> **状态：已发布（2026-12-13）** — 仓库 https://github.com/Totechnology/DeskBridge ，Release https://github.com/Totechnology/DeskBridge/releases/tag/v1.6.0 。下方步骤为复现记录。

# 发布检查清单（GitHub Release v1.6.0）

按此顺序执行，避免漏传资产或版本不一致。

## 1. 发布前自检（已在本机通过）

```bash
bash tests/check.sh
python3 tests/verify_release.py
(cd npm && node --test test/*.test.js)
```

期望：`checks` 全部 PASS；PE 版本、DMG 签名、内嵌 EXE 哈希一致；npm 5 项测试通过。

## 2. 确认发布资产

位于 `release/1.6.0/verified/`：

| 文件 | SHA-256 |
| :--- | :--- |
| `DeskBridge-1.6.0-arm64.dmg` | `c659c04e3b5276e4b9893f4fd48d1ce7bf587de67836332e2f3ce53920261e22` |
| `DeskBridgeWin-Setup-1.6.0.exe` | `80f8a33d0314d9e9d6e414525164e7fbd35a9ef4e7e388689d6c0d78b7687b4d` |
| `DeskBridgeWin-1.6.0.exe` | `15d7f75927494812787d2cb4f9f5dfa72a6d46a0479de96704afcad6089855a2` |
| `DeskBridge-1.6.0-source.zip` | `557d3d04e86b7a76b8197c7aaade1df7357231665b1c248c8d3e72338df4e8ab` |
| `SHA256SUMS` | `03d38554df513707eca46112d8efa0a67764d714d12572772204519454e241b8` |
| `Checks-1.6.0.txt` | 校验记录 |

## 3. 首次建仓库并推送

```bash
cd DeskBridge
git init
git add -A
git commit -m "DeskBridge 1.6.0: Mac/Win shared display, KVM, clipboard and file transfer"
git branch -M main
git remote add origin https://github.com/Totechnology/DeskBridge.git
git push -u origin main
```

> 若仓库名 / 用户名不同，先改 `npm/package.json` 的 `repository`、`homepage`、`bugs` 和 `npm/lib/config.js` 的默认仓库，再推送。

## 4. 打 tag 并上传安装包

```bash
git tag -a v1.6.0 -m "DeskBridge 1.6.0"
git push origin v1.6.0
```

然后在 GitHub 网页「Releases → Draft a new release」选择 `v1.6.0`，上传以下 6 个文件：

- `DeskBridge-1.6.0-arm64.dmg`
- `DeskBridgeWin-Setup-1.6.0.exe`
- `DeskBridgeWin-1.6.0.exe`
- `DeskBridge-1.6.0-source.zip`
- `SHA256SUMS`
- `Checks-1.6.0.txt`

Release 说明可直接用 `README.md` 的「安装」与「快速上手」两节。

## 5. 发布 npm 包

```bash
cd npm
npm login
npm publish --access public
```

发布后验证：

```bash
npx -y deskbridge info --json
npx -y deskbridge assets --json
```

## 6. 发布后检查清单

- [ ] Release 页面 6 个文件均可下载，文件名与 `SHA256SUMS` 完全一致
- [ ] `npx -y deskbridge info --json` 返回 `ok: true`
- [ ] `npx -y deskbridge download --out ./dl --json` 下载成功且 `verified: true`
- [ ] Apple Silicon Mac 安装后可在辅助功能中看到 DeskBridge
- [ ] Windows x64 绿色版与 Setup 二选一，均能启动控制台
- [ ] README 中徽章链接指向实际仓库地址
