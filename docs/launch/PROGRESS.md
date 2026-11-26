# Launch work progress

## 2026-11-27 — Start live call directly from the account page

Added a prominent Start live call assistant button beside personal-key setup.
It targets the bundled helper through NSWorkspace, reusing an open workspace and
delivering a strict, parameter-free start command. The helper starts only if idle;
missing keys or unsuccessful permission checks show settings. Repeated clicks
cannot toggle a running call off. Opening settings alone still makes no paid call.

Verified the new native button and existing saved-key indicators without reading
keys or starting capture. Offline native checks pass, including rejected foreign
or parameterized start URLs. The full live-start path was not executed because it
would initiate provider usage. The installed original app remains separate.

## 2026-11-26 — Optional personal Claude API keys

Added an account-screen entry to a separately identified Assistant Personal helper.
It reuses the original assistant workspace, with personal Claude/transcription keys
saved explicitly in a separate Keychain service and checked save/delete failures.
Typed questions, screen assistance, original meeting controls and context/settings
are available without Assistant wallet minutes. Live transcription still needs a
separate transcription provider key. Personal files and settings are isolated from
the installed original app, whose binary checksum remains unchanged.

Verified native launch, secure fields, disabled empty Save controls and provider
billing explanation. Native offline checks pass; package verification includes the
signed helper and executable modes. No real keys were entered or paid calls made.
Provider billing and full live session behavior still require owner testing.

## 2026-11-26 — Google enabled; stale readiness response corrected

Owner enabled Google in Supabase and registered Assistant Mac Beta in Google Cloud.
The dashboard and fresh public API now both confirm enablement. A previously cached
settings response incorrectly reported disabled; native and CLI settings checks now
use a fresh non-secret query identifier and no-cache headers. Strict settings
validation, PKCE/state and backend account verification remain required.

The rebuilt app opens Google's actual sign-in page with the expected client and
Supabase callback. Owner completed sign-in; the native app returned and displayed
the real signed-in account after backend verification, with zero available minutes
and managed AI disabled. Google login passed this live check. Email OTP delivery
and subsequent saved-session/restart behavior remain separate checks. Native preview checks, targeted readiness
tests and backend typecheck pass. No paid AI or payment call occurred.

## 2026-11-26 — Google disabled-provider browser error fixed

The app now reads Supabase’s public auth settings before starting a Google browser
session. Disabled Google produces a clear in-app setup message; malformed settings
and provider/network failures also stop before browser launch. Each attempt checks
again, so the provider can be enabled without restarting the app. No session, token
or role is granted by this check; PKCE/state and backend verification remain intact.

Verified against the actual project in the native UI: clicking Continue with Google
shows the setup message inside the app and does not launch the JSON-error page.
283 preview checks and 138 original checks pass (421 native checks). Google Cloud
currently shows no OAuth clients, and Supabase’s real probe still reports Google
disabled. Successful Google login is not claimed; client registration and private
client-secret entry in Supabase are still required. No paid provider call occurred.


## 2026-11-26 — Dedicated email service selected

Owner superseded the temporary Gmail delivery plan with a dedicated service.
Selected Resend SMTP for Supabase Auth, initially on its free transactional tier.
Prepared the [configuration and acceptance checks](DEDICATED_EMAIL.md), with no
email API key in the Mac app, public settings or backend. The Resend sign-in page
is open; account sign-in/terms and the owner’s sending domain are pending. No
Resend account, domain verification, key or live delivery is claimed complete.
Gmail credential revocation is deferred until a verified replacement is working.


## 2026-11-26 — Real project connection, provider setup in progress

Owner created the Assistant Supabase project and approved its native callback.
Saved the existing publishable key and project origin only in ignored local backend
configuration and the app’s public connection file. Started the managed backend
on 8788; health returns local-supabase/Postgres and unauthenticated account access
returns 401. The separate sample backend remains available on 8787.

Actual read-only provider checks confirm Email enabled, Google disabled and ES256
keys published. The app displays the managed sign-in screen. Supabase reported a
successful native redirect allowlist save. Google branding is prepared for Assistant
with an external testing audience in the owner’s existing Google Cloud project,
but its policy agreement is awaiting the owner. The owner has no SMTP provider;
a temporary Gmail sender is proposed pending their choice. This Supabase project
requires custom SMTP before numeric-OTP email template edits. No numeric OTP,
Google login, saved user credential or complete real authentication is verified.
No AI or payment calls occurred; neither gate was enabled.

## 2026-11-25 — Real-login setup and OTP usability

Owner confirmed no Supabase project and deferred Razorpay until the end; latest
payment direction is time-credit packs (example pricing is not finalized).
Added native Sign-in Setup with validated public settings persisted for Finder
launches, repair UI on invalid configuration, and explicit environment precedence.
OTP UI now displays the bound recipient and resend countdown and gates verification
until a request exists. Added a managed-backend configuration checker, read-only
provider readiness probe and migration/start runner, plus an OTP email template
and [exact setup instructions](REAL_LOGIN_SETUP.md). This runner rejects enabled
AI/payment flags and uses port 8788 independently of the sample backend on 8787.

