import Foundation

/// Replays conversations against TurnEngine on a simulated clock, ticking every 50 ms like the app.
/// Assumes the Balanced setting: 0.8 s hold after a finished question, 4 s after an unfinished one.
struct TurnScenario {
    enum Event {
        case interim(String)
        case final(String)
        case end
        case me(String)
        case classified(TurnIntent)
        case manual
        case auto(Bool)
        case audio(Bool)
    }

    struct Result {
        var commits: [String] = []
        var lastCommitAt: Double?
        var drafts = 0
        var retracts = 0
    }

    let name: String
    let events: [(Double, Event)]
    let commits: [String]
    var shownAt: Double? = nil
    var drafts: Int? = nil
    var retracts: Int? = nil

    func run() -> Result {
        var engine = TurnEngine()
        var result = Result()
        var classifyID = 0
        var audioOn = false
        let base = Date(timeIntervalSince1970: 1_000_000)

        func absorb(_ actions: [TurnEngine.Action], at time: Double) {
            for action in actions {
                switch action {
                case .commit(let text):
                    result.commits.append(text)
                    result.lastCommitAt = time
                case .speculate: result.drafts += 1
                case .classify(let id, _): classifyID = id
                case .retractAnswer:
                    result.retracts += 1
                    if !result.commits.isEmpty { result.commits.removeLast() }
                case .cancelSpeculation: break
                }
            }
        }

        var pending = events
        let end = (events.last?.0 ?? 0) + 10
        var time = 0.0
        while time <= end {
            let now = base.addingTimeInterval(time)
            while let next = pending.first, next.0 <= time {
                pending.removeFirst()
                switch next.1 {
                case .interim(let text): absorb(engine.themInterim(text, at: now), at: time)
                case .final(let text): absorb(engine.themFinal(text, at: now), at: time)
                case .end: absorb(engine.themEndOfSpeech(at: now), at: time)
                case .me(let text): absorb(engine.meSpoke(wordCount: QuestionDetector.wordsOf(text).count), at: time)
                case .classified(let intent): absorb(engine.classified(id: classifyID, intent: intent, at: now), at: time)
                case .manual:
                    if let text = engine.manualCommit(interim: "", fallback: nil, at: now) {
                        result.commits.append(text)
                        result.lastCommitAt = time
                    }
                case .auto(let on): absorb(engine.setAutoAnswer(on), at: time)
                case .audio(let on): audioOn = on
                }
            }
            absorb(engine.audio(level: audioOn ? 0.5 : 0, at: now), at: time)
            absorb(engine.tick(at: now), at: time)
            time += 0.05
        }
        return result
    }

