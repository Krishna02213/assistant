# Native simulated AI actions

The separate Mac preview's account panel and floating workspace now share a **Test
action** selector: Answer, Classify, Draft, Prewarm, Summary and Screen text. Enter
text, start/resume test time and select Run test (Ask for Answer), or press Return
in the floating input. Every action is manual and simulated. Summary and screen
text use only the typed input; there is no automatic transcript, OCR, screenshot,
audio collection, classifier decision, draft promotion or provider prewarming.
Real provider access remains disabled pending explicit Claude authorization.

The native client routes Answer to /answers with question, and the other purposes
to /actions/{purpose} with input. It shares one ephemeral loopback-only URLSession,
authentication headers, idempotency key, versioned active meter and byte-framed SSE
transport. No legacy SessionController or provider keys are accessed. Input limits
match the backend's 4,000 UTF-16-unit limit. The server remains authoritative for
shared concurrency/budgets and elapsed billing.

Started/completed purpose fields must match the action requested. Action streams
cannot omit purpose; the original answer stream still accepts older frames without
it. The client rejects incomplete or mismatched SSE and invalid utility payloads.
Classification must be simulated uncertain; prewarm must be simulated_only with
provider_ready=false. Utility results render in plain language and never trigger
real actions or claim provider readiness. Other outputs reuse the existing answer
card, with purpose labels retained while browsing history.

The shared model permits only one request across both windows. The picker is
locked during streaming. Pause, stop, hide, connection recovery and logout cancel
all purposes. UI submissions capture the model revision and fetch fresh meter
context at dispatch, so logout invalidates queued work as well as late replies.
A new submission always requires an active lease; summaries after Stop are denied.

Optional local persistence stores completed Answer/Draft/Summary/Screen text
responses with purpose. Classification and prewarm utility output remain memory
only. Older saved records lacking purpose load as Answer; no destructive migration
is needed. Logout resets selector/input/output/history memory. Existing account
file limits and clearing behavior still apply.

Build with scripts/build-account-preview.sh. Run --account-selftest for 106 native
account/meter/answer/storage/action checks. With a migrated local-ledger backend,
--action-smoke verifies all six routes through the real Swift HTTP/SSE client,
then verifies pause cancellation and final settlement. This smoke uses canned
local providers and test seconds only, distinct from paid legacy test commands.
The original 138 offline checks also pass.

Visible QA confirmed the action selector, labeled simulated classification and
Run test becoming disabled after Pause. Local HTTP smoke covers every purpose.
The installed personal app remains unchanged. Automatic legacy feature routing,
audio/image adapters, real auth/payment, website and signed release remain work.
