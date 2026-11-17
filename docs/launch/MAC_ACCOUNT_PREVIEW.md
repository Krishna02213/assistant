# Mac account preview — local client slice

The owner chose to continue without a Supabase project. This separate development
app exercises the Mac account UI against the existing `local-fake` backend. It
does not replace the Desktop app or connect its interview overlay to accounts yet.
It does not provide real Google/email OTP login, purchases or paid sessions.

## Build and open

From the project root, start the backend in one terminal:

```sh
cd backend
npm ci
ASSISTANT_BACKEND_MODE=local-fake npm start
```

In another terminal at the project root:

```sh
scripts/build-account-preview.sh
open 'build/account-preview/Assistant Account Preview.app'
```

Choose Alice (600 sample seconds), Bob (zero), or the disabled-account fixture.
Open the sample account, refresh the balance, sign out and switch accounts. Stop
the backend to try the connection error. Cancel clears pending state; late replies
cannot sign the user back in or replace a newly selected account.

Google/email-code buttons explain the pending provider setup and are unavailable.
They do not pretend to run OAuth or send an email. Every balance is labeled sample
data. There is no credit consumption, top-up or microphone/screen capture in this
entry point. A zero wallet still allows account viewing and signout.

The build is ad-hoc signed as `local.assistant.accountpreview`, with its own name and
entry point. It has no capture-permission descriptions and is not a distribution
artifact. The build script never invokes install.sh, opens Assistant or replaces
`build/Assistant.app`. On the observed CLT interface mismatch, it uses a workspace
copy of matching public manifest interfaces; it does not modify system tools.

## Configuration and isolation

Default backend: `http://127.0.0.1:8787`. To use another local port, run the preview
executable with `ASSISTANT_PREVIEW_BACKEND_URL` set to that loopback URL. Validation
rejects remote hosts, credentials, paths, query strings and fragments. Redirects
are refused so fixture tokens cannot be forwarded to another host.

The client uses an ephemeral URLSession with cookie, credential and disk-cache
storage disabled. Public fixture tokens exist only in code/memory; nothing is
written to Keychain or the existing app's preferences, resume or session folders.
Responses must explicitly declare local-fake mode, disabled paid sessions and a
simulated nonnegative wallet matching the selected account. Real provider tokens
are not accepted by this client. No original SessionController is instantiated.

Preview entry points run before original CLI/provider dispatch. Do not use existing
paid flags such as --ask, --benchmark or --answer-test for this work. Claude API
calls remain prohibited until expressly authorized.

## Verify

After building, use the separate preview executable:

```sh
'build/account-preview/Assistant Account Preview.app/Contents/MacOS/AssistantPreview' --account-selftest
'build/account-preview/Assistant Account Preview.app/Contents/MacOS/AssistantPreview' --account-smoke
```

Self-tests use a URLProtocol fixture and controllable async requests to verify
configuration, account/wallet validation, safe errors, cancellation and account
switching. Smoke checks require the local-fake backend and cover Alice, balance
refresh, Bob, logout and disabled-account rejection. Neither uses a paid provider.
The original `--selftest` remains an offline check of existing interview logic.

For local visual QA only, `ASSISTANT_PREVIEW_AUTOSIGNIN=alice` (or bob/disabled)
loads that fixture first. No real user data is included. This control is confined
to the account-preview entry point. Inspect the actual window for visual checks;
NSView bitmap caching does not reliably capture SwiftUI/native control layers.

## Remaining integration

Real Google/email OTP flows need provider configuration, PKCE/browser callbacks,
confirmed sessions, refresh, secure Keychain handling and provider/backend logout.
The main app still needs account-scoped data migration and enforced entitlement
across its existing audio, manual and screen-answer paths. This preview is a
testable client milestone, not completion of the whole authentication launch gate.
