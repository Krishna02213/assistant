import Combine
import Foundation

enum PreviewMeterState: String, Decodable {
    case preparing, active, paused, stopped, expired, exhausted
    var isOpen: Bool { [.preparing, .active, .paused].contains(self) }
    var title: String {
        switch self {
        case .preparing: return "Preparing"
        case .active: return "Running"
        case .paused: return "Paused"
        case .stopped: return "Stopped"
        case .expired: return "Connection expired"
        case .exhausted: return "Test minutes used up"
        }
    }
}

struct PreviewMeterSession: Decodable, Equatable {
    let id: String
    let user_id: String
    let state: PreviewMeterState
    let active_ms: Int
    let charged_seconds: Int
    let reserved_seconds: Int
    let last_metered_ms: Int?
    let lease_expires_ms: Int?
    let command_version: Int
}

struct PreviewMeterWallet: Decodable, Equatable {
    let available_seconds: Int
    let reserved_seconds: Int
    var total: Int { available_seconds + reserved_seconds }
}

struct PreviewMeterSnapshot: Decodable, Equatable {
    let session: PreviewMeterSession
    let wallet: PreviewMeterWallet
    let server_time_ms: Int
    let simulated_services: Bool

    func validated(for persona: PreviewPersona, sessionID: String? = nil) throws -> Self {
        guard simulated_services == !persona.isManaged, session.user_id == persona.rawValue,
              UUID(uuidString: session.id) != nil, sessionID == nil || session.id == sessionID,
              session.active_ms >= 0, session.charged_seconds >= 0, session.reserved_seconds >= 0,
              session.command_version >= 0, wallet.available_seconds >= 0, wallet.available_seconds <= Int(Int32.max),
              wallet.reserved_seconds >= 0, wallet.reserved_seconds <= Int(Int32.max),
              wallet.reserved_seconds == session.reserved_seconds, server_time_ms > 0 else {
            throw PreviewAccountError.response
        }
        if session.state == .active || session.state == .preparing {
            guard let deadline = session.lease_expires_ms, deadline > server_time_ms,
                  deadline - server_time_ms <= 15_000 else { throw PreviewAccountError.response }
        } else if session.lease_expires_ms != nil { throw PreviewAccountError.response }
        return self
    }
}

enum PreviewMeterAction: String { case activate, heartbeat, pause, resume, stop }

@MainActor
protocol PreviewMeterService {
    func currentMeter(_ persona: PreviewPersona) async throws -> PreviewMeterSnapshot?
    func prepareMeter(_ persona: PreviewPersona, key: String) async throws -> PreviewMeterSnapshot
    func commandMeter(_ persona: PreviewPersona, id: String, action: PreviewMeterAction,
                      key: String, version: Int?) async throws -> PreviewMeterSnapshot
}

extension PreviewBackendClient: PreviewMeterService {
    func currentMeter(_ persona: PreviewPersona) async throws -> PreviewMeterSnapshot? {
        struct Current: Decodable { let current: PreviewMeterSnapshot? }
        let response: Current = try await request("v1/sessions/current", persona: persona)
        return try response.current?.validated(for: persona)
    }
    func prepareMeter(_ persona: PreviewPersona, key: String) async throws -> PreviewMeterSnapshot {
        let value: PreviewMeterSnapshot = try await request("v1/sessions", persona: persona, method: "POST", key: key)
        return try value.validated(for: persona)
    }
    func commandMeter(_ persona: PreviewPersona, id: String, action: PreviewMeterAction,
                      key: String, version: Int?) async throws -> PreviewMeterSnapshot {
        guard UUID(uuidString: id) != nil else { throw PreviewAccountError.response }
        let value: PreviewMeterSnapshot = try await request("v1/sessions/\(id)/\(action.rawValue)", persona: persona,
                                                          method: "POST", key: key, version: version)
        return try value.validated(for: persona, sessionID: id)
    }
}

