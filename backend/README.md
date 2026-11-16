# Assistant backend — local foundation

This is Part 2a's local HTTP/streaming skeleton and PostgreSQL foundation. It does
not connect to the Mac app yet. The HTTP server still uses simulated accounts,
wallets and answers in memory; its state resets on restart. A separate tested
PostgreSQL account repository and migration workflow are now available below.
There is no real Google/OTP login, ledger, session billing, checkout or provider access.
No customer funds or real credentials
belong here. Demo answers are deliberately under `/dev`, outside the future paid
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
exercise access errors. Only `/v1/me`, `/v1/wallet`, `/health` and `/dev/answers`
exist. SSE emits complete JSON events; consumers must handle chunk boundaries.

## Verify

```sh
cd backend
npm run check
```

Tests use real ephemeral loopback HTTP servers and no external services. They cover
identity failures, ownership, input limits, streamed responses/errors, fake balance
stability, browser-origin/host rejection and refusal to run in production mode.
No production metering or identity security is claimed by these fixture checks.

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
role and an explicit provisioning flow. There is no direct customer database access.
Do not insert real customers or money into this development database.

`PostgresAccounts` provides parameterized reads by identity subject. It is tested
against PostgreSQL but is not wired into the fake HTTP entry point. Account creation
and atomic wallet/ledger mutation belong to the next authentication/billing slices.

## Extension points

`src/contracts.ts` isolates identity verification, account storage and answer
streaming. `src/fakes.ts` implements local adapters. `src/app.ts` contains HTTP
validation/routing and sanitized errors; `src/server.ts` owns local configuration
and process lifecycle. No request body, credential or conversation is logged.

Next: choose/configure managed authentication and introduce verified identity/account
provisioning, then connect the Mac login UI. Type checks, migrations and database
repository tests are available locally; paid sessions remain unimplemented.
Build real ledger/session authorization before replacing demo answers with Claude.
Never enable fake tokens or `/dev/answers` in a production application.

Design: [architecture](../docs/launch/ARCHITECTURE.md),
[product rules](../docs/launch/PRODUCT.md), [roadmap](../docs/launch/ROADMAP.md).
Runtime reference: [Node TypeScript support](https://nodejs.org/api/typescript.html).
Database references: [node-postgres transactions](https://node-postgres.com/features/transactions),
[PostgreSQL row security](https://www.postgresql.org/docs/current/ddl-rowsecurity.html).
