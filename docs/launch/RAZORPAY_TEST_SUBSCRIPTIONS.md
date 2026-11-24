# Razorpay test subscription flow — November 23, 2026

November 24 update: cancellation, explicit recovery and a narrow optional test
refund policy are now implemented. See PAYMENT_MANAGEMENT.md; the limitations
listed at the end below describe the earlier checkout milestone.

Owner selected Razorpay test mode. Native checkout controls and backend payment-to-
minutes processing are implemented and fixture-tested. No Razorpay API, hosted
checkout, payment, notification, Claude or transcription call was made. This is
configuration-ready code, not verified sandbox or live payment functionality.

## Configuration

The server requires `local-supabase` mode, identity configuration, migrated local
PostgreSQL and explicit test switches. `backend/.env.example` keeps switches off;
the server does not load that file implicitly.

- `ASSISTANT_RAZORPAY_TEST_ENABLED=true`, `ASSISTANT_ALLOW_RAZORPAY_TEST_CALLS=true`.
- Server-only `RAZORPAY_TEST_KEY_ID`, `RAZORPAY_TEST_KEY_SECRET`, a separate
  `RAZORPAY_TEST_WEBHOOK_SECRET`, and `RAZORPAY_TEST_ACCOUNT_ID`. Live keys fail.
- `ASSISTANT_SUBSCRIPTION_PLAN_ID`, `ASSISTANT_SUBSCRIPTION_AMOUNT` in currency minor
  units, uppercase `ASSISTANT_SUBSCRIPTION_CURRENCY`, `ASSISTANT_SUBSCRIPTION_SECONDS`,
  `ASSISTANT_SUBSCRIPTION_CYCLES`, `ASSISTANT_SUBSCRIPTION_ROLLOVER=accumulate`.

There are no default commercial values. Supply a matching quantity-one monthly
Razorpay plan; no trials, add-ons, discounts, taxes or upgrades are supported. The
explicit accumulate policy is for this test implementation, not a final commercial
rollover/refund decision. Payment configuration does not enable AI calls, and
constructing the configuration makes no network request. Never commit real secrets
or package them in the app. No switch was enabled for development verification.

## Customer flow and API

One subscription includes Assistant plus AI/transcription minutes. It grants
seconds in our ledger; it does not transfer credits into a personal Claude account.
The backend continues to own and fund its provider accounts.

| Route | Contract |
| --- | --- |
| `GET /v1/subscription` | Signed account's exact plan snapshot and checkout status. |
| `POST /v1/subscription/checkout` | Signed/current account, empty body, stable `Idempotency-Key`; server selects all plan values. |
| `POST /v1/payments/webhook` | Raw JSON, valid Razorpay signature/event headers; no user token. |

Configured wiring advertises `subscription_checkout:"razorpay_test"` through
`/v1/me`. Only then does the managed native account show its test purchase panel.
It displays price/month, included minutes, billing cycle count and rollover policy.
The browser opens only on an explicit click and only for validated HTTPS
`rzp.io/rzp/...` links. Late checkout results are suppressed after logout.

Returning from checkout grants nothing. Refresh payment and balance after payment
verification. “Credited” means an invoice was credited, not that renewal is currently
active. Customer/card payloads and browser payment callbacks cannot mint minutes.

## Checkout safety

Before the provider POST, a durable row reserves the account's single subscription
slot and plan snapshot. The gateway fetches and validates the monthly plan, then
creates quantity one with no add-ons, no customer notification and only the opaque
checkout ID in notes. Calls have fixed endpoints, blocked redirects, bounded JSON,
a 7-second deadline and no automatic retries. No subscription-create idempotency
support is assumed.

Unknown create outcomes remain `creating`; reattempts cannot create a second
subscription. An existing link is reused. Without a link, operator reconciliation
against provider records is required; do not delete the row and blindly retry.
A verified charge with the matching backend checkout ID can recover a lost-response
mapping. Native retries preserve the operation key, including uncertain failures.

## Verification and atomic grants

Validate HMAC-SHA256 over exact raw bytes before parsing. Check the configured
merchant, bounded body/header fields and future timestamps. Razorpay's signature
does not include a timestamp; valid delayed retries remain accepted/deduplicated.
Only `subscription.charged` can grant minutes. Authentication, activation, payment
failure, pending, cancellation and unrelated events grant nothing.

Re-fetch subscription, payment and invoice using the test-key API. Match their IDs,
our checkout/plan, customer/order relationships, quantity/cycle count, exact paid
amount/currency, captured/non-refunded payment and a single normal monthly paid
invoice line with no tax or remaining balance. Use invoice billing periods so old
renewals can arrive after newer ones.

Invoice admission, overlapping-period checks, ledger grant and event receipt commit
in one transaction under the same account/wallet lock order as session metering.
Event ID, invoice ID, payment ID and billing-period checks prevent duplicate grants;
event headers alone are not the credit-deduplication mechanism. Failed commits roll
back all credit and can safely retry. Only required IDs, plan/allowance snapshots,
periods, event type and payload hashes are stored, not raw customer/card payloads.

## Evidence and reproduction

- `npm --prefix backend run check`: strict typecheck and 42 offline tests.
- `npm --prefix backend run test:db`: 52 isolated database tests, covering races,
  failed charges/commit, redelivery, overlapping/out-of-order periods, uncertain
  creation, revoked identity and renewal concurrent with metered session stop.
- 380 native checks: 242 preview (18 subscription checks) and 138 original.

Build with `bash scripts/build-account-preview.sh`. Run the built executable with
`--account-selftest` and `--selftest`. For compiled Swift HTTP smoke, start local
PostgreSQL (`npm --prefix backend run db:up`), set the existing local
`ASSISTANT_DATABASE_URL` and set `ASSISTANT_NATIVE_SMOKE_BINARY` to the absolute
built `AssistantPreview` executable path before `npm --prefix backend run test:db`.
The test supplies generated signed credentials, isolated databases and mocked
providers. Payment smoke checks capabilities, plan, checkout URL, stable creation
and zero balance before payment; the managed session smoke also passes. No browser
or external provider participates. Stop the database with `npm --prefix backend run
db:down` afterward; generated databases/servers are cleaned up by the tests.

## Remaining limits

No real Razorpay sandbox authorization/renewal has run; account and plan configuration
are absent. The loopback-only dev backend cannot receive ordinary external webhooks;
an explicitly configured staging/forwarding setup is needed for eventual authorized
sandbox verification. No hosting or tunnel was configured in this change.

Cancellation/resume, abandoned-checkout replacement, refunds, chargebacks, credit
clawbacks/debt and operator reconciliation tools are not implemented. Refunds seen
before a grant reject that charge; later refund events do not undo granted credit.
Cancellation currently requires the provider dashboard. Each account retains one
subscription slot, including uncertain creation; automatic re-subscribe is absent.
Resolve these limitations before live payments. Website/download packaging and
real authentication/audio/provider verification remain separate work.

Official contracts: [create subscription](https://razorpay.com/docs/api/payments/subscriptions/create-subscription),
[subscription events](https://razorpay.com/docs/webhooks/subscriptions),
[signature validation and ordering](https://razorpay.com/docs/webhooks/validate-test),
[invoice fields](https://razorpay.com/docs/api/payments/subscriptions/fetch-invoices).
