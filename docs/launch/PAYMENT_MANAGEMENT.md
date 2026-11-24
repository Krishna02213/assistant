# Test payment cancellation, recovery and refunds

Added November 24, 2026, on top of RAZORPAY_TEST_SUBSCRIPTIONS.md. Migration 010
adds management state, refund records and append-only refund/reversal ledger kinds.
All existing test-only key/mode/call gates apply; no provider call occurred during
implementation. This is configuration-ready code, not a live financial integration.

Signed, active, nonrevoked owners can POST an empty body to:

- `/v1/subscription/recover`: re-fetch a known subscription, or search at most 1,000
  test subscriptions for its opaque checkout note after a lost creation response.
  Ambiguous/incomplete searches fail safely. No new subscription is created.
- `/v1/subscription/cancel`: commit cancellation intent, issue one immediate provider
  cancellation and record confirmation. Duplicate requests do not issue another
  POST. Unknown results need recovery; paid minutes are retained.
- `/v1/subscription/refund/:invoice_id`: request one full test-charge refund under
  the optional policy below. The invoice must belong to the signed account.

GET `/v1/subscription` includes provider/cancellation state, up to 120 invoices and
refund state. It still does not infer current renewal status from old webhooks.
The Mac panel exposes management only when supported, asks before a cancellation
or refund, disables concurrent operations and discards late results after logout.

## Optional test refund policy

`ASSISTANT_TEST_REFUND_POLICY=full_unused` must be explicitly supplied to enable
self-service refunds; unset keeps them unavailable. This is a beta test policy,
not the final customer contract. It permits only a full invoice charge when its
entire corresponding allowance is available and no session is preparing/active/
paused. Minutes are fungible in the accumulated balance; no individual consumption
lot attribution or partial refund is implemented.

Under account/wallet locks, the refund row and minute debit commit together before
the non-idempotent provider POST. Debit uses an append-only ledger entry and does
not touch session reservations. Replays return existing state. Unknown results
retain the debit and cannot blindly create another refund. Explicit recovery
matches provider refund receipt, notes, payment, amount, currency and resource ID.
Processed refunds keep the debit. A definitively failed refund restores minutes
exactly once with a reversal entry. Ambiguous/malformed/pending responses never
restore spendable credit speculatively. No refund or cancellation affects Claude
account credit; this is our own time ledger.

Cancellation and refund are separate explicit actions. Refunds do not automatically
cancel renewal; cancellation does not refund a prior invoice. Both are stated in
the confirmation UI. Terminal failed refunds currently require support before a new
refund attempt, and cancellation retries after uncertain results require recovery.

## Limits and evidence

45 backend offline tests and 56 isolated database tests pass. Payment cases cover
concurrent duplicate cancel/refund, lost checkout recovery, refund eligibility,
unknown refund outcome, definitive-failure reversal, cross-account access, revoked
identity, ledger integrity and payment/session races. Compiled Swift HTTP fixtures
verify payment recovery and cancellation without browser/provider calls. Native
model tests verify management updates and blocked reopening after cancellation.

No actual sandbox cancellation/refund occurred. Pagination caps may require manual
operator review on larger accounts. No safe automatic release of an abandoned
unknown checkout slot is attempted. External dashboard refunds, partial refunds,
chargebacks, debt handling and replacement subscriptions are still production gaps;
they are not covered by this narrow self-service test policy. Real sandbox and
production account/retention/commercial policies remain Day 2/later prerequisites.

Contracts: [Razorpay cancellation](https://razorpay.com/docs/api/payments/subscriptions/cancel-subscription),
[Razorpay refunds](https://razorpay.com/docs/api/refunds/).
