# Mac account and timer preview

The separate development app supports static `local-fake` accounts and persistent
`local-ledger` accounts with timed sessions. Real Google login has been verified
with the owner's Supabase project; see [real login setup](REAL_LOGIN_SETUP.md).
Managed AI and payments remain gated. The optional personal-key workspace uses
the owner's own provider accounts directly, as described below.
The installed Desktop app and its interview overlay remain unchanged.

## Use your own Claude API key

Click **Open personal-key workspace / settings** on the account screen. The separate
Assistant Personal helper opens the original overlay and settings. In Settings →
General, enter an Anthropic API key in the secure Claude field and click Save.
Saving makes no network request. A checkmark indicates a saved key; Remove deletes
it. Existing keys are never displayed or copied from the old app. Typed questions
and screen assistance use the Claude key; live listening additionally requires an
AssemblyAI or Deepgram key and the normal macOS permissions. Use Settings → Context
to add resume/job context for this workspace.

Personal mode spends the configured providers' API balance, independently of the
Assistant wallet. It does not transfer Claude credits or grant Assistant minutes.
Only explicit user actions such as Ask, Screen or Start initiate provider usage;
Start also enables the older workspace's automatic answer and prewarm behavior.
Claude subscription credit is separate from API billing. Requests go directly to
Anthropic's [Messages API](https://platform.claude.com/docs/en/api/overview).

Keys use `local.assistant.accountpreview.personal-keys` in Keychain, with checked
save/delete errors and device-only unlocked access. Personal data uses
`~/Library/Application Support/Assistant Account Preview Personal`. The helper has
its own bundle identity and does not read inherited API-key environment variables.
The main app's real-login credentials, metered backend and original app remain
separate. This optional workspace does not require the local backend to operate.
Live paid requests and real credential persistence were not exercised by the agent.

After saving keys, click **Start live call assistant** directly on the account page.
It opens or reuses Assistant Personal and requests session start, without toggling
an existing call off. Missing keys or denied permissions return to its settings;
macOS microphone/screen-recording permissions remain user controlled. Stop uses
the workspace's existing Stop control. This button spends personal provider usage,
not the managed wallet. Merely opening the account page never starts a call.

## Run the persistent preview

From the project root, start the backend in one terminal:

```sh
cd backend
npm ci
npm run db:up
export ASSISTANT_DATABASE_URL='postgresql://assistant_local:assistant_local_dev@127.0.0.1:55432/assistant_local'
npm run db:migrate
npm run db:seed
ASSISTANT_BACKEND_MODE=local-ledger npm start
```

In another terminal at the project root:

```sh
scripts/build-account-preview.sh
open 'build/account-preview/Assistant Account Preview.app'
```

Choose Alice (a once-only 600-second grant minus previous usage), Bob (empty), or
the disabled fixture. Start, pause, resume and stop a test session. Refresh and
signout remain available. The UI shows remaining test time, elapsed time and final
rounded charge. No real payment, provider call or capture occurs.

The client renews a running lease every four seconds. Display estimates use uptime;
server time, reservations and cumulative settlement decide actual usage. Active
leases last at most 15 seconds without renewal. On connection failure, renewals
stop and Recover session fetches authoritative state. On reopening, a restored
active session is paused, requiring explicit Resume; orphaned preparation is stopped.
Paused sessions do not bill, though one fractional second can remain reserved.

Signout and quit attempt to stop a known open session. Failed cleanup is not shown
as confirmed: the user is told to recover on next sign-in. A disconnected active
lease expires; a paused fractional reservation remains until recovery/settlement.
Late replies cannot restore a signed-out meter or overwrite a newer account.
Distinct stale commands are rejected using the server command version; safety stop
is unversioned, and uncertain operations use recovery rather than blind resubmission.

For the earlier static account experience, run `local-fake` instead. It needs no
DB and does not consume minutes. The Google/email-code buttons stay unavailable
until provider setup. An empty wallet disables Start but permits viewing and signout.

## Configuration and isolation

