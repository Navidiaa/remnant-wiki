#!/bin/bash
# Assemble an unsigned iPhone/iPad IPA. This script never imports a signing identity.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build dist
work="$(mktemp -d "$PWD/.build/ipa.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcodebuild -quiet -project RemnantWiki.xcodeproj -scheme RemnantWiki \
    -destination 'generic/platform=iOS' -configuration Release \
    -derivedDataPath "$PWD/.build/device" -jobs "${JOBS:-2}" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEBUG_INFORMATION_FORMAT=dwarf \
    'OTHER_SWIFT_FLAGS=$(inherited) -file-prefix-map "$(SRCROOT)=."' \
    'OTHER_CFLAGS=$(inherited) "-ffile-prefix-map=$(SRCROOT)=."' build
app="$PWD/.build/device/Build/Products/Release-iphoneos/RemnantWiki.app"
test -s "$app/Guide.sqlite"
test -s "$app/Walkthrough/guide.json"
if find "$app" \( -name '*.mobileprovision' -o -name '*.p12' -o -name '*party-runtime.bin' \) -print -quit | grep -q .; then
    echo "本地签名或私人计算文件不应出现在公开包中。" >&2
    exit 1
fi
mkdir "$work/Payload"
ditto --noextattr --noqtn --norsrc "$app" "$work/Payload/RemnantWiki.app"
/usr/bin/strip -x "$work/Payload/RemnantWiki.app/RemnantWiki"
(cd "$work" && /usr/bin/zip -qry -X output.ipa Payload)
mv "$work/output.ipa" dist/RemnantWiki-unsigned.ipa
shasum -a 256 dist/RemnantWiki-unsigned.ipa
echo "这是未签名的 iOS 包。请自行签名，或直接在 Xcode 中选择自己的 Team 运行。"
