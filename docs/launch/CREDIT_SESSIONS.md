# Credit ledger and timed sessions — local backend slice

Implemented: persistent app-second grants, reservations, consumption/releases,
idempotent commands and one open timed session per account. This uses PostgreSQL
transactions and server time. It is not a connected payment system, subscription
checkout or a live AI/audio service. The separate [Mac preview](MAC_ACCOUNT_PREVIEW.md)
now connects its timer and session controls to local-ledger mode.

## Subscription intent

The owner chose one subscription price covering the UI/app and Claude/transcription
within an included minute allowance. A future verified invoice handler will map
the server-owned plan to seconds and call `grantIncludedSeconds(userId, sourceId,
seconds)`. The source must identify the canonical provider invoice/billing cycle,
not a webhook delivery ID: multiple deliveries of the same invoice grant only once.
No customer HTTP route grants credits or accepts a quantity, price or client clock.

The company must fund its provider API account. App seconds are not transferred
Claude account credits. Subscription price, allowance, renewal, rollover, refund
and cancellation policy require decisions and payment sandbox tests before sale.
There is no renewal scheduler, invoice verification or real payment handler yet.
The current ledger is additive; it does not implement period expiry or refunds.

## Local setup and smoke test

From `backend/`:

```sh
npm ci
npm run db:up
export ASSISTANT_DATABASE_URL='postgresql://assistant_local:assistant_local_dev@127.0.0.1:55432/assistant_local'
npm run db:migrate
npm run db:seed
ASSISTANT_BACKEND_MODE=local-ledger npm start
```

In another terminal, run `npm --prefix backend run session:smoke` from the project
root. It prepares, activates, pauses, resumes and stops a **simulated** session,
then retries stop. It consumes a small amount of Alice's local test seconds.
Set the same `PORT` on both commands if 8787 is occupied. Stop the server with Ctrl-C,
then run `npm run db:down` in backend to free resources; the local volume persists.

`db:seed` creates Alice/Bob/disabled sample accounts and grants Alice 600 seconds
only once. Rerunning seed does not refill a consumed balance, clear history or
reactivate disabled accounts. The sample tokens are public, local-only fixtures.
No fake credentials are allowed in `local-supabase`; no remote host or production
NODE_ENV is allowed by these development entry points.

The Mac preview supports local-ledger timing and the earlier static local-fake
mode. The existing interview overlay is still separate; real AI/audio does not run
through the timed preview.

## HTTP contract

Use `Authorization: Bearer local-alice` only in local-ledger mode. Supabase mode uses
verified provider access tokens with the same database session routes. All POSTs
below have **no body** and require an `Idempotency-Key` of 8–128 letters, digits or
`._:-`. Use a new key for a new command, reuse the same key for an exact retry.
Activate, heartbeat, pause and resume require `X-Session-Version` containing the last
returned `session.command_version`. Missing versions return 428; stale versions
return 409. Reads do not advance the counter. Safety stop allows no version so it
can close a session after lost replies.

| Endpoint | Behavior |
| --- | --- |
| POST /v1/sessions | Reserve up to 15 test seconds and prepare; no time consumed yet |
| POST /v1/sessions/{id}/activate | Begin simulated timing; no real provider starts |
| POST /v1/sessions/{id}/heartbeat | Settle elapsed time and renew the lease, at most 15 seconds |
| POST /v1/sessions/{id}/pause | Stop timing; release unused time except a fractional-second hold |
| POST /v1/sessions/{id}/resume | Reserve time and resume timing |
| POST /v1/sessions/{id}/stop | Settle once and release all remaining reservations |
| GET /v1/sessions/{id} | Owner-only state; reconcile an expired lease |
| GET /v1/sessions/current | Recover the current open session after a client restart |
| GET /v1/wallet | Reconcile current session and return available/reserved seconds |

Responses include `simulated_services: true`, the authoritative session/wallet,
server time and lease deadline. Terminal states are stopped, expired or exhausted.
Terminal sessions cannot be revived. Incorrect owner/ID returns 404; insufficient
credit 402; duplicate open session, wrong state or mismatched idempotency payload
409. Exact retries return the original response, which may be historical: it is
not a bearer entitlement. Read current state before acting on a recovered session.

## Settlement and invariants

- All operations lock account then wallet, then the owned session. Database
  uniqueness prevents simultaneous open sessions across processes/devices.
- Ledger entries project balances atomically. Direct balance edits and ledger
  update/delete/truncate fail. Owners/superusers can alter database protections;
  least-privilege deployment roles and independent audit storage remain release work.
- The ledger records an opening snapshot for any preexisting local balances.
  New wallets start at zero and server grants must have a unique source reference.
- Active duration accumulates in milliseconds. Whole seconds are consumed during
  use; the cumulative session duration is rounded up only on final settlement.
  Pausing preserves at most one reserved fractional second. It does not bill the
  paused interval. A remaining partial second can be resumed even at zero available
  balance because its one-second reservation is still owned by that session.
- Startup reservations expire after 15 seconds with no consumption. Active leases
  last at most 15 seconds; missing heartbeats cannot bill beyond that deadline.
  A five-second reconciliation loop releases expired reservations, including for
  disabled accounts. A server restart can recover entirely from persisted state.
- Current managed logout revokes the auth session before stopping the account's
  open meter. Transactional revocation checks prevent a previously verified token
  from restarting the meter after revocation. Repeated logout retries cleanup.
- Grants and their idempotency records commit together. Failed commands roll back
  ledger entries, wallet projection, session changes and operation records.

## Required before paid usage

Connect provider-owned readiness before activation, enforce leases/cancellation
on actual upstream streams/requests, bound models/tokens/images/drafts/summaries,
and integrate the main interview overlay with the meter. The preview timer and
command-version checks are implemented. Currently
activation starts a local timer only; it does not prove any provider is ready.
Distinct delayed pause/resume/heartbeat commands are rejected by expected-version
checks. Identical retries remain idempotent. Native recovery pauses an old active
session instead of silently sustaining it.
No demo answer bypass exists in either database-backed mode; paid AI remains disabled.

Add verified payment webhooks, an authoritative plan catalog, invoice reconciliation,
subscription lifecycle, refunds/chargebacks, expiry policy, production roles and
account/data deletion before enabling checkout. Do not charge a customer while
these integrations are absent or unverified. Claude calls still require explicit
owner authorization.

## Guarded response milestone

The native preview now sends typed questions through an active-session-gated
simulated stream. Pause/Stop/expiry cancel request metadata and upstream fake work;
resume cannot revive an old stream. The existing interview overlay and real AI/audio
remain unconnected. [Contract and provisional limits](METERED_ANSWERS.md).
