'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const platform = require('../lib/platform');
const manifest = require('../lib/manifest');
const config = require('../lib/config');

test('platform detection maps supported targets', () => {
  assert.equal(platform.detect({ platform: 'darwin', arch: 'arm64' }).supported, true);
  assert.equal(platform.detect({ platform: 'win32', arch: 'x64' }).supported, true);
  assert.equal(platform.detect({ platform: 'darwin', arch: 'x64' }).supported, false);
  assert.equal(platform.detect({ platform: 'linux', arch: 'x64' }).supported, false);
  assert.equal(platform.detect({ platform: 'win32', arch: 'arm64' }).emulated, true);
});

test('assetFor picks the right release asset', () => {
  const mac = platform.detect({ platform: 'darwin', arch: 'arm64' });
  const win = platform.detect({ platform: 'win32', arch: 'x64' });
  assert.equal(platform.assetFor(mac).kind, 'dmg');
  assert.equal(platform.assetFor(win).kind, 'setup-exe');
  assert.equal(platform.assetFor(win, { portable: true }).kind, 'portable-exe');
  assert.equal(platform.assetFor(platform.detect({ platform: 'linux', arch: 'x64' })), null);
});

test('asset names match the built release files', () => {
  const v = '1.6.0';
  assert.equal(manifest.assetName(v, 'dmg'), 'DeskBridge-1.6.0-arm64.dmg');
  assert.equal(manifest.assetName(v, 'setup-exe'), 'DeskBridgeWin-Setup-1.6.0.exe');
  assert.equal(manifest.assetName(v, 'portable-exe'), 'DeskBridgeWin-1.6.0.exe');
  assert.equal(manifest.expectedSha256(v, 'DeskBridge-1.6.0-arm64.dmg'),
    'c659c04e3b5276e4b9893f4fd48d1ce7bf587de67836332e2f3ce53920261e22');
  assert.equal(manifest.expectedSha256('9.9.9', 'anything.dmg'), null);
});

test('parseSha256Sums handles BSD and GNU formats', () => {
  const text = [
    'c659c04e3b5276e4b9893f4fd48d1ce7bf587de67836332e2f3ce53920261e22  DeskBridge-1.6.0-arm64.dmg',
    '80f8a33d0314d9e9d6e414525164e7fbd35a9ef4e7e388689d6c0d78b7687b4d *DeskBridgeWin-Setup-1.6.0.exe',
  ].join('\n');
  const map = manifest.parseSha256Sums(text);
  assert.equal(map.get('DeskBridge-1.6.0-arm64.dmg'),
    'c659c04e3b5276e4b9893f4fd48d1ce7bf587de67836332e2f3ce53920261e22');
  assert.equal(map.get('DeskBridgeWin-Setup-1.6.0.exe'),
    '80f8a33d0314d9e9d6e414525164e7fbd35a9ef4e7e388689d6c0d78b7687b4d');
});

test('repo normalization accepts URL and owner/name forms', () => {
  assert.equal(config.normalizeRepo('https://github.com/acme/DeskBridge.git'), 'acme/DeskBridge');
  assert.equal(config.normalizeRepo('git@github.com:acme/DeskBridge.git'), 'acme/DeskBridge');
  assert.equal(config.normalizeRepo('acme/DeskBridge'), 'acme/DeskBridge');
  assert.throws(() => config.normalizeRepo('bad'), /owner\/name/);
});

test('1.6.3 ships pinned installer digests for both platforms', () => {
  assert.equal(manifest.VERSION, '1.6.3');
  for (const kind of ['dmg', 'setup-exe', 'portable-exe']) {
    const name = manifest.assetName(manifest.VERSION, kind);
    assert.match(manifest.expectedSha256(manifest.VERSION, name), /^[a-f0-9]{64}$/);
  }
});
