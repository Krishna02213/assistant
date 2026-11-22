# Bounded continuous native audio

The existing capture panel now offers **Listen up to 60s** alongside the one-second
sample check. The explicit action requests microphone/system-audio permissions,
prepares an owned session for free and waits for full PCM frames from both sources
before activating metering. It then keeps capture open and relays ordered one-second
chunks on each channel. This is available through the local-ledger sample flow;
managed-login AI/audio services are still disabled. Transcripts remain simulated.

No device is opened at app startup, sign-in or by expanding the panel. This new
path uses the same audio-only ScreenCaptureKit/microphone adapter. It does not
register screen output, save raw audio, access provider keys or call real STT/Claude.
This implementation has only been exercised with generated/mock sources; device
success, denial, revocation and OS-specific behavior remain unverified.

## Buffering and authorization

Capture callbacks append synchronously to a lock-protected inbox. Per source it
retains at most two complete 32,000-byte frames and one partial frame: under 192 KB
of queued/partial PCM across both sources, excluding initial/in-flight buffers and
framework-owned memory. It produces no Task per packet. Overflow or source failure
clears pending PCM and emits only one failure notification. Both sources stop;
there is no silent drop-and-continue behavior or unbounded replay queue.

One sender per channel processes frames in order. Channel/sequence/format/size and
simulation flags are validated before display. Both senders use fresh active meter
context for each request and check the owned account/session. A short admission
counter prevents our own heartbeat from changing the command version during an
audio POST; renewal waits briefly for submissions instead of skipping a full tick.
Already-running renewals are allowed to finish before another chunk is sent. A
concurrent external command can still invalidate a request, which stops the check.

Native pacing waits until estimated active milliseconds allow the next full frame,
so readiness preroll/chunk jitter cannot outrun the relay's one-second lead limit.
The backend remains authoritative for balances, versions, pacing and request caps.
No failed chunk is automatically replayed under a new key. Each new check starts
an owned session and recovers its channel counters before transmission.

## Cutoff and current limits

A duration watchdog requests capture shutdown after 60 active seconds. Source
stalls (three seconds without another frame), overflowing buffers, failed relay,
expired/uncertain meter state, hide/logout or explicit cancel also stop capture and
request final settlement. OS cleanup and network confirmation remain asynchronous;
recover an unconfirmed stop. Server leases continue to bound lost connections.
Partial PCM is discarded on stop. The last forty validated transcript entries are
kept in memory only and never trigger automatic AI.

Pause ends this beta audio check and schedules safety-stop of its session. It is
not a resumable recording pipeline yet: restart explicitly after the meter stops.
The ordinary text-session pause/resume behavior remains separate. True continuous
audio pause/resume, permission/device changes, clock synchronization and silence
semantics still need integration. In particular, a quiet system source that stops
emitting PCM can trigger the conservative stall cutoff; no readiness is fabricated.

Backend local caps (120 chunks/user/minute, 240/session and two-second requests)
still apply, so prior fixture traffic can exhaust a check early. These are local
beta test limits, not approved commercial allowances. Device validation and real
provider measurements are required before presenting this as meeting-ready STT.

## Verification

Build and all 200 preview checks plus 138 existing offline checks pass (338 total).
Fifteen new continuous checks cover partial assembly, queue caps/overflow, closed
receivers, source failure, multi-chunk sequencing, duration cutoff, transcript
clearing, stall cutoff and uncertain-renewal shutdown.

--continuous-smoke uses paced generated sources with the actual Swift/HTTP relay.
It crosses a real heartbeat boundary, checks command version advancement, validates
ordered results and automatic settlement. No device permissions/capture or provider
calls are used. The original capture-check fixtures remain supported by the shared
receiver protocol. Live hardware behavior has not been tested during this change.