No Supabase project, SMTP or Google credentials were created or configured. No
actual email, OAuth, payment, Claude or transcription call occurred. Real login
and email delivery remain blocked on provider setup; Razorpay intentionally stays
off and its existing monthly-subscription prototype needs a credit-pack revision.

Verification: 50 backend offline tests and typecheck, 277 preview checks and
138 original checks pass (465 checks). Native UI inspection confirmed setup fields,
the default managed port and empty-input rejection. The screenshot surface returned
a blank image with legacy exclusion enabled; that is not evidence of invisibility
in any meeting app. No valid settings were saved on the user's Mac during UI QA.
The original installed executable's hash remains unchanged. Provider readiness is
fixture-tested only; actual probing requires the future project's public values.


## 2026-11-24 — Day 2 local integration milestone

Connected validated Them transcripts to opt-in bounded automatic answers. Added
reviewed screenshot capture/import/upload and same-account profile context with
explicit opt-in, strict limits and no database content storage. Fixed awaitable
watchdog billing cleanup and stale account balance after workspace hide. Rebuilt
the separate beta and website package; original installed app remains untouched.

Verification: 47 backend tests/typecheck, 58 DB tests with the compiled Mac journey,
269 preview checks and 138 original checks (512 total). Fresh ZIP passes native
self-tests, checksum, file whitelist, executable mode and signature validation.
Desktop sample flow/empty-wallet/account switching and the balance fix were observed
via native UI; browser rendering remains unavailable. No paid providers or actual
device/Google/OTP/Keychain/Razorpay credentials were exercised. All call gates stay
off. [Evidence and remaining live-service/production gates](DAY2_VERIFICATION.md).

## 2026-11-24 — Day 1 local beta milestone

Completed local website/download/support/privacy content and a real, whitelisted
Mac preview ZIP with source/architecture metadata and SHA-256. Added test payment
recovery, durable cancellation, optional full-unused refund debit/reversal and
native management controls. Added managed explicit classifier/draft/summary/
readiness/reviewed-screen-text actions under the existing authenticated meter.
Paid API gates stay off; no actual provider/service/device was exercised.

Verification: 45 backend tests/typecheck, 56 isolated DB tests and 387 native checks.
Compiled Swift HTTP fixture journeys cover managed actions, checkout recovery and
cancellation. Website assets and ZIP HTTP/checksum/whitelist/signature checks pass.
Browser visual QA was unavailable because its access host was down. The installed
Assistant app hash is unchanged. Local generated artifacts remain ignored; source
and build scripts are pushed to the private repository.

[Current two-day target and remaining scope](TWO_DAY_BETA.md),
[download reproduction](BETA_DOWNLOAD.md), [payment limits](PAYMENT_MANAGEMENT.md).

## 2026-11-23 — Razorpay test checkout and verified invoice grants

Owner selected Razorpay test mode. Added disabled-by-default configuration,
test-key-only gateway, migration 009, signed account/checkout routes, bounded
raw webhook verification, authoritative payment/invoice checks and atomic
invoice/ledger/event admission. Renewals grant once per nonoverlapping period;
authorization/failed/forged events grant nothing. Unknown checkout results cannot
blindly create a second subscription. Added native purchase controls with visible
plan terms, validated link, stable key and logout guards.

Verification: 42 offline backend tests/typecheck, 52 database tests, 380 native
checks and compiled Swift payment/session HTTP fixture smoke. No Razorpay API,
browser checkout, real payment, notification, Claude/STT, personal device capture,
secret configuration or installed-app change occurred. All switches remain off.
Actual sandbox checks, cancellation/refund/recovery tools, website and real-service
verification are pending. [Setup and limits](RAZORPAY_TEST_SUBSCRIPTIONS.md).

## 2026-11-23 — Managed native session and provider consumption

Connected managed-account capabilities to native metering, typed-answer SSE and
audio transports. Strict mode matching prevents canned output appearing as managed
AI and vice versa. The managed workspace now exposes its supported controls with
truthful labels; unsupported AI actions stay hidden and transport-blocked.
Capability removal stops owned time; renewal can adopt newly configured access.

Verification: 362 native checks (224 preview + 138 original), strict backend
typecheck and 35 offline tests, plus 43 database tests. An actual compiled Swift
HTTP smoke passed signed bootstrap, capability discovery, session lifecycle,
silence, SSE answer, pause/resume and stop against generated identities and mocked
upstream responses, with no active session left and reconciled ledger. No paid
APIs, real devices, credentials, production configuration or installed-app changes.
All provider call gates remain off. Payments, website and real-service/device
verification are still pending. [Scope and reproduction](MANAGED_NATIVE_SESSION.md).

## 2026-11-22 — Guarded backend provider adapters

Added configuration-ready Claude SSE and Deepgram PCM transcription adapters with
server-only keys, explicit disabled-by-default call gates, fixed endpoints,
bounded input/output/deadlines, cancellation and sanitized errors. Managed mode
requires verified auth and metered stores; sample identities cannot enable it.
Managed output/status reports `simulated:false`. Empty transcription is accepted
as silence in the backend and native preview.

