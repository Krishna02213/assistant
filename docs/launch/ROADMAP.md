# Incremental execution roadmap

Day 2 local implementation is now integrated and verified; see
[Day 2 evidence](DAY2_VERIFICATION.md). Real account/device/provider checks, hosted
deployment and launch gates remain pending, so the full live project is not claimed
complete. Historical milestone details follow.

Current accelerated target: [two-day beta](TWO_DAY_BETA.md). The November 24 Day 1
local code milestone covers download packaging/site, explicit managed text actions
and test payment management. Day 2 integration and real-service/device verification
remain. Earlier targets and evidence below are historical.

## Current target: three-day functional beta, public launch deferred

Owner approved the three-day beta plan on 2026-11-22 and excluded public launch.
The owner also confirmed there is still no Supabase project; build configuration-
ready integration. [Nov 22–24 execution checklist](THREE_DAY_BETA.md). Native
managed auth, bounded continuous capture and managed native meter/AI transports are
implemented/tested with fixtures. Live login/device/provider verification, checkout
and the website remain incomplete. The Claude-call
restriction remains active. Historical launch schedules below are not current.

Nov 23 payment update: Razorpay test checkout, native purchase controls and verified
invoice grants are implemented/tested locally. Actual sandbox activity and payment
cancellation/refund/reconciliation tools remain pending. [Evidence](RAZORPAY_TEST_SUBSCRIPTIONS.md).

Additional 2026-11-18 milestone: the Mac preview now consumes persistent test
minutes through start/pause/resume/stop, renews leases and recovers old sessions
without silently resuming. Backend command versions reject delayed actions.
This completes local native timer integration, not main-overlay AI/audio metering.
[Setup and limitations](MAC_ACCOUNT_PREVIEW.md).

2026-11-18 product decision: one bundled subscription includes the app and an
allowance of managed AI/transcription minutes. The credit/session backend is now
implemented and tested locally, including one-time invoice-source grants and timed
leases. [Scope and setup](CREDIT_SESSIONS.md). Subscription checkout/renewals,
actual paid provider usage remain unverified. Native managed timer/provider
consumption is now integrated; see [Nov 23 evidence](MANAGED_NATIVE_SESSION.md).

## Historical target: ten working days (superseded on 2026-11-22)

Agreed after the original milestone breakdown. These are delivery targets, subject
to external account setup and passing release checks; no work is auto-scheduled.
The numbered parts below remain the detailed implementation checklist.

| Target day | Outcome |
| --- | --- |
| 1 | Database/backend foundation and final product rules |
| 2 | Google/email OTP and account management |
| 3 | Credit wallet, included subscription allowance and session metering |
| 4 | Secure Claude/transcription backend integration using fakes until authorized |
| 5 | Connect existing Mac features to accounts and entitlement |
| 6 | Subscription payment sandbox, renewal grants, history and refund handling |
| 7 | Product/pricing/download/support/policy website |
| 8 | Website-to-app purchase and usage flow |
| 9 | Authorized live checks, recovery tests and fixes |
| 10 | Signed/notarized app, website deployment and launch checks |

Claude API calls require explicit user authorization. Real Google/OTP, payment,
domain and Apple signing configuration depend on provider accounts. Website
download must point to the verified release artifact; no placeholder purchase or
unverified production flow may be described as ready.

## Detailed milestones

Each numbered part is a milestone, not a promise to finish in one calendar day.
At each working session, take the smallest reviewable slice, verify it, and update
PROGRESS.md. No automatic daily work is scheduled. Retain the existing installed
app while developing a separate staging build.

