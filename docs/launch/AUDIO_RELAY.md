# Local dual-channel audio relay fixtures

This backend milestone accepts small PCM chunks for two channels and returns canned,
normalized transcript JSON. It does not capture a microphone/call or recognize
speech. Only local-ledger explicitly wires FakeAudioProvider. No external provider,
key, SDK, paid transcription or Claude request is used. Native audio transport and
real audio-mode readiness remain separate work.

## Contract

POST /v1/sessions/{id}/audio/{me|them} requires Bearer authentication, Idempotency-Key,
current X-Session-Version, Content-Type: application/octet-stream,
X-Audio-Format: pcm_s16le_16000_mono and X-Audio-Sequence (nonnegative integer).
The body is signed little-endian 16-bit, 16 kHz, mono PCM, 2–32,000 bytes with even
length (at most one second). Unsupported formats/channels and invalid/oversized
bodies are rejected. No resampling or codec decoding is performed.

Successful JSON contains request_id, channel, sequence, text, final=true,
simulated=true, format and billing=active_session_time. Text explicitly identifies
the microphone/call simulation and says no speech recognition occurred. This is
one bounded HTTP request per chunk, not a live WebSocket/STT connection. Speaker
normalization currently distinguishes only me/them; diarization is not implemented.

GET /v1/sessions/{id}/audio returns each channel's next_sequence and running flag,
with the same owner/account/active-lease checks. A resumed active client must obtain
fresh meter state/version and these sequence counters before sending new audio.
Status is unavailable while paused/stopped; recover/resume the meter first.

Sequences start at zero and increase by one per admitted chunk independently for
each channel. Every admitted chunk, including failures/cancellations, advances its
channel sequence. Repeated keys never transcribe again; changed data/key payloads
conflict. Failed or uncertain delivery is not blindly resent with a new key/sequence.
Clients recover metadata, discard stale buffered audio and send newly captured data.
No transcript replay API is provided.

## Limits and lifecycle

There is one in-flight chunk per account/channel, allowing both channels at once.
Audio has separate request slots from AI answers. Limits are shared across channels:
120 admissions per rolling user minute and 240 total per session. Restarting a
session cannot reset the rolling-minute budget. These are provisional local-fixture
limits, not commercial plan terms. Small chunks also count as full admissions.

PCM duration per channel may lead cumulative active server time by at most one
second. This prevents sending arbitrary accumulated audio faster than elapsed
entitled time. Active-time billing uses the existing session clock once, independent
of channel count; it does not charge twice for two streams. Silence is still active
time. Both streams being ready is not implied by a text session being active:
real audio-mode preparation/readiness has not yet been connected.

Ownership, account/revocation, token expiry, lease and session version guard
admission. Active authorization is rechecked before provider invocation, after
results and every 100 ms while waiting. Pause/stop/expiry persist cancellation in
the same session transaction, preventing rapid resume from reviving old chunks.
Disconnect aborts the cooperative adapter. Each request has a two-second deadline
and a 2,000-byte transcript limit. Provider errors are sanitized. No provider work
runs under database locks. Adapters must honor AbortSignal before real usage.

Migration 008 stores only IDs, channel/sequence, operation key, fingerprint,
byte count, state/error code and timestamps. It stores no PCM/transcript content.
Expired lost-server slots can be cancelled on status/admission; next sequence stays
persistent. A late completion cannot revive a cancelled row. Metadata has RLS and
no PUBLIC grants. Loopback/host/origin restrictions remain in force.

## Verification and setup

Apply migrations, start the seeded local-ledger backend, then run:

    PORT=8787 npm --prefix backend run audio:smoke

The smoke generates 100 ms of silence per channel in memory, checks normalization,
duplicate rejection, sequence recovery, pause cutoff and final settlement. It never
opens audio devices. It consumes only local sample seconds and stops its session.

Strict TypeScript plus 25 offline and 41 isolated PostgreSQL tests passed. Coverage
includes format/size/identity/version gates, two channels, replay/sequence/pacing,
concurrent-channel cancellation, deadlines, disconnect, sanitized errors/output
limits, shared/session-reset budgets and lost-server recovery. Existing native
six-purpose action smoke passed after migration 008, confirming billing compatibility.

Remaining: native chunking/backpressure/recovery and transcript UI, resampling,
explicit permissions, dual-stream audio-mode readiness, provider normalization and
speech/diarization behavior. Real provider checks require authorization. This local
fixture milestone does not complete production audio or app launch readiness.

## 2026-11-20 native audio fixture update

The floating Mac workspace now sends generated-silence pairs through the audio
relay with sequence recovery, bounded pending frames, cancellation and memory-only
transcript display. This supersedes earlier notes that no native audio transport
consumer exists. Real capture/continuous audio and STT remain pending.
[Native scope and checks](NATIVE_AUDIO.md).
