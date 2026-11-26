#!/usr/bin/env python3
"""Verify the downloadable bundle and, optionally, its local HTTP delivery."""
from pathlib import Path
import hashlib, json, os, plistlib, subprocess, tempfile, urllib.request, zipfile, sys
root = Path(__file__).resolve().parent.parent
manifest = json.loads((root / 'build/beta/release.json').read_text())
if manifest['architecture'] not in ('arm64', 'x86_64') or manifest['filename'] != f'Assistant-beta-macos-{manifest["architecture"]}.zip':
    raise SystemExit('Unexpected beta filename.')
archive_path = root / 'build/beta' / manifest['filename']
data = archive_path.read_bytes()
assert hashlib.sha256(data).hexdigest() == manifest['sha256'] and len(data) == manifest['bytes']
expected = {'Assistant Beta/START HERE.txt', 'Assistant Beta/release.json'} | {
    'Assistant Beta/Assistant Account Preview.app/Contents/' + name for name in
    ('Info.plist', 'MacOS/AssistantPreview', 'Resources/AppIcon.icns', '_CodeSignature/CodeResources')}
helper = 'Assistant Beta/Assistant Account Preview.app/Contents/Helpers/Assistant Personal.app/Contents/'
expected |= {helper + name for name in ('Info.plist', 'MacOS/AssistantPersonal', 'Resources/AppIcon.icns', '_CodeSignature/CodeResources')}
with zipfile.ZipFile(archive_path) as archive:
    assert set(archive.namelist()) == expected
    executable = archive.getinfo('Assistant Beta/Assistant Account Preview.app/Contents/MacOS/AssistantPreview')
    assert (executable.external_attr >> 16) & 0o111
    with tempfile.TemporaryDirectory(prefix='assistant-beta-verify-') as directory:
        archive.extractall(directory)
        app = Path(directory) / 'Assistant Beta/Assistant Account Preview.app'
        os.chmod(app / 'Contents/MacOS/AssistantPreview', 0o755)
        helper_app = app / 'Contents/Helpers/Assistant Personal.app'
        os.chmod(helper_app / 'Contents/MacOS/AssistantPersonal', 0o755)
        assert (archive.getinfo(helper + 'MacOS/AssistantPersonal').external_attr >> 16) & 0o111
        with (helper_app / 'Contents/Info.plist').open('rb') as stream:
            helper_info = plistlib.load(stream)
        assert helper_info['CFBundleIdentifier'] == 'local.assistant.accountpreview.personal' and helper_info['AssistantPersonalKeys'] is True
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
        with (app / 'Contents/Info.plist').open('rb') as stream:
            info = plistlib.load(stream)
        assert info['CFBundleIdentifier'] == 'local.assistant.accountpreview' and info['AssistantAccountPreview'] is True
        if '--selftest' in sys.argv:
            for flag in ('--account-selftest', '--selftest'):
                subprocess.run([str(app / 'Contents/MacOS/AssistantPreview'), flag], check=True, timeout=60)
if '--http' in sys.argv:
    base = 'http://127.0.0.1:' + os.environ.get('ASSISTANT_WEBSITE_PORT', '4173') + '/'
    for name in ('', 'support.html', 'privacy.html', 'style.css', 'site.js', 'release.json'):
        with urllib.request.urlopen(base + name, timeout=5) as response:
            assert response.status == 200
    with urllib.request.urlopen(base + 'downloads/' + manifest['filename'], timeout=5) as response:
        assert hashlib.sha256(response.read()).hexdigest() == manifest['sha256']
print('Verified bundle checksum, strict file whitelist, executable mode and extracted signature' + (' plus local HTTP download.' if '--http' in sys.argv else '.'))
