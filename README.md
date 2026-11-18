# Assistant

Launch development is tracked in the private **assistant** repository. See the
[current progress](docs/launch/PROGRESS.md), [launch roadmap](docs/launch/ROADMAP.md),
[local backend setup](backend/README.md) and [contribution workflow](CONTRIBUTING.md).
The existing Mac app below still uses its original personal API-key flow while
the commercial account, billing and backend integration are developed.
For the separate local Mac account interface, see [Account Preview setup](docs/launch/MAC_ACCOUNT_PREVIEW.md).
For the local credit ledger and timed-session backend, see [session setup](docs/launch/CREDIT_SESSIONS.md).

A native macOS overlay for live technical interviews. It transcribes the microphone and the call audio, detects when
the interviewer has finished a question, and streams an answer from Claude as Short and Detailed bullet points with
highlighted keywords, plus Notes that explain each key term.

The project has no third-party dependencies. It builds from source with SwiftPM, and Xcode isn't required.

## Setup instructions for Claude Code

If you are Claude Code setting this up for someone, follow these steps in order. Commands run from this folder.

**Rules**

- Never ask the user to paste an API key into chat, and never print, log or commit a key.
- Don't re-save keys during a rebuild. Keys stay in Keychain across updates.
- Steps 4 and 5 call paid APIs, but only for a few cents. Tell the user before running them.
- Steps marked **Person** need the user. You can't grant macOS permissions on their behalf.

**1. Check requirements**

```bash
sw_vers -productVersion
swift --version
```

macOS must be 14.2 or later. If `swift` is missing, ask the user to run `xcode-select --install` and wait for it to finish.

**2. Build, test and install**

```bash
scripts/install.sh
```

This builds the app, runs the offline self-test, installs `/Applications/Assistant.app` and opens it. A passing run prints `N/N checks passed` with both numbers equal. Stop and investigate if it doesn't.

**3. Add keys (Person)**

The user needs Anthropic and AssemblyAI keys. Deepgram is optional, and is only used if selected.

In the app, click **Keys & resume** and paste the keys there. It saves each key to Keychain.

| Service | Purpose | Get a key |
|---|---|---|
| Anthropic | Answers and question detection | console.anthropic.com |
| AssemblyAI | Speech to text (default) | assemblyai.com |
| Deepgram | Speech to text (alternative) | deepgram.com |

The Anthropic account must have access to `claude-sonnet-5-5` (answers) and `claude-haiku-5-5` (question detection).

**4. Test the services without audio devices**

macOS may show a Keychain prompt the first time. The user should click **Always Allow**.

```bash
A=/Applications/Assistant.app/Contents/MacOS/Assistant
"$A" --ask "What is a Kubernetes liveness probe?"
"$A" --classify "How would you debug a pod stuck in CrashLoopBackOff?"
say -o /tmp/assistant_test.wav --data-format=LEI16@16000 --file-format=WAVE "How would you debug a pod stuck in crash loop back off in Kubernetes?"
"$A" --transcribe /tmp/assistant_test.wav --assemblyai
"$A" --transcribe /tmp/assistant_test.wav
```

Expected results:

- `--ask` prints `## Short`, `## Detailed` and `## Notes`.
- `--classify` prints `complete`.
- The first `--transcribe` prints text from AssemblyAI, and the second from Deepgram. Skip the second if there's no Deepgram key.

**5. Test the full answer flow**

```bash
"$A" --e2e /tmp/assistant_test.wav
"$A" --emulate
"$A" --answer-test
```

`--e2e` plays the audio file through transcription, question detection and Claude, and prints timings. `--emulate` plays a scripted interview. `--answer-test` asks 12 questions and reports any format problems.

Occasional `PROBLEM` lines in `--answer-test` are known, such as a bullet with no highlight or 4 bullets in a part. Treat errors, missing sections or empty answers as failures.

**6. Test a real call (Person)**

1. Optional: click **Upload PDF** in the overlay and choose a PDF. It is parsed and saved automatically; the status changes to **Uploaded**, with **Change** and **Remove** buttons. Scanned pages use on-device OCR. Check extracted text under **Keys & resume > Context** if needed. Add a job description under **Keys & resume > Context** if desired. The app works without a resume, using a general DevOps, SRE and platform profile.
2. Click **Start**. Allow **Microphone** and **System Audio Recording** when asked, then click Start again if audio doesn't arrive.
3. Join a Meet, Zoom or Teams call with another person, or play an interview question from a video, and use headphones.
4. Check that the transcript shows both Me and Interviewer lines, and that an answer appears after a question.
5. To test alone with only a mic, turn on **Solo test: treat my mic as the interviewer**.

To grant permissions manually, use System Settings > Privacy & Security. The **Screen** button separately needs Screen Recording permission.

**7. Report back**

Summarise which steps passed, any errors, and the timings. Session files are in `~/Library/Application Support/Assistant/sessions/`. Each has `transcript.md`, `answers.md` and `metrics.csv`. These may contain private conversations, so ask before sharing them.

## Controls

The window has Start, Auto/Manual, Answer, Screen, and quit controls, with settings for sensitivity, model, length, tone and text size.

Click the percentage button at the top-right to cycle glass opacity: 100% → 70% → 30% → 20% → 5% → 100%.
100% is the strongest glass effect, never a solid background. Each lower level makes the glass more
transparent while keeping the text readable. There is no dropdown, and the choice is remembered.

**Upload PDF** imports PDFs up to 25 MB and 30 pages. Parsing and OCR run locally; the original PDF
is not uploaded. Saved text is included in Claude answer requests as context, without model training or
fine-tuning by this app. Resume facts inform relevant experience answers; unsupported experience must
not be invented. Changes apply to the next answer. Click **Change** or **Remove** to clear the current resume and return to **Upload PDF**; then choose a new PDF if desired. Edit or clear the saved text under **Keys & resume > Context**. There is no separate resume window.

