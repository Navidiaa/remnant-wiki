#!/bin/bash
# Build locally and run on one available iOS simulator. No Apple account needed.
set -euo pipefail
cd "$(dirname "$0")/.."
action=build
if [[ "${1:-}" == --test ]]; then action=test; shift; fi
if [[ $# -gt 1 || "${1:-}" == --help ]]; then
    echo "用法：tools/run_simulator.sh [--test] [模拟器 UDID]"
    exit 0
fi
id="$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
devices = []
for runtime, rows in json.load(sys.stdin)["devices"].items():
    match = re.search(r"\.iOS-(\d+)(?:-(\d+))?", runtime)
    if not match or int(match[1]) < 26: continue
    for d in rows:
        if sys.argv[1] and d["udid"].lower() != sys.argv[1].lower(): continue
        devices.append((d["state"] == "Booted", d["name"].startswith("iPhone"),
                        int(match[1]), int(match[2] or 0), d["name"], d["udid"]))
if not devices:
    sys.exit("找不到匹配的 iOS 26+ 模拟器，请在 Xcode 的 Components 中安装 iOS 平台和模拟器运行时")
chosen = max(devices)
print("使用模拟器", chosen[-2], file=sys.stderr)
print(chosen[-1])
' "${1:-}")"
mkdir -p .build
log="$PWD/.build/simulator-$action.log"
echo "正在启动模拟器，构建日志保存在 $log"
if ! xcrun simctl bootstatus "$id" -b >"$log" 2>&1; then
    tail -n 20 "$log" >&2
    exit 1
fi
args=(-project RemnantWiki.xcodeproj -scheme RemnantWiki -configuration Debug
    -destination "platform=iOS Simulator,id=$id" -derivedDataPath "$PWD/.build/simulator"
    -jobs "${JOBS:-2}")
if [[ "$action" == test ]]; then args+=(-parallel-testing-enabled NO); fi
echo "正在执行 xcodebuild ${action}，首次编译可能需要几分钟。"
if ! xcodebuild "${args[@]}" "$action" >>"$log" 2>&1; then
    grep -E 'error:|failed \(' "$log" | tail -n 15 >&2 || true
    tail -n 15 "$log" >&2
    exit 1
fi
if [[ "$action" == test ]]; then
    echo "界面测试通过"
else
    open -a Simulator --args -CurrentDeviceUDID "$id"
    app="$PWD/.build/simulator/Build/Products/Debug-iphonesimulator/RemnantWiki.app"
    identifier="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
    xcrun simctl install "$id" "$app"
    xcrun simctl launch --terminate-running-process "$id" "$identifier"
fi
