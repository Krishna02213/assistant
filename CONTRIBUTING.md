# Maven development workflow

This repository contains the existing Assistant Mac app and the Maven launch work.
The app has not yet been renamed. Launch implementation status is tracked in
[PROGRESS.md](docs/launch/PROGRESS.md); backend setup is in [backend/README.md](backend/README.md).

The owner requested that completed daily work be committed and pushed to this
private repository. After each requested working session:

1. Complete the scoped milestone and relevant verification.
2. Update the progress note with implemented work, checks, limitations and next step.
3. Inspect the diff and ensure credentials, personal data, generated builds and
   dependencies are excluded.
4. Commit with an accurate message and push to the configured private origin.
5. Verify the remote commit and report the result. Do not imply an automatic daily
   task exists; this applies when a work session is actually requested.

Use the owner's account-associated commit identity. Do not fabricate earlier
commit dates or split changes merely to inflate the contribution graph. Preserve
private repository visibility; changing visibility requires an explicit instruction.

Claude API calls are prohibited until the owner explicitly authorizes them. Use
fake providers for development. Current local tokens and Compose credentials are
publicly documented disposable fixtures, never production credentials.
