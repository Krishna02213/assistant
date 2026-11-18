# Backend and integration design

Status: reference design, with an implemented local subset tracked in PROGRESS.md.
Accounts, auth-session revocation, credit ledger, wallet projections, idempotency
and timed session leases now have migrations/services/tests. Current implementation
uses `billing_sessions` and reservation fields plus ledger entries, rather than the
proposed separate reservation table below. [Credit/session details](CREDIT_SESSIONS.md).
Hosted identity, real payments/providers, native metering and deployment remain work.

## Proposed components

Retain the Swift app. Use managed Google/email OTP identity (provisionally Supabase),
PostgreSQL for transactional billing, and a small TypeScript API/worker on a host
supporting persistent WebSockets and streamed HTTP responses. Hosting is undecided;
do not assume short-lived functions can sustain audio sessions. Use separate local,
staging and production configurations. Validate provider/SDK support when implemented.

```text
Mac app ── Google / email OTP ── Managed identity
   │
   ├── HTTPS API + streamed answers ── Backend ── Claude
   └── two authenticated audio sockets ──┤     └─ Transcription providers
                                        ├── PostgreSQL ledger + session leases
Hosted checkout ── verified webhook ─────┤
                                        └── Reconciliation/summary worker
```

The app gets user tokens, never provider master keys or a database service key.
Audio is relayed through the backend initially for enforceable cutoffs. Preserve
separate mic/call channels and normalized transcription events so existing turn
detection can be reused. Measure additional latency before beta. Disallow direct
provider fallback in customer builds. A token-based direct audio path can be
evaluated later only if provider session lifetime can enforce the paid lease.

## Suggested data model

All ownership IDs reference the managed identity subject. All money uses integer
minor units plus currency; time uses explicit integer units. Store UTC timestamps.

| Table | Main fields and invariants |
| --- | --- |
| accounts | user_id, status, role, created_at; no customer role updates |
| wallets | user_id unique, available_seconds >= 0, reserved_seconds >= 0, version; balance cache updated only with ledger transactions |
| credit_ledger | id, user_id, session_id/order_id, kind, delta_available_seconds, delta_reserved_seconds, unique operation_key, created_at; immutable audit trail |
| packages | id, version, granted_seconds, currency, amount_minor, active, terms_version; purchased snapshot immutable |
| orders | id, user_id, package snapshot, provider, unique provider_payment_id, state; server-created price only |
| payment_events | provider + event_id unique, processing status, related order; minimal retained payload |
| sessions | id, user_id, mode, state, active_duration_ms, settled_seconds, lease_expiry, last_server_activity_at, version; one nonterminal session per account |
| reservations | id, session_id, generation, reserved_seconds, granted_at, deadline, settled_at; each generation settled once |
| ai_requests | id, session_id, purpose, idempotency_key, status, provider request ID, token/audio usage, estimated cost; omit content |
| summary_jobs | session_id unique, state, attempt count, budget, expiry; one bounded post-session job |
| admin_audit | actor_id, action, target_id, reason, timestamp; no direct unaudited balance edits |

Database transactions lock the wallet/session in a consistent order. Reserve:
available -= N, reserved += N. Settle C consumed seconds: reserved -= N,
available += N-C, with a ledger entry. Refunds/adjustments use compensating entries.
Implement cumulative duration reconciliation so fractional seconds and overlapping
lease generations never double charge. Ledger sums must match wallet projections.

Use a partial unique index for preparing/active/paused sessions. Serialize renewal,
stop and expiry transitions with version checks; the unique constraint, not an
in-memory flag, prevents concurrent spend across servers/devices. Reconciliation
workers must claim work transactionally and safely retry after a crash.

Chargebacks may exceed unspent credit: revoke remaining entitlement, suspend or
record the outstanding amount separately; never violate the nonnegative wallet
constraint. Final customer policy is a prerequisite for production payments.

## API outline (v1)

Identity-provider SDK handles login, OTP verification and token refresh. OAuth uses
the system authentication browser with PKCE/state and validated callbacks; no
embedded client secret. Each backend endpoint verifies the user token and ownership.

