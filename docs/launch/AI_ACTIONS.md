# Guarded simulated AI actions

Local-ledger now exposes POST /v1/sessions/{id}/actions/{purpose}, where purpose is
classify, draft, prewarm, summary or screen. These are backend fixtures; the native
legacy actions have not yet been connected to them. No external provider is called.
The server does not import a provider SDK or obtain customer/company API keys for
these routes. local-fake and local-supabase do not wire these action services.

Send JSON {"input":"text"}, a Bearer sample token, Idempotency-Key and current
X-Session-Version. Only input is accepted. The same 16 KiB body and 4,000-character
text limits as typed answers apply, including summaries. Screen accepts previously
extracted text only; image uploads, screenshot capture and audio are unsupported.
Prewarm is an authorization/transport fixture and explicitly reports
provider_ready=false. Classification always returns simulated uncertain, not a
real decision. Draft, screen and summary output is canned and labeled simulated.
Inputs are not echoed in outputs.

Responses use the answer SSE envelope: started, delta, completed or failed. Started
and completed include purpose and simulated=true. Classification and prewarm delta
text can be assembled into their canned JSON value. No consumer should mistake
these fixtures for useful AI inference or actual provider readiness.

All purposes share the answer request table and its existing account/session
locks, one-running-request slot, 20 admissions/user/minute and 30/session budgets.
They cannot multiply quotas by switching endpoints. Duplicate operation keys never
invoke again; changing purpose with the same key conflicts. Migration 007 adds a
checked purpose column with default answer. Existing answer fingerprints remain
unchanged, preserving duplicate rejection across upgrades. Metadata contains no
raw text or output.

Active owned session, current command version and sufficient leased time are
required. Checks continue before provider invocation, before chunks and while
waiting. Pause/stop/revocation/expiry, timeout, output limits and disconnect use the
same cancellation path as typed answers. Limits remain 8 seconds, 32 KiB output and
256 chunks. Billing is active session time with no extra per-action debit. Summary
is active-session-only; post-stop summarization is not currently authorized.

These provisional limits are for local simulations, not an approved commercial
plan. Native routing for all legacy AI entry points, audio relay, image/token/cache
cost controls, provider readiness and post-session finalization policy remain work.
Real Google/OTP, subscription checkout, website and release signing are separate
launch gates. Explicit owner authorization is still required before any Claude call.

Verification: strict TypeScript, 23 offline backend tests and 31 isolated PostgreSQL
tests passed. New cases cover purpose outputs, abort, route absence without wiring,
wrong owner/expired token/stale command, input-field rejection, pause/resume,
shared deduplication/concurrency/budgets and metadata-only persistence. Existing
request lease/output/disconnect tests exercise the same streaming mechanism.
The unchanged native typed-answer client also passes its local HTTP stream smoke
with the additive purpose field in SSE events.

## 2026-11-20 native action update

The account panel and floating workspace now expose manual simulated actions for
all six purposes. This supersedes earlier notes that the action routes have no
native consumer. Automatic detection/capture/audio and live AI remain pending.
Optional local history includes completed Answer/Draft/Summary/Screen text outputs
with purpose; utility results are not persisted. [Details](NATIVE_AI_ACTIONS.md).
