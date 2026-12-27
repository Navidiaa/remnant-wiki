# 存档与可选资源

[返回首页](../README.md) · [游戏 Mod](https://github.com/Navidiaa/tlr-remastered-mod)

## 先保留存档副本

图鉴可以完全离线使用。只有查看自己的进度、生成素材缺口、同步追踪或编辑存档时才需要选择数据来源。首次尝试请用副本，完整保留同目录的隐藏文件和 `.tlr-mod`。修改存档前先退出游戏，确认有可恢复的独立备份。图鉴和游戏不要同时写入同一个槽位。

## 在图鉴中选择存档

点底部「我的」→「存档来源」→「存档与战斗同步」。在标签栏放不下时，先点「更多」或「More」。

- 如果游戏装在同一台 iPhone 上，点「选择本机游戏文件夹」，在「我的 iPhone」里选择整个游戏文件夹。图鉴会读取其中的存档。此前连过 Mac 时，可点「切换到本机存档」。
- 如果游戏装在 Mac 上，保持这个页面打开，按照下方说明进行局域网配对。

## 同一局域网连接 Mac

1. 在配套 Mac Mod 里先正常保存一次。进入本仓库的根目录，运行 `./tools/lan_bridge.sh`。它在前台运行，不会安装开机服务。若只想检查能否编译，使用 `./tools/lan_bridge.sh --check`。
2. 工具默认读取 `~/Library/Application Support/TLR-Mod/0100AC800D022000/save`。若使用其他位置，用 `./tools/lan_bridge.sh "/存档副本/save"` 指定直接包含 `savegameNN` 的目录。
3. 保持第一个终端开启，另开终端进入同一仓库，执行 `pbcopy < .build/bridge/pairing-code`。配对码只交给自己的设备。服务启动后才能复制。
4. 在图鉴内进入「存档与战斗同步」，粘贴配对码，允许访问本地网络。Mac 地址先留空，点「连接并读取存档」。自动发现不可用时可填写 Mac 的局域网 IP。
5. 用完在服务终端按 Control+C。要更换配对码，停止服务，将 `.build/bridge/pairing-code` 移走，再启动并重新配对。

请仅在可信网络中使用，勿将 TCP 37652 端口转发到公网。自动发现使用 `_remnant-save._tcp`。如果连接失败，检查两台设备的时间是否一致、Mac 防火墙是否允许同步工具、路由器是否开启了客户端隔离。保存原始日志前，请去掉设备名、路径、地址和配对资料。

## 仅限本地的编队计算

读取个人存档后，可在编队页保存预设。真正重算队伍属性并写回需要与个人游戏版本匹配的计算程序和数据表，仓库没有附带。普通查询、收藏、地图和支线查询都不依赖这些文件。

**启用编队回写后，确认保存会覆盖所选的原存档槽位。** 工具会保留修改前的备份，请同时保留自己的独立副本。

已有相应开发数据时才需要以下步骤。`GAME_WORK` 应包含 `main.elf`、`drop-tables/resources_patched/table_schema.json` 和 `drop-tables/resources_patched/tables/*.bin`。游戏 Mod 的普通安装目录不会自动生成这套开发数据。输入不兼容时请停用编队回写。

```bash
python3 -m venv .build/party
.build/party/bin/python -m pip install capstone==5.0.9 unicorn==2.1.4
GAME_WORK="/本机/游戏开发数据"
```

- 只在 Mac 端计算时，使用 `WIKI_PARTY_ROOT="$GAME_WORK" WIKI_PYTHON="$PWD/.build/party/bin/python" ./tools/lan_bridge.sh "/存档副本/save"`。普通启动不会启用此功能。
- 为自己的 iOS 构建生成计算文件时，可运行 `.build/party/bin/python tools/build_party_native.py "$GAME_WORK" "/存档副本/savegame01"`。可传入多个与版本匹配的存档样本。执行路径由样本决定，可能覆盖不全。成功后会写出 `Sources/PartyNativeProgram.inc` 与 `Resources/Walkthrough/party-runtime.bin`，在 Xcode 清理构建目录后重新运行。保留这些文件时不要发布构建产物。

## 自备底图

`Shared/Resources/Guide.sqlite` 的 `map_sheet` 表保存每张图的代码、文件名和像素尺寸。可用以下命令查尺寸。

```bash
sqlite3 Shared/Resources/Guide.sqlite 'SELECT code,name,image,width,height FROM map_sheet LIMIT 10'
```

将你有权使用且坐标吻合的 WebP 文件按 `image` 列命名，放入 `Shared/Resources/maps/` 后重新构建。例如 `ETV_0101.webp` 的尺寸是 2024 × 1068。没有底图时 App 使用网格显示相对点位。不要提交个人图片、存档、编队计算文件或签名材料。

## 个人包和公开包

公开发布请使用干净的源码副本。运行 `./tools/package_ipa.sh --check` 可在编译前检查可选目录和编队计算文件。要保留自备底图或计算文件供自己使用，请运行 `./tools/package_ipa.sh --local`，输出 `dist/RemnantWiki-local-unsigned.ipa`。请勿上传个人包。默认的公开包命令会拒绝这些本地文件。
