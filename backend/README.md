# Assistant backend — local foundation

This backend contains the local HTTP/streaming foundation and a verified Supabase
identity handoff with PostgreSQL account provisioning. It does not connect to the
Mac app yet. The default `local-fake` mode uses simulated accounts, wallets and
answers in memory; its state resets on restart. Optional `local-supabase` mode
requires project configuration and uses verified identities/persisted accounts.
The credit ledger and timed-session backend are available with simulated services.
Google/OTP client flows, subscription checkout and AI provider access are not
implemented. No customer funds belong in this local development setup.
Demo answers are deliberately under `/dev`, outside the future paid
session routes, and do not deduct even simulated credit.

## Run

Node >=24.12 is required (tested on 25.2.1). Install the locked dependencies once
using `npm ci`. Built-in TypeScript stripping runs sources; `npm run typecheck`
separately performs strict static checking. PostgreSQL access uses `pg`.

From the project root:

```sh
cd backend
npm ci
ASSISTANT_BACKEND_MODE=local-fake npm start
```

The server binds only to `127.0.0.1:8787`. Set `PORT` to another unoccupied port
between 1024 and 65535 if needed. Stop with Ctrl-C. Explicit local mode is required;
production NODE_ENV is rejected. Do not publish or tunnel this server.

For persistent sample credits and timed sessions without Supabase, use
`local-ledger` mode. See [credit/session setup](../docs/launch/CREDIT_SESSIONS.md)
for migrations, one-time sample grants and `session:smoke`. It does not call AI,
capture audio or accept payments. The Mac preview now supports this persistent
timer mode and the earlier static `local-fake` mode.

In another terminal:

```sh
curl http://127.0.0.1:8787/health
curl -H 'Authorization: Bearer local-alice' http://127.0.0.1:8787/v1/me
curl -H 'Authorization: Bearer local-alice' http://127.0.0.1:8787/v1/wallet
curl -N http://127.0.0.1:8787/dev/answers \
  -H 'Authorization: Bearer local-alice' \
  -H 'Content-Type: application/json' \
  --data '{"question":"What is Kubernetes?"}'
```

Expected: health reports `local-fake`, Alice has 600 **simulated** seconds, and
answers emit started/delta/completed SSE events explicitly marked simulated.
Fixed tokens are public local test fixtures, not an authentication mechanism.
`local-bob` has zero seconds; `local-disabled`, `local-expired` and `local-orphan`
exercise access errors. In fake mode only `/v1/me`, `/v1/wallet`, `/health` and
`/dev/answers` exist. SSE emits complete JSON events; consumers must handle chunk boundaries.

## Verified authentication handoff

See [AUTH_SETUP.md](../docs/launch/AUTH_SETUP.md) for public project configuration,
the bootstrap/logout contract, limits and remaining Google/email OTP setup.
`local-supabase` and `local-ledger` modes disable all `/dev` answer routes. Managed
auth never falls back to fake tokens. It verifies signed tokens and the current confirmed provider user before
provisioning one account/wallet. Login cannot assign roles, reset balances or revive
disabled accounts. Backend logout persists a session-ID block, including for
refreshed tokens. Provider signout and Mac Keychain integration are separate work.

## Verify

```sh
cd backend
npm run check
```

Tests use real ephemeral loopback HTTP servers and no external services. They cover
identity failures, ownership, input limits, streamed responses/errors, fake balance
stability, browser-origin/host rejection, refusal to run in production mode, real
local JWT signature checks and mocked current-user verification. They make no live
Google, email or Supabase requests; real project compatibility remains unverified.

## Local PostgreSQL

Docker must be running. From `backend/`, start the dedicated, loopback-only database:

```sh
npm run db:up
export ASSISTANT_DATABASE_URL='postgresql://assistant_local:assistant_local_dev@127.0.0.1:55432/assistant_local'
npm run db:migrate
npm run test:db
npm run db:down
```

The URL/password above are disposable local fixtures, never hosted credentials.
`.env.example` is a reference; commands do not load it automatically. Change
`ASSISTANT_DB_PORT` for Compose and the URL port together if 55432 is occupied.
Database commands reject remote hosts, unrelated database names, URL overrides
and production NODE_ENV. The image is pinned by digest. The named Docker volume
survives `db:down`; no automatic reset/deletion command is provided.