Verification: 35 backend offline tests plus strict typechecking, 43 isolated
database integration tests and 339 native checks (201 preview + 138 original).
Signed-account integration checks use generated credentials and injected provider
responses. No paid Claude/STT requests, real capture, credentials, hosted services
or original installed-app changes. Native live-provider consumption, real-device
verification, payments and website remain pending. [Details](MANAGED_PROVIDERS.md).

## 2026-11-22 — Bounded continuous audio pipeline

Extended the existing real-capture adapter to a reusable bounded PCM receiver and
added a continuous mode to the same workspace panel. It waits for both sources
before activation, keeps capture open, sends ordered one-second chunks and shows
up to forty validated transcript entries. Output remains from the local fake STT.
No actual microphone/system-audio source was opened during development checks.

Added partial-frame assembly, two queued frames/source, <192 KB inbox bound,
one-shot failure notification, overflow/stall cutoff, owned-context checks and a
60-second shutdown watchdog. Native pacing accounts for readiness preroll. Audio
admission coordinates our heartbeat so renewals wait briefly rather than race a
POST or skip an entire interval. Failed/uncertain state ends the check; there is no
blind chunk replay. Pause ends this beta check, requiring explicit restart; true
audio pause/resume and production silence/device semantics are still pending.

Verification: build and 200 preview checks plus all 138 original offline checks
passed (338 total). Fifteen continuous tests cover FIFO assembly, memory bounds,
overflow, multi-chunk output, duration cutoff, source stall and lost renewal.
Actual Swift HTTP smoke passed paced dual sources, a verified heartbeat version
advance and automatic cutoff/settlement. No private audio, Keychain credentials,
Claude/STT payment call, real-device permissions or deployment occurred. Test
sessions/services were cleaned up after checks. [Scope and limits](CONTINUOUS_AUDIO.md).

Next: configuration-ready backend AI/transcription adapters and their account gates;
then subscription sandbox and website. Missing Supabase/project/provider settings
still block actual-service beta verification; this is not a completed beta claim.

## 2026-11-22 — Three-day beta plan and native managed-auth integration

Owner approved a three-day functional beta and deferred launch. Saved Nov 22–24
scope/checkpoints in THREE_DAY_BETA.md. Owner confirmed there is no Supabase
project and chose configuration-ready work. Prioritized the account prerequisite;
continuous audio remains the next core integration rather than marking Day 1 done.

Connected managed Google PKCE/email OTP to the existing account screen and
backend bootstrap using public configuration. Added strict mode separation,
S256/state callback checks, scoped Keychain storage, refresh rotation/scheduling,
in-place same-user identity renewal, backend/provider signout, expired saved
revocation and cancellation cleanup. Project-scoped account files and failed
Keychain/provider paths cannot restore a different/fixture account. Original API
keys/files are untouched. Managed AI/payment services remain disabled.

Verification: build, 185 preview checks (33 new auth) and 138 original checks passed
(323 total). Auth coverage includes provider HTTP request contracts using intercepted
requests, mocked browser/vault, tampered callback rejection, credential refresh,
profile preservation, cleanup and mode separation. Existing local native audio and
capture-fixture HTTP smokes passed. Visible managed UI was inspected with public
placeholder configuration only; no controls were invoked. No project, Google/email
session, Keychain credential write, Claude/STT/payment call or launch occurred.
Local services were stopped after checks. [Managed setup and limits](MANAGED_AUTH.md).

Next: continuous dual-source audio plus configuration-ready real provider adapters;
then bundled subscription sandbox, website and final beta workflow verification.
Live service completeness remains dependent on actual configuration/authorization.

## 2026-11-21 — Explicit real-capture check and permission preparation

Added a bounded, opt-in one-second microphone/system-audio capture path to the
separate Mac workspace, connected to the local simulated relay. Permissions happen
before credit preparation; both source samples and stream shutdown must complete
before activation. Added a fixed 64 KB mailbox, readiness watchdog, free-failure
cleanup, owned-session safety stop and queued/late cancellation. The preview now
includes microphone/system-audio purpose strings. Output remains simulated.

Reused existing PCM conversion and microphone capture, with an audio-only SCK
receiver (no screen output or fallback). Fixed microphone cleanup after start
failure, device-format validation/downmix and queued device-change restarts after
Stop. No hardware recording occurred during development checks. Native system-
stream stop is awaited before activation; continuous capture remains separate work.

Verification: build, 152 preview checks and all 138 original offline checks passed
(290 total). New capture cases cover generated resampling, mailbox caps, readiness,
permission/setup/timeout failure, cleanup and cancellation during permission wait.
Initial resampling assertions incorrectly assumed zero converter priming; sustained
conversion checks now reflect measured streaming behavior. No converter rewrite
or forced priming override was needed. Local HTTP mock-source smoke verified zero
charge on failed readiness, then dual sample relay and final stop. Visible QA
reviewed the disclosure only; no permission prompt or device was activated. Built
plist usage keys were checked. Original installed executable hash is unchanged.
Test sessions/services were cleaned up. No Claude/STT/payment/deployment occurred.

Next: continuous capture lifecycle/backpressure and authorized device verification;
real transcription/auth/payment, website and release signing remain launch gates.
[Exact scope and unverified hardware behavior](CAPTURE_CHECK.md).

