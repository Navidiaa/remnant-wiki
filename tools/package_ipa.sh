#!/bin/bash
# Build from scratch so a prior personal build cannot leave extra bundle resources.
set -euo pipefail
cd "$(dirname "$0")/.."
action="${1:-}"
case "$action" in
    ""|--check|--local) ;;
    *) echo "用法：tools/package_ipa.sh [--check|--local]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then echo "只能指定一个选项。" >&2; exit 2; fi
target="dist/RemnantWiki-unsigned.ipa"
program=Sources/PartyNativeProgram.inc
tables=Resources/Walkthrough/party-runtime.bin
if [[ "$action" == --local ]]; then
    target="dist/RemnantWiki-local-unsigned.ipa"
    if [[ ( -e "$program" && ! -s "$tables" ) || ( -e "$tables" && ! -s "$program" ) ]]; then
        echo "编队计算文件不完整。请重新生成，或将两份文件都移出项目。" >&2
        exit 1
    fi
else
    optional="$(find Shared/Resources/maps Resources/Portraits Resources/WeaponThumbnails Resources/RegionGuideMaps \
        \( -type l -o \( -type f ! -name .gitkeep ! -name .DS_Store \) \) -print -quit)"
    extra="$(find Resources/Walkthrough \( -type l -o \( -type f ! -name '*.json' ! -name .DS_Store \) \) -print -quit)"
    if [[ -e "$program" || -L "$program" || -n "$optional" || -n "$extra" ]]; then
        echo "发现本地计算文件或自备资源。公开包请用干净源码，个人使用可加 --local。" >&2
        exit 1
    fi
    if [[ "$action" == --check ]]; then
        echo "公开包可选资源检查通过。"
        exit 0
    fi
fi
mkdir -p .build dist
work="$(mktemp -d "$PWD/.build/ipa.XXXXXX")"
trap 'rm -rf "$work"' EXIT
log="$PWD/.build/ipa-build.log"
echo "正在编译 iOS 发布包，完整日志保存在 $log"
if ! xcodebuild -project RemnantWiki.xcodeproj -scheme RemnantWiki \
    -destination 'generic/platform=iOS' -configuration Release \
    -derivedDataPath "$work/DerivedData" -jobs "${JOBS:-2}" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEBUG_INFORMATION_FORMAT=dwarf \
    'OTHER_SWIFT_FLAGS=$(inherited) -file-prefix-map "$(SRCROOT)=."' \
    'OTHER_CFLAGS=$(inherited) "-ffile-prefix-map=$(SRCROOT)=."' build >"$log" 2>&1; then
    grep -E 'error:' "$log" | tail -n 15 >&2 || true
    tail -n 15 "$log" >&2
    exit 1
fi
app="$work/DerivedData/Build/Products/Release-iphoneos/RemnantWiki.app"
cmp "$app/Guide.sqlite" Shared/Resources/Guide.sqlite
cmp "$app/Walkthrough/guide.json" Resources/Walkthrough/guide.json
forbidden="$(find "$app" \( -name '*.mobileprovision' -o -name '*.p12' -o -name '*.pem' \
    -o -name '*.pfx' -o -name 'savegame*' -o -name pairing-code -o -name _CodeSignature \) -print -quit)"
if [[ -n "$forbidden" || ( "$action" != --local && -e "$app/Walkthrough/party-runtime.bin" ) ]]; then
    echo "发现不应打入此包的本地文件。" >&2
    exit 1
fi
mkdir "$work/Payload"
ditto --noextattr --noqtn --norsrc "$app" "$work/Payload/RemnantWiki.app"
/usr/bin/strip -x "$work/Payload/RemnantWiki.app/RemnantWiki"
(cd "$work" && /usr/bin/zip -qry -X output.ipa Payload)
/usr/bin/unzip -tq "$work/output.ipa"
mv "$work/output.ipa" "$target"
shasum -a 256 "$target"
echo "这是未签名的 iOS 包。请自行签名，或直接在 Xcode 中选择自己的 Team 运行。"
