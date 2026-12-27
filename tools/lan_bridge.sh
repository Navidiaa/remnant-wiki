#!/bin/bash
# A foreground-only companion. Stop with Ctrl+C. No LaunchAgent is installed.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/.build/bridge"
save="${1:-$HOME/Library/Application Support/TLR-Mod/0100AC800D022000/save}"
if [[ "$save" != --check && ! -d "$save" ]]; then
    echo "未找到存档目录，先在 Mac 游戏中保存一次，或传入包含 savegameNN 的目录。" >&2
    exit 1
fi
mkdir -p "$out"
xcrun swiftc -O "$root"/Sources/{LANSaveTransport,GameBattleSnapshot,PartyFormationData}.swift \
    "$root"/tools/{PartyBridge,LANSaveBridge}.swift -o "$out/lan-save-bridge"
codesign --force --sign - --identifier org.example.RemnantWiki.bridge "$out/lan-save-bridge"
codesign --verify --strict "$out/lan-save-bridge"
if [[ "$save" == --check ]]; then echo "同步工具编译通过，未开启监听。"; exit 0; fi
save="$(cd "$save" && pwd -P)"
key="$out/pairing-code"
if [[ ! -s "$key" ]]; then /usr/bin/openssl rand -base64 32 > "$key"; fi
chmod 600 "$key"
# Only enable native party writes when explicitly configured for this launch.
rm -f "$out/party-runtime.json"
if [[ -n "${WIKI_PARTY_ROOT:-}" ]]; then
    python="${WIKI_PYTHON:-python3}"
    "$python" -c 'import unicorn'
    cp "$root/tools/party_save.py" "$root/tools/party_native.py" \
        "$root/Resources/Walkthrough/party-formations.json" "$out/"
    "$python" - "$WIKI_PARTY_ROOT" "$out/party-runtime.json" <<'PY'
from pathlib import Path
import json, sys
game = Path(sys.argv[1]).resolve()
if not (game/"main.elf").is_file() or not (game/"drop-tables/resources_patched/table_schema.json").is_file():
    raise SystemExit("缺少本机编队所需的已验证游戏数据")
Path(sys.argv[2]).write_text(json.dumps({"game": str(game), "python": sys.executable}))
PY
    echo "已启用编队回写。操作前请备份存档并完全退出游戏。"
fi
echo "局域网同步服务在前台运行，按 Control+C 结束。"
echo "在仓库目录的另一个终端执行以下命令复制配对码，仅在自己的设备上使用。"
echo "pbcopy < .build/bridge/pairing-code"
exec "$out/lan-save-bridge" "$save" "$key"