## 2026-11-20 — Native audio relay fixture client completed

Connected the separate Mac workspace to relay sequence recovery and dual PCM POSTs
through the existing ephemeral loopback client. A new Audio relay test panel sends
100 ms generated silence per source and displays labeled normalized transcript
fixtures. No device permissions, capture, STT provider or Claude call is involved.

Added native format/sequence/response validation, a bounded per-channel FIFO utility,
one producer/pair guard and twenty-entry memory transcript display. Every explicit
pair recovers server counters; busy/error conditions discard pending data without
blind retries. Failed partial pairs are not displayed. Meter inactivity/hide cancels;
logout/switch clear state and block queued/late work. Transcripts are not persisted
or used to trigger automatic answers. This does not implement continuous capture.

Verification: build and 129 preview checks (23 new audio) passed, plus all 138
legacy offline checks, 267 total. Native audio checks cover FIFO/frame/queue caps,
active/busy gates, concurrent pair dispatch, recovered sequences, sanitized failure,
output validation, history bounds and queued/late logout work. Actual Swift HTTP
smoke passed two channels, repeat recovery, pause gate, resume and logout. Visible
QA confirmed the disclosure, generated transcript pair, disabled send after Pause
and expanded layout. Installed original app remains unchanged. Local sessions and
services were cleaned up afterward; no paid call, capture or deployment.

Next: explicit permissions, capture/resampling adapters and true dual-source audio
readiness. Real provider/auth/payment setup, website and signed release remain
launch gates. [Exact native scope](NATIVE_AUDIO.md).

## 2026-11-20 — Dual-channel backend audio relay fixtures

Added guarded PCM chunk routes for me/them and active-owner sequence recovery.
FakeAudioProvider returns canned normalized transcript JSON without decoding audio,
capturing devices, accessing keys or calling a transcription provider. Independent
channel slots permit simultaneous inputs; source pacing, per-user minute and
per-session limits bound admission. Idempotency and persisted sequences prevent
replay. Audio shares the active session clock, not double time for two channels.

Migration 008 stores audio request metadata only. Session pause/stop/expiry cancel
running audio rows atomically; checks and cancellation bound stale/late results.
Deadline/output caps, provider error sanitization, disconnect and expired-slot
recovery are implemented. Provider work remains outside database locks. This is
bounded per-chunk HTTP transport; native capture/live STT/audio-mode readiness are
not yet connected.

Verification: strict TypeScript and all 66 backend tests passed (25 offline + 41
isolated PostgreSQL), including dual-channel concurrency, auth/format/body gates,
sequence/replay/pacing, rapid pause/resume, deadlines, errors, disconnect, budgets
and recovery. Running-server generated-silence smoke passed both channels, pause
cutoff and settlement (one local sample second). Existing native all-six-action
HTTP smoke also passed. Applied migration 008 locally; test sessions were closed
and local services stopped after checks. No Claude, paid transcription, device
capture, real payment or deployment occurred.

Next: native audio fixture client, bounded chunk queue/recovery and transcript UI;
then authorized capture/provider integration. Real auth/payment/website/signing
remain launch gates. [Audio contract and limitations](AUDIO_RELAY.md).

## 2026-11-20 — Native guarded AI-action integration

Connected all six simulated purposes to the separate Mac account panel and
floating workspace via a shared Test action selector. Added native action routing,
matching input fields, expected-purpose SSE validation and safe utility rendering.
Classification stays simulated uncertain and prewarm explicitly reports no real
provider readiness. Summary and screen text use typed input only. No automatic
legacy actions, capture or provider keys are activated.

All UI actions share the existing active meter, request slot and cancellation.
Added queued-submission revision checks so logout blocks work not yet dispatched.
Purpose labels survive navigation and optional completed-output persistence;
classification/prewarm utilities remain memory only. Existing files without a
purpose still decode as answers. Input validation now matches backend UTF-16 units.

Verification: build and 106 native checks passed, plus all 138 original offline
checks (244). Added 24 action checks for dispatch/gates, utility validation,
purpose mismatch, saved-record compatibility, cross-purpose concurrency, queued
and late logout work and persistence filtering. Running-server native smoke passed
all six routes plus pause cancellation and settlement. Visible QA confirmed selector,
labeled classification and disabled action after Pause. The UI was closed and test
services stopped afterward. No Claude call, payment, capture or deployment.

Next: local dual-channel audio-relay fixtures and lifecycle limits, followed by
remaining automatic feature adapters. Hosted auth, live provider/payment setup,
website and release signing remain launch gates. [Native behavior](NATIVE_AI_ACTIONS.md).

## 2026-11-20 — Shared authorization for simulated AI purposes

Added local-ledger backend routes for classify, draft, prewarm, summary and screen
text. Each uses the existing metered streaming machinery and shared request store;
all purposes compete for one running slot and the same user/session budgets.
Migration 007 adds constrained purpose metadata. Answer fingerprints are preserved
for retries created before the migration. Inputs/outputs are not saved in metadata.

Fake adapters are canned, do not echo inputs, access keys or call external APIs.
Classification is always simulated uncertain, prewarm reports provider_ready=false,
and summaries/drafts/screen results identify simulation. Only text is supported;
no images or audio are accepted. Summaries require an active session. Existing
native legacy features are not yet wired to the new backend routes.

