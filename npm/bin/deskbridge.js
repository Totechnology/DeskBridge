#!/usr/bin/env node
'use strict';

const fs = require('node:fs');
const path = require('node:path');

const platformLib = require('../lib/platform');
const manifest = require('../lib/manifest');
const config = require('../lib/config');
const download = require('../lib/download');
const installer = require('../lib/installer');

const EXIT = { OK: 0, FAIL: 1, UNSUPPORTED: 2, CHECKSUM: 3, NETWORK: 4 };

const HELP = `
DeskBridge 一键安装器 1.7.0
用法：npx -y deskbridge [命令] [选项]

命令（默认 install）：
  install      检测系统 → 下载对应安装包 → 校验 SHA-256 → 安装
  download     只下载安装包到缓存，不安装
  info         只打印检测结果与计划，不联网
  assets       列出当前版本的全部发布资产 URL

选项：
  --release <v>      指定版本，默认 ${manifest.VERSION}
  --repo <owner/name> GitHub 仓库，默认 gongchenyu/DeskBridge
                      （可用环境变量 DESKBRIDGE_REPO 覆盖）
  --portable         Windows 使用绿色版单文件（默认，静默安装）
  --setup            Windows 改为运行 Setup 向导（有 GUI 点击）
  --install-dir <p>  macOS 安装目录，默认 /Applications
  --no-autostart     Windows 不写入开机自启
  --launch           安装完成后启动应用（默认不自动启动）
  --file <path>      从本地安装包安装，跳过下载（离线环境）
  --out <dir>        download 命令的输出目录
  --no-verify        跳过 SHA-256 校验（不推荐）
  --yes, -y          显式声明非交互（默认即是，兼容 Agent 调用模板）
  --dry-run          只打印计划，不下载也不安装
  --json             输出单行 JSON，供 IDE / Agent 解析
  --quiet            只输出结果，不输出进度
  -V, --version      打印本安装器版本
  -h, --help         打印帮助

适用于豆包 Work、WorkBuddy、Codex、Antigravity 等主流 IDE / Agent：
  - 全程非交互，不会提问、不会弹确认框
  - 加 --json 得到机器可读结果；错误同样输出 JSON 并以非 0 退出码结束
  - 退出码：0 成功 / 1 失败 / 2 平台不支持 / 3 校验失败 / 4 下载失败
`;

function parseArgs(argv) {
  const opts = {
    command: 'install', release: manifest.VERSION, repoOverride: null,
    portable: true, setup: false, installDir: null, autostart: true,
    launch: false, file: null, out: null, verify: true, dryRun: false,
    json: false, quiet: false, help: false, cliVersion: false, positional: [],
  };
  const flagsWithoutValue = new Set([
    '--portable', '--setup', '--no-autostart', '--launch', '--no-verify',
    '--dry-run', '--json', '--quiet', '--help', '-h', '--version', '-V',
    '--yes', '-y',
  ]);
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith('--') && !flagsWithoutValue.has(a)) {
      const key = a.slice(2);
      const value = argv[++i];
      if (value === undefined) throw new Error(`选项 ${a} 缺少取值`);
      const map = {
        release: 'release', repo: 'repoOverride', 'install-dir': 'installDir',
        file: 'file', out: 'out',
      };
      if (!map[key]) throw new Error(`未知选项：${a}`);
      opts[map[key]] = value;
    } else if (flagsWithoutValue.has(a)) {
      if (a === '--portable') opts.portable = true;
      else if (a === '--setup') { opts.setup = true; opts.portable = false; }
      else if (a === '--no-autostart') opts.autostart = false;
      else if (a === '--launch') opts.launch = true;
      else if (a === '--no-verify') opts.verify = false;
      else if (a === '--dry-run') opts.dryRun = true;
      else if (a === '--json') opts.json = true;
      else if (a === '--quiet') opts.quiet = true;
      else if (a === '--help' || a === '-h') opts.help = true;
      else if (a === '--version' || a === '-V') opts.cliVersion = true;
      else if (a === '--yes' || a === '-y') { /* non-interactive by default */ }
    } else if (a.startsWith('-')) {
      throw new Error(`未知选项：${a}`);
    } else {
      opts.positional.push(a);
    }
  }
  const commands = new Set(['install', 'download', 'info', 'assets']);
  if (opts.positional.length) {
    const cmd = opts.positional[0];
    if (!commands.has(cmd)) throw new Error(`未知命令：${cmd}`);
    opts.command = cmd;
  }
  return opts;
}

function say(text, opts) {
  if (!opts.json && !opts.quiet) process.stderr.write(text + '\n');
}

function emit(payload, opts) {
  process.stdout.write((opts.json ? JSON.stringify(payload) : payload.message || '') + '\n');
}

