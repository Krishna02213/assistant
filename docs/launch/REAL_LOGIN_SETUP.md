# Enable Google and email OTP on this Mac

November 26 status: the owner created the Assistant Supabase project. Its public
configuration is saved locally for the app and managed backend on port 8788. A real
read-only probe confirms Email and Google enabled and ES256 signing keys published.
The app opens Google's real sign-in page using the registered Assistant Mac Beta
client. The approved native callback was saved (dashboard success
notification observed). Owner completed Google sign-in and the app returned to a
real signed-in account after backend verification, with zero available minutes.
Delivered numeric OTP and dedicated email delivery remain unverified. Google
consent branding was created by the owner. The owner chose a dedicated delivery
service instead of Gmail; follow [the Resend setup](DEDICATED_EMAIL.md). Claude
and payment gates remain off. Razorpay is deferred.

## 1. Create and configure the project

Create a Supabase project in your account. Copy its **public project URL** and
**publishable key** (`sb_publishable_…`). No service-role, secret key or Google
client secret belongs in the Mac app or chat.

In Authentication:

- Enable Email and Google. Configure Google's client ID and secret in Supabase,
  and register the exact callback shown by Supabase in Google Cloud.
- Add `assistant-account-preview://auth/**` to the redirect allowlist for this
  development build. The native client validates the exact callback host/path and
  fresh state. Do not substitute a website redirect.
- Use ES256 or RS256 project signing keys. This backend deliberately rejects HS256.
- Set the **Magic link / OTP** email template to the contents of
  `backend/auth-templates/email-otp.html`. Ensure new-user confirmation templates
  also contain `{{ .Token }}` if your project's first-time flow uses them.
- Set an appropriate OTP expiry and provider rate limits. The app enforces a
  60-second local resend cooldown; provider limits still apply.
- Configure custom SMTP for outside testers. The default Supabase sender is
  restricted to project-team email addresses and is not a general delivery service.
  Disable email link tracking. Keep SMTP credentials in Supabase only.

Official setup: [Google](https://supabase.com/docs/guides/auth/social-sign-in/auth-google),
[email OTP](https://supabase.com/docs/guides/auth/auth-email-passwordless),
[SMTP restrictions and setup](https://supabase.com/docs/guides/auth/auth-smtp),
[email template variables](https://supabase.com/docs/guides/auth/auth-email-templates).

## 2. Configure and start the managed backend

From the repository root, copy `backend/managed-login.env.example` to
`backend/.env.managed.local` and replace the two public Supabase placeholders.
The local file is ignored by git. Keep AI and payment switches false. This path
uses port **8788**, leaving the sample backend on 8787 independent.

```sh
npm --prefix backend run db:up
node backend/scripts/managed-login.ts check backend/.env.managed.local
node backend/scripts/managed-login.ts probe backend/.env.managed.local
node backend/scripts/managed-login.ts start backend/.env.managed.local
```

`check` validates configuration without network access. `probe` only reads public
auth settings and published signing-key metadata from the configured project; it
does not send an OTP, start OAuth, use a secret key or confirm SMTP delivery.
`start` runs the existing local migrations, then the managed backend in the
foreground. Keep that terminal open. It creates no sample grants. Startup failure
does not fall back to fake users or AI. The runner rejects enabled paid-provider
or payment flags. Do not expose this loopback development server to the internet.

## 3. Configure the app once

Open the newly built **Assistant Account Preview.app**. Choose
**Assistant Account Preview → Sign-in Setup…** (Command-comma). Enter the public
project URL, publishable key and `http://127.0.0.1:8788`. Save, quit and reopen.

Normal Finder launches now load these settings; no Terminal environment is needed
for the app. They are saved at
`~/Library/Application Support/local.assistant.accountpreview/connection.json`
with owner-only file permissions. The file contains public configuration only.
User credentials continue to use the existing project/backend-scoped Keychain.
Invalid saved configuration opens a repair screen rather than silently selecting
a sample account. Save repaired settings and reopen. Explicit auth environment
values take precedence over disk; partial/invalid overrides fail closed.

No settings file means sample mode. To return intentionally to sample mode, quit,
remove only this public connection file and reopen without auth environment
overrides. Never delete the original Assistant app's keys or account files.

## 4. Verify the real flow after provider setup

Test an existing and a new email with **Send email code**, then **Verify code**.
The UI shows the original recipient, resend countdown and disables verification
until a code was requested. Editing the email field does not change which pending
code is being verified. Check that resend, invalid/expired code and cancellation
fail without creating a signed-in account. Verify Google browser consent/cancel,
backend account bootstrap, zero initial balance, explicit saved-sign-in restore,
renewal and signout. Never send an OTP or token in a test report.

This setup does not enable AI, transcription or purchases. Real-device/browser,
Keychain and email delivery still require this project and an explicit user login.

## Payments decision

Razorpay remains disabled and deferred. The latest direction is **time-credit
packs**, with “$5 for 10 minutes” given as an example, not approved pricing.
Existing Razorpay code is a **monthly subscription prototype** and must be adapted
to one-time pack orders before enabling purchases. Keep the same verified-payment,
account ownership and exactly-once ledger protections; choose currency, final price,
minute allowance, expiry and refund policy before payment setup. No recurring plan
or automatic billing is activated by this authentication work.