| Part | Small deliverable | Completion evidence |
| --- | --- | --- |
| 1: Foundation | Source integration audit, product rules, backend design and roadmap | Documents saved; unresolved business choices explicit |
| 2a: Local backend | API skeleton, migrations, fake identity/provider adapters | Local health check; reproducible setup; no secrets |
| 2b: Authentication | Managed Google/email OTP, verified tokens, account roles | Staging login/refresh/logout and wrong-user/expired-token rejection |
| 3a: Mac account UI | Login, callback handling, Keychain tokens and account states | End-to-end sign-in; handled cancellation and credential failure |
| 3b: Account isolation | Per-user files and explicit legacy import | User B cannot see user A's cached resume/history |
| 4a: Timed session core | Ledger, reservations, server clock, leases and fake provider | Concurrency/crash/retry tests; no negative balance or duplicate debit |
| 4b: Secure AI | Backend answer/classification/prewarm/summary routes | Fake-provider checks for every paid entry point; no client master key |
| 4c: Audio relay | Two channels, provider normalization and enforced cutoff | Local fixtures first; bounded, deliberate live smoke test later |
| 5: Mac integration | Server-authorized start/pause/resume/stop and balance | Test credits → answer → stop → exact reconciled balance |
| 6a: Checkout | Provider selection, sandbox checkout, payment ledger | Duplicate/out-of-order events grant credit once; failed checkout grants none |
| 6b: Customer/admin | Purchases, receipts/status, usage, support, audited adjustments | Refund/chargeback scenarios; admin access denied to customers |
| 7a: Product reliability | Permissions, errors, reconnects, limits, deletion and diagnostics | Fresh-install and lifecycle matrix; no private content in logs |
| 7b: Release | Signing, notarization, signed updates and download material | Clean-Mac install/update smoke test; rollback procedure |
| 8: Private beta | Small tester group and measured real sessions | Cost/minute, first-text latency, failures, payment reconciliation reviewed |
| 9: Launch | Fix beta blockers, publish terms/prices/support and release | Launch checklist signed off against measured results |

As of 2026-11-16: Part 2a is complete: local HTTP server, fake-provider tests,
PostgreSQL migrations/account repository, database tests and static type checking.
Hosted identity, billing and Mac integration remain. See PROGRESS.md.

Additional 2026-11-16 progress: the backend portion of Part 2b is implemented:
Supabase signed-token/current-user verification, atomic account/wallet creation
and persisted backend logout. Local signature, HTTP and PostgreSQL tests cover it.
Real Google/email OTP and Mac client flows remain pending project configuration
and client integration. [Setup and exact scope](AUTH_SETUP.md).

2026-11-17: the owner chose continued local development without a Supabase project.
A separate Mac account preview now exercises sample login, balance, refresh, errors,
logout and account switching against the local fake backend. Native/UI verification
passed. [Build and scope](MAC_ACCOUNT_PREVIEW.md). This is the local portion of Part
3a; real provider flows, Keychain and main-overlay integration are not completed.

Session core precedes production provider access: a login proxy without billing
enforcement is not ready for paid customers. Test with fake credits before money.

## Cost discipline

- Read only files relevant to the current slice. No agents or broad rewrites needed.
- Use offline fixtures and deterministic tests for billing and authorization.
- Use payment test mode. Never run the existing paid benchmark/emulation suite by default.
- Before live provider checks, state scope and estimated maximum cost, use small
  samples, and record measured usage. Do not promise a price without measurements.
- No paid hosting, account subscriptions or deployment during foundation work.
- Reuse audio capture, OCR, parsers and UI components. Avoid a platform rewrite.
- Add dependencies only when the current milestone needs them.
- Finish each session with changed files, verification, blockers and one next slice.

## Unit economics worksheet (fill with measurements before pricing)

For a representative session, record duration, mic and call stream billed duration,
answer input/output/cache tokens, classifier calls, cancelled draft usage, image
usage, summary cost, backend relay/compute/network cost and payment fees. Include
idle active time, heavy question bursts and premium settings. Use actual provider
billing units; two audio streams can cost more than one session minute.

Cost per sold minute = total variable session cost / customer-billed minutes.
Contribution = package revenue excluding tax - provider/hosting/payment/refund costs.
Stress-test peak concurrency and expensive users; define limits and a target margin
before enabling real checkout. Cost estimates should carry a measurement date.

## Release gates

