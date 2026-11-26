# Dedicated OTP email delivery

Chosen path: **Supabase Auth → Resend SMTP → the user’s inbox**. Supabase creates
and verifies the OTP; Resend delivers it. The Mac app does not contain an email
API key or send mail directly. This supersedes the temporary Gmail sender plan.

Current status: Resend account sign-in and the owner’s sending domain are pending.
No Resend domain, DNS verification, API key or delivery has been configured or
verified yet. Existing Gmail credentials have not been copied or exposed.

## Account and domain

Start on the free transactional plan. At verification on November 26, 2026, its
limits are 3,000 emails/month and 100/day. No paid subscription or overage option
is needed for setup. Review capacity before inviting a larger audience.

Use a domain the owner controls. Prefer a dedicated sending subdomain such as
`auth.example.com`; `example.com` is a placeholder, not a domain to register.
The sender would be `Assistant <noreply@auth.example.com>`. Final names depend
on the real domain and must not be guessed from the app name.

Add the chosen domain in Resend and copy the exact DNS records it generates.
Verify those records with the actual DNS provider, then wait for Resend to report
verified sending status. Keep open/click tracking disabled for authentication
messages. DNS access and the domain must exist before customer delivery can work.

## Supabase SMTP

In Authentication → Emails → SMTP Settings, replace the temporary Gmail transport
with the following once the Resend domain is verified:

| Field | Value |
| --- | --- |
| Sender name | Assistant |
| Sender email | Address on the verified sending domain |
| Host | smtp.resend.com |
| Port | 465 |
| Username | resend |
| Password | Resend API key, entered privately in Supabase |

Create an email-sending key with the narrowest available scope for this domain.
Keep it only in Supabase’s encrypted SMTP configuration; never paste it into chat,
commit it, include it in the Mac bundle or add it to the public connection JSON.
No Resend key is required in the local backend because Supabase sends auth emails.
The owner completes new credential creation/entry in the provider dashboards.

After saving SMTP, update the Magic link / OTP template using
`backend/auth-templates/email-otp.html` so the email contains `{{ .Token }}`.
Check first-time account confirmation templates as well. Do not turn off email
confirmation or signature verification to make login appear successful.

## Acceptance checks

With the owner’s test address, explicitly request one code in the Mac app. Confirm
it is delivered by Resend from the verified domain, then have the owner enter it
privately in the app. Verify backend bootstrap, zero starting balance, restore and
signout. Check an incorrect/expired code fails and resend obeys provider limits.
Do not log the code, token, message body or secret credentials.

Only after this succeeds, retire the Gmail SMTP configuration and have the owner
revoke the temporary Gmail app password in Google Account settings. Google OAuth
login is a separate configuration task; changing email delivery does not finish it.

Sources: [Supabase SMTP integration](https://resend.com/docs/send-with-supabase-smtp),
[verified domains](https://resend.com/docs/dashboard/domains/introduction),
[pricing](https://resend.com/pricing).