`db:migrate` applies numbered SQL inside a transaction, serializes concurrent
runners with an advisory lock, and checks the history against source checksums.
An unchanged second run is a no-op. Never edit applied SQL; add a new migration.
`test:db` requires the same URL and creates uniquely named disposable test databases,
then removes only those generated databases. Local test credentials have CREATEDB
and role-management privileges; these are not suitable production runtime credentials.

The first migration creates private `assistant.accounts` and `assistant.wallets`.
Wallets start at zero; balances cannot be negative. Database constraints enforce
ownership references, valid roles/statuses and one wallet per account. Row-level
security has no client policies, so unprivileged roles cannot read rows. The local
owner bypasses RLS; before hosted integration, introduce a least-privilege backend
role. There is no direct customer database access.
Do not insert real customers or money into this development database.

The third/fourth migrations add session leases, idempotency, an append-only ledger
and protected wallet projections. Grants enter through trusted server code only;
future verified subscription invoices will supply the included seconds. Direct
balance edits are rejected; refunds and period-expiry policies remain unimplemented.
The fifth migration adds command versions: activation/renewal/pause/resume HTTP
calls require `X-Session-Version` to reject delayed or reordered actions.

`PostgresAccounts` provides parameterized reads, transactional verified account
provisioning and persistent session revocation. It is wired only into optional
`local-supabase` mode. The second migration adds default-deny revoked-session
storage. `PostgresBilling` supplies reservations, metering, pause/resume, expiry and
settlement. Real provider readiness, cancellation and paid service enforcement remain future work.

## Extension points

`src/contracts.ts` isolates identity verification, account storage and answer
streaming. `src/fakes.ts` implements local adapters. `src/app.ts` contains HTTP
validation/routing and sanitized errors; `src/server.ts` owns local configuration
and process lifecycle. No request body, credential or conversation is logged.

The [Mac account preview](../docs/launch/MAC_ACCOUNT_PREVIEW.md) can now exercise
this server's local-fake mode without provider configuration.
Next: configure the managed project and connect real Mac Google/email OTP login,
callbacks, refresh and Keychain handling. Type checks, migrations and backend
authentication/session tests are available locally; paid services remain disabled.
Connect upstream readiness/cancellation and native meter controls before live usage.
Never enable fake tokens or `/dev/answers` in a production application.

Design: [architecture](../docs/launch/ARCHITECTURE.md),
[product rules](../docs/launch/PRODUCT.md), [roadmap](../docs/launch/ROADMAP.md).
Runtime reference: [Node TypeScript support](https://nodejs.org/api/typescript.html).
Database references: [node-postgres transactions](https://node-postgres.com/features/transactions),
[PostgreSQL row security](https://www.postgresql.org/docs/current/ddl-rowsecurity.html).

## Metered simulated answers

Local-ledger mode now enables POST /v1/sessions/{id}/answers with active ownership,
command version, request deduplication, concurrency/rate/session/output limits and
lease-aware cancellation. It uses only a delayed canned provider. Local-supabase
paid providers remain disabled. Migration 006 stores metadata, not question/answer
bodies. See [setup and limits](../docs/launch/METERED_ANSWERS.md).

## Shared AI-action simulation

Migration 007 and local-ledger wiring add metered SSE routes at
`/v1/sessions/{id}/actions/{classify|draft|prewarm|summary|screen}` using JSON
`{"input":"text"}` and the same token, idempotency and session-version headers as
answers. All purposes share request slots and budgets. Fake outputs only; screen
is text-only and summaries require active time. No provider SDK/key/API call is
used. [Contract and limitations](../docs/launch/AI_ACTIONS.md).

## Audio relay fixtures

Apply migration 008 for metered local-ledger PCM routes at
`POST /v1/sessions/{id}/audio/{me|them}` and active-owner sequence recovery at
`GET /v1/sessions/{id}/audio`. Explicit PCM format, per-channel sequence, operation
key and session version are required. `PORT=8787 npm run audio:smoke` generates
silence in memory and checks both channels without capture or provider calls.
[Contract, caps and remaining integration](../docs/launch/AUDIO_RELAY.md).
