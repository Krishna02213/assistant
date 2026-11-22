# Native audio fixture client

The separate Mac floating workspace now has an **Audio relay test** disclosure.
Start/resume test time and choose **Send silence pair**. The client generates
100 ms of silence for each of me/them in memory, retrieves the relay's sequence
status, posts both channels concurrently and displays the normalized fixture
transcripts. It never opens an audio device, requests microphone permission or
uses a real transcription provider. This is a native transport/lifecycle fixture,
not live speech recognition or dual-stream audio-mode readiness.

Transport shares the existing loopback-only ephemeral URLSession. Status and PCM
requests carry the sample identity; POST also carries the current session version,
a fresh idempotency key, format and per-channel sequence. JSON results must match
expected channel/sequence, valid request UUID, simulated/final flags, format,
active-time billing and transcript size. Duplicate/invalid status channels are
rejected. Redirect, cookie, credential and cache restrictions remain in force.

Each explicit test fetches fresh status, rejects a busy channel and sends one pair.
The bounded FIFO utility permits at most two frames/channel, 32 KB/frame and
128 KB total pending PCM. The fixture uses one 3.2 KB frame per channel. The
shared model blocks overlapping producers. Live frame production, continuous
chunking/resampling and capture backpressure are not wired yet.

On any error, pending frames are discarded without automatic replay. A new explicit
fixture test reads server counters again. If only one channel succeeds, the partial
pair is not displayed; its server sequence still advances. This is not transcript
replay/recovery. A heartbeat racing the captured command version may reject a pair;
retry explicitly after the meter settles. Previously completed transcripts remain
readable until cleared or signed out, bounded to twenty entries in memory.

Pause/Stop/recovery and hiding cancel the native operation. Logout/account switch
clear audio state and invalidate queued tasks as well as late results. URLSession
cancellation propagates through child tasks. **Cancel fixtures** and **Clear
transcripts** cancel only fixture requests; the session timer needs Pause/Stop.
No audio or transcript is persisted locally or used to trigger AI automatically.

Build with scripts/build-account-preview.sh. --account-selftest includes 23 native
audio checks (129 preview checks total), plus the original --selftest has 138.
With a migrated local-ledger backend, run --audio-smoke using
ASSISTANT_PREVIEW_BACKEND_URL to verify Swift status/dual POST transport, repeated
sequence recovery, pause gate, resume and logout cleanup. It consumes only test
seconds. Visible QA confirmed both transcripts, disabled send after Pause and
expanded layout. No capture or paid call occurred.

Next: explicit permissions and dormant capture/resampling adapters, audio-mode
readiness for both sources, continuous queue/reconnect policy and authorized real
provider tests. Current fixture HTTP chunk caps are provisional; commercial
transcription limits and cost checks still need real measurement before release.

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