@MainActor
final class PreviewMeterModel: ObservableObject {
    @Published private(set) var snapshot: PreviewMeterSnapshot?
    @Published private(set) var isBusy = false
    @Published private(set) var needsRecovery = false
    @Published private(set) var message: String?
    @Published private(set) var isEnabled = false
    var onInactive: (() -> Void)?
    func renewIdentity(_ value: PreviewPersona) {
        guard persona?.storageKey == value.storageKey else { return }
        persona = value
    }
    private let service: (any PreviewMeterService)?
    private var persona: PreviewPersona?
    private var generation = 0
    private var request: Task<PreviewMeterSnapshot?, Error>?
    private var heartbeat: Task<Void, Never>?
    private var audioAdmissions = 0
    func withAudioContext<T>(_ body: @MainActor (PreviewPersona, PreviewMeterSession) async throws -> T) async throws -> T {
        guard let (persona, session) = activeAnswerContext else { throw ContinuousAudioError.interrupted }
        audioAdmissions += 1
        defer { audioAdmissions -= 1 }
        return try await body(persona, session)
    }
    private var receivedUptime = ProcessInfo.processInfo.systemUptime
    private let automaticHeartbeat: Bool

    init(service: (any PreviewMeterService)?, automaticHeartbeat: Bool = true) {
        self.service = service
        self.automaticHeartbeat = automaticHeartbeat
    }

    func attach(_ persona: PreviewPersona, enabled: Bool) async {
        _ = await detach()
        self.persona = persona
        isEnabled = enabled && service != nil
        if isEnabled { await recover() }
    }

    // Local preview logout ends the meter; it does not invoke real provider auth.
    @discardableResult func detach() async -> Bool {
        onInactive?()
        generation += 1
        heartbeat?.cancel(); heartbeat = nil
        request?.cancel(); request = nil
        let previous = snapshot
        let owner = persona
        snapshot = nil; persona = nil; isEnabled = false; isBusy = false
        message = nil; needsRecovery = false
        guard let previous, previous.session.state.isOpen, let owner, let service else { return true }
        do {
            _ = try await service.commandMeter(owner, id: previous.session.id, action: .stop, key: UUID().uuidString, version: nil)
            return true
        } catch { return false } // No renewals; the existing lease still bounds billing.
    }

    private func run(_ operation: @escaping @MainActor (Int) async throws -> PreviewMeterSnapshot?, interrupt: Bool = false) async {
        guard isEnabled, !isBusy || interrupt else { return }
        generation += 1
        let current = generation
        request?.cancel()
        isBusy = true; message = nil
        let job = Task { try await operation(current) }
        request = job
        defer { if generation == current { isBusy = false; request = nil } }
        do {
            let value = try await job.value
            guard current == generation else { return }
            snapshot = value; needsRecovery = false
            receivedUptime = ProcessInfo.processInfo.systemUptime
            if value?.session.state == .active { startHeartbeat() }
            else { heartbeat?.cancel(); heartbeat = nil; onInactive?() }
        } catch {
            guard current == generation else { return }
            heartbeat?.cancel(); heartbeat = nil
            needsRecovery = true
            onInactive?()
            message = (error as? PreviewAccountError)?.localizedDescription ?? PreviewAccountError.unavailable.localizedDescription
        }
    }

    func recover(pauseActive: Bool = true) async {
        if pauseActive { onInactive?() }
        guard let persona, let service else { return }
        await run { current in
            guard let value = try await service.currentMeter(persona) else { return nil }
            guard current == self.generation else { throw CancellationError() }
            // An app restart must not silently sustain an old running lease.
            if pauseActive && (value.session.state == .active || value.session.state == .preparing) {
                return try await service.commandMeter(persona, id: value.session.id,
                    action: value.session.state == .active ? .pause : .stop, key: UUID().uuidString,
                    version: value.session.state == .active ? value.session.command_version : nil)
            }
            return value
        }
    }