Verification: TypeScript and 54 backend tests passed (23 offline + 31 isolated
PostgreSQL). Tests cover all purposes, ownership/token/version/field rejection,
metadata, cross-purpose duplicate/concurrent/budget rejection and pause/resume
cancellation. Native typed-answer HTTP smoke confirms additive SSE compatibility.
Applied migration 007 to the local development DB. Test sessions were closed and
local services stopped after checks. No Claude call, real payment or deployment.

Next: native adapters for the remaining purposes and local audio-relay fixtures.
Real provider/auth/payment setup, website and signed release remain launch gates.
[Contracts and current limitations](AI_ACTIONS.md).

## 2026-11-20 — Account-specific local profiles and saved answers

Added isolated local account files to the separate preview. Users can explicitly
save resume/job text or import a chosen UTF-8 .txt/.md file into an editor before
saving. Original files are never migrated automatically or changed. Profile text
is not sent to the simulated provider. Each text field has a 100 KB UTF-8 limit.

History saving defaults off per account. When enabled, only future successfully
completed answers are appended, bounded to 20. Signout/switch cancels work and
clears all profile/question/answer memory; opted-in files remain for next sign-in.
Turning saving off erases persisted answers; workspace Clear history removes saved
and visible answers. Profile drafts require Save profile and are discarded on logout.

Storage uses a separate AssistantAccountPreview/accounts folder, hashed account-ID
filenames, version/owner/size validation, atomic writes and 0700/0600 permissions.
Unreadable or mismatched files fail closed without overwriting. Symlink files and
arbitrary parent symlinks are rejected (the fixed macOS /var and /tmp system aliases
are allowed). These local fixture accounts are not real identity enforcement or
protection against another process running as the same macOS user.

Verification: build passed, 82 account/meter/answer/file checks plus all 138 legacy
offline checks passed (220 total). File checks cover Alice/Bob isolation, bounded
opt-in history, re-login restoration, clear/disable, limits, owner mismatch,
corruption, permissions, chosen-file import and symlink rejection. Callback checks
reject persistence of incomplete output. A fixture-path failure exposed macOS's
Foundation /var alias normalization; the narrow system-alias handling fixes it.
Visible QA confirmed editors, default-off setting, Save and restored profile after
logout/re-login. Disposable UI files and local server were cleaned up afterward.
Installed personal app remains unchanged. No Claude call, payment or deployment.

Next: guarded adapters for the remaining AI purposes and audio; real auth/provider
setup, subscription payments, website and signed release remain launch gates.
[Storage behavior and limits](ACCOUNT_FILES.md).

## 2026-11-18 — Floating metered workspace completed

Added a floating, resizable assistant workspace to the separate account preview.
It shares the account's backend answer adapter, timer and question state; it never
constructs the legacy SessionController or accesses personal keys/files. The
existing Short/Detailed/Notes card renders streamed simulated answers. Button and
Return submissions require the same active lease. Added previous/next navigation,
in-memory history bounded to 20 answers, adjustable answer text size and clear.
Logout/account switching clears the entire history and hides the workspace.

Closing/hiding pauses through a server-state read, interrupting pending renewals.
A stale renewal cannot restore the local active state. Failed suspension stops
renewals, blocks asking and exposes recovery in the account window. An uncertain
server lease can still bill until its existing expiry (at most 15 seconds).
Closing the account window settles and quits all preview windows. Added the Mac
Edit menu after visible QA exposed missing Select All shortcuts.

Verification: preview build, 57 native account/meter/answer checks and all 138
original offline checks passed. Native HTTP smoke passed a simulated answer and
workspace-hide cancellation. Visible QA confirmed formatted answers, navigation,
Return's inactive gate, Select All replacement, pause on both hide and close,
cleared input after signout/re-sign-in, and account-window quit. Original installed
app executable hash remains unchanged. Local test services were stopped afterward.
No Claude/API provider call, real payment, capture or deployment occurred.

Next: account-scoped resume/job/history storage and explicit legacy import, then
remaining guarded AI/audio adapters. Real auth, payment, website and release setup
remain launch requirements. [Workspace scope](METERED_WORKSPACE.md).

## 2026-11-18 — Credit-gated simulated answers completed

Added a typed-question stream in the separate Mac preview using the existing
Short/Detailed/Notes card. Admission requires owned active credit/lease state and
the current command version. The server revalidates before provider invocation,
before chunks and while waiting; pause/stop/expiry persist cancellation so fast
resume cannot revive the old response. Local cancellation and logout also stop
client consumption, and logout/account changes clear question and output memory.

Migration 006 stores request metadata and fingerprints, not raw content. Duplicate
keys never generate twice. Limits bound one running answer per account, per-user
minute/session admissions, duration, chunks and output. No unmetered /dev bypass
exists in ledger mode. Only local-ledger wires the delayed canned provider; real
providers and the local-supabase answer route remain disabled.

