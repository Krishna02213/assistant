# Local website and downloadable beta

The buildless website lives in `website/`; no hosting was registered or published.
It provides the product introduction, membership status, download, setup/support
and development privacy notes. Pricing is unconfigured and no live checkout or
tracking is added. Illustrative interface content is labeled as such.

Build and serve from the repository root:

```sh
bash scripts/build-account-preview.sh
python3 scripts/package-beta.py
node scripts/build-website.mjs
node scripts/serve-website.mjs
```

Open `http://127.0.0.1:4173`. `ASSISTANT_WEBSITE_PORT` selects another local port.
The server binds loopback, restricts serving to its output tree, blocks writes and
sets a local-only content policy. It does not expose the backend or payment keys.
`python3 scripts/verify-beta.py --http` checks the package and served download.
Add `--selftest` to execute all offline native checks from the extracted ZIP before
discarding the temporary extraction. No original installed app is invoked.

`build/beta/Assistant-beta-macos-arm64.zip` is produced on the current Apple silicon
machine; Intel filenames are generated only when an Intel binary is actually built.
The package contains the preview executable, Info.plist, icon and code signature,
plus the separately identified personal-key helper's executable, metadata, icon and
signature, public release metadata and START HERE note. It does not copy source,
environment variables, extended attributes, credentials, personal files or caches.
It verifies the preview bundle identifier before packaging and re-signs that copy
ad hoc. It never installs/replaces the user's original Assistant.app.

The separate development app is **not notarized**. Account features need the local
backend; the optional personal-key workspace uses the user's own API accounts.
The page states this before download and links setup notes. It is not a standalone
public customer release. Do not bypass macOS protections; request a properly signed
build when required. macOS 14.2 is the declared minimum, not a completed compatibility
matrix. No Intel or alternate-OS runtime verification is claimed.

The external manifest records architecture, version, source revision, dirty-source
status, local-backend requirement, signing state, exact size and SHA-256. Rebuild the
package after committing to record a clean source revision. The manifest inside the
ZIP has source metadata only; it cannot include the ZIP's own checksum. Generated
packages and website output stay in ignored `build/` and `dist/`; GitHub contains
source and reproducible packaging, not credentials or binary release uploads.

Verified locally: pages/assets return 200, download bytes match SHA-256, the exact
package whitelist/executable bit match, and the extracted app passes codesign.
JavaScript syntax checks passed. Browser visual/responsive QA could not run because
the browser access host was unavailable. Responsive styles and reduced-motion/focus
rules are present, but this is not a claim of browser-rendered visual verification.

## Screen-sharing privacy (November 25 update)

The account window, metered workspace and preview file pickers request
`NSWindow.sharingType = .none` before display, matching the older overlay's
legacy exclusion mode. Reopening the workspace reapplies the setting. This is
independent of the original app's visibility preference. The “Pause & hide”
button was removed; closing the workspace still stops capture, cancels answers
and pauses metering. Explicit Pause and Stop controls remain.

This is best effort, **not guaranteed invisibility**. Apple describes `.none` as
a legacy constant and advises against relying on it to omit captured content:
https://developer.apple.com/documentation/appkit/nswindow/sharingtype-swift.enum/none
Modern full-display capture can still include these windows. The setting does
not control a meeting application's capture filter or external browser/system UI.
Verify from a second device with the exact meeting app and sharing mode before
relying on privacy. Sharing a selected unrelated window limits the intended scope.

Verification: separate preview build succeeded; 269 preview and 138 original
offline checks passed. The synthetic-marker diagnostic
`.build/account-preview/debug/Assistant --capture-exclusion-test --preview-capture-policy`
reported “Not tested: Assistant needs Screen Recording permission.” It did not
request permission, capture the desktop, or make provider calls. Meeting-app
visibility is unverified. The original installed app was not changed.
