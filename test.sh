#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
extra=()
include="$(xcode-select -p)/usr/include/swift"
if [ -f "$include/module.modulemap" ] && [ -f "$include/bridging.modulemap" ]; then
  echo '// masked duplicate module map' > .build/empty.modulemap
  /usr/bin/python3 -c 'import json, os, sys; json.dump({"version": 0, "roots": [{"type": "file", "name": sys.argv[1], "external-contents": os.path.abspath(sys.argv[2])}]}, open(sys.argv[3], "w"))' "$include/module.modulemap" .build/empty.modulemap .build/overlay.json
  extra=(-vfsoverlay "$PWD/.build/overlay.json")
fi
app_sources=()
for source in Sources/*.swift; do
  [[ "$source" == Sources/main.swift ]] || app_sources+=("$source")
done
frameworks=(-framework Cocoa -framework AVFoundation -framework Carbon -framework ApplicationServices -framework IOKit)
.venv/bin/python -m unittest discover -s tests -v
for mode in -O -Onone; do
  swiftc "${extra[@]}" -warnings-as-errors "$mode" Sources/MouseStream.swift tests/MouseStreamTest.swift -o .build/mouse-stream-test
  .build/mouse-stream-test
  swiftc "${extra[@]}" -warnings-as-errors "$mode" Sources/MouseStream.swift Sources/MouseReportBuffer.swift tests/MouseReportBufferTest.swift -o .build/mouse-buffer-test
  .build/mouse-buffer-test
  swiftc "${extra[@]}" -warnings-as-errors "$mode" Sources/FocusSession.swift tests/FocusSessionTest.swift -o .build/focus-session-test -framework ApplicationServices
  .build/focus-session-test
  swiftc "${extra[@]}" -warnings-as-errors "$mode" Sources/FocusSession.swift Sources/FocusEditability.swift Sources/FocusReader.swift tests/FocusReaderTest.swift -o .build/focus-reader-test -framework Cocoa -framework ApplicationServices
  .build/focus-reader-test
  swiftc "${extra[@]}" -warnings-as-errors "$mode" Sources/FocusSession.swift Sources/FocusEditability.swift tests/FocusEditabilityTest.swift -o .build/focus-editability-test -framework ApplicationServices
  .build/focus-editability-test
  swiftc "${extra[@]}" -parse-as-library -warnings-as-errors "$mode" Sources/VoiceInkCommandV.swift Sources/PasteKeySender.swift tests/PasteKeySenderTest.swift -o .build/paste-key-sender-test -framework CoreGraphics
  .build/paste-key-sender-test
  swiftc "${extra[@]}" -warnings-as-errors "$mode" Sources/FocusSession.swift Sources/VoiceInkCommandV.swift Sources/PasteKeySender.swift Sources/AutoPasteController.swift tests/AutoPasteControllerTest.swift -o .build/auto-paste-controller-test -framework ApplicationServices -framework Carbon
  .build/auto-paste-controller-test
  swiftc "${extra[@]}" -warnings-as-errors "$mode" Sources/FocusSession.swift Sources/InputDiagnostics.swift tests/InputDiagnosticsTest.swift -o .build/input-diagnostics-test -framework ApplicationServices
  .build/input-diagnostics-test
  for name in AppState AppFocusLifecycle; do
    swiftc "${extra[@]}" -parse-as-library -warnings-as-errors "$mode" "${app_sources[@]}" "tests/${name}Test.swift" -o ".build/${name}-test" "${frameworks[@]}"
    ".build/${name}-test"
  done
  printf 'All native tests passed (%s)\n' "$mode"
done