Verification: strict TypeScript, 47 backend tests (20 offline + 27 PostgreSQL), 50
native account/meter/answer checks and all 138 original offline checks passed. The
first native streaming smoke exposed a framing mismatch; preserving SSE separators
from bytes fixed it, with CRLF/UTF-8 regression coverage. Native running-server smoke
then passed complete output and pause cancellation. Backend checks cover ownership,
versions, deduplication, rapid pause/resume, expiry, rate/session budgets, output
limits, provider errors, disconnect and lost-server request recovery.

Actual-window QA confirmed the question field, streamed/formatted simulated answer,
disabling Ask after Stop, and clearing content on logout. An older preview process
was closed before verifying the rebuilt client. Preview/server and local database
were stopped after checks. Development test credits alone were consumed.

No Claude call, real payment/authentication, capture or deployment occurred. The
Desktop app and its original bundle are unchanged. Source and setup notes are
committed/pushed to the private repository. [Exact scope](METERED_ANSWERS.md).

Next: main-overlay backend adapters and account-scoped data, then audio and other
AI-purpose gates. Real provider/auth/payment configuration, website and release
checks remain necessary. The explicit Claude-call prohibition continues.

## 2026-11-18 — Accelerated next step: Mac timer connected to the ledger

Connected the separate Mac preview to persistent local-ledger accounts. Added
remaining-time/elapsed displays, Start/Pause/Resume/Stop, automatic four-second
renewals, final settlement, zero-balance controls, network recovery and cleanup on
signout/quit. Display estimates use uptime and stay bounded by the server lease.
Actual charges still come from server time and cumulative session rounding.

Recovery fetches server state without storing user tokens on disk. It pauses an
old active session instead of sustaining billing silently; preparation is cancelled.
Connection uncertainty stops renewals and requires recovery. Late responses cannot
restore a signed-out account/meter. Unconfirmed stop is explicitly reported, not
represented as successful. The earlier local-fake/static account mode still works.

Migration 005 adds a command version. HTTP activate/heartbeat/pause/resume require
the last version; stale commands return 409 and missing versions 428. Reads do not
advance command ordering. Unversioned safety stop remains available after lost
replies. Exact retries retain idempotency protection. Updated the CLI smoke flow
and added concurrency/stale-command checks. No existing migration was edited.

Verification: native build passed; 37 native account/meter fixture checks, all 138
original offline checks, strict TypeScript and 39 backend tests passed (20 offline
and 19 PostgreSQL). Native running-server smoke verified a real heartbeat, pause,
recover, resume and stop, consuming six test seconds. The CLI smoke also passed.
Actual-window QA confirmed persistent balance, timer controls, paused/resumed/final
states, and restoring a deliberately active fixture into a paused UI. Quit cleanup
settled that fixture. Sample credit consumption during QA was local only.

The preview and temporary HTTP server were closed and the development database
stopped after checks. Source and setup notes are committed/pushed to the private
repository. Desktop Assistant and original build/Assistant.app are unchanged.
No Claude call, real authentication/payment, audio capture or deployment occurred.

Next: credit-gated simulated answer streaming and main-overlay service adapters,
then real provider/authentication/payment configuration when available/authorized.
Account-scoped personal files, actual OAuth/OTP, Keychain and subscription checkout
remain pending. [Current preview setup](MAC_ACCOUNT_PREVIEW.md).

## 2026-11-18 — Credit ledger and timed-session backend completed locally

Owner confirmed one customer subscription should bundle app access and included
Claude/transcription usage; customers do not supply provider keys or pay Claude
separately. Recorded that decision in PRODUCT.md. The company still funds its
provider account. No Claude calls are permitted without explicit authorization.

Implemented PostgreSQL credit entries, wallet projection guards, unique invoice-
source grants and idempotent session operations. Server-controlled timing supports
free preparation, activation, heartbeats, pause/resume, final rounding, stop,
exhaustion and lease expiry. At most one open session owns an account's credit.
Pauses preserve at most one fractional second, avoiding extra rounding. A periodic
worker reconciles expired sessions and handles disabled accounts without billing
beyond the lease. Managed logout revokes access before closing the open meter.

Added `local-ledger` development mode with persisted sample accounts and balances,
explicit one-time seed grants and a running-server smoke command. No customer
route grants credits or accepts quantities/client time. Future verified subscription
invoice handling will map a trusted plan to `grantIncludedSeconds`; actual invoice
verification, subscription lifecycle, refunds and expiry are not implemented.

Verification: strict TypeScript checking and all 38 tests passed (20 offline/API
checks + 18 PostgreSQL integration tests). New checks cover duplicate/concurrent
grants, competing sessions, exact retries, pause/resume fractions, no startup charge,
lost-session caps, exhaustion, cross-user access, direct balance/ledger edits,
transaction rollback, disabled/revoked accounts and signed-user logout settlement.
Running-server smoke consumed one simulated second and verified stop retry and
reseeding do not deduct/grant twice. Temporary test DBs were cleaned up without
force; the local HTTP server and Compose database were stopped after verification.

Migrations 003/004 were applied locally without editing already-applied SQL. No
payment was taken, customer credit created, paid provider contacted, hosted auth
configured or deployment performed. The Desktop app and existing Mac preview were
unchanged. Backend changes, instructions and decisions are committed/pushed through
the private repository workflow. [Run and exact scope](CREDIT_SESSIONS.md).

