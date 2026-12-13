'use strict';

const os = require('node:os');

// DeskBridge ships a macOS arm64 DMG and two Windows x64 executables.
// No Linux build exists: Linux cannot host either endpoint of the pair.
const SUPPORTED = new Set(['darwin-arm64', 'win32-x64']);

function detect(override = {}) {
  const platform = override.platform || os.platform();
  const arch = override.arch || os.arch();
  const id = `${platform}-${arch}`;

  return {
    platform,
    arch,
    id,
    supported: SUPPORTED.has(id),
    isMac: platform === 'darwin',
    isWindows: platform === 'win32',
    hostname: os.hostname(),
    // Windows ARM64 can run x64 binaries through emulation; flag it, allow it.
    emulated: id === 'win32-arm64',
  };
}

function describe(info) {
  const names = {
    'darwin-arm64': 'macOS 14+ Apple Silicon (arm64)',
    'darwin-x64': 'macOS Intel (x64) — 暂无官方构建',
    'win32-x64': 'Windows x64',
    'win32-arm64': 'Windows ARM64（通过 x64 模拟运行）',
  };
  return names[info.id] || `${info.platform}/${info.arch}`;
}

function assetFor(platformInfo, { portable = false } = {}) {
  if (platformInfo.isMac && platformInfo.arch === 'arm64') {
    return { kind: 'dmg', name: 'mac' };
  }
  if (platformInfo.isWindows) {
    return { kind: portable ? 'portable-exe' : 'setup-exe', name: 'win' };
  }
  return null;
}

function unsupportedHint(info) {
  if (info.id === 'darwin-x64') {
    return 'Intel Mac 暂无 DMG。请用源码自建：bash mac/build-app.sh，或改用 Apple Silicon 机器。';
  }
  if (info.isMac) {
    return '仅支持 Apple Silicon Mac。当前架构：' + info.arch;
  }
  if (info.platform === 'linux') {
    return 'DeskBridge 是 Mac + Windows 双端协同工具，没有 Linux 端。请在 Mac 与 Windows 上分别安装。';
  }
  return `不支持的平台：${info.platform}/${info.arch}`;
}

module.exports = { detect, describe, assetFor, unsupportedHint, SUPPORTED };
