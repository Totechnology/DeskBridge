'use strict';

const path = require('node:path');

// The only place that knows where releases live. Override with
// DESKBRIDGE_REPO=owner/name when publishing under a different account.
function repo(override) {
  if (override) return normalizeRepo(override);
  if (process.env.DESKBRIDGE_REPO) return normalizeRepo(process.env.DESKBRIDGE_REPO);
  return 'Totechnology/DeskBridge';
}

function normalizeRepo(value) {
  let v = String(value).trim();
  v = v.replace(/^git\+/, '').replace(/\.git$/, '');
  const m = v.match(/github\.com[:/](.+?\/.+?)$/i);
  if (m) v = m[1];
  if (!/^[^/\s]+\/[^/\s]+$/.test(v)) {
    throw new Error(`仓库格式应为 owner/name，收到：${value}`);
  }
  return v;
}

function releaseBase(repoSlug) {
  return `https://github.com/${repoSlug}/releases`;
}

function downloadDir() {
  const base = process.env.XDG_CACHE_HOME || path.join(require('node:os').homedir(), '.cache');
  return path.join(base, 'deskbridge-installer');
}

module.exports = { repo, normalizeRepo, releaseBase, downloadDir };