All promised features work in the new account flow; no route bypasses entitlement;
balance reconciliation survives crashes/retries; no provider master key ships;
Google/OTP and account deletion work; purchases reconcile; support can diagnose
without conversation contents; permitted Mac configurations install/update cleanly;
privacy and pricing text match implemented behavior. Verify current provider terms,
models, payment eligibility and Apple requirements at their implementation gates.

## Reference starting points

Reviewed in the planning conversation; recheck current SDK/provider behavior when
integrating rather than treating these links as a verified implementation.

- [Supabase Swift guide](https://supabase.com/docs/guides/getting-started/tutorials/with-swift)
- [Supabase Google authentication](https://supabase.com/docs/guides/auth/social-sign-in/auth-google)
- [AssemblyAI temporary-token guidance](https://support.assemblyai.com/articles/1706304778-resolving-not-authorized-error-when-generating-temporary-tokens-for-streaming-transcription)
- [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## Additional 2026-11-18 completion

Credit-gated simulated answer streaming is connected to the Mac preview, with
request deduplication, per-user/session limits and lifecycle cancellation. Existing
answer-card formatting is reused. This is a local typed-question slice of guarded
provider integration; real Claude/audio and the main overlay remain pending.
[Details](METERED_ANSWERS.md).

Additional 2026-11-18 completion: a floating assistant workspace now shares the
preview's metered typed-answer flow, bounded memory history and lifecycle cleanup.
This is partial Mac integration; legacy audio/OCR/AI features and per-account
persistent files still need adapters. [Exact scope](METERED_WORKSPACE.md).

## 2026-11-20 account file update

The preview now saves resume/job text per sample account, with explicit chosen-text
import and opt-in history of completed answers. Logout clears memory; opted-in
files survive. Profile text is not sent to the simulated provider. This supersedes
earlier descriptions of memory-only history/no local files. Legacy personal files
remain separate. [Current scope and limits](ACCOUNT_FILES.md).

## 2026-11-20 guarded AI-action update

Backend simulation routes now cover classification, drafts, prewarming, active-session
summaries and screen text, sharing the answer/session gates and budgets. Native
action routing, images/audio and real provider access remain pending.
[Exact contract and limits](AI_ACTIONS.md).

## 2026-11-20 native action update

The account panel and floating workspace now expose manual simulated actions for
all six purposes. This supersedes earlier notes that the action routes have no
native consumer. Automatic detection/capture/audio and live AI remain pending.
Optional local history includes completed Answer/Draft/Summary/Screen text outputs
with purpose; utility results are not persisted. [Details](NATIVE_AI_ACTIONS.md).

## 2026-11-20 audio-fixture milestone

Backend dual-channel PCM relay and recovery are implemented with fake transcripts,
shared session billing, ordered chunks, pacing/usage limits and lifecycle cutoff.
Native audio transport/capture and real transcription remain pending.
[Exact scope](AUDIO_RELAY.md).

## 2026-11-20 native audio fixture update

The floating Mac workspace now sends generated-silence pairs through the audio
relay with sequence recovery, bounded pending frames, cancellation and memory-only
transcript display. This supersedes earlier notes that no native audio transport
consumer exists. Real capture/continuous audio and STT remain pending.
[Native scope and checks](NATIVE_AUDIO.md).

## 2026-11-21 one-shot capture update

The preview now includes an explicit real microphone/system-audio one-shot check
with permissions and both-source readiness before activation. It sends bounded
samples to the local simulated relay and auto-stops. Earlier statements that all
native audio paths are generated-only now apply to the fixture controls, not this
new opt-in action. Real-device behavior has not been exercised; continuous capture
and real STT remain pending. [Scope and verification](CAPTURE_CHECK.md).

## 2026-11-22 bounded continuous audio update

The same capture panel now includes a continuous mode with ordered full-second
frames, bounded inboxes, native pacing, coordinated heartbeat and automatic cutoff.
It is exercised with mock/generated sources and simulated STT only. Earlier notes
that continuous transport is wholly absent are superseded; real device, silence,
resumable audio and provider behavior remain unverified. [Details](CONTINUOUS_AUDIO.md).
