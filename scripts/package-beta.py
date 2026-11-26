#!/usr/bin/env python3
"""Package only the separately built preview bundle. Never installs or reads credentials."""
from pathlib import Path
import hashlib, json, plistlib, shutil, subprocess, tempfile, zipfile

root = Path(__file__).resolve().parent.parent
app = root / 'build/account-preview/Assistant Account Preview.app'
with (app / 'Contents/Info.plist').open('rb') as stream:
    info = plistlib.load(stream)
if info.get('CFBundleIdentifier') != 'local.assistant.accountpreview' or info.get('AssistantAccountPreview') is not True:
    raise SystemExit('Build the separate account preview first; refusing any other app.')
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
binary = app / 'Contents/MacOS' / info['CFBundleExecutable']
arch = subprocess.check_output(['lipo', '-archs', str(binary)], text=True).strip()
if arch not in ('arm64', 'x86_64'):
    raise SystemExit('Expected one supported beta architecture.')
revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
dirty = bool(subprocess.check_output(['git', 'status', '--porcelain'], cwd=root, text=True).strip())
output = root / 'build/beta'
output.mkdir(parents=True, exist_ok=True)
filename = f'Assistant-beta-macos-{arch}.zip'
manifest = {'schema': 1, 'filename': filename, 'architecture': arch, 'minimum_macos': '14.2',
            'version': info['CFBundleShortVersionString'], 'revision': revision, 'dirty_source': dirty,
            'signing': 'ad-hoc', 'notarized': False, 'requires_local_backend': True}
with tempfile.TemporaryDirectory(prefix='assistant-beta-') as temp:
    stage = Path(temp) / 'Assistant Beta'
    stage.mkdir()
    target = stage / app.name
    # Whitelist: executable, public bundle metadata and icon. No source/env/Keychain data.
    helper = 'Contents/Helpers/Assistant Personal.app/Contents/'
    for relative in ('Contents/Info.plist', f'Contents/MacOS/{info["CFBundleExecutable"]}', 'Contents/Resources/AppIcon.icns',
                     helper + 'Info.plist', helper + 'MacOS/AssistantPersonal', helper + 'Resources/AppIcon.icns'):
        source = app / relative
        if source.is_symlink() or not source.is_file():
            raise SystemExit('Unexpected bundle input.')
        destination = target / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, destination)
    subprocess.run(['codesign', '--force', '--sign', '-', '--identifier', 'local.assistant.accountpreview.personal', str(target / 'Contents/Helpers/Assistant Personal.app')], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', '--identifier', 'local.assistant.accountpreview', str(target)], check=True)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(target)], check=True)
    (stage / 'release.json').write_text(json.dumps(manifest, indent=2) + '\n')
    (stage / 'START HERE.txt').write_text('Assistant development beta\n\nmacOS 14.2+, matching processor required.\nThis separate preview needs a running local backend.\nIt is ad-hoc signed, not notarized and not a public release.\nIf macOS blocks it, ask the developer for a signed build. Do not disable security protections.\n\nSee docs/launch/MAC_ACCOUNT_PREVIEW.md and BETA_DOWNLOAD.md in the repository.\nSample mode uses generated responses. Managed sign-in, AI and payments require separate configuration.\nNo credentials or personal files are included.\n\nScreen sharing: legacy exclusion is best effort. Complete invisibility is not guaranteed; test from a second device before relying on it.\n')
    archive = output / filename
    if archive.exists():
        archive.unlink()
    # ZIP file modes preserve the executable bit without copying macOS xattrs,
    # provenance/resource-fork metadata or extra AppleDouble payloads.
    with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED) as package:
        for source in sorted(stage.rglob('*')):
            if source.is_file():
                package.write(source, source.relative_to(stage.parent))
manifest['bytes'] = archive.stat().st_size
manifest['sha256'] = hashlib.sha256(archive.read_bytes()).hexdigest()
(output / 'release.json').write_text(json.dumps(manifest, indent=2) + '\n')
print(f'Packaged {filename} ({manifest["bytes"]} bytes); SHA-256 {manifest["sha256"]}')
