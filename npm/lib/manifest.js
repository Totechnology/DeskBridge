'use strict';

const path = require('node:path');

const VERSION = '1.6.0';

// Known-good SHA-256 values from release/1.6.0/verified/SHA256SUMS.
// For versions not in this table the installer fetches SHA256SUMS from the
// GitHub Release itself, so bumping the version never breaks verification.
const KNOWN = {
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
