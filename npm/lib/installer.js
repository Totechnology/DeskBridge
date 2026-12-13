'use strict';

const fs = require('node:fs');
const fsp = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawn } = require('node:child_process');

function run(cmd, args = [], { allowFailure = false } = {}) {
  try {
    return execFileSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true });
  } catch (err) {
    if (allowFailure) return { failed: true, error: err };
    throw new Error(`${cmd} 执行失败：${err.message}`);
  }
}

function parseMountPoints(output) {
  return output.split(/\r?\n/).map((line) => {
    const m = line.match(/\/Volumes\/(.+)$/);
    return m ? path.join('/Volumes', m[1].trim()) : null;
  }).filter(Boolean);
}

async function installMacDMG(dmgPath, { installDir } = {}) {
  const actions = [];
  const warnings = [];
  const attached = run('hdiutil', ['attach', '-nobrowse', '-noautoopen', dmgPath]);
  const mounts = parseMountPoints(attached);
  const mount = mounts[0];
  if (!mount) throw new Error('DMG 已挂载，但找不到 /Volumes 挂载点');

  try {
    const src = path.join(mount, 'DeskBridge.app');
    try {
      await fsp.access(src);
    } catch {
      throw new Error(`DMG 内缺少 DeskBridge.app：${src}`);
    }

    const candidates = [installDir, '/Applications', path.join(os.homedir(), 'Applications')].filter(Boolean);
    let dest = null;
    let lastErr;
    for (const dir of candidates) {
      const target = path.join(dir, 'DeskBridge.app');
      try {
        await fsp.mkdir(dir, { recursive: true });
        // Never silently destroy an existing install; keep a timestamped backup.
        try {
          await fsp.access(target);
          const backup = `${target}.backup-${Date.now()}`;
          await fsp.rename(target, backup);
          actions.push(`已备份旧版本 → ${backup}`);
        } catch { /* no existing app */ }
        await run('cp', ['-R', src, target]);
        dest = target;
        break;
      } catch (err) {
        lastErr = err;
        warnings.push(`无法写入 ${dir}：${err.message}`);
      }
    }
    if (!dest) throw lastErr || new Error('无法确定安装目录');

    // The release is ad-hoc signed and not notarized: strip quarantine so
    // Gatekeeper does not refuse to open it. Documented in the README.
    run('xattr', ['-dr', 'com.apple.quarantine', dest], { allowFailure: true });
    run('chmod', ['+x', path.join(dest, 'Contents', 'MacOS', 'DeskBridge')], { allowFailure: true });
    actions.push(`已安装 → ${dest}`);
    actions.push('已移除 quarantine 属性（本地临时签名，非 Apple 公证）');
    return { installedPath: dest, actions, warnings };
  } finally {
    run('hdiutil', ['detach', mount, '-force'], { allowFailure: true });
  }
}

async function installWindowsPortable(exePath, { autostart = true } = {}) {
  const actions = [];
  const warnings = [];
  const base = process.env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local');
  const dir = path.join(base, 'DeskBridgeWin');
  const target = path.join(dir, 'DeskBridgeWin.exe');

  run('taskkill', ['/F', '/IM', 'DeskBridgeWin.exe'], { allowFailure: true });
  await fsp.mkdir(dir, { recursive: true });
  try {
    await fsp.access(target);
    const backup = `${target}.backup-${Date.now()}`;
    await fsp.rename(target, backup).catch(() => fsp.rm(target, { force: true }));
    actions.push(`已备份旧版本 → ${backup}`);
  } catch { /* fresh install */ }
  await fsp.copyFile(exePath, target);
  await fsp.chmod(target, 0o755);
  actions.push(`已安装 → ${target}`);

  if (autostart) {
    const regResult = run('reg', [
      'add', 'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run',
      '/v', 'DeskBridgeWin', '/t', 'REG_SZ', '/d', `"${target}" --minimized`, '/f',
    ], { allowFailure: true });
    if (regResult && regResult.failed) warnings.push('开机自启写入失败（不影响手动启动）');
    else actions.push('已写入当前用户开机自启');
  }

  // Best-effort shortcuts; skip if PowerShell is unavailable or locked down.
  const desktop = path.join(os.homedir(), 'Desktop');
  const startMenu = path.join(process.env.APPDATA || path.join(base, 'Roaming'), 'Microsoft', 'Windows', 'Start Menu', 'Programs');
  for (const shortcutDir of [desktop, startMenu]) {
    const lnk = path.join(shortcutDir, 'DeskBridge Win.lnk');
    const ps = `$ws=New-Object -ComObject WScript.Shell;$s=$ws.CreateShortcut('${lnk.replace(/'/g, "''")}');$s.TargetPath='${target.replace(/'/g, "''")}';$s.WorkingDirectory='${dir.replace(/'/g, "''")}';$s.IconLocation='${target.replace(/'/g, "''")},0';$s.Save()`;
    const r = run('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', ps], { allowFailure: true });
    if (r && r.failed) warnings.push(`快捷方式创建失败：${shortcutDir}`);
  }
  actions.push('已创建桌面与开始菜单快捷方式（若权限允许）');
  return { installedPath: target, actions, warnings };
}

function launchDetached(target) {
  const child = spawn(target, [], { detached: true, stdio: 'ignore', windowsHide: true });
  child.unref();
  return child.pid || null;
}

module.exports = { installMacDMG, installWindowsPortable, launchDetached };
