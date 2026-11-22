# Explicit one-shot real audio capture check

The separate Mac workspace now offers **Real audio capture check**. Stop other
sessions, expand the disclosure and choose **Start capture check**. This is the
first opt-in hardware path in the new account flow. It collects one second of
resampled microphone PCM and one second of system-audio PCM, closes the devices,
then sends that pair only to the loopback relay. The relay still returns simulated
transcripts; no real STT or Claude service is enabled. It is not continuous meeting
capture, synchronized channel streaming or useful speech recognition yet.

The UI explains capture, local-only transport, no saved content and the test-minute
charge before the action. Nothing starts just by signing in or opening the panel.
Microphone access and Screen & System Audio Recording access are requested only
by this explicit action. If permission is refused, the check stops before reserving
credits or opening capture sources. The preview bundle includes microphone and
system-audio usage descriptions. macOS may require granting access in System
Settings/relaunching; repeated automatic prompts/settings changes are not performed.

## Readiness and bounded data

After permission, a free preparing session is created. MicCapture and an audio-only
ScreenCaptureKit output produce 16 kHz mono signed Int16 PCM. No screen output,
image encoding, file recording, Core Audio fallback or external provider is used by
this check. ScreenCaptureKit excludes the app's own output. The microphone path
validates its device format and explicitly downmixes. Silent system audio may not
produce enough frames; the check fails closed rather than claiming both sources
are ready. Play an appropriate local test sound for a later authorized device check.

Callback threads write into one lock-protected mailbox, capped at 32,000 bytes per
source and 64,000 total. Oversized callbacks are trimmed, closed mailboxes drop late
frames, and no Task is created per packet. Both samples must be full before taking
the pair. A five-second readiness watchdog requests source shutdown; OS start/stop
completion can still depend on the framework. The code awaits system-stream stop
before activation and rechecks the deadline. Only then can the meter activate and
send the two bounded requests. Failure of permission/readiness never activates
billable time. Failed preparation requests an unversioned stop to release credit.
An uncertain network activation/stop still requires authoritative meter recovery.

Each source sample is independent; clock synchronization, echo handling and
continuous queues are not implemented here. Resampling uses the existing streaming
converter. Generated stereo 44.1/48 kHz checks account for initial converter priming
instead of assuming the first output packet has the full nominal duration.

The native flow validates relay channel, sequence, format, simulation flags and
output size, then automatically stops its owned session. Pausing/stopping, hiding,
logout/account switch and explicit cancellation stop capture and invalidate queued
or late work. A stale cleanup task checks its session ID before stopping anything.
No raw PCM or capture-check transcript is persisted. Successful result text is
memory-only and clears on logout. Cancelling OS permission dialogs themselves is
left to the user; a late permission result cannot start cancelled work.

MicCapture also now ignores queued configuration-change notifications after Stop,
clears its handler and tears down on initial start failure. The installed personal
app bundle remains untouched; this source fix applies on future builds.

## Verification and limits

The preview builds and all 152 preview checks plus 138 existing offline checks pass
(290 total). New cases exercise bounded mailbox/drain/late data, generated resampling,
readiness-before-activation, denied permissions, setup failure, one-source timeout,
automatic stop and cancellation while permissions are pending. Tests use generated
PCM and mocked capture sources only, never request permissions or open devices.

With a migrated local-ledger backend, --capture-smoke also uses mock sources. It
verifies failed dual readiness charges zero, then a ready generated pair reaches
the real Swift HTTP client/relay and auto-stops. Visible QA only reviewed the
expanded disclosure and button; Start capture check was not invoked during QA.
Usage keys were checked in the built plist. No paid API call was made.

Real-device success/denial/revocation, device switching, sleep/wake, OS-version and
fresh-install permission checks are still unverified. Do not call this production
capture-ready. Continuous capture/backpressure, real dual-source preparation,
transcription/provider costs and the other launch gates remain work.

Implementation references: [Apple microphone usage description](https://developer.apple.com/documentation/bundleresources/information-property-list/nsmicrophoneusagedescription),
[ScreenCaptureKit audio configuration](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/capturesaudio),
[excluding app audio](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/excludescurrentprocessaudio),
and [sample-rate conversion](https://developer.apple.com/documentation/technotes/tn3136-avaudioconverter-performing-sample-rate-conversions).

## 2026-11-22 bounded continuous audio update

The same capture panel now includes a continuous mode with ordered full-second
frames, bounded inboxes, native pacing, coordinated heartbeat and automatic cutoff.
It is exercised with mock/generated sources and simulated STT only. Earlier notes
that continuous transport is wholly absent are superseded; real device, silence,
resumable audio and provider behavior remain unverified. [Details](CONTINUOUS_AUDIO.md).