Next slice: connect native timer controls and ordered/recoverable commands to this
local meter, followed by metered fake-provider requests. Before real charging,
implement upstream readiness/cancellation, provider budgets, payment verification,
subscription policies and production database roles. Native billing, Google/OTP
and website/payment launch gates remain incomplete.

## 2026-11-17 — Mac local account interface completed

Owner confirmed there is no Supabase project and requested continued local work.
Completed a separate Assistant Account Preview client: sample sign-in, validated
account/balance display, refresh, empty-wallet state, safe connection/access errors,
cancel, signout and account switching. Real Google/email-code buttons are explicitly
unavailable until provider setup; no OAuth or OTP delivery is simulated as real.

The preview accepts only loopback URLs, refuses redirects, uses an ephemeral
session without cookie/credential/cache storage and requires local-fake responses
matching the selected account. Logout cancels pending work and clears memory;
late results cannot restore an old account. No Keychain, resume, preference or
history storage is read or changed. The preview entry point does not instantiate
the original SessionController or call paid APIs.

Delivered a separately signed development bundle at
`build/account-preview/Assistant Account Preview.app`, with its own identifier and
CLI entry points. [Run/setup instructions](MAC_ACCOUNT_PREVIEW.md). The Desktop app
and original build/Assistant.app were not replaced or installed over.

Verification: 19/19 native account fixture checks, 5/5 Swift-to-local-backend smoke
checks and 138/138 original offline self-tests passed. Actual native-window QA
confirmed disabled real-sign-in controls, offline error, Alice 10-minute balance,
refresh, signout and Bob's zero balance. During QA, fixed selftest dispatch so the
preview bundle runs explicit offline tests before selecting its GUI entry point.
The final UI-only cleanup removed an unreliable NSView bitmap snapshot helper;
actual window screenshots were used for visual inspection. Existing account tests
and smoke checks are independent of that helper.

Build initially exposed an existing CLT mismatch: old private PackageDescription
interfaces beside a newer public interface/library. The preview build script uses
a workspace-only public-interface copy when this precise mismatch is detected.
The current Swift 6.3.3 debug build passes; system tools and Package.swift were not
modified. Other compiler/macOS configurations remain untested.

No Claude calls, real sign-in, payments, captures or hosted deployment occurred.
The preview and temporary local HTTP server were stopped after QA. Signed app
bundle/screenshots remain ignored local build artifacts; all source/docs are pushed
to the private repository through the daily-work workflow.

Next slice: account-scoped local data and the backend credit/session ledger can
advance with fixtures while provider configuration is unavailable. Real OAuth/OTP,
refresh/Keychain integration, provider/backend signout and main-overlay entitlement
still need implementation; the whole production login milestone is not complete.

## 2026-11-16 — Next part: backend authentication and account provisioning

User requested an additional day's part now. Completed the backend identity/account
handoff slice, including Supabase ES256/RS256 JWT verification, configured issuer/
audience/expiry/session checks and current confirmed provider-user lookup. JWT
metadata cannot assign app roles. Authentication outages fail closed without
falling back to fake identities.

Added optional loopback-only `local-supabase` mode with PostgreSQL bootstrap,
account/wallet reads and backend logout. Bootstrap atomically creates one customer
account with one zero-default wallet, preserves existing balance/role, updates only
verified email and rejects disabled accounts. A second migration persists session
revocation, including against refreshed tokens with the same session ID. Concurrent
provisioning/logout are serialized. Paid AI and `/dev` answers are disabled in
managed mode; no Claude API calls were made.

Verification: strict type checking, 20 offline/API/auth tests and 9 PostgreSQL
integration tests passed (29 total). Tests generate ephemeral ES256 keys in memory;
no test key/token is saved. Current-user responses are mocked. Covered forged/
expired/wrong-issuer tokens, confirmation/status failures, provider outages, account
creation rollback/concurrency, balance preservation, signed-token HTTP bootstrap,
backend logout/replay rejection and RLS. No hosted auth endpoint was contacted.
Migrations were applied locally; temporary test databases were removed and the
development database was stopped after checks.

No Supabase/Google configuration was found locally. A public project URL was
requested while independent local work continued. [AUTH_SETUP.md](AUTH_SETUP.md)
records required configuration and the tested contract. Real Google sign-in, OTP
delivery, browser callbacks, client refresh, provider refresh-token signout,
Keychain handling and account deletion are not yet implemented or verified; the
whole Day 2 login milestone is not complete. The Mac app/Desktop installation is
unchanged. No production deployment or real payment occurred.

Next slice: implement the Mac login interface and provider flows, using a separate
development build and the project's public configuration. Continue offline tests
if configuration is pending. Preserve the Claude-call prohibition. This part is
committed and pushed through the daily-work workflow after verification.

## 2026-11-16 — Private GitHub repository established

