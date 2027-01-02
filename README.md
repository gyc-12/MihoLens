<div align="center">
  <img src="docs/public/miholens-logo.png" width="124" alt="MihoLens" />

# MihoLens

**看见网络，掌控连接。** · See your network. Take control.

原生 macOS 菜单栏应用，用 [mihomo](https://github.com/MetaCubeX/mihomo) 管理代理、查看流量、排查分流与网络问题。

[![CI](https://github.com/gyc-12/MihoLens/actions/workflows/ci.yml/badge.svg)](https://github.com/gyc-12/MihoLens/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/gyc-12/MihoLens)](https://github.com/gyc-12/MihoLens/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black)
[![GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

[下载正式版](https://github.com/gyc-12/MihoLens/releases/latest) · [更新记录](CHANGELOG.md) · [问题反馈](https://github.com/gyc-12/MihoLens/issues)

<img src="docs/public/miholens-light.png" width="42%" alt="MihoLens 浅色面板" />
<img src="docs/public/miholens-black.png" width="42%" alt="MihoLens 深色面板" />

</div>

## 能做什么

- **代理管理**：切换配置、刷新订阅、管理代理提供商与代理组，查看节点实时延迟和历史趋势。
- **分流与诊断**：按应用或域名添加规则，查看连接命中的规则、策略链和实际出口。持久规则使用原生 YAML，配置可脱离应用运行。
- **网络检测**：从代理组标题栏的「更多」菜单选择「检测 IP 质量…」，或右键代理组或代理提供商选择「批量检测 IP 质量…」，查看出口、IPv6、DNS 和 AI 服务地区可用性。检测使用独立临时内核，不切换当前代理。
- **流量统计**：按应用、域名或策略查看日、周、月流量，区分直连与代理。
- **日常使用**：支持远程控制器、WebDAV 配置备份与恢复、按 Wi-Fi 切换配置、中英文界面和六款猫咪图标。

## 安装与首次连接

1. 在「关于本机」确认处理器，从 [Releases](https://github.com/gyc-12/MihoLens/releases) 选择对应 DMG。首次使用推荐内置核心版。

   | 处理器 | 内置核心 | 无核心 |
   | --- | --- | --- |
   | Apple Silicon | `apple-silicon.dmg` | `apple-silicon-no-core.dmg` |
   | Intel | `intel.dmg` | `intel-no-core.dmg` |

2. 把对应 `.sha256` 与 DMG 放在同一目录，在该目录执行 `shasum -a 256 -c 文件名.dmg.sha256`。`v0.1.0` 使用临时签名，未经 Apple 公证，请核对下载来源。
3. 打开 DMG，将 `MihoLens.app` 拖入「应用程序」后启动。无核心版如需在本机运行，请先按[快速开始](docs/content/docs/quick-start.mdx)准备可执行的 mihomo 核心。
4. 从菜单栏打开面板，导入本地 YAML 或订阅，选择配置并启动核心。按需启用系统代理或 TUN，切勿让多个客户端同时接管同一个端口或系统代理。

## 常见问题

**配置存在哪里？** 数据目录为 `~/Library/Application Support/MihoLens/`。MihoLens 是独立应用，不会自动读取、迁移或清理其他客户端的配置、钥匙串或历史数据。

**订阅更新会覆盖编辑吗？** 整份订阅覆盖可能替换本地 YAML 中的更改。手动刷新可先预览差异，右键配置可查看和恢复本地备份。定时更新仍会直接应用。WebDAV 仅用于配置同步。

**为什么不能批量检测？** 批测需要可用的本地核心和本地配置，不支持在远程机器上执行。更多信息见[排障说明](docs/content/docs/troubleshooting.mdx)。

## 本地构建

需要 macOS、Xcode 和 Swift 6.2+。OpenSpec 与 CodeGraph 另需 Node.js 和 npm。

```sh
git clone https://github.com/gyc-12/MihoLens.git
cd MihoLens
swift build
swift test
make spec-check
make dist WITH_CORE=1
```

安装包位于 `dist/`。运行 `make dist` 可生成无内核版。测试隔离和发版流程见 [DEVELOPMENT.md](DEVELOPMENT.md)。

## 来源与许可

MihoLens 基于 [Sitoi/ClashBar](https://github.com/Sitoi/ClashBar) 及 [gyc-12/ClashBar](https://github.com/gyc-12/ClashBar) 的开发历史独立维护，感谢原作者与每一位贡献者。自 2026-12-13 起以 MihoLens 名称独立构建和发布，使用新的应用标识、工作目录与版本体系。

本项目遵循 [GNU GPL v3](LICENSE)。代理内核由 [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) 提供，YAML 解析使用 [Yams](https://github.com/jpsim/Yams)。
