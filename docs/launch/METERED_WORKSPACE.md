# Floating metered workspace

Build/run the [separate Mac preview](MAC_ACCOUNT_PREVIEW.md) with local-ledger.
Sign into a sample account and choose **Open assistant workspace**. A floating,
resizable panel shows the account, remaining test time and session controls.

Start/Resume authorizes typed simulated questions through the same versioned
backend route used by the account screen. Ask and Return share the active-lease
gate. One shared answer model prevents concurrent submissions across windows.
No legacy SessionController, Keychain access, capture or external AI is instantiated.
The installed personal app remains unchanged.

The panel reuses Short/Detailed/Notes rendering, with previous/next navigation,
text size and 20 answers maximum in memory. History may contain partial responses
after cancellation/failure; it is local display data, not a replay from the server.
A new request selects the newest answer. Clear history cancels the local response
and removes all questions/answers; it does not pause the meter. Logout and account
switch clear the same memory and hide the panel. No resume/job/history files are
read or persisted by this workspace yet.

Hide and the panel's close button cancel local streaming and attempt to pause.
Suspension interrupts a pending renewal, reads the authoritative session version,
then pauses active state (or stops an orphaned preparation). A late renewal reply
cannot overwrite the resulting state. Concurrent server changes can reject the
pause; in that case renewals stop and the account window requires recovery. An
unconfirmed active lease may run up to its existing 15-second deadline. Resume is
explicit. Closing the account window or quitting attempts final settlement.

All output is marked simulated. Audio, screen reading, automatic question detection,
classification, drafts and summaries are not connected here. Their legacy controls
are not exposed in this workspace until they have backend authorization adapters.
This is an incremental development panel, not the final commercial build. Real
Google/OTP, bundled subscription payments, provider configuration, account-scoped
storage, website/download and signing/notarization remain pending. Claude calls
continue to require explicit owner authorization.

Verification: --account-selftest covers bounded history, previous/next, clearing,
late responses, suspension during pending heartbeat and failed suspension recovery.
--answer-smoke checks real local HTTP streaming and workspace suspension cancellation.
Both are free local fixtures, distinct from paid legacy provider test commands.

## 2026-11-20 account file update

The preview now saves resume/job text per sample account, with explicit chosen-text
import and opt-in history of completed answers. Logout clears memory; opted-in
files survive. Profile text is not sent to the simulated provider. This supersedes
earlier descriptions of memory-only history/no local files. Legacy personal files
remain separate. [Current scope and limits](ACCOUNT_FILES.md).

## 2026-11-20 native action update

The account panel and floating workspace now expose manual simulated actions for
all six purposes. This supersedes earlier notes that the action routes have no
native consumer. Automatic detection/capture/audio and live AI remain pending.
Optional local history includes completed Answer/Draft/Summary/Screen text outputs
with purpose; utility results are not persisted. [Details](NATIVE_AI_ACTIONS.md).

## 2026-11-20 native audio fixture update

The floating Mac workspace now sends generated-silence pairs through the audio
relay with sequence recovery, bounded pending frames, cancellation and memory-only
transcript display. This supersedes earlier notes that no native audio transport
consumer exists. Real capture/continuous audio and STT remain pending.
[Native scope and checks](NATIVE_AUDIO.md).

## 2026-11-21 one-shot capture update

The preview now includes an explicit real microphone/system-audio one-shot check
with permissions and both-source readiness before activation. It sends bounded
samples to the local simulated relay and auto-stops. Earlier statements that all
native audio paths are generated-only now apply to the fixture controls, not this
new opt-in action. Real-device behavior has not been exercised; continuous capture
and real STT remain pending. [Scope and verification](CAPTURE_CHECK.md).

## 2026-11-22 bounded continuous audio update

The same capture panel now includes a continuous mode with ordered full-second
frames, bounded inboxes, native pacing, coordinated heartbeat and automatic cutoff.
It is exercised with mock/generated sources and simulated STT only. Earlier notes
that continuous transport is wholly absent are superseded; real device, silence,
resumable audio and provider behavior remain unverified. [Details](CONTINUOUS_AUDIO.md).