Created [Krishna02213/assistant](https://github.com/Krishna02213/assistant) and verified it
is private. Initialized local `main` with this repository as `origin`. The initial
baseline contains the existing Swift app, resources/scripts, backend implementation,
locked dependencies, database migration/tests and all launch planning/progress.
Generated bundles, build output, node_modules, local environment files and signing
credentials are excluded by ignore rules. A staged-file credential-pattern scan
found no recognized secret patterns; documented local fixtures remain included.

Local commit identity uses the owner's GitHub-associated noreply address. No past
commit dates are fabricated. Strict TypeScript and all 12 offline checks passed
again before initial publication; the 5 PostgreSQL checks passed earlier today.

The owner requested daily commits/pushes starting with subsequent work sessions.
[CONTRIBUTING.md](../../CONTRIBUTING.md) records that workflow and the continuing
prohibition on Claude API calls. This does not create an unattended daily schedule.

Repository was initially named Maven due to a mistaken interpretation of the
owner's message, then renamed to `assistant` at their request. The local origin
and current documentation now use `Krishna02213/assistant`; visibility stays private.

## 2026-11-16 — Additional step: Part 2a completed

User requested the next step today after agreeing to a ten-working-day target for
the Mac app plus download website. Claude API calls remain prohibited until the
user explicitly authorizes them.

Delivered:
- Strict static TypeScript checks for backend code, scripts and tests; locked npm
  dependencies and `npm ci` setup. PostgreSQL driver and compiler are local tools.
- Dedicated loopback PostgreSQL Docker setup with a pinned image and persistent
  development volume; no hosted service or paid account provisioned.
- Transactional numbered migrations, checksums, concurrent-run locking and rollback.
- Private account/wallet schema with zero-balance defaults, valid roles/statuses,
  ownership constraints, nonnegative balances and default-deny row security.
- Parameterized PostgreSQL account/wallet read adapter, ready for later integration.
- Isolated database tests that create/remove only generated temporary databases.

Verification: strict type checking passed; 12 offline/API tests and 5 real
PostgreSQL integration tests passed (17 total). Initial migration applied to the
empty development database; a second run reported it already up to date. Tests
verified concurrent runners, account persistence/isolation, constraints, rollback,
checksum drift and unprivileged access. Test databases were cleaned up. The Compose
database was stopped after verification; its development volume remains for reuse.

The fake HTTP server still uses memory and canned answers. Database adapter wiring,
real identity verification, account provisioning, ledger mutations and metered
sessions are not implemented. No Mac code/bundle or Desktop installation changed;
no Claude calls, paid service checks or public deployment occurred.

Next slice: managed authentication and verified account provisioning, with Google
and email OTP as the proposed login options. A real provider project/configuration
is required for end-to-end Google/OTP checks. Develop local adapters and account
provisioning tests first if those settings are not yet available. Keep the explicit
Claude prohibition in all future progress notes until revoked by the user.

## 2026-11-16 — Local backend skeleton completed (Part 2a, first slice)

Delivered [backend setup and run instructions](../../backend/README.md), TypeScript
HTTP server, injectable identity/account/answer interfaces and in-memory fixtures.
Endpoints: health, current account, simulated wallet and development-only streamed
answer. Access checks cover expired/unknown tokens and disabled/unprovisioned
accounts. Fixture access requires loopback, expected Host and no browser Origin.
Startup requires explicit local-fake mode and refuses production NODE_ENV.

Verification: `cd backend && npm test` — 11/11 passing integration tests on Node
25.2.1. Separate `npm start` smoke check verified health and Alice's fake balance;
the smoke server was stopped. No dependencies installed, external API calls, real
credentials, provisioning or Mac source/bundle changes. Public local fixture tokens
are not real login. Demo answers never debit a wallet and are not a paid API.

Remaining Part 2a work: database migration/setup and a compiler/type-check gate.
No PostgreSQL tooling is installed; no migration is claimed as written or verified.
Node's built-in TypeScript execution does not perform static type checking.
No persistence, Google/OTP, real credit ledger, timed sessions, payment or provider
connection exists yet. The installed Desktop app still uses its original flow.

Next suggested working session: add the type-check gate and establish a local
PostgreSQL migration/test workflow, then account/wallet schema. Keep it local and
use fake providers; choose managed authentication before hosted integration.

## 2026-11-15 — Part 1 completed

Scope authorized: planning documents and source integration review only.

Delivered:
- [Product rules and open decisions](PRODUCT.md)
- [Backend model, API outline and code integration map](ARCHITECTURE.md)
- [Small implementation milestones and release gates](ROADMAP.md)

Source review covered the existing key storage, direct provider requests, two audio
streams, session lifecycle, typed/screen requests, drafts/classification/prewarming,
post-session summary, local file ownership and CLI entry points. Existing app
sources, bundle, Desktop installation, personal data and credentials were not changed.

Verification: documentation links and required sections checked locally. No runtime
tests were necessary for documentation-only changes. Earlier installed-build checks
passed 138/138; they were not rerun today and do not validate the proposed backend.
No paid APIs, service provisioning, dependency installation or deployment performed.

Open decisions are in PRODUCT.md. Email OTP as an alternative to Google, Supabase,
package sizes and lease timings remain proposals, not confirmed business rules.

Next suggested slice: Part 2a, a local-only backend skeleton with fake identity and
provider adapters, plus a reproducible run command. Do not add real OAuth credentials,
payments or provider calls in that slice. Begin when the user requests the next part;
today's instruction does not schedule or authorize unattended daily execution.