Default endpoint: `http://127.0.0.1:8787`. For another port, run the preview executable
with `ASSISTANT_PREVIEW_BACKEND_URL` set to that loopback URL. Remote hosts, URL
credentials, paths, query/fragment overrides and redirects are rejected. Responses
must identify local-fake/local-ledger mode, disabled paid services and matching
sample ownership. Managed provider access tokens are not accepted by this client.

The URLSession is ephemeral, with cookie/credential/cache storage disabled. Public
sample tokens stay in code/memory. No Keychain, original preferences, resume or
history files are read or written. Session recovery uses server state, not a stored
client identity. The original SessionController is never instantiated here.

The app is separately ad-hoc signed as `local.assistant.accountpreview`. The script
never installs or replaces Assistant.app. It uses workspace-only public manifest
interfaces for the observed CLT mismatch; system tools are unchanged. This remains
a development artifact, not a signed/notarized public distribution.

## Verification

After building:

```sh
'build/account-preview/Assistant Account Preview.app/Contents/MacOS/AssistantPreview' --account-selftest
'build/account-preview/Assistant Account Preview.app/Contents/MacOS/AssistantPreview' --meter-smoke
```

Self-tests cover account validation, safe errors, async cancellation, ownership,
versioned meter commands, recovery and stale replies with local fixtures. Meter
smoke needs local-ledger mode and checks real renewal, pause, recovery, resume and
settlement. Optional `--account-smoke` instead needs local-fake mode. Original
`--selftest` remains offline. Never use paid --ask/--benchmark/--answer-test flags.

For local visual QA, `ASSISTANT_PREVIEW_AUTOSIGNIN=alice` loads that sample account.
Inspect the actual window; NSView bitmap caching misses native/SwiftUI layers.

Stop the HTTP server with Ctrl-C and run `npm run db:down` in backend after use.
The local volume persists and reseeding does not refill consumed credits.

## Remaining work

Real OAuth/OTP, browser callbacks, refresh and secure Keychain/provider signout need
provider configuration and client work. Account-scoped personal-data migration and
main-overlay entitlement are pending. Upstream readiness/cancellation, AI/audio
budgets, real subscription webhooks and production release checks are not implemented.
Claude calls remain prohibited until explicitly authorized by the owner.

## Credit-gated simulated responses

The preview now includes a question field and streamed Short/Detailed/Notes card.
Ask test question requires an active local-ledger session. Pause/Stop cancels output;
Cancel response does not pause the timer. Logout clears the question and response.
Run the preview executable with `--answer-smoke` for the local integration check.
See [metered answer scope and limits](METERED_ANSWERS.md). Real AI remains disabled.

## Floating assistant workspace

In a local-ledger sample account, select **Open assistant workspace**. The floating
window shares the account timer and guarded simulated stream. It adds typed Return
submission, previous/next answers (20 in memory), text size and Clear history.
Hide or close pauses; closing the account window quits and settles. Signout clears
all question/answer memory. [Behavior and remaining work](METERED_WORKSPACE.md).

## 2026-11-20 account file update

The preview now saves resume/job text per sample account, with explicit chosen-text
import and opt-in history of completed answers. Logout clears memory; opted-in
files survive. Profile text is not sent to the simulated provider. This supersedes
earlier descriptions of memory-only history/no local files. Legacy personal files
remain separate. [Current scope and limits](ACCOUNT_FILES.md).

## 2026-11-20 native action update

The account panel and floating workspace now expose manual simulated actions for
all six purposes. This supersedes earlier notes that the action routes have no
native consumer. Automatic detection/capture/audio and live AI remain pending.
Optional local history includes completed Answer/Draft/Summary/Screen text outputs
with purpose; utility results are not persisted. [Details](NATIVE_AI_ACTIONS.md).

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

## 2026-11-22 native managed-auth update

The Mac account screen now has configuration-ready Google PKCE/email OTP, scoped
Keychain credentials, rotation/revocation and project-scoped account files. This
supersedes earlier statements that no native auth integration exists. No project
is configured and live login has not run; managed AI/payment remain disabled.
[Setup, verification and limits](MANAGED_AUTH.md).