    static let all: [TurnScenario] = [
        TurnScenario(name: "duplicate silence signal after a finished answer changes nothing",
                     events: [(0, .final("How would you debug a failing pod?")), (0, .end), (1.2, .end)],
                     commits: ["How would you debug a failing pod?"], shownAt: 0.8, drafts: 1),
        TurnScenario(name: "noise interim then silence still answers",
                     events: [(0, .final("How would you debug a failing pod?")), (0, .end),
                              (0.3, .interim("in the")), (1.5, .end)],
                     commits: ["How would you debug a failing pod?"], shownAt: 2.3, drafts: 2),
        TurnScenario(name: "complete question waits only for the hold",
                     events: [(0, .final("How would you debug a failing pod?")), (0, .end)],
                     commits: ["How would you debug a failing pod?"], shownAt: 0.8, drafts: 1),
        TurnScenario(name: "pause after dangling words keeps listening",
                     events: [(0, .final("So how would you")), (0, .end), (2, .interim("debug a")),
                              (2.5, .final("debug a failing pod?")), (2.5, .end)],
                     commits: ["So how would you debug a failing pod?"], shownAt: 3.3, drafts: 1),
        TurnScenario(name: "resuming within the hold drops the draft unseen",
                     events: [(0, .final("How would you debug a pod?")), (0, .end), (0.5, .interim("in production")),
                              (1, .final("In production, with no logs?")), (1, .end)],
                     commits: ["How would you debug a pod? In production, with no logs?"], shownAt: 1.8, drafts: 2, retracts: 0),
        TurnScenario(name: "continuing after the answer appears redoes it",
                     events: [(0, .final("How would you debug a pod?")), (0, .end), (2, .interim("and what about")),
                              (3, .final("And what about the node?")), (3, .end)],
                     commits: ["How would you debug a pod? And what about the node?"], shownAt: 3.8, retracts: 1),
        TurnScenario(name: "small talk never answers",
                     events: [(0, .final("Can you hear me okay?")), (0, .end), (3, .final("How are you doing today?")), (3, .end)],
                     commits: []),
        TurnScenario(name: "short acknowledgement never answers",
                     events: [(0, .final("Okay, great.")), (0, .end), (2, .final("Thanks.")), (2, .end)], commits: []),
        TurnScenario(name: "narration then classifier says not a question",
                     events: [(0, .final("We've been migrating most of our workloads to Kubernetes.")), (0, .end),
                              (0.3, .classified(.notQuestion))],
                     commits: []),
        TurnScenario(name: "scenario setup waits for the actual question",
                     events: [(0, .final("Suppose you have a hundred nodes and the API server gets slow.")), (0, .end),
                              (0.3, .classified(.incomplete)), (2, .interim("how would you")),
                              (3, .final("How would you find the cause?")), (3, .end)],
                     commits: ["Suppose you have a hundred nodes and the API server gets slow. How would you find the cause?"],
                     shownAt: 3.8),
        TurnScenario(name: "setup with no question never shows an answer",
                     events: [(0, .final("Suppose you have a hundred nodes and the API server gets slow.")), (0, .end),
                              (0.3, .classified(.incomplete))],
                     commits: []),
        TurnScenario(name: "indirect question found by classifier",
                     events: [(0, .final("I'm really curious about scaling at your last company.")), (0, .end),
                              (0.3, .classified(.complete))],
                     commits: ["I'm really curious about scaling at your last company."], shownAt: 1.1),
        TurnScenario(name: "stale classifier result is ignored after they resume",
                     events: [(0, .final("We run a pretty large multi region deployment today.")), (0, .end),
                              (0.2, .interim("and we also run")), (0.3, .classified(.complete))],
                     commits: []),
        TurnScenario(name: "candidate replying cancels the pending answer",
                     events: [(0, .final("How would you debug a pod?")), (0, .end), (0.4, .me("I would start with the logs"))],
                     commits: [], drafts: 1),
        TurnScenario(name: "candidate's one word reply doesn't cancel",
                     events: [(0, .final("How would you debug a pod?")), (0, .end), (0.4, .me("Sure"))],
                     commits: ["How would you debug a pod?"], shownAt: 0.8),
        TurnScenario(name: "acknowledgement after the answer doesn't retract it",
                     events: [(0, .final("How would you debug a pod?")), (0, .end), (2, .interim("okay great")), (2.5, .final("Okay, great."))],
                     commits: ["How would you debug a pod?"], retracts: 0),
        TurnScenario(name: "next question after the window is a new turn",
                     events: [(0, .final("How would you debug a pod?")), (0, .end), (20, .final("What is etcd?")), (20, .end)],
                     commits: ["How would you debug a pod?", "What is etcd?"], shownAt: 20.8, retracts: 0),
        TurnScenario(name: "question mark added at a pause doesn't end the question",
                     events: [(0, .final("Great. So how would you?")), (0, .end), (2, .final("debug a failing pod?")), (2, .end)],
                     commits: ["Great. So how would you? debug a failing pod?"], shownAt: 2.8, drafts: 1),
        TurnScenario(name: "question ending in a preposition is finished",
                     events: [(0, .final("What is etcd used for?")), (0, .end)],
                     commits: ["What is etcd used for?"], shownAt: 0.8),
        TurnScenario(name: "earlier narration stays out of the question",
                     events: [(0, .final("I lead platform.")), (0, .end), (1, .final("Then how do you handle upgrades?")), (1, .end)],
                     commits: ["Then how do you handle upgrades?"], shownAt: 1.8),
        TurnScenario(name: "classifier narration stays out of the question",
                     events: [(0, .final("Thanks for joining, I lead the platform team here today.")), (0, .end),
                              (0.3, .classified(.notQuestion)), (3, .final("How do you handle upgrades?")), (3, .end)],
                     commits: ["How do you handle upgrades?"], shownAt: 3.8),
        TurnScenario(name: "audio resuming stops an early answer before any text arrives",
                     events: [(0, .audio(true)), (1, .audio(false)), (1.6, .final("So how would you")), (1.6, .end),
                              (3.5, .audio(true)), (6.5, .audio(false)),
                              (7.1, .final("debug a failing pod?")), (7.1, .end)],
                     commits: ["So how would you debug a failing pod?"], shownAt: 7.3, retracts: 0),
        TurnScenario(name: "hold counts from when their audio stopped",
                     events: [(0, .audio(true)), (2, .audio(false)), (2.6, .final("How do you scale Kafka?")), (2.6, .end)],
                     commits: ["How do you scale Kafka?"], shownAt: 2.8, drafts: 1),
        TurnScenario(name: "brief noise doesn't cancel the answer",
                     events: [(0, .final("How do you scale Kafka?")), (0, .end), (0.3, .audio(true)), (0.4, .audio(false))],
                     commits: ["How do you scale Kafka?"], shownAt: 0.8, drafts: 1),
        TurnScenario(name: "longer noise delays but doesn't lose the answer",
                     events: [(0, .final("How do you scale Kafka?")), (0, .end), (0.3, .audio(true)), (0.8, .audio(false))],
                     commits: ["How do you scale Kafka?"], shownAt: 2.0, drafts: 2),
        TurnScenario(name: "manual mode never auto-answers",
                     events: [(0, .auto(false)), (0, .final("How would you debug a pod?")), (0, .end)], commits: []),
        TurnScenario(name: "manual trigger answers immediately",
                     events: [(0, .auto(false)), (0, .final("How would you debug a pod?")), (0, .end), (1, .manual)],
                     commits: ["How would you debug a pod?"], shownAt: 1),
        TurnScenario(name: "manual trigger overrides small talk",
                     events: [(0, .final("Nice weather there today.")), (0, .end), (1, .manual)],
                     commits: ["Nice weather there today."], shownAt: 1),
        TurnScenario(name: "fillers after an answer never withdraw it",
                     events: [(0, .final("How would you debug a failing pod?")), (0, .end), (1, .final("Hmm.")), (1.2, .end),
                              (1.5, .final("ठीक है, ठीक है।")), (1.6, .end), (2, .final("嗯。")), (2.2, .interim("um uh"))],
                     commits: ["How would you debug a failing pod?"], shownAt: 0.8, retracts: 0),
        TurnScenario(name: "fillers during the hold don't delay the answer",
                     events: [(0, .final("How would you debug a failing pod?")), (0, .end), (0.3, .final("Um,")), (0.4, .end)],
                     commits: ["How would you debug a failing pod?"], shownAt: 0.8, drafts: 1),
        TurnScenario(name: "short remark after an answer doesn't withdraw it",
                     events: [(0, .final("How would you debug a failing pod?")), (0, .end), (1.5, .final("Got that?"))],
                     commits: ["How would you debug a failing pod?"], retracts: 0),
        TurnScenario(name: "chat after the short window keeps the answer",
                     events: [(0, .final("How would you debug a failing pod?")), (0, .end), (5, .final("So I studied Java last semester, it was hard.")), (5, .end)],
                     commits: ["How would you debug a failing pod?"], retracts: 0),
        TurnScenario(name: "turning auto off during a hold stops it",
                     events: [(0, .final("How would you debug a pod?")), (0, .end), (0.3, .auto(false))], commits: []),
        TurnScenario(name: "unfinished question answers after the long hold",
                     events: [(0, .final("So how would you")), (0, .end)], commits: ["So how would you"], shownAt: 4, drafts: 0),
    ]

