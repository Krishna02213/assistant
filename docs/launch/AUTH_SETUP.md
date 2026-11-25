# Authentication handoff — current backend part

Implemented: signed access-token verification, confirmed provider-user lookup,
atomic account/zero-wallet provisioning and backend session revocation, plus native
Google PKCE, email OTP, refresh, Keychain and browser callback integration in the
separate account app. The native Sign-in Setup menu saves public connection settings
for Finder launches. Follow [the current setup guide](REAL_LOGIN_SETUP.md).
No Supabase project exists yet; real Google login, delivery and Keychain behavior
still need provider configuration and actual verification. The original installed
overlay remains separate and unchanged.

## Configuration needed for real checks

1. Create/select the app's Supabase project. Provide its **public project URL** and
   **publishable key** through local configuration; do not paste secret keys into chat.
2. Enable asymmetric signing keys (ES256 or RS256). This adapter intentionally
   rejects legacy symmetric HS256 access tokens. Confirm the project's issuer and
   JWKS endpoint before live testing.
3. Enable Google in Supabase. Register the provider's callback in Google Cloud
   using the exact URL shown by the Supabase dashboard. Keep the Google client
   secret in provider configuration, never in app code or git.
4. Enable email sign-in and configure numeric OTP templates, expiry, resend/attempt
   limits and appropriate email delivery. Phone OTP is not implemented.
5. Register the preview callback allowlist described in REAL_LOGIN_SETUP.md.
   The native integration already uses the system authentication browser,
   PKCE/state validation and cancellation handling. Verify the complete flow with
   your actual project before sharing a managed beta.

No real provider project configuration was found during this session. No Google
account was signed in, email OTP sent, or hosted identity endpoint contacted.

## Backend contract

Run database migrations as described in backend/README.md. Then set these variables
locally (example values are placeholders, not functional credentials):

```sh
export ASSISTANT_BACKEND_MODE=local-supabase
export ASSISTANT_DATABASE_URL='postgresql://assistant_local:assistant_local_dev@127.0.0.1:55432/assistant_local'
export SUPABASE_URL='https://yourproject.supabase.co'
export SUPABASE_PUBLISHABLE_KEY='sb_publishable_replace_with_public_key'
npm --prefix backend start
```

The server still binds only to loopback and refuses production NODE_ENV. Missing
configuration fails startup; there is no fallback to local-alice or fake balances.
No paid AI endpoint is available in this mode. Never publish/tunnel this development
entry point or deploy its local database owner as a production runtime identity.

After the client completes Google or OTP with the provider:

| Request | Result |
| --- | --- |
| POST /v1/auth/bootstrap, Bearer provider access token, **no body** | Create/update account by verified subject; ensure one zero-default wallet; return account/wallet |
| GET /v1/me | Verified current account and capabilities |
| GET /v1/wallet | Persisted wallet; no mutations |
| POST /v1/auth/logout, same Bearer token, **no body** | Revoke this provider session ID for backend requests; retries are safe |

Each request verifies signature/algorithm, configured issuer, authenticated audience,
role, expiry/not-before, UUID subject/session and a current confirmed nonanonymous
provider user. It never accepts identity, email, role or credit values in a bootstrap
body. User metadata cannot assign an administrator role. Google and OTP identities
are linked only by the managed provider, not merged by matching email strings.
Provider outages return `503 auth_unavailable`; invalid tokens return 401 and
disabled application accounts return 403. Tokens, OTPs and provider response bodies
are never included in server logs or API errors.

Logout's scope is the backend session, including refreshed access tokens carrying
that session ID. Other device sessions remain independent. The client must also
call managed-provider signout to revoke refresh credentials, and clear its Keychain
tokens and in-memory data. Supabase access JWTs can remain valid until expiry;
our revocation table supplies the additional backend block. Request/stream checks
for future paid sessions must recheck entitlement and respond to revocation.
Revocation-record deletion/retention belongs to the later account-deletion work.

## Local verification

`npm --prefix backend run check` uses generated ES256 test keys and an in-process
JWKS resolver; provider user lookups are mocked. These are real signature checks,
but do not validate real Google configuration or email delivery. No test private
key or signed fixture token is written to disk. `npm run test:db` adds PostgreSQL
concurrency, rollback, wallet preservation and signed-token HTTP/logout tests.

References used for implementation:
- [Supabase JWT guidance](https://supabase.com/docs/guides/auth/jwts)
- [Google setup](https://supabase.com/docs/guides/auth/social-sign-in/auth-google)
- [Email OTP setup](https://supabase.com/docs/guides/auth/auth-email-passwordless)
- [Provider user verification](https://supabase.com/docs/reference/javascript/auth-getuser)
- [Signout and access-token expiry](https://supabase.com/docs/reference/javascript/auth-signout)
- [jose verification API](https://github.com/panva/jose/blob/main/docs/jwt/verify/functions/jwtVerify.md)

## 2026-11-22 native managed-auth update

The Mac account screen now has configuration-ready Google PKCE/email OTP, scoped
Keychain credentials, rotation/revocation and project-scoped account files. This
supersedes earlier statements that no native auth integration exists. No project
is configured and live login has not run; managed AI/payment remain disabled.
[Setup, verification and limits](MANAGED_AUTH.md).
