# DeskBridge — Agent 集成指南

面向豆包 Work、WorkBuddy、Codex、Antigravity 等主流 IDE / AI Agent 的非交互安装说明。

## 一句话指令（可直接复制给 Agent）

```
用户要在当前电脑安装 DeskBridge。请执行：npx -y deskbridge install --yes --json
根据返回的 JSON 判断 ok 字段：true 则把 nextSteps 逐条告诉用户；false 则把 error.code 与 error.message 原样报出，不要自行改动系统设置。不要启动应用，除非用户明确要求。
```

## Agent 行为约定

1. **检测优先** — 先跑 `npx -y deskbridge info --json` 拿到平台、架构与将下载的资产名。
2. **非交互** — 安装器不会提问、不会弹 GUI 确认框。不要加 `--setup`（它需要人工点击）。
3. **校验必开** — 默认校验 SHA-256。除非用户明确要求，不要传 `--no-verify`。
4. **不自动启动** — 安装器默认不启动应用。只有用户说"装完打开"才加 `--launch`。
5. **报告结果** — 始终读取 `--json` 输出；成功时报 `install.installedPath` 与 `nextSteps`，失败时报 `error.code` / `error.message`。

## 机器可读输出示例

```json
{
  "ok": true,
  "command": "install",
  "detected": { "platform": "darwin", "arch": "arm64", "supported": true },
  "release": "1.6.0",
  "asset": "DeskBridge-1.6.0-arm64.dmg",
  "localPath": "/Users/xxx/.cache/deskbridge-installer/1.6.0/DeskBridge-1.6.0-arm64.dmg",
  "sha256": "c659c04e...",
  "verified": true,
  "install": {
    "installedPath": "/Applications/DeskBridge.app",
    "actions": ["已安装 → /Applications/DeskBridge.app", "已移除 quarantine 属性"],
    "warnings": []
  },
  "nextSteps": ["在另一台电脑上也运行同一命令", "到系统设置 → 隐私与安全性 → 辅助功能中授权"]
}
```

## 退出码

| 码 | 含义 | Agent 应如何处理 |
| :--- | :--- | :--- |
| 0 | 成功 | 报告 `installedPath` 与 `nextSteps` |
| 1 | 通用失败 | 报告 `error.message` |
| 2 | 平台不支持 | 告知用户该平台无构建，建议换机或从源码构建 |
| 3 | SHA-256 校验失败 | **停止**，提示下载可能被篡改或网络异常，不要重试覆盖 |
| 4 | 下载失败 | 可重试一次；仍失败建议用 `--file` 本地安装 |

## 常用命令速查

```bash
# 探测（不联网）
npx -y deskbridge info --json

# 安装（自动检测 Mac / Win）
npx -y deskbridge install --yes --json

# 只下载，不安装
npx -y deskbridge download --out ./dl --json

# 离线：从本地文件安装并校验
npx -y deskbridge --file ./DeskBridge-1.6.0-arm64.dmg --json

# 列出全部发布资产 URL
npx -y deskbridge assets --json
```

## 双端部署提示

安装完一端后，Agent 应提醒用户：**另一端也需要安装相同版本**。协议无认证、无加密，只可在可信局域网使用。Windows 端若自动发现失败，需在控制台手填 Mac 的局域网 IP。
