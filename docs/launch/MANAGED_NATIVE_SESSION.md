# Managed native session integration — November 23, 2026

The separate Mac development app now connects a verified managed account to its
backend session, typed-answer SSE and transcription transports. Sample-account
mode continues to use simulated services. Nothing enables paid provider calls by
default; all three gates in MANAGED_PROVIDERS.md remain false.

## Behavior

After verified bootstrap, `/v1/me` must explicitly advertise both `managed_ai:true`
and `metered_sessions:true` before the managed workspace becomes available. Missing
capabilities leave it disabled; inconsistent enabling fails. The backend advertises
them only with managed provider wiring and verified identity/metered stores.
New accounts still have zero minutes. Checkout and invoice processing remain pending.

The account panel and workspace expose owned start/pause/resume/stop, recovery,
typed questions, generated-silence checks and existing bounded audio capture. The
managed UI labels its provider use and omits unsupported simulated action choices.
The client also rejects managed classification/draft/prewarm/summary/screen actions
before transport, even if called without the UI. Profile/history context and
automatic transcript-to-answer orchestration remain future work.

Meter, SSE start/completion, audio status and transcript responses must match the
configured service mode. Managed responses carry false simulation markers; sample
responses carry true. Ownership, session version, lease bounds, frame/sequence
validation and cancellation remain enforced. Capability removal on refresh stops
the current meter and clears its controls; credential renewal can adopt newly
configured capabilities without changing account file ownership.

## Evidence and reproducible checks

Build: `bash scripts/build-account-preview.sh`. Native offline checks:
`build/account-preview/Assistant Account Preview.app/Contents/MacOS/AssistantPreview`
with `--account-selftest` or `--selftest` (quote the path because it contains spaces).
There are 23 managed-session checks covering native signed transport, service-mode
confusion, wrong ownership, versioned lifecycle, silence, unsupported actions and
capability changes. Total native checks: 224 preview plus 138 original = 362.

Backend verification: `npm --prefix backend run check` (35 tests and typecheck),
then start the disposable local PostgreSQL service with `npm --prefix backend run db:up`.
Set the existing local `ASSISTANT_DATABASE_URL` and set `ASSISTANT_NATIVE_SMOKE_BINARY`
to the absolute built `AssistantPreview` executable path when running
`npm --prefix backend run test:db` (43 integration tests).

That optional integration starts a local managed backend with a generated signing
key, generated token, isolated database, internal fixture credit grant and injected
provider HTTP responses. It launches the compiled Swift client against that server
and checks bootstrap → capability discovery → preparation/activation → silence →
SSE answer → pause/resume → stop, then verifies no active session and ledger balance.
Token fixtures are passed only to the child environment, never printed or saved.
No Google/email delivery, Keychain, real microphone/system audio, external provider
endpoint or payment service participates. The harness cleans up its server/database;
stop its PostgreSQL service afterward with `npm --prefix backend run db:down`.

## Remaining limits

Live sign-in, refresh/revocation and devices still need real configuration and
verification. Claude/STT performance, continuous chunk accuracy, provider charges
and production permission/recovery behavior are unverified. The 60-second audio
beta bound and local-loopback backend restriction remain. This is a tested local
integration milestone, not a live beta or a launch-ready product.
