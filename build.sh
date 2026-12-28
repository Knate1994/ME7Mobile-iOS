#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
work=$(mktemp -d)
fetch() {
  local name="$1" digest="$2" url="$3"
  curl -fsSL --retry 3 --max-time 100 -o "$work/$name.zip" "$url"
  echo "$digest  $work/$name.zip" | shasum -a 256 -c -
  unzip -q "$work/$name.zip" -d "$work/$name"
}
fetch gen ff0f326038509375ba0406181d6c3c395250c0a451e0a4cf4e7f918a6ee27529 https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.artifactbundle.zip
if [[ "$(uname -m)" == arm64 ]]; then
  fetch svg 6720c6c1cea5ea65297571a49f765183c3074977a9e84554cdc036296c5c7b57 https://github.com/linebender/resvg/releases/download/v0.51.0/resvg-macos-aarch64.zip
else
  fetch svg 7456793302f49bafba1f7438c4e6d23e86c9596d1d3fa017c9b0e6afc4c25b1b https://github.com/linebender/resvg/releases/download/v0.51.0/resvg-macos-x86_64.zip
fi
gen=$(find "$work/gen" -name xcodegen -type f -print -quit)
svg=$(find "$work/svg" -name resvg -type f -print -quit)
chmod +x "$gen" "$svg"
"$svg" Assets/Icon.svg Assets.xcassets/AppIcon.appiconset/AppIcon.png
"$gen" generate
xcodebuild -project MED91Log.xcodeproj -target MED91Log -configuration Release -sdk iphoneos \
  SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
mkdir -p "$work/Payload"
ditto build/Release-iphoneos/MED91Log.app "$work/Payload/MED91Log.app"
(cd "$work"; zip -qr MED91Log.ipa Payload)
cp "$work/MED91Log.ipa" build/MED91Log.ipa
python3 - <<'PY'
import os, zipfile, plistlib, hashlib
name = 'build/MED91Log.ipa'
with zipfile.ZipFile(name) as f:
    assert f.testzip() is None
    root='Payload/MED91Log.app/'
    i=plistlib.loads(f.read(root+'Info.plist'))
    assert i['CFBundleIdentifier']=='com.oleg.med91log'
    assert i['CFBundleDisplayName']=='MED9 Log' and i['UIDeviceFamily']==[1]
    assert 'iPhoneOS' in i['CFBundleSupportedPlatforms'] and i['MinimumOSVersion']=='16.0'
    assert i['NSLocalNetworkUsageDescription'] and i['UIFileSharingEnabled']
    assert f.getinfo(root+i['CFBundleExecutable']).file_size > 0 and f.getinfo(root+'Assets.car').file_size > 0
    assert not any(n.lower().endswith(('.log','.fls','.bin','.epr','.csv')) for n in f.namelist())
print('IPA SHA256',hashlib.sha256(open(name,'rb').read()).hexdigest())
PY