function fail(message, { code = 'FAIL', exit = EXIT.FAIL, opts, extra = {} } = {}) {
  const payload = { ok: false, error: { code, message }, ...extra };
  if (opts && opts.json) {
    process.stdout.write(JSON.stringify(payload) + '\n');
  } else {
    process.stderr.write(`✗ ${message}\n`);
  }
  process.exit(exit);
}

async function main() {
  let opts;
  try {
    opts = parseArgs(process.argv.slice(2));
  } catch (err) {
    process.stderr.write(`${err.message}\n${HELP}`);
    process.exit(EXIT.FAIL);
  }

  if (opts.help) { process.stdout.write(HELP); return; }
  if (opts.cliVersion) {
    if (opts.json) process.stdout.write(JSON.stringify({ ok: true, installer: '1.7.0', appRelease: manifest.VERSION }) + '\n');
    else process.stdout.write('deskbridge-installer 1.7.0 (DeskBridge ' + manifest.VERSION + ')\n');
    return;
  }

  const info = platformLib.detect();
  const repoSlug = config.repo(opts.repoOverride);
  const kind = platformLib.assetFor(info, { portable: opts.portable });
  const asset = kind ? manifest.assetName(opts.release, kind.kind) : null;
  const checksumAsset = manifest.assetName(opts.release, 'checksums');
  const url = asset ? `${config.releaseBase(repoSlug)}/download/v${opts.release}/${asset}` : null;
  const checksumsUrl = `${config.releaseBase(repoSlug)}/download/v${opts.release}/${checksumAsset}`;

  const base = {
    ok: false,
    command: opts.command,
    detected: { ...info, description: platformLib.describe(info) },
    release: opts.release,
    repository: repoSlug,
    asset,
    url,
    dryRun: opts.dryRun,
  };

  if (!info.supported && !info.emulated && opts.command !== 'assets') {
    fail(platformLib.unsupportedHint(info), {
      code: 'UNSUPPORTED_PLATFORM', exit: EXIT.UNSUPPORTED, opts, extra: base,
    });
  }

  if (opts.command === 'info') {
    const payload = {
      ...base, ok: true,
      plan: asset ? `下载 ${asset} 并${opts.command === 'download' ? '保存到本地' : '安装'}` : '当前平台无可用安装包',
      nextSteps: info.supported || info.emulated
        ? ['两端都升级到 ' + opts.release + ' 后再测试', 'macOS 需在系统设置 → 隐私与安全性 → 辅助功能中授权']
        : [platformLib.unsupportedHint(info)],
      message: [
        `系统：${platformLib.describe(info)}`,
        `仓库：${repoSlug}`,
        `版本：${opts.release}`,
        `资产：${asset || '无'}`,
        `地址：${url || '无'}`,
      ].join('\n'),
    };
    emit(payload, opts);
    return;
  }

  if (opts.command === 'assets') {
    const kinds = ['dmg', 'setup-exe', 'portable-exe', 'source', 'checksums'];
    const assets = kinds.map((k) => {
      const name = manifest.assetName(opts.release, k);
      return { kind: k, name, url: `${config.releaseBase(repoSlug)}/download/v${opts.release}/${name}` };
    });
    const payload = { ...base, ok: true, assets, message: assets.map((a) => a.url).join('\n') };
    emit(payload, opts);
    return;
  }

  if (!asset) {
    fail(platformLib.unsupportedHint(info), {
      code: 'NO_ASSET', exit: EXIT.UNSUPPORTED, opts, extra: base,
    });
  }

  say(`→ 系统：${platformLib.describe(info)}`, opts);
  say(`→ 版本：${opts.release}  资产：${asset}`, opts);

  if (opts.dryRun) {
    const payload = { ...base, ok: true, wouldDownload: url, message: `[dry-run] 将下载 ${url} 并安装` };
    emit(payload, opts);
    return;
  }

  let expected = opts.verify ? manifest.expectedSha256(opts.release, asset) : null;
  if (!expected && opts.verify) {
    say('→ 内置校验表无此版本，尝试从 Release 获取 SHA256SUMS', opts);
    try {
      const sumsText = await download.getText(checksumsUrl);
      expected = manifest.parseSha256Sums(sumsText).get(asset) || null;
      if (!expected) throw new Error('SHA256SUMS 中没有 ' + asset);
    } catch (err) {
      fail(`无法获取校验值：${err.message}`, { code: 'CHECKSUM_UNAVAILABLE', opts, extra: base });
    }
  }

  const destDir = opts.command === 'download' && opts.out ? path.resolve(opts.out) : config.downloadDir();
  const localPath = opts.file ? path.resolve(opts.file) : path.join(destDir, opts.release, asset);

  if (opts.file) {
    try { await fs.promises.access(localPath); }
    catch { fail(`本地文件不存在：${localPath}`, { code: 'FILE_NOT_FOUND', opts, extra: base }); }
    say(`→ 使用本地文件：${localPath}`, opts);
  } else {
    say(`→ 下载：${url}`, opts);
    try {
      await download.downloadFile(url, localPath, {
        sha256: expected,
        onProgress: (bytes, total) => {
          if (opts.quiet || opts.json) return;
          const pct = total ? Math.floor((bytes / total) * 100) : 0;
          process.stderr.write(`\r→ 下载中 ${pct}% (${(bytes / 1048576).toFixed(1)} MB)`);
        },
      });
      if (!opts.quiet && !opts.json) process.stderr.write('\n');
    } catch (err) {
      const code = err.code === 'CHECKSUM_MISMATCH' ? 'CHECKSUM_MISMATCH' : 'DOWNLOAD_FAILED';
      fail(`下载失败：${err.message}`, {
        code,
        exit: code === 'CHECKSUM_MISMATCH' ? EXIT.CHECKSUM : EXIT.NETWORK,
        opts,
        extra: { ...base, expectedSha256: expected },
      });
    }
  }

  // Verify local file when --file was supplied.
  if (opts.file && opts.verify && expected) {
    const crypto = require('node:crypto');
    const actual = crypto.createHash('sha256').update(await fs.promises.readFile(localPath)).digest('hex');
    if (actual !== expected.toLowerCase()) {
      fail(`SHA-256 不匹配：期望 ${expected}，实际 ${actual}`, {
        code: 'CHECKSUM_MISMATCH', exit: EXIT.CHECKSUM, opts, extra: base,
      });
    }
  }

  const realSha = require('node:crypto').createHash('sha256')
    .update(await fs.promises.readFile(localPath)).digest('hex');

  const common = {
    ...base, ok: true, localPath, sha256: realSha,
    verified: opts.verify && !!expected,
    expectedSha256: expected,
  };

  if (opts.command === 'download') {
    const payload = {
      ...common,
      nextSteps: ['两端都使用同一版本，先完全退出旧版'],
      message: `已下载 ${asset} → ${localPath}\nSHA-256 ${realSha}`,
    };
    emit(payload, opts);
    return;
  }

  let installResult;
  try {
    if (info.isMac) {
      installResult = await installer.installMacDMG(localPath, { installDir: opts.installDir });
    } else if (info.isWindows) {
      if (opts.setup) {
        // GUI wizard: hand off to the user, cannot be automated non-interactively.
        const spawned = installer.launchDetached(localPath);
        installResult = {
          installedPath: localPath,
          actions: [`已启动 Setup 向导（PID ${spawned || '未知'}），请在向导中点击「确定」完成安装`],
          warnings: ['Setup 向导需要 GUI 点击，Agent 无法自动完成最后一步；默认使用 --portable 可全自动'],
        };
      } else {
        installResult = await installer.installWindowsPortable(localPath, { autostart: opts.autostart });
        if (installResult.warnings.length === 0) installResult.warnings.push('未配置防火墙规则：如需局域网发现，请允许专用网络的 47890-47892 端口');
      }
    }
  } catch (err) {
    fail(`安装失败：${err.message}`, { code: 'INSTALL_FAILED', opts, extra: { ...common, partial: true } });
  }

  let launchedPid = null;
  if (opts.launch && installResult.installedPath) {
    try {
      launchedPid = installer.launchDetached(installResult.installedPath);
    } catch (err) {
      installResult.warnings.push(`自动启动失败：${err.message}`);
    }
  }

  const nextSteps = [
    '在另一台电脑上也运行同一命令（两端同为 ' + opts.release + '）',
    'Windows：把共用屏设为主显示器，开启 DDC/CI；Windows 接 DP，Mac 接 HDMI',
    'macOS：系统设置 → 隐私与安全性 → 辅助功能，确认 DeskBridge 已授权',
    '两端接入同一可信局域网；协议未认证未加密，勿暴露到公网',
  ];

  const payload = {
    ...common,
    install: installResult,
    launchedPid,
    nextSteps,
    message: [
      `✓ 已安装 DeskBridge ${opts.release}`,
      ...installResult.actions.map((a) => '  - ' + a),
      ...installResult.warnings.map((w) => '  ! ' + w),
      '',
      '下一步：',
      ...nextSteps.map((s, i) => `  ${i + 1}. ${s}`),
    ].join('\n'),
  };
  emit(payload, opts);
}

main().catch((err) => {
  process.stderr.write(`未处理错误：${err.stack || err.message}\n`);
  process.exit(EXIT.FAIL);
});
