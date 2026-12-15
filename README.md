# DeskBridge

> 一块外接显示器，两台电脑。MacBook 与 Windows 可左右互换，一套键鼠、一个剪贴板、桌面直接互传文件。

[![License: MIT](https://img.shields.io/badge/License-MIT-1e7a55.svg)](LICENSE)
[![macOS 14+ arm64](https://img.shields.io/badge/macOS-14%2B%20arm64-1565a8.svg)](https://github.com/Totechnology/DeskBridge/releases)
[![Windows x64](https://img.shields.io/badge/Windows-x64-1565a8.svg)](https://github.com/Totechnology/DeskBridge/releases)
[![Release](https://img.shields.io/badge/release-v1.7.0-8a5f14.svg)](https://github.com/Totechnology/DeskBridge/releases/tag/v1.7.0)

DeskBridge 让一台 MacBook 和一台 Windows 电脑共用同一台外接显示器。切到 Windows 模式时，Mac 合盖、外屏交给 Windows 独占；切回 Mac 模式时，外屏恢复为 Mac 的扩展桌面。无需 KVM 硬件，走可信局域网，2.5G 有线网络体验最佳。

**当前版本：1.7.0 · MIT 协议 · 开源免费**

---

## 功能

- **显示切换** — DDC/CI 控制外接屏输入源（DP / HDMI），自动读回确认，避免"写了没生效"的黑屏。
- **跨屏键鼠** — 开盖后，在任一端拖动显示器图示，即可交换左右位置。鼠标从相邻边缘穿越，合盖时暂停跨屏。
- **剪贴板同步** — 双向同步文本。
- **桌面快传** — 把文件拖到 Mac 或 Windows 控制台的任意位置，也可拖到 Mac 菜单栏面板，直达对方桌面，同名文件不覆盖。
- **开合盖感知** — 合盖/开盖自动调整布局与镜像策略；Windows 关机、重启、休眠时 Mac 自动回切接管外屏。
- **局域网自发现** — UDP 广播自动找到对端，也可在 Windows 控制台手填 Mac IP。
- **常驻托盘** — Windows 关闭窗口后退到托盘，右键彻底退出；可配置开机自启。

## 鼠标与屏幕排列

两个客户端每两秒检查本机的鼠标设备。蓝牙、有线和 2.4G 依据系统与 USB 设备描述区分。接收器被识别时仍需确认鼠标电源。通用 USB 设备不一定能区分有线和无线，界面会显示类型未确认。对端离线时不推测其鼠标状态。

两端在线时任一端都能调整位置，Mac 保存最终排列。Windows 离线拖动会记录待同步的排列，重连后提交。如果两端离线时都改动过，以 Windows 尚未提交的排列为准。

## 键盘映射
请先在 Mac 菜单栏和 Windows 托盘退出旧版，两端均安装 1.7.0。Mac 需要辅助功能权限。
在任一端打开“键鼠与跨屏边缘”里的“键盘映射”。Mac 用下拉菜单，Windows 点击每一行的目标键。选中已占用的目标会交换两行，点击“恢复默认”可重置。
默认 Ctrl ↔ Control，Win ↔ Option，Alt ↔ Command，Shift ↔ Shift。左右键共用映射，位置保留。仅在跨屏控制时生效。已按住的组合键松开后再应用新设置。Windows 离线修改在连接后提交。
例如，用 Windows 键盘操作 Mac 时，Alt+C 复制，Alt+V 粘贴，Alt+Tab 切换应用。想用 Ctrl+C 复制，可把 Ctrl 对应的目标选成 Command。Windows 的 Ctrl+Alt+Esc 固定按物理键收回控制。

## 安装

1.6.3 调整了 Mac → Windows 的文件连接方向。两端升级后，Mac 发出通知，Windows 自动连回 Mac 获取文件，不依赖 Windows 入站文件端口。若仅升级一端，仍会沿用旧路径。

本次为本地构建。请使用随附的 1.7.0 安装文件。源码内包含 npm 安装器，公开发布前请使用本地文件进行验证。

| 平台 | 文件 | 说明 |
| :--- | :--- | :--- |
| macOS 14+ Apple Silicon | `DeskBridge-1.7.0-arm64.dmg` | 拖入「应用程序」。本地临时签名，未经 Apple 公证 |
| Windows x64 | `DeskBridgeWin-Setup-1.7.0.exe` | 安装向导：快捷方式、开机自启、防火墙规则 |
| Windows x64 | `DeskBridgeWin-1.7.0.exe` | 绿色版单文件，二选一即可 |
| 源码 | `DeskBridge-1.7.0-source.zip` | 自行构建用 |

两个 Windows 程序都未做商业代码签名，首次运行可能出现 SmartScreen 提示。请先核对来源与哈希。校验值见 Release 的 `SHA256SUMS` 与 `Checks-1.7.0.txt`。

## 快速上手

1. **两端都升级到 1.7.0** — 先在两台电脑上从菜单栏 / 托盘彻底退出旧版本，再安装新版本。
2. **接好显示器** — 共用屏设为 Windows 主显示器，显示器菜单开启 DDC/CI。**Windows 接 DP，Mac 接 HDMI**。
3. **确认输入值** — 在 Mac 控制台「显示器 & DDC/CI」检查输入值。DP 1 通常是 15，HDMI 1 为 17，HDMI 2 为 18。手动设置优先于 EDID 推断。
4. **连同一网络** — 两端接同一个可信局域网。自动发现失败时，在 Windows 控制台手填 Mac IP。
5. **授权辅助功能** — macOS 首次打开后到「系统设置 → 隐私与安全性 → 辅助功能」勾选 DeskBridge。必要时移除旧条目、重新添加并重启应用。
6. **切换** — 任一控制台选择目标模式；Mac 上 `⌘⇧S` 切换、`⌘⇧M` 请求回到 Mac；Windows 上 `Ctrl+Alt+Esc` 请求收回本机控制。

## 典型场景

- 开盖：按住任一显示器拖过中线，看到“松开交换位置”时松手即可互换左右顺序。Mac 模式下会调整原生扩展桌面，Win 模式下会改变键鼠跨屏边缘。
- 合盖：暂停跨屏，当前模式使用外接显示器。重新开盖后恢复两块屏幕的左右顺序。
- Windows 关机 / 重启 / 休眠：Mac 收到 `SHUTDOWN` 帧后自动把外屏切回 HDMI 并接管。
- 传文件：把本地普通文件拖入任一控制台，松开后依次发送到对方桌面，无需点击确认。写入完成后自动显示成功，若系统首次请求桌面访问权限，请允许访问。

## 架构与协议

```
   MacBook (mac/Sources/DeskBridge, Swift 6)          Windows (win-go, Go 1.23)
   ┌─────────────────────────────────────┐            ┌─────────────────────────────┐
   │ 菜单栏面板 / 主控台 / 显示器管理      │            │ Win32 GUI 控制台 / 托盘      │
   │ DDC 读写 · 布局编排 · 输入注入        │◀──────────▶│ DDC 读写 · 输入钩子 · 自启    │
   │ 剪贴板 · 快传 · 心跳 · 状态协调       │            │ 剪贴板 · 快传 · 心跳         │
   └──────────────┬──────────────────────┘            └──────────────┬──────────────┘
                  │  2.5G 可信局域网（无认证、无加密）                  │
                  └──────────── UDP 47892 发现 ────────────────────────┘
                  ├──────────── TCP 47890 控制 / 键鼠 / 剪贴板 ────────┤
                  └──────────── TCP 47891 文件传输（4 MB 分块） ────────┘
```

帧格式、消息类型、文件传输流程见 [`PROTOCOL.md`](PROTOCOL.md)。

## 隐私与安全

协议**没有认证、没有加密**。只在可信的私有局域网内使用，不要把 47890–47892 端口映射到公网或暴露到公共 Wi-Fi。安装包为本地临时签名 / 无商业代码签名，详见上方说明。

## 从源码构建

需要 Swift 6、Go 1.23、Python 3。历史 `win/` 下的 C# 与 Inno Setup 文件为旧实现，当前发布代码在 `mac/Sources/DeskBridge` 与 `win-go`。

```bash
bash mac/build-app.sh          # 生成 mac/dist/DeskBridge-1.7.0-arm64.dmg
bash win-go/build.sh           # 生成 Windows EXE 与 Setup（需在 macOS 上交叉编译）
bash tests/check.sh            # Go 竞态检测 + Windows 静态检查 + Swift 无界面测试
python3 tests/verify_release.py # 校验发布包版本、签名、内嵌内容与哈希
```

`tests/e2e_test.py` 为可选联网测试，仅应在隔离环境运行。

## 在 IDE / AI Agent 中使用

DeskBridge 的安装命令被设计成**非交互、可机器解析**，可直接交给豆包 Work、WorkBuddy、Codex、Antigravity 等主流 IDE / Agent 执行：

```bash
npx -y deskbridge install --yes --json
```

仓库根目录的 [`AGENTS.md`](AGENTS.md) 提供了一段可直接复制给 Agent 的指令，说明如何让它在检测到 Mac / Windows 时自动完成安装、校验与后续提示。

## 目录

| 路径 | 内容 |
| :--- | :--- |
| `mac/` | macOS Swift 应用源码、打包脚本、DMG |
| `win-go/` | Windows Go 客户端源码、安装器、构建脚本 |
| `npm/` | `deskbridge` npm 一键安装器源码（零依赖） |
| `docs/` | 截图、Agent 集成说明、发布检查清单 |
| `release/1.7.0/verified/` | 已校验的发布产物与 SHA256SUMS（上传 Release 用） |
| `tests/` | 静态检查、竞态检测、发布校验、可选 E2E |
| `assets/` | 应用图标与生成脚本 |

## 许可证

[MIT](LICENSE) © 2026 Gong Chenyu
