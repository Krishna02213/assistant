# Account files in the local Mac preview

Build/run the [Mac preview](MAC_ACCOUNT_PREVIEW.md). In a signed-in sample account,
expand **Resume, job & saved history**. Edit resume/job text and select **Save
profile**. Both static local-fake and metered local-ledger accounts support profiles.
A chosen UTF-8 .txt/.md file up to 100 KB can be imported into either editor;
review it before saving. Import does not change the source file. To bring legacy
profile/job text across, explicitly select the relevant original .md file; there
is no automatic scan, import of session folders or destructive migration. PDF
resume parsing remains a future adapter in this separate preview.

Saving history starts off for every account. Turning it on stores future completed
simulated answers only; partial, cancelled and failed streams are not appended.
A maximum of 20 completed answers is retained, restored on sign-in into the floating
workspace's navigation. No pending question or active stream is restored. Visible
history may include partial answers in the current run; those remain memory only.
Turning saving off removes the saved answer list but preserves visible answers.
**Clear history** in the workspace cancels the response and clears both visible
and saved answers, while preserving the profile and preference. Neither control
pauses the session timer. Write failures are shown in the account data panel;
failed writes may leave the previous disk version intact.

Signout and switching clear all account data from model memory and cancel streams.
Saved profiles and opted-in history remain on this Mac until edited/cleared. Unsaved
profile edits are discarded. Save blank resume/job text to remove profile content.
There is no cloud sync or backend profile transmission in this slice. Profile
context is not yet used to personalize simulated answers.

Files live under ~/Library/Application Support/AssistantAccountPreview/accounts,
separate from legacy ~/Library/Application Support/Assistant. Filenames are SHA-256
of the verified local account ID. Each JSON file has schema version and owner;
load validates owner, sizes and record limits. File writes are atomic. The account
folder is mode 0700 and files 0600. Unexpected symlinks are rejected; only fixed
macOS /var→/private/var and /tmp→/private/tmp aliases are allowed. Corrupt or
wrong-owner documents do not fall back to other accounts and cannot be overwritten
through the model; repair/recovery UI remains pending.

These are plain-text files protected by macOS permissions, not encrypted vaults.
Sample tokens are public development fixtures. This separation prevents accidental
cross-account display; it is not a security boundary against software running as
the same macOS user. Real authenticated account storage, identity-project scoping,
retention/deletion, backup policy and production privacy review remain release work.
The original installed app, Keychain and legacy personal data remain unchanged.

Run --account-selftest for temporary-directory fixtures covering isolation, opt-in,
limits, corrupted/mismatched files, symlink rejection, clearing and re-login.
No Claude/provider request is needed for these checks.

## 2026-11-20 native action update

The account panel and floating workspace now expose manual simulated actions for
all six purposes. This supersedes earlier notes that the action routes have no
native consumer. Automatic detection/capture/audio and live AI remain pending.
Optional local history includes completed Answer/Draft/Summary/Screen text outputs
with purpose; utility results are not persisted. [Details](NATIVE_AI_ACTIONS.md).

## 2026-11-22 native managed-auth update

The Mac account screen now has configuration-ready Google PKCE/email OTP, scoped
Keychain credentials, rotation/revocation and project-scoped account files. This
supersedes earlier statements that no native auth integration exists. No project
is configured and live login has not run; managed AI/payment remain disabled.
[Setup, verification and limits](MANAGED_AUTH.md).
