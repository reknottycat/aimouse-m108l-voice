#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="轻声输入.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>轻声输入</string>
<key>CFBundleExecutable</key><string>Voice</string>
<key>CFBundleIdentifier</key><string>local.mousevoice.dictation</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>6</string>
<key>CFBundleShortVersionString</key><string>0.3.2</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>用于录制您主动开始的语音，并在本机转换成文字。</string>
</dict></plist>
PLIST
/usr/bin/python3 - "$app/Contents/Info.plist" "$PWD" <<'PYPLIST'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)
data["VoiceProjectPath"] = sys.argv[2]
with open(sys.argv[1], "wb") as f:
    plistlib.dump(data, f)
PYPLIST
extra=()
include="$(xcode-select -p)/usr/include/swift"
if [ -f "$include/module.modulemap" ] && [ -f "$include/bridging.modulemap" ]; then
  mkdir -p .build
  echo '// masked duplicate module map' > .build/empty.modulemap
  /usr/bin/python3 -c 'import json, os, sys; json.dump({"version": 0, "roots": [{"type": "file", "name": sys.argv[1], "external-contents": os.path.abspath(sys.argv[2])}]}, open(sys.argv[3], "w"))' "$include/module.modulemap" .build/empty.modulemap .build/overlay.json
  extra=(-vfsoverlay "$PWD/.build/overlay.json")
fi
swiftc "${extra[@]}" -O Sources/*.swift -o "$app/Contents/MacOS/Voice" -framework Cocoa -framework AVFoundation -framework Carbon -framework ApplicationServices -framework IOKit
mkdir -p "$app/Contents/Resources/Licenses/VoiceInk"
cp ThirdParty/VoiceInk/LICENSE ThirdParty/VoiceInk/UPSTREAM.md "$app/Contents/Resources/Licenses/VoiceInk/"
codesign --force --sign - "$app" >/dev/null
printf '已生成 %s\n' "$app"
