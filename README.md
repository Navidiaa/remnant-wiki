# 遗迹图鉴

《最后的神迹 Remastered》的非官方中文离线图鉴，适用于 iPhone 和 iPad。下载后即可查怪物、反查素材、查看装备和职业、规划采集路线、检索支线并收藏条目。查询不需要游戏、存档、账号或网络。

> 图鉴可以独立使用。配套游戏 Mod 适配 Switch 版 **1.0.1**（`v65536`）。**本项目不包含游戏源文件，请自行查找。**

[下载源码 ZIP](https://github.com/Navidiaa/remnant-wiki/archive/refs/heads/main.zip) · [下载未签名 IPA](https://github.com/Navidiaa/remnant-wiki/releases/latest/download/RemnantWiki-unsigned.ipa) · [配套游戏 Mod](https://github.com/Navidiaa/tlr-remastered-mod)

<p align="center">
  <img src="docs/images/home.png" width="30%" alt="首页与全库搜索">
  <img src="docs/images/map.png" width="30%" alt="子地图的宝箱点位与掉落清单">
  <img src="docs/images/quest.png" width="30%" alt="支线的接取位置、委托人和奖励">
</p>

## 选择一种运行方式

| 目标 | 操作 |
| --- | --- |
| 先看效果 | 在 Mac 上用 Xcode 打开 `RemnantWiki.xcodeproj`，选 `RemnantWiki` 方案和 iOS 26 或更新的模拟器，按 ⌘R |
| 装到自己的设备 | 在 Xcode 给 App 选择自己的 Team，换用唯一的 Bundle Identifier，连接设备后按 ⌘R |
| 已有 iOS 签名工具 | 从 [Releases](https://github.com/Navidiaa/remnant-wiki/releases/latest) 下载 `RemnantWiki-unsigned.ipa`，用自己的有效签名和描述文件签名后安装 |
| 只改图鉴资料 | 使用 Python 3.9 或更新版本运行下文的编辑工具，改好后再构建 App |

**IPA 未签名，无法在 iPhone 上直接点开安装。** 刚开始用 Xcode 时，在 Settings → Accounts 添加 Apple 账号，在项目的 Targets → RemnantWiki → Signing & Capabilities 勾选 Automatically manage signing。按设备提示信任 Mac 并启用开发者模式。若要运行真机 UI 测试，也请给测试目标配置自己的签名。

仓库包含 Xcode 工程、共享方案和离线数据库。用完整 Xcode 27.1 验证过，最低部署目标为 iOS / iPadOS 26。普通构建不需要安装 XcodeGen、CocoaPods 或数据库服务。

## 从终端运行

下载 ZIP 后解压，进入含 `project.yml` 的目录。也可以使用 Git。

```bash
git clone https://github.com/Navidiaa/remnant-wiki.git
cd remnant-wiki
./tools/run_simulator.sh
```

脚本优先选择已启动的兼容模拟器。选定设备可用 `./tools/run_simulator.sh <模拟器UDID>`。首页点「素材反查」或「怪物图鉴」即可查看详情。在窄屏上，收藏可能收在「更多」菜单中。

## 修改一条资料

先在项目根目录查找名称。多个配置可能同名，请按 ID 选择。

```bash
python3 tools/catalog.py check
python3 tools/catalog.py find 迦南族战士
python3 tools/catalog.py export monster:0 --out .build/monster.json
open -e .build/monster.json
```

把 `"alias": ""` 改成 `"alias": "迦南战士"` 并保存。可以调整 `name` 和 `fields`，字段值包括数字都要用字符串。保留 `id`、`kind` 和 `revision`。接着运行

```bash
python3 tools/catalog.py apply .build/monster.json
python3 tools/catalog.py find 迦南战士
python3 tools/catalog.py check
```

工具在一个事务内更新 `Shared/Resources/Guide.sqlite`、搜索索引和已有数值排序字段。重新构建 App 后即可搜索新别名。再次编辑要重新导出到新文件，工具不会覆盖已有的 JSON。试改时可以先复制数据库，再给每个命令加 `--db .build/副本.sqlite`，例如 `python3 tools/catalog.py --db .build/副本.sqlite check`。

| 想改的内容 | 入口 |
| --- | --- |
| 首页卡片、导航、标签栏 | [WikiApp.swift](Sources/WikiApp.swift) |
| 条目查询、详情及地图 | [Catalog.swift](Sources/Catalog.swift)、[Article.swift](Sources/Article.swift)、[AtlasMap.swift](Sources/AtlasMap.swift) |
| 任务、指南、阵型及技能资料 | [Resources/Walkthrough](Resources/Walkthrough) |
| 存档解析、装备与编队 | [Sources](Sources)、[tools](tools) |
| 新增源文件或工程设置 | 修改 [project.yml](project.yml) 后运行 `brew install xcodegen` 和 `xcodegen generate`。重新生成会覆盖直接在工程中设置的签名选项 |

## 自检与打包

```bash
python3 tools/test_catalog.py
./tools/run_simulator.sh --test
./tools/package_ipa.sh
shasum -a 256 dist/RemnantWiki-unsigned.ipa
```

编辑测试使用内存副本。界面测试只需模拟器，覆盖素材详情、怪物收藏、支线目录和地图。打包命令输出 `dist/RemnantWiki-unsigned.ipa`。如果提示找不到模拟器，请在 Xcode → Settings → Components 安装 iOS 运行时。

## 公开版的资料范围

- 内置 16,340 条图鉴记录、70 个支线任务和 85 张地图的 3,024 个点位。记录含重制版数据和部分电脑版资料，按条目标识区分。点位图显示相对位置，不表示实际通路。
- 公开版提供查询指南和结构化任务信息。原游戏贴图、肖像、地图底图、第三方攻略正文和电子书页面未随包分发。
- 存档同步完全可选。读取个人存档后可保存编队预设，缺少本地计算文件时会阻止编队写回。连接游戏和备份的步骤见[存档与可选资源](docs/local-data.md)。

## 许可与致谢

原创代码采用 [MIT](LICENSE)。任务编号参考遥远的天空的 [Steam 社区指南](https://steamcommunity.com/sharedfiles/filedetails/?l=schinese&id=3006469651)。原作名称、商标和第三方资料归相应权利人所有，代码许可不涵盖这些内容。本项目与游戏发行方无关联。

反馈问题请附系统版本、Xcode 版本、条目 ID 和复现步骤，勿附个人存档、配对码、证书、游戏文件或未脱敏的日志。
