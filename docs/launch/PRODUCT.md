# Mac launch product rules

Status: proposed implementation baseline, not a deployed service or approved pricing.
Created: 2026-11-15 (Asia/Kolkata).

## First release

Mac-only application, retaining the existing Swift/AppKit/SwiftUI interface and
macOS 14.2 minimum until compatibility testing establishes the release matrix.
Customer journey: download → sign in → buy minutes → grant permissions → start
session → see remaining time → stop or top up.

Updated owner decision (2026-11-18): offer **one subscription payment** that includes
the app, an allowance of minutes, Claude and transcription usage within that
allowance. Users do not buy a separate Claude subscription or enter provider keys.
The company pays its providers from its own funded API account; no Claude account
credits are transferred to customers. Verified subscription invoices will grant
app seconds automatically. Price, renewal interval, allowance and rollover/expiry
are still undecided. Extra top-ups are optional future work, not a required launch
purchase. Older package examples below are provisional, superseded for the initial
offer by this bundled subscription decision.

2026-11-23: owner selected **Razorpay test mode**. A configuration-ready monthly
subscription implementation now exists; see RAZORPAY_TEST_SUBSCRIPTIONS.md.
Commercial values remain undecided. The explicit accumulate policy is supported
for testing only, not a finalized customer rollover/refund policy.

Preserve live mic/call transcripts, interviewer labels, automatic/manual spoken
question detection, streamed Short/Detailed/Notes answers, code rendering,
typed questions, screenshot answers, local window OCR with review before answer,
PDF resume extraction/OCR, job context, answer history, summaries, appearance
controls, shortcuts, provider selection and solo-test mode. Developer diagnostics
remain available in development builds; paid diagnostics cannot bypass production
authorization. Existing model choices remain represented, subject to server
availability and an explicit pricing policy before release.

## Identity and access

- Offer Google sign-in OR email OTP as alternative sign-in methods. Email OTP is
  an assumption; phone OTP or Google followed by OTP needs a separate decision.
- Use a managed identity provider; do not implement OTP cryptography ourselves.
- Store refresh/session credentials in Keychain, with explicit error handling.
- Verify issuer, audience, expiry and signature on the server; derive user ID
  from the verified token, never a caller-supplied account ID.
- Every paid action checks account status, session ownership and entitlement.
- One active billable session per account initially, enforced in the database.
- Customer and administrator roles are distinct. Clients cannot assign roles.
- Expired credentials, logout, account suspension and deletion stop access.
- Google and OTP identities may be linked only through a verified provider flow;
  an email string alone is not proof of account ownership.

## Credits and time

- Display minutes; store integer seconds. The subscription grants its configured
  allowance per verified billing cycle. Price, taxes, currency and expiry are undecided.
- The server ledger owns the balance. The app's countdown is an estimate refreshed
  from the server, not proof of entitlement.
- Starting with no balance is rejected. Preparing permissions/connections is free.
- Billing starts only when the server grants an active lease and required services
  are ready. Audio mode requires both configured audio streams; solo/text mode
  declares its required services explicitly. Never silently charge for a degraded
  audio session. Failed preparation releases all reservations.
- While active, time is consumed even during silence. Show this before Start.
- Pause stops billing and closes paid streams. A fractional second may remain
  reserved until final settlement so repeated pauses cannot cause extra rounding.
  Resume requires a new valid lease.
  Stop ends the session. Paused time does not count.
- Aggregate active durations at millisecond precision within a session and round
  up to whole seconds once on settlement, capped by reserved credit. Avoid
  rounding each heartbeat or pause separately.
- Proposed lease: up to 15 seconds, renewable approximately every 5 seconds.
  Reserve time atomically before granting access; reserve less near zero balance.
  Settle consumed time and release unused reservations transactionally.
- Without renewal, the server closes providers at lease expiry. If a disconnect
  is detected earlier, stop services and billing at that point. If detection is
  delayed, service may continue through the paid lease; explain this bounded
  interval in the customer billing terms. Never trust a client-reported stop time.
- On crash/restart, reconcile the existing session before allowing another. Never
  debit again for a retried heartbeat, stop request or settlement job.
- Warn at proposed thresholds of 2 minutes and 30 seconds where applicable.
  Zero balance ends paid access and presents top-up; local history remains readable.
- Buying a package adds to the wallet; purchase duration is not an expiry timer.
  Production refund, expiry and chargeback rules must be finalized before checkout.

## Other paid work

Typed questions and screenshot answers require an active timed session, including
when audio is off. Local OCR and PDF parsing stay free and local. Speculative
drafting, question classification and cache prewarming require session entitlement.
Use per-session budgets and concurrency limits; time alone does not limit API cost.

Allow one bounded summary after an eligible session stops: issued by a server-side
job linked to that session, with a fixed budget and no unbounded retries. The session
price includes this cost; no separate running timer during summary creation.
Keep the current eight-segment minimum and solo-test exclusion initially.
Exact answer/token/image limits and premium-model pricing require measurement.
Publish these limits before selling minutes; never silently change purchased terms.

## Data and distribution

Provider master keys never ship in the app. The backend receives audio, question
text and relevant resume/context for processing; screenshots are sent only for
explicit Screen requests. Window OCR and PDF extraction remain on-device.
Do not persist raw audio or screenshots by default. Logs contain operational IDs,
timings and usage, not request bodies, transcripts, resumes, tokens or secrets.

Local resume/history currently belongs to the Mac installation, not an account.
Before multi-account release, partition app-managed files by user ID; require an
explicit import of legacy data. Logout clears in-memory content and account tokens.
Define local-data removal, server deletion, backup retention and legally necessary
billing-record retention before release. Do not promise deletion rules we have not
implemented or provider retention terms we have not checked.

Proposed first channel: website download, Developer ID signing and notarization,
with signed updates. Mac App Store is a later distribution decision.
Screen-share exclusion remains best effort, never a promise of invisibility.

## Decisions needed before relevant implementation or public sale

| Decision | Proposed starting point | Needed by |
| --- | --- | --- |
| OTP channel and relationship to Google | Email, alternative login | Authentication integration |
| Business location and first markets | Unspecified | Payment provider selection |
| Subscription currency, allowance, price, renewal, rollover and refunds | One bundled subscription; values TBD | Checkout |
| Identity/database provider | Supabase Auth + PostgreSQL | Hosted authentication |
| API hosting | Container host supporting long-lived sockets | Hosted streaming |
| Default/premium models and usage limits | Measure before setting | Paid beta |
| Brand, domain and support contact | Unspecified | OAuth configuration/public beta |
| Retention and customer-facing policies | Local history, minimal server storage | Public beta |
| Apple Developer account and signing identity | Developer ID distribution | Signed external beta |

These are tracked decisions, not permission requests for unrelated local work.