    static let intentCorpus: [(text: String, verdict: Verdict)] = [
        ("Walk me through how DNS works.", .question),
        ("Explain the CAP theorem", .question),
        ("So what's your experience with Terraform?", .question),
        ("Have you ever run Kafka in production?", .question),
        ("And why did you choose Istio over Linkerd?", .question),
        ("Could you describe your on-call process?", .question),
        ("Design a logging pipeline for a thousand services.", .question),
        ("Write a Bash script that rotates logs", .question),
        ("How do you handle secrets in Kubernetes?", .question),
        ("What happens when you run kubectl apply?", .question),
        ("Right, and how would that fail?", .uncertain),
        ("Tell me more.", .question),
        ("What is an SLO?", .question),
        ("Which metrics would you alert on?", .question),
        ("Why?", .uncertain),
        ("So, are we going to play badminton tomorrow?", .uncertain),
        ("Hi, Aru, how you doing?", .statement),
        ("Mm-hmm.", .statement),
        ("Uh-huh.", .statement),
        ("ठीक है, ठीक है, ठीक है।", .statement),
        ("हाँ सही बात है।", .statement),
        ("嗯嗯嗯。", .statement),
        ("तो बढ़िया है ना और क्या?", .uncertain),
        ("So can you tell me what are the main components of Kubernetes?", .question),
        ("Thanks.", .statement),
        ("Got it.", .statement),
        ("That's interesting.", .statement),
        ("Please share your screen.", .statement),
        ("You're on mute.", .statement),
        ("Are you ready?", .statement),
        ("Nice to meet you.", .statement),
        ("Design is a big part of our team culture here.", .uncertain),
        ("Our stack is mostly Go and Python running on EKS.", .uncertain),
        ("Suppose you have a hundred nodes in a single cluster.", .uncertain),
        ("I'd say the team has grown a lot this last year.", .uncertain),
    ]
}
