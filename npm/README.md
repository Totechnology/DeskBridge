# deskbridge

DeskBridge 的 npm 一键安装器。**零依赖**，仅用 Node.js 内置模块，Mac 与 Windows 自动识别。

```bash
npx -y deskbridge
```

它会：

1. 检测当前系统与架构（macOS arm64 / Windows x64）
2. 从 GitHub Releases 下载对应的安装包
3. 校验 SHA-256（内置 v1.6.3 校验表，其他版本读取 Release 的 `SHA256SUMS`）
4. 静默安装到标准位置

不会自动启动应用。不会提问。全部结果可机器解析。

## 安装位置

| 平台 | 默认资产 | 安装位置 |
| :--- | :--- | :--- |
| macOS 14+ arm64 | `DeskBridge-1.6.3-arm64.dmg` | `/Applications/DeskBridge.app` |
| Windows x64 | `DeskBridgeWin-1.6.3.exe`（绿色版） | `%LOCALAPPDATA%\DeskBridgeWin\DeskBridgeWin.exe` |

macOS 会挂载 DMG、复制应用、移除 quarantine（因为使用本地临时签名，未做 Apple 公证）。Windows 绿色版会写入当前用户开机自启并创建桌面 / 开始菜单快捷方式。安装前若已有旧版本，会改名为 `.backup-<时间戳>` 保留，不会直接删除。

## 命令

```
npx -y deskbridge [命令] [选项]
```

| 命令 | 作用 |
| :--- | :--- |
| `install`（默认） | 检测 → 下载 → 校验 → 安装 |
| `download` | 只下载到缓存 / `--out` 目录 |
| `info` | 只打印检测结果，不联网 |
| `assets` | 列出当前版本全部发布资产 URL |

## 选项

| 选项 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `--release <v>` | `1.6.3` | 指定版本 |
| `--repo <owner/name>` | `Totechnology/DeskBridge` | GitHub 仓库；也可用环境变量 `DESKBRIDGE_REPO` |
| `--portable` | 开启 | Windows 绿色版静默安装 |
| `--setup` | 关闭 | Windows 改为 Setup 向导（GUI，需人工点击） |
| `--install-dir <p>` | `/Applications` | macOS 安装目录 |
| `--no-autostart` | 关闭 | Windows 不写入开机自启 |
| `--launch` | 关闭 | 安装完成后启动应用 |
| `--file <path>` | 无 | 从本地安装包安装，跳过下载（离线环境） |
| `--out <dir>` | 缓存目录 | `download` 的输出目录 |
| `--no-verify` | 关闭 | 跳过 SHA-256 校验（不推荐） |
| `--yes`, `-y` | 开启 | 显式声明非交互（默认即是，兼容 Agent 模板） |
| `--dry-run` | 关闭 | 只打印计划 |
| `--json` | 关闭 | 输出单行 JSON |
| `--quiet` | 关闭 | 不输出进度 |
| `-V, --version` | — | 打印版本 |
| `-h, --help` | — | 打印帮助 |

## 供 Agent 使用

```bash
npx -y deskbridge install --yes --json
```

输出为单行 JSON，含 `ok`、`detected`、`asset`、`sha256`、`verified`、`install.installedPath`、`install.actions`、`nextSteps`。失败时含 `error.code` 与 `error.message`，并以非 0 退出码结束。

退出码：`0` 成功 / `1` 失败 / `2` 平台不支持 / `3` 校验失败 / `4` 下载失败。

完整说明见仓库 [AGENTS.md](../AGENTS.md)。

## 代理 / 离线

支持 `HTTPS_PROXY` / `HTTP_PROXY` / `NO_PROXY` 环境变量（含 HTTPS CONNECT 隧道）。完全离线环境可先手动下载安装包，再用：

```bash
npx -y deskbridge --file ./DeskBridge-1.6.3-arm64.dmg
```

## 许可证

MIT © 2026 Gong Chenyu
