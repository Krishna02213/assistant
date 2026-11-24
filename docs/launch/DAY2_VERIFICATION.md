# Day 2 local integration and verification — November 24, 2026

Implementation and local verification are complete for this milestone. The full
project is **not yet a verified live beta**: Google/email delivery, actual provider
responses, physical devices, hosted webhook delivery and production release gates
remain unverified. No paid API authorization has been inferred from this task.

## Connected behavior

### Spoken questions

The continuous capture relay now delivers validated transcripts to an opt-in
automatic-answer coordinator. It accepts only real-marked Them transcripts for
the bound identity/session, ignores Me/sample/outdated sequence data, buffers at
most 4,000 UTF-16 units and uses local question detection. Quiet gaps/silence flush
the buffer. Clear questions enter a latest-only queue; uncertain speech stays for
manual review without an extra classification call. It deduplicates questions,
waits behind an existing response, imposes a six-second cooldown and permits six
automatic answers per explicit enable. Existing backend admission budgets still
apply. Pause, stop, capture end, error, sign-out and account changes turn it off.

This does not fix upstream one-second transcription chunk accuracy; actual STT
latency, utterance boundaries and non-English detection still need live testing.
Uncertain/non-English input should be reviewed manually in this beta.

### Reviewed screenshots and profile

The managed workspace can explicitly capture the main display excluding Assistant
or choose a PNG/JPEG. It normalizes to a fresh JPEG, strips source metadata,
downsamples to a 1,280-pixel long edge and caps output at 512 KiB. ImageIO inspects
input dimensions before thumbnail decoding. Local input is limited to 8 MiB,
8,192 pixels per edge and 32 megapixels. A capture watchdog permits explicit cancel
and blocks late results. Only **Send reviewed screenshot** uploads the image, and
the review is bound to the same identity/session. The image clears after submission
or account/session cleanup. Choosing/capturing for review alone does not invoke AI.

The account profile has a separate opt-in, off at every sign-in/account attach.
When enabled, current resume/job text accompanies answer/draft/screen requests.
Each field is limited to 2,000 UTF-16 units; larger fields fail without truncation.
Only the matching account's data can be used. Context does not become the displayed
or saved question. Unsubmitted/opted-in local files retain their existing semantics.

The authenticated request accepts only declared context fields. JPEG base64,
size, header dimensions and scan structure are checked; no image URLs are fetched.
The whole body is capped at 750,000 bytes. Image context is screen-only; classifier,
summary and readiness requests cannot attach profile/image context. Claude receives
bounded image/text blocks with the existing 512-output-token cap and deadline.
Images/profile are not stored in the database. Idempotency fingerprints include
context, so changing context cannot bypass a previously used operation key.

JPEG validation is not a full server image decoder; malformed entropy can still
be rejected by the provider. Model vision compatibility and actual image cost need
authorized live verification. The native app produces normalized decodable JPEGs.

## Bugs fixed during the joined journey

- Watchdog cancellation previously ended the capture task before asynchronous
  billing-stop cleanup finished. Cleanup is now awaitable; the integration asserts
  confirmed stopped/settled state before declaring the journey successful.
- Hiding a just-finished workspace could show the old account balance after the
  current-session endpoint returned null. Hide now refreshes the authoritative
  account/balance after suspending, with an account-identity guard.
- The workspace's expandable controls are scrollable, keeping the question and
  response controls usable when capture/automatic/screenshot panels are expanded.

## Evidence

| Check | Result |
| --- | --- |
| Backend strict typecheck + offline tests | 47 pass |
| Isolated database integration tests | 58 pass, none skipped with native binary configured |
| Native preview tests | 269 pass |
| Original native offline tests | 138 pass |
| Combined automated checks | 512 pass |
| Compiled Swift joined HTTP journey | Signed bootstrap, test checkout, verified grant, synthetic dual audio, automatic answer with profile, reviewed generated image, settled stop, cancellation and revoked logout pass |
| Fresh ZIP | Exact six-file whitelist, executable mode, SHA-256, extracted codesign, all 407 native checks pass |
| Desktop UI | Sample sign-in, typed canned answer, pause/disabled Ask, stop/hide, corrected balance, sign-out and Bob/no-credit gate observed through AX; native workspace screenshot reviewed |
| Website | HTTP assets/download checksum verified; browser rendering unavailable because browser access host is down |

Fixtures use generated signing keys/tokens, synthetic PCM and artificial image
pixels with injected provider fetchers. No real provider, Google/email account,
Keychain credential, microphone or app screen-capture permission flow was used.
Desktop inspection used the separate preview UI; it did not exercise the app's
physical audio or screenshot capture adapters. The original installed app's hash
remains unchanged. Temporary servers and generated databases are cleaned up.

Reproduction:

```sh
bash scripts/build-account-preview.sh
npm --prefix backend run check
npm --prefix backend run db:up
```

Set the documented disposable local `ASSISTANT_DATABASE_URL` and
`ASSISTANT_NATIVE_SMOKE_BINARY` to the absolute built preview executable, then run
`npm --prefix backend run test:db`. Without the native binary, the joined Day 2
test explicitly skips; do not report it as verified. Finish with `npm --prefix
backend run db:down`. Package and verify with `python3 scripts/package-beta.py`,
`node scripts/build-website.mjs`, and `python3 scripts/verify-beta.py --selftest`.
Use `--http` while the local website server is running to verify actual delivery.

## Required external verification

The owner previously chose configuration-ready work without a Supabase project.
To finish real-world verification, provide/configure the public project URL/key,
Google provider and numeric OTP delivery, Razorpay test account/plan/merchant and
webhook forwarding, and funded backend AI/STT credentials. Real paid Claude calls
still require explicit owner authorization. Never put secrets in chat or the app.

Run real browser/Keychain rotation/logout, device grant/deny/revoke, source changes,
longer capture/recovery, real STT/question quality, vision/model latency/cost, actual
Razorpay authorization/renewal/refund and hosted delivery checks afterward. Keep
each unverified until observed. Missing credentials/permission are not success.

This beta still uses a loopback backend, a 60-second continuous capture bound, ad-hoc
signing and no notarization. Intel/other macOS versions are not runtime-verified.
Production external refunds/chargebacks, debt, replacement subscription and final
commercial/retention policies remain outside this local milestone. Public launch
and production deployment are deferred, as requested.

Vision wire contract: [official Claude image content blocks](https://platform.claude.com/docs/en/build-with-claude/vision).
