# Three-day functional beta execution

Owner decision: 2026-11-22. Target work dates: November 22–24, Asia/Kolkata.
Public launch, production deployment and Apple notarization are out of this
execution target. The beta still needs an honest working end-to-end user flow.
This supersedes the earlier ten-day launch target; it is a timebox, not a claim
that missing provider accounts or approvals have been completed.

| Day | Work | Completion evidence |
| --- | --- | --- |
| 1 — Nov 22 | Managed Google/email OTP client, continuous dual-source capture, backend Claude/transcription adapters | Verified account → permitted audio → answer → stop → reconciled seconds. External calls only when configured/authorized. |
| 2 — Nov 23 | One bundled subscription in sandbox, verified invoice-to-credit grants and renewals, local download/pricing/support website | Payment success grants once; duplicate/out-of-order/failure events cannot mint credit; website serves the actual beta artifact. |
| 3 — Nov 24 | Integrate all journeys, recovery and permission matrix, fix blockers, package the beta | Fresh installation, wrong-account/expired token, no-credit cutoff, cancellation, reconnect, purchase and restore checks recorded. |

Scope is frozen to Mac, the existing interface, one subscription, one configured
Claude model and one transcription provider. Reuse existing capture/rendering and
ledger code. No new cosmetic rebuild or alternative provider work until the core
journeys function. Public hosting, signing/notarization and launch approvals are
not required by this beta milestone.

## Current evidence

Native managed-auth integration is implemented configuration-ready: Google PKCE,
email OTP, Keychain credentials, rotation, backend bootstrap/revocation, in-place
same-user token renewal and project-scoped account files. Thirty-three new auth
checks and 323 total native checks pass. Existing local audio/capture HTTP checks
also pass. Real Google/email delivery and actual Keychain/browser credential use
are unverified because the owner confirmed there is no Supabase project yet.
See MANAGED_AUTH.md. The bounded continuous capture pipeline is now also implemented and fixture-tested;
see CONTINUOUS_AUDIO.md. Day 1 is not yet complete: real-device capture and live
provider connections remain outstanding. Backend Claude/transcription adapters
are now configuration-ready and offline-tested (MANAGED_PROVIDERS.md). Native
managed meter/provider consumption is now integrated and passes a compiled Swift
HTTP fixture journey (MANAGED_NATIVE_SESSION.md). Live/device checks still remain;
no paid calls were made.

Razorpay test subscriptions are now configuration-ready, including native checkout
controls and atomic verified invoice-to-minute grants (RAZORPAY_TEST_SUBSCRIPTIONS.md).
They pass fixture tests but real sandbox checkout/renewal, cancellation/refund tools
and website/download packaging remain incomplete. This does not complete Day 2.

## Dependencies and accounting

The owner chose configuration-ready work without a Supabase project. Real sign-in
requires its public URL/key, configured Google provider and numeric OTP delivery.
Managed AI needs funded backend provider credentials and explicit permission to
call Claude; that earlier restriction remains active. One-subscription checkout
needs a configured payment sandbox and allowance/price configuration. Keep all
secrets in local/backend configuration, not chat, source or the app bundle.

Build and test the authorized code while configurations are absent. Label each
live integration unverified until it has actually run. A local simulation/config-
ready result does not count as completed real-service functionality. Record actual
costs and duration only for authorized live checks, and retain a zero-cost offline
regression path. Update progress and push each reviewable milestone to the existing
private assistant repository.