    func start(whenReady: @escaping @MainActor () async throws -> Void = {}) async {
        guard let persona, let service, !needsRecovery, snapshot?.session.state.isOpen != true else { return }
        await run { current in
            let prepared = try await service.prepareMeter(persona, key: UUID().uuidString)
            guard current == self.generation else { throw CancellationError() }
            self.snapshot = prepared
            do {
                try await whenReady()
                guard current == self.generation else { throw CancellationError() }
                return try await service.commandMeter(persona, id: prepared.session.id, action: .activate,
                                                      key: UUID().uuidString, version: prepared.session.command_version)
            } catch {
                // Preparation/readiness is free. Safety-stop also covers an uncertain activation.
                _ = try? await service.commandMeter(persona, id: prepared.session.id, action: .stop,
                                                    key: UUID().uuidString, version: nil)
                throw error
            }
        }
    }

    // Hiding the workspace must interrupt a pending renewal, then read the
    // authoritative version before pausing. A late renewal cannot restore it.
    func suspend() async {
        onInactive?()
        heartbeat?.cancel(); heartbeat = nil
        guard let persona, let service else { return }
        await run({ current in
            guard let value = try await service.currentMeter(persona) else { return nil }
            guard current == self.generation else { throw CancellationError() }
            if value.session.state == .active || value.session.state == .preparing {
                return try await service.commandMeter(persona, id: value.session.id,
                    action: value.session.state == .active ? .pause : .stop, key: UUID().uuidString,
                    version: value.session.state == .active ? value.session.command_version : nil)
            }
            return value
        }, interrupt: true)
    }

    func act(_ action: PreviewMeterAction) async {
        if action == .pause || action == .stop { onInactive?() }
        guard let persona, let service, let value = snapshot,
              action == .stop || !needsRecovery else { return }
        await run({ _ in
            try await service.commandMeter(persona, id: value.session.id, action: action,
                                           key: UUID().uuidString, version: action == .stop ? nil : value.session.command_version)
        }, interrupt: action == .stop)
    }

    private func startHeartbeat() {
        guard automaticHeartbeat, heartbeat == nil else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard let self, self.snapshot?.session.state == .active, !self.needsRecovery else { return }
                while self.isBusy || self.audioAdmissions > 0 {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    guard self.snapshot?.session.state == .active, !self.needsRecovery else { return }
                }
                await self.act(.heartbeat)
            }
        }
    }

    var activeAnswerContext: (PreviewPersona, PreviewMeterSession)? {
        guard isEnabled, !isBusy, !needsRecovery, let persona, let value = snapshot,
              value.session.state == .active, let deadline = value.session.lease_expires_ms,
              Double(deadline - value.server_time_ms) > (ProcessInfo.processInfo.systemUptime - receivedUptime) * 1000 else { return nil }
        return (persona, value.session)
    }

    // Display estimates use uptime, never the Mac's adjustable wall clock. The
    // backend clock/lease remains authoritative and the estimate cannot go negative.
    func estimatedActiveMilliseconds(uptime: Double = ProcessInfo.processInfo.systemUptime) -> Int {
        guard let value = snapshot else { return 0 }
        guard value.session.state == .active, !needsRecovery, let end = value.session.lease_expires_ms else { return value.session.active_ms }
        let elapsed = max(0, min(Double(end - value.server_time_ms), (uptime - receivedUptime) * 1000))
        return value.session.active_ms + Int(elapsed)
    }

    func remainingSeconds(uptime: Double = ProcessInfo.processInfo.systemUptime) -> Int? {
        guard let value = snapshot else { return nil }
        let elapsed = estimatedActiveMilliseconds(uptime: uptime) - value.session.active_ms
        let fraction = value.session.state.isOpen ? value.session.active_ms % 1000 : 0
        let milliseconds = max(0, value.wallet.total * 1000 - fraction - elapsed)
        return (milliseconds + 999) / 1000
    }
}