| Hotkey | Action |
|---|---|
| ⌘⌥S | Start or stop |
| ⌘⌥↩ | Answer now |
| ⌘⌥A | Auto or manual |
| ⌘⌥H | Hide or show |
| ⌘⌥L | Click-through |
| ⌘⌥↑ / ↓ | Background opacity |
| ⌘⌥← / → | Previous or next answer |
| ⌘⌥J / K | Scroll down or up |
| ⌘⌥Q | Quit |

## Local meeting screen monitoring

Click the **eye button** beside Screen. Click Refresh and choose the window showing the
meeting's shared question (Meet, Teams, Zoom, or another app), then click **Monitor**.
The selected window is captured every two seconds and read using on-device OCR. A question
appears after two matching scans. Review or edit it, then press **Enter** inside Assistant
or click **Answer ↩**. Shift-Enter inserts a newline in the question editor. The existing
⌘⌥↩ shortcut also answers a pending screen question. Enter in the typed-question field
submits that field; when empty it answers the pending screen question.

Screen monitoring works independently of audio Start. It never automatically answers a
screen question or calls a model to detect one. The existing audio Auto mode still applies
to spoken questions; select Manual if you want all answers to wait for confirmation.
Question detection uses local English prompt patterns; Dismiss skips a prompt, and Pause
stops capture. Refresh after a meeting window closes or changes. The window selection is
not saved and monitoring does not start automatically on launch.

Only the selected window is captured; screenshots are neither saved nor uploaded. Pressing
Answer sends the reviewed text and normal answer context to your configured API. OCR can
misread small text, multi-column code, formulas or diagrams; use the existing manual Screen
button when needed (that button sends a screenshot to the API). Screen Recording permission
is required. This feature only exists in this local source/build and has not been pushed.

## How it works

| Need | Approach |
|---|---|
| You vs. them | Mic and call audio are separate streams |
| Call audio | ScreenCaptureKit audio when Screen Recording permission is available; Core Audio process tap fallback with System Audio Recording permission |
| Several interviewers | Speaker labels on the call audio stream |
| Speech to text | AssemblyAI by default, with Deepgram selectable |
| Is it a question? | Local rules first, then Claude Haiku for unclear cases |
| Interviewer pauses | A hold after they stop talking, set by Sensitivity. A hidden draft starts during the hold and is shown only if they stay silent |
| Speed | Sonnet with thinking off, and a prompt cache warmed at Start |
| Data sent per answer | Cached resume and role, the last 40 transcript lines, the last 2 Short answers, and the current question |
| Saved data | Text only, in `~/Library/Application Support/Assistant/`. Audio is never written to disk |
| Keys | Keychain. The environment variables `ANTHROPIC_API_KEY`, `ASSEMBLYAI_API_KEY` and `DEEPGRAM_API_KEY` override it |

## Command-line checks

Use `/Applications/Assistant.app/Contents/MacOS/Assistant` with one of these:

| Flag | What it does | Paid API calls |
|---|---|---|
| `--selftest` | Logic checks | No |
| `--capture-exclusion-test` | Local full-display capture test using a synthetic marker. Launch with `open -n`; writes only results to `$TMPDIR/assistant-capture-exclusion-test.json` | No |
| `--meeting-audio-check file.wav` | Plays a synthetic WAV through the Mac output and measures loopback audio. Launch with `open -n`; saves only callback count, peak level and backend to `$TMPDIR/assistant-meeting-audio-check.json`, never audio | No |
| `--demo` | Plays a scripted conversation in the app | No |
| `--ask "question"` | Answers one question | Yes |
| `--classify "text"` | Runs question detection | Yes |
| `--transcribe file.wav [--assemblyai]` | Streams a 16 kHz mono WAV to speech to text | Yes |
| `--e2e file.wav [--deepgram]` | Runs the full pipeline on a recording | Yes |
| `--emulate` | Plays a scripted interview | Yes |
| `--answer-test` | Checks answer format across 12 questions | Yes |
| `--latency-test [runs]` | Compares time to first text across models | Yes |
| `--benchmark [runs]` | Measures Claude latency | Yes |
| `--render-card out.png "question"` | Draws a real answer to an image | Yes |
| `--tap-test` | Records 15 s of call audio to the data folder. Launch with `open` | No |

`ASSISTANT_RESUME_TERMS="employer one,employer two"` makes `--answer-test` flag technical answers that mention those names.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Only your voice is transcribed | Enable Assistant under System Audio Recording, in Privacy & Security, then restart the session |
| 401 errors | The key is wrong or was replaced. Re-enter it in Keys & resume |
| Model not found | The Anthropic account lacks access to the model. Choose another under Model |
| Interviewer repeated under Me | Use headphones |
| Permissions lost after an update | Check that the build was installed with `scripts/install.sh`, which keeps the app's signing identity |

## Limits

- Answers can be wrong. Check facts before relying on them.
- Time to first text is usually around 1 s, but isn't guaranteed.
- Speaker labels can sometimes split one voice into two speakers.
- **Visible in share** controls capture behavior immediately and is remembered. On allows capture; Off requests exclusion using the legacy macOS window flag for the overlay, Settings and resume file chooser. Off is experimental: meeting apps and recorders may still capture them. Do not assume invisibility during full-display sharing; verify from another participant's view. Use window/tab sharing or a separate unshared display for reliable separation.
- Recording a conversation may require everyone's consent where you live. Check before using it.
- Interview rules may restrict live assistance. Check the rules that apply to you.
- The app is ad-hoc signed, so build it on each Mac instead of copying the built app.