| Endpoint | Purpose |
| --- | --- |
| GET /v1/me | Account status and enabled capabilities |
| GET /v1/wallet | Available/reserved seconds and server timestamp |
| GET /v1/packages | Server-owned offers and terms |
| POST /v1/checkouts | Create checkout for a package ID; authenticated order owner |
| POST /v1/payments/webhook | Provider signature verification on raw body; not user-token authenticated |
| GET /v1/orders/{id} | Authoritative purchase status; checkout redirect is not proof |
| POST /v1/sessions | Prepare mode and reserve credit; no billing until ready |
| POST /v1/sessions/{id}/activate | Server verifies required provider readiness and grants lease |
| POST /v1/sessions/{id}/heartbeat | Renew authorized lease; return remaining time and deadline |
| POST /v1/sessions/{id}/pause | Close streams and settle active interval |
| POST /v1/sessions/{id}/resume | Reserve next interval and prepare connections |
| POST /v1/sessions/{id}/stop | Idempotent final settlement; optionally enqueue summary |
| GET /v1/sessions/{id} | Recover authoritative state after reconnect/restart |
| WS /v1/sessions/{id}/audio | Bounded PCM frames tagged mic/call; normalize provider events |
| POST /v1/sessions/{id}/answers | Stream validated answer events; typed/audio/screenshot purpose |
| POST /v1/sessions/{id}/classifications | Bounded ambiguous-question classification |
| GET /v1/sessions/{id}/summary | Bounded eligible summary result/status |
| DELETE /v1/me | Revoke access, stop streams and initiate defined deletion process |

All mutating customer calls carry an idempotency key scoped to user and operation;
reject reuse with a different payload. Heartbeats also carry a monotonic sequence.
Use stable error codes: unauthenticated, account_disabled, insufficient_credit,
session_conflict, lease_expired, invalid_state, rate_limited, provider_unavailable.
Return server time and retry hints. Do not expose provider errors containing secrets.

Answer events: started(request_id), delta(text), completed(usage), failed(code).
Cancel propagation must close upstream work on pause/expiry; completed answers
are not regenerated on retries. Drafts and prewarming are server-budgeted purposes,
not a general-purpose proxy accepting arbitrary URLs/models/system instructions.
The server owns model IDs, prompt templates, token limits and supported settings.

## Payment and authorization invariants

- Fulfill only verified successful payment for the server-created order, amount
  and currency. Check account/package snapshots; never trust client balance fields.
- Record payment-event deduplication, order fulfillment and credit grant atomically.
  Retry safely, handle out-of-order events, and reconcile missing deliveries.
- Every AI/provider operation checks live server authorization, including drafts,
  classification, prewarming and summaries. Session membership alone is insufficient.
- Enforce input sizes, request rate, concurrent generations, model/token budgets,
  socket lifetime and spend limits. Cancel provider activity when access ends.
- Clients have no direct wallet/ledger write permissions. Use row ownership policies
  if any user-scoped reads are exposed through the managed database API.

## Existing code integration map

| Existing file/path | Change in a later milestone |
| --- | --- |
| Sources/Assistant/Network.swift: Keys-dependent TranscriptionStream/ClaudeClient | Introduce injectable service interfaces; add backend transport and normalized events; keep fakes for offline checks |
| Sources/Assistant/SessionController.swift: start/stop/reset | Add account, balance and preparing/active/paused/reconciling state; server readiness before timer |
| SessionController: classify/startStream/prewarmClaude/summarize | Route every paid purpose through authorized backend; bounded summary after stop |
| SessionController: ask/readScreen/answerScreenQuestion | Require timed text/audio session for network requests; retain free local OCR |
| Sources/Assistant/Store.swift: Keychain/Keys/Store/SessionLog/Prompts | Account credentials with handled Keychain errors, account-scoped local files, legacy import; server-owned prompt policy |
| Sources/Assistant/Views.swift | Login, permissions onboarding, balance, top-up, pause/resume, account and explicit failure states |
| Sources/Assistant/App.swift + Resources/Info.plist | OAuth callback handling, app lifecycle reconciliation, accurate permission descriptions |
| Sources/Assistant/ScreenMonitor.swift + Resume.swift | Preserve local extraction/OCR and explicit answer action |
| Sources/Assistant/main.swift + paid CLI diagnostics | Separate development tools from production API authorization; no shipping key bypass |
| scripts/build.sh/install.sh/package.sh | Keep current personal install intact; later add separate staging artifact and signed release pipeline |

Current facts from source review: direct provider keys are in Keychain/environment;
two audio sockets reconnect independently; stop triggers summary after eight segments;
history/resume are installation-scoped; API model IDs and prompt rules live in the
client. Provider/model compatibility needs live verification in a later milestone.

## Verification targets

Offline fakes: expired/wrong-user tokens, depleted wallet, duplicate/reordered
heartbeats, simultaneous starts, crash during settlement, stop/expiry races, repeated
payment events, partial startup failure, denied provider access after pause, and
zero balance during streaming. Deterministic clock and provider adapters make these
checks independent of paid APIs. Later staging checks measure relay latency, real
OAuth callbacks, OTP delivery, payment sandbox events and provider cancellation.
