# DeskBridge

> 一块外接显示器，两台电脑。MacBook 在左，Windows 在右，一套键鼠、一个剪贴板、桌面直接互传文件。

[![License: MIT](https://img.shields.io/badge/License-MIT-1e7a55.svg)](LICENSE)
[![macOS 14+ arm64](https://img.shields.io/badge/macOS-14%2B%20arm64-1565a8.svg)](https://github.com/Totechnology/DeskBridge/releases)
[![Windows x64](https://img.shields.io/badge/Windows-x64-1565a8.svg)](https://github.com/Totechnology/DeskBridge/releases)
[![Release](https://img.shields.io/badge/release-v1.6.0-8a5f14.svg)](https://github.com/Totechnology/DeskBridge/releases/tag/v1.6.0)

DeskBridge 让一台 MacBook 和一台 Windows 电脑共用同一台外接显示器。切到 Windows 模式时，Mac 合盖、外屏交给 Windows 独占；切回 Mac 模式时，外屏恢复为 Mac 的扩展桌面。无需 KVM 硬件，走可信局域网，2.5G 有线网络体验最佳。

**当前版本：1.6.0 · MIT 协议 · 开源免费**

---

## 功能

- **显示切换** — DDC/CI 控制外接屏输入源（DP / HDMI），自动读回确认，避免"写了没生效"的黑屏。
- **跨屏键鼠** — 开盖时鼠标从 Mac 内屏右缘进入 Windows、从 Windows 左缘回到 Mac；合盖时外设完全交给 Windows。
- **剪贴板同步** — 文本与 PNG 图片双向同步，Windows 控制台支持文本剪贴板。
- **桌面快传** — 把文件拖到 Mac 菜单栏面板 / Windows 控制台，直达对方桌面，同名文件不覆盖。
- **开合盖感知** — 合盖/开盖自动调整布局与镜像策略；Windows 关机、重启、休眠时 Mac 自动回切接管外屏。
- **局域网自发现** — UDP 广播自动找到对端，也可在 Windows 控制台手填 Mac IP。
- **常驻托盘** — Windows 关闭窗口后退到托盘，右键彻底退出；可配置开机自启。

## 界面

macOS 菜单栏面板（可切换模式、查看连接状态、拖文件）：

![macOS 菜单栏面板](docs/screenshots/mac-menubar.svg)

Windows 控制台（模式切换、键鼠焦点、网络延迟、快传、活动记录）：

![Windows 控制台](docs/screenshots/windows-dashboard.svg)

> 以上为依据 v1.6.0 界面源码还原的示意图，用于展示布局与功能；实际界面随系统主题与连接状态变化。

## 安装

### 方式一：npm 一键部署（推荐）

无需手动挑平台，安装器自动判断 macOS / Windows 并下载对应架构的安装包，校验 SHA-256 后安装：

```bash
npx -y deskbridge
```

你也可以指定版本或只下载不安装：

```bash
npx -y deskbridge --release 1.6.0          # 指定版本
npx -y deskbridge download --out ./dl      # 只下载到 ./dl
npx -y deskbridge info --json              # 机器可读的探测结果
npx -y deskbridge --file ./local.dmg       # 离线环境：用本地安装包
```

Windows 默认使用绿色版单文件静默安装到 `%LOCALAPPDATA%\DeskBridgeWin` 并写入当前用户开机自启；加 `--setup` 改为运行 Setup 向导。macOS 会挂载 DMG、复制 `DeskBridge.app` 到 `/Applications` 并移除 quarantine 属性。**安装器不会自动启动应用**——需要启动请加 `--launch`。完整参数见 [`npm/README.md`](npm/README.md)。

### 方式二：直接下载安装包

从 [Releases](https://github.com/Totechnology/DeskBridge/releases/tag/v1.6.0) 下载：

| 平台 | 文件 | 说明 |
| :--- | :--- | :--- |
| macOS 14+ Apple Silicon | `DeskBridge-1.6.0-arm64.dmg` | 拖入「应用程序」。本地临时签名，未经 Apple 公证 |
| Windows x64 | `DeskBridgeWin-Setup-1.6.0.exe` | 安装向导：快捷方式、开机自启、防火墙规则 |
| Windows x64 | `DeskBridgeWin-1.6.0.exe` | 绿色版单文件，二选一即可 |
| 源码 | `DeskBridge-1.6.0-source.zip` | 自行构建用 |

两个 Windows 程序都未做商业代码签名，首次运行可能被 SmartScreen 提示，请选择"更多信息 → 仍要运行"。校验值见 Release 的 `SHA256SUMS` 与 `Checks-1.6.0.txt`。

## 快速上手

1. **两端都升级到 1.6.0** — 先在两台电脑上从菜单栏 / 托盘彻底退出旧版本，再安装新版本。
2. **接好显示器** — 共用屏设为 Windows 主显示器，显示器菜单开启 DDC/CI。**Windows 接 DP，Mac 接 HDMI**。
3. **确认输入值** — 在 Mac 控制台「显示器 & DDC/CI」检查输入值。DP 1 通常是 15，HDMI 1 为 17，HDMI 2 为 18；本机缓存的 Q27G3S 用 HDMI 2。手动设置优先于 EDID 推断。
4. **连同一网络** — 两端接同一个可信局域网。自动发现失败时，在 Windows 控制台手填 Mac IP。
5. **授权辅助功能** — macOS 首次打开后到「系统设置 → 隐私与安全性 → 辅助功能」勾选 DeskBridge。必要时移除旧条目、重新添加并重启应用。
6. **切换** — 任一控制台选择目标模式；Mac 上 `⌘⇧S` 切换、`⌘⇧M` 请求回到 Mac；Windows 上 `Ctrl+Alt+Esc` 请求收回本机控制。

## 典型场景

- 开盖：Mac 内屏在左、外接屏在右，鼠标跨边无缝移动；外设焦点跟随当前模式。
- 合盖：Mac  HDMI 设为内屏镜像以保留信号，Windows 独占外屏；切回 Mac 模式恢复扩展布局。
- Windows 关机 / 重启 / 休眠：Mac 收到 `SHUTDOWN` 帧后自动把外屏切回 HDMI 并接管。
- 传文件：把文件拖到 Mac 菜单栏面板的虚线区域，或点 Windows 控制台「选择文件」，对方桌面上出现副本。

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
bash mac/build-app.sh          # 生成 mac/dist/DeskBridge-1.6.0-arm64.dmg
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
| `release/1.6.0/verified/` | 已校验的发布产物与 SHA256SUMS（上传 Release 用） |
| `tests/` | 静态检查、竞态检测、发布校验、可选 E2E |
| `assets/` | 应用图标与生成脚本 |

## 许可证

[MIT](LICENSE) © 2026 Gong Chenyu
