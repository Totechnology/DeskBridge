'use strict';

const path = require('node:path');

const VERSION = '1.7.0';

// Known-good SHA-256 values from the verified build for each release.
// For versions not in this table the installer fetches SHA256SUMS from the
// GitHub Release itself, so bumping the version never breaks verification.
const KNOWN = {
  '1.7.0': {
    'DeskBridge-1.7.0-arm64.dmg': 'b657ceee58cc5e7abdc55a45551efe6106e3adaa807c4731ae9ec3e8fcd7f197',
    'DeskBridgeWin-Setup-1.7.0.exe': '3566fbdab42466ac1a450abf0e64d0b0a5c53dabcd6b5118aa2161985b667f65',
    'DeskBridgeWin-1.7.0.exe': '27637da6abf5f5f3bc54112fa2048de1b463bda7865c182d9fe0789076869f47',
  },
  '1.6.3': {
    'DeskBridge-1.6.3-arm64.dmg': '834eba3ab5d7017fa5b03fa1b00d45629673681feb6c45577f73300becc5a9fc',
    'DeskBridgeWin-Setup-1.6.3.exe': '61c88b331df0c70958dc633228f57a3a962def95fe6bfdfd93ea8b406ab55022',
    'DeskBridgeWin-1.6.3.exe': '63ea86e5eba3666be26af7259d8fbdf6747dc95e9e74613eda22c11277262d1a',
  },
  '1.6.2': {
    'DeskBridge-1.6.2-arm64.dmg': 'd05b08a53a9df62c429ca847dc363d27779440d684970603c69d2fb4261cd7ac',
    'DeskBridgeWin-Setup-1.6.2.exe': 'ea160a09fa30e850a3e8ae488716ec072ad41a7cab535288057ceec709104e06',
    'DeskBridgeWin-1.6.2.exe': '3e5b08aaf4307da1db2d5d2d9cec6840360a724bd2b4a441aa31603fbd02123d',
  },
  '1.6.1': {
    'DeskBridge-1.6.1-arm64.dmg': '7255254c037577f2329ffa4e8b038ee3649d7e9414e36494bf9bf882a281c816',
    'DeskBridgeWin-Setup-1.6.1.exe': '047e564c89e906eff248b70500f37c12181449047aa249cb23d8007edc771878',
    'DeskBridgeWin-1.6.1.exe': 'b556d82235afc6b4e381b912796366ce55f585b11d224f0ca9aa2ae96b094e6a',
  },
  '1.6.0': {
    'DeskBridge-1.6.0-arm64.dmg': 'c659c04e3b5276e4b9893f4fd48d1ce7bf587de67836332e2f3ce53920261e22',
    'DeskBridgeWin-Setup-1.6.0.exe': '80f8a33d0314d9e9d6e414525164e7fbd35a9ef4e7e388689d6c0d78b7687b4d',
    'DeskBridgeWin-1.6.0.exe': '15d7f75927494812787d2cb4f9f5dfa72a6d46a0479de96704afcad6089855a2',
    'DeskBridge-1.6.0-source.zip': '557d3d04e86b7a76b8197c7aaade1df7357231665b1c248c8d3e72338df4e8ab',
    'SHA256SUMS': '03d38554df513707eca46112d8efa0a67764d714d12572772204519454e241b8',
  },
};

function assetName(version, kind) {
  const table = {
    dmg: `DeskBridge-${version}-arm64.dmg`,
    'setup-exe': `DeskBridgeWin-Setup-${version}.exe`,
    'portable-exe': `DeskBridgeWin-${version}.exe`,
    source: `DeskBridge-${version}-source.zip`,
    checksums: 'SHA256SUMS',
  };
  if (!table[kind]) throw new Error(`未知的资产类型：${kind}`);
  return table[kind];
}

function expectedSha256(version, name) {
  const table = KNOWN[version];
  if (table && table[name]) return table[name];
  return null; // caller falls back to the release's SHA256SUMS
}

function latestKnownVersion() {
  return VERSION;
}

function parseSha256Sums(text) {
  const out = new Map();
  for (const line of String(text).split(/\r?\n/)) {
    const m = line.trim().match(/^([0-9a-fA-F]{64})\s+\*?(.+)$/);
    if (m) out.set(path.basename(m[2].trim()), m[1].toLowerCase());
  }
  return out;
}

module.exports = { VERSION, KNOWN, assetName, expectedSha256, latestKnownVersion, parseSha256Sums };
