# Backend provider adapters

Day 2 update (November 24): bounded JPEG screenshot context and opted-in account
resume/job context now reach the managed provider through authenticated requests.
Automatic Them-question answers are opt-in and locally detected. Context remains
out of the DB, and operation fingerprints include it. [Current bounds and tests](DAY2_VERIFICATION.md).
Earlier scope statements below are historical; no real provider calls are verified.

November 24 update: managed explicit classification, drafts, summaries, readiness
and reviewed screen-text actions now use purpose-specific bounded prompts and the
shared session admission. Structured classifier/readiness output is validated.
Native action choices appear only with `managed_actions:true`. All paid-call gates
remain off. There is still no image upload, automatic transcript-to-answer flow or
profile-context integration in these adapters. See TWO_DAY_BETA.md.

Implemented on November 22, 2026. Configuration-ready code only; no paid requests
have been made. As of November 23, native managed-account metering/provider controls
are integrated and fixture-tested (MANAGED_NATIVE_SESSION.md); they remain disabled
unless the configured backend explicitly advertises access. The local sample flow
continues to use canned providers. This is not yet an end-to-end live AI beta.

The backend now supports Claude Messages SSE for typed questions and Deepgram
prerecorded transcription for bounded PCM chunks. Credentials stay on the backend;
customers do not enter API keys. Customer minutes remain our ledger balance, not a
transfer into a personal Claude account. Payments and provider funding are separate
integrations, still pending.

## Configuration contract

The server does not load `.env` implicitly. `backend/.env.example` keeps all three
call gates false. Following explicit owner authorization, the operator must supply:

- `ASSISTANT_BACKEND_MODE=local-supabase` with the existing valid public Supabase
  configuration and local PostgreSQL configuration/migrations.
- `ASSISTANT_MANAGED_PROVIDERS_ENABLED=true`, `ASSISTANT_ALLOW_CLAUDE_CALLS=true`
  and `ASSISTANT_ALLOW_TRANSCRIPTION_CALLS=true`. None is enabled by this change.
- Server-only `ANTHROPIC_API_KEY`, `DEEPGRAM_API_KEY`, `ASSISTANT_CLAUDE_MODEL` and
  `ASSISTANT_TRANSCRIPTION_MODEL`. Model identifiers are explicitly configured;
  there is no silently chosen model. Never commit real values or package them in
  the app/website. Do not paste secrets into chat.

The server rejects enabled providers in public sample-identity modes. Verified
current identity, account status, active owned session, credit reservation, token
expiry, command version, request deduplication and admission budgets still apply.
There is no public credit-grant endpoint. New managed accounts have zero seconds.
Responses, audio status and metering snapshots carry false simulation markers in
managed mode. Native parsers enforce the configured service mode on every response.

## Bounds and limitations

Claude uses a fixed HTTPS endpoint, pinned API version `2026-10-21`, a 512 output
token cap, 7-second adapter deadline, 128 KiB wire cap and 32 KiB text cap. SSE must
complete with `end_turn`; truncation, malformed data, upstream errors and missing
completion fail. Canceling the session/request cancels upstream work. Partial text
can have arrived before an error; no automatic retry occurs. This slice covers
typed answers only, without tools, screenshots, profile/history context or the
classification/draft/prewarm/summary action adapters.

Transcription sends raw PCM s16le/16 kHz/mono, at most one second per request, with
a 1.5-second adapter deadline and 64 KiB response cap. Empty transcript means
silence; the native view shows `(no speech)`. There is no fabricated speech or
stored audio/transcript. `mip_opt_out=true` is sent; Deepgram documents pricing
implications for opting out of its model improvement program. Accuracy across
one-second chunk boundaries, real latency, device behavior and actual billing are
unverified. These limits may need adjustment after an authorized measured test;
this is not a production streaming transcription implementation.

Both adapters reject redirects and expose generic errors. No automatic retries,
custom endpoints, credentials in output, or paid startup probes are introduced.
Stopping an HTTP request does not guarantee the upstream provider charges nothing.

## Verification

`npm --prefix backend run check` runs strict typechecking and injected-fetch
adapter tests with generated SSE/JSON. Database integration uses disposable local
databases, generated signing keys, synthetic PCM and mock provider responses. No
external provider endpoint is contacted. Native offline checks include acceptance
of a valid empty transcript. Real authentication delivery and live provider tests
remain pending configuration and owner authorization.

Protocol references: [Claude Messages](https://platform.claude.com/docs/en/api/messages/create),
[Claude SSE](https://platform.claude.com/docs/en/build-with-claude/streaming),
[Deepgram prerecorded audio](https://developers.deepgram.com/reference/speech-to-text/listen-pre-recorded),
[raw audio encoding](https://developers.deepgram.com/docs/encoding/).
