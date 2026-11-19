# Metered simulated answers

The local Mac preview now sends a typed question during an active test session and
renders streamed Short/Detailed/Notes using the existing answer card. The response
is deliberately canned and labeled simulated. It is not a technical answer from
Claude. No external AI request, provider key or real payment is used.

## Try it

Follow [Mac preview setup](MAC_ACCOUNT_PREVIEW.md), apply the latest migrations and
run local-ledger mode. Sign into Alice, start a test session, enter a question and
select Ask test question. Pause/Stop cancels an in-flight response. Cancel response
stops only that response; the timer continues until Pause or Stop. Responses remain
readable until replaced or signed out. Logout/account switch clears input, output
and pending work from memory. The outer account view scrolls to fit the answer.

Offline checks: `--account-selftest` now includes parser/model checks. With the
local backend running, `--answer-smoke` verifies Swift-to-HTTP streaming and pause
cancellation. This is distinct from the existing paid `--answer-test`, which must
not be used without authorization.

## Contract and controls

POST `/v1/sessions/{id}/answers` accepts only JSON `{"question":"..."}`, Bearer
authentication, Idempotency-Key and the current X-Session-Version. It is enabled
only when simulated answer services are explicitly wired in local-ledger mode.
Local-supabase paid providers remain disabled; this simulation route is not exposed
there by default. There is no unmetered /dev answer bypass in ledger mode.

Events: started(request_id, simulated), delta(text), completed(simulated,
billing=active_session_time), or failed(code). Invalid/missing terminal frames fail
the client closed. A byte framer preserves blank event separators, CRLF and UTF-8.
The first native check exposed a framing mismatch with the line iterator; byte
framing fixed it and is covered by a regression check.

Admission checks ownership, active state, version and budgets atomically. Request
metadata stores IDs, operation key, question fingerprint, status/code and timestamps;
it does not save raw questions or responses. Reusing a key never generates again;
prior response bodies are not persisted/replayed. Payload mismatch returns 409.
After uncertain delivery, a user explicitly submits a new request, subject to budgets.

Provisional local limits: one running answer per account, 20 admissions per rolling
minute across sessions, 30 per session, 8 seconds per request, 32 KiB of text and
256 chunks. These are simulation limits, not approved commercial plan terms.

The server checks session/account/revocation/token expiry before invoking the
adapter, before chunks and every 100 ms while waiting. Pause/stop/expiry persist
cancellation with session changes, so quick resume cannot revive an old response.
Disconnect, expiry and limits abort the cooperative fake provider. Socket backpressure
is respected, errors are sanitized, and lost-server request slots can expire.

## Remaining integration

Real provider readiness, abort, token/cache/image budgets and cost checks require
explicit Claude authorization before live testing. The floating metered workspace now shares this typed-question flow; see
[METERED_WORKSPACE.md](METERED_WORKSPACE.md). Audio, classification, drafts,
screenshots and summaries still need guarded adapters.
Real login, payments, production roles, retention/deletion, website and signing
remain separate launch gates. Confirm failure/refund behavior before real charging.

## 2026-11-20 guarded AI-action update

Backend simulation routes now cover classification, drafts, prewarming, active-session
summaries and screen text, sharing the answer/session gates and budgets. Native
action routing, images/audio and real provider access remain pending.
[Exact contract and limits](AI_ACTIONS.md).
