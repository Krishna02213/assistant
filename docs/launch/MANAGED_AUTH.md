# Configuration-ready native managed authentication

**November 25 update:** [one-time app setup and managed backend runner](REAL_LOGIN_SETUP.md)
now support public connection settings saved from the native Sign-in Setup menu,
normal Finder launches, configuration repair and an OTP resend countdown. The real
project is now connected locally; provider setup is still in progress. Razorpay is deferred; credit packs replace the earlier planned
subscription direction. Environment setup below remains an alternative.

The existing Mac account preview can now run either local fixture accounts or
managed Google/email OTP login. These modes are explicit and cannot exchange
credentials. No Supabase project is available yet; no real Google login, OTP email,
provider session, refresh or actual Keychain credential write has been tested.
All new tests use a mocked browser, in-memory vault and intercepted HTTP.

## Enable when a project exists

Follow AUTH_SETUP.md for asymmetric project signing keys, Google configuration
and numeric email OTP delivery. Run the loopback backend in local-supabase mode
with matching public project configuration and migrated Postgres. This development
server remains loopback-only; do not publish/tunnel it.

Set these public variables for the Mac executable:

    export ASSISTANT_AUTH_PROJECT_URL='https://yourproject.supabase.co'
    export ASSISTANT_AUTH_PUBLISHABLE_KEY='sb_publishable_your_public_key'
    export ASSISTANT_PREVIEW_BACKEND_URL='http://127.0.0.1:8787'
    'build/account-preview/Assistant Account Preview.app/Contents/MacOS/AssistantPreview' --account-preview

Both auth variables are required together. Only standard HTTPS *.supabase.co
project origins and sb_publishable_ keys are accepted. Secret/service keys, URL
credentials, paths, ports, query overrides and fragments are rejected. Missing
configuration keeps the existing sample mode. Partial/invalid configuration exits
instead of silently enabling fixtures. No sign-in is auto-started on opening.

The callback scheme is included in the preview bundle:
assistant-account-preview://auth/callback. The Google redirect_to also contains a
random state query. Configure the project redirect allowlist to permit that path
and variable state query (for example assistant-account-preview://auth/**), then
verify against the actual project before a live beta. The client rejects callbacks
with another host/path/scheme, duplicate/mismatched state, missing code, fragments
or unexpected success parameters. Google credentials stay in the provider's server
configuration, never in this app.

## Flow and isolation

Google uses ASWebAuthenticationSession with an ephemeral browser preference,
cryptographically random in-memory PKCE verifier/state, SHA-256 S256 challenge,
strict callback checking and a code-for-token exchange. Email OTP uses /otp and
/verify type=email, with the originally requested email bound to verification,
6–8 numeric digits, local 60-second resend cooldown and provider-side limits.
OTP, verifier and state are never persisted or logged. CAPTCHA/extra provider
challenges are not implemented; such responses fail without a bypass.

Provider responses are checked for confirmed-email user shape, UUID, token syntax,
refresh/response limits and bounded expiry. This is not client-side JWT signature
verification: the existing backend independently verifies signature/issuer/current
provider user and returns the authoritative account. Bootstrap precedes credential
save and account file access. A provider response alone cannot grant an app role
or minutes. The configured mode requires local-supabase responses and real persisted
wallet semantics; fixtures cannot be used in managed mode or vice versa.

Saved credentials use the separate Keychain service local.assistant.accountpreview.auth,
scoped to project and backend origins, with WhenUnlockedThisDeviceOnly accessibility.
The original app's API-key Keychain service is never read or changed. Stored
refresh rotation is saved before subsequent backend work. Opening the app does
not read Keychain; Restore saved sign-in is explicit. Once signed in, renewal is
scheduled ahead of token expiry and remains a single serialized auth operation.
Same-user renewal updates identity without clearing unsaved profile edits or
resetting the meter. Renewal failure clears local account access; no fake fallback.

Logout cancels pending work, stops meter/capture, clears account memory, revokes
the backend session and provider local session, and deletes the scoped Keychain
item. Expired saved signout may refresh only to obtain a token for revocation;
it does not restore account UI. Unconfirmed remote cleanup or credential deletion
is reported and can be retried from the signed-out panel. Quit clears account
memory/stops work but retains the saved credential for later explicit restoration.

Managed files are hashed from project host plus verified account UUID, preventing
accidental cross-project cache reuse. The provider identity is not selectable as
a fixture. Keychain failure cannot leave the account appearing signed in.

## Current scope

As of November 23, managed login enables the native meter/answer/audio workspace
only when the backend explicitly advertises managed capabilities. See
MANAGED_NATIVE_SESSION.md for the new fixture-tested integration. Without configured
providers the account screen shows its verified balance with services unavailable.
New accounts receive zero minutes; there is no free-credit/grant shortcut. Payment
routes, live verification and the complete functional beta remain unfinished.

Build and --account-selftest pass 33 auth checks plus 152 existing preview checks;
--selftest passes 138 existing checks (323 total). Coverage includes configuration,
PKCE RFC vector and tampered callbacks, OTP email binding, backend bootstrap,
mode isolation, credential rotation, in-place renewal, failed Keychain save,
expired signout, late cancellation, provider REST paths/payloads and safe errors.
Visible QA only inspected the configured screen using public placeholder values;
no sign-in controls were invoked. Real provider/browser/Keychain behavior, secure
hardware/permission integration and remote account configuration remain unverified.

References: [Supabase passwordless email](https://supabase.com/docs/guides/auth/auth-email-passwordless),
[PKCE flow](https://supabase.com/docs/guides/auth/sessions/pkce-flow),
[native deep links](https://supabase.com/docs/guides/auth/native-mobile-deep-linking),
and the [official auth client transport](https://github.com/supabase/auth-js).

## Disabled Google provider handling

Before Google OAuth, the client GETs the fixed public `/auth/v1/settings` endpoint
using only the project publishable key. If `external.google` is false it explains
the missing provider setup in the app instead of launching a raw JSON error page.
Missing/malformed settings and network errors fail closed. Every attempt rechecks;
this status is not cached indefinitely. Actual Google login still requires an OAuth
client ID/secret configured in Supabase and the registered callback.
