'use strict';

const fs = require('node:fs');
const fsp = require('node:fs/promises');
const https = require('node:https');
const http = require('node:http');
const path = require('node:path');
const crypto = require('node:crypto');

const MAX_REDIRECTS = 5;

function pickProxy(url) {
  const u = new URL(url);
  const env = u.protocol === 'https:'
    ? (process.env.HTTPS_PROXY || process.env.https_proxy)
    : (process.env.HTTP_PROXY || process.env.http_proxy);
  const noProxy = process.env.NO_PROXY || process.env.no_proxy || '';
  if (env && noProxy.split(',').some((p) => p.trim() && (u.hostname === p.trim() || u.hostname.endsWith('.' + p.trim().replace(/^\./, ''))))) {
    return null;
  }
  return env || null;
}

function requestOnce(url, { method = 'GET', headers = {}, timeout = 120000 } = {}) {
  return new Promise((resolve, reject) => {
    const target = new URL(url);
    const proxy = pickProxy(url);
    const doRequest = (opts, cb) => {
      const mod = opts.protocol === 'http:' ? http : https;
      const req = mod.request(opts, cb);
      req.setTimeout(timeout, () => req.destroy(new Error(`请求超时：${url}`)));
      req.on('error', reject);
      req.end();
      return req;
    };

    if (!proxy) {
      const opts = {
        protocol: target.protocol,
        hostname: target.hostname,
        port: target.port || undefined,
        method,
        path: target.pathname + target.search,
        headers: { 'User-Agent': 'deskbridge-npm-installer/1.6.3', ...headers },
      };
      doRequest(opts, resolve);
      return;
    }

    // Minimal HTTPS CONNECT tunnel. Works with standard HTTP proxies without
    // pulling in a third-party agent package (keeps npx cold-start fast).
    const p = new URL(proxy);
    const connectReq = http.request({
      host: p.hostname,
      port: p.port || 80,
      method: 'CONNECT',
      path: `${target.hostname}:${target.port || 443}`,
      headers: { Host: `${target.hostname}:${target.port || 443}` },
    });
    connectReq.setTimeout(timeout, () => connectReq.destroy(new Error('代理连接超时')));
    connectReq.on('error', reject);
    connectReq.on('connect', (res, socket) => {
      if (res.statusCode !== 200) {
        socket.destroy();
        reject(new Error(`代理 CONNECT 失败：HTTP ${res.statusCode}`));
        return;
      }
      const opts = {
        socket,
        agent: false,
        protocol: target.protocol,
        hostname: target.hostname,
        port: target.port || 443,
        method,
        path: target.pathname + target.search,
        headers: { 'User-Agent': 'deskbridge-npm-installer/1.6.3', ...headers },
      };
      doRequest(opts, resolve);
    });
    connectReq.end();
  });
}

async function getWithRedirects(url, options = {}, hops = 0) {
  const res = await requestOnce(url, options);
  if ([301, 302, 303, 307, 308].includes(res.statusCode) && res.headers.location) {
    res.resume();
    if (hops >= MAX_REDIRECTS) throw new Error('重定向次数过多');
    const next = new URL(res.headers.location, url).toString();
    return getWithRedirects(next, options, hops + 1);
  }
  return res;
}

async function getText(url, options = {}) {
  const res = await getWithRedirects(url, options);
  if (res.statusCode < 200 || res.statusCode >= 300) {
    res.resume();
    throw new Error(`HTTP ${res.statusCode}：${url}`);
  }
  const chunks = [];
  for await (const chunk of res) chunks.push(chunk);
  return Buffer.concat(chunks).toString('utf8');
}

async function downloadFile(url, dest, { sha256, timeout = 120000, retries = 2, onProgress } = {}) {
  await fsp.mkdir(path.dirname(dest), { recursive: true });
  let lastError;

  for (let attempt = 0; attempt <= retries; attempt++) {
    const tmp = `${dest}.part`;
    const hash = crypto.createHash('sha256');
    let bytes = 0;
    try {
      const res = await getWithRedirects(url, { timeout });
      if (res.statusCode < 200 || res.statusCode >= 300) {
        res.resume();
        throw new Error(`HTTP ${res.statusCode}：${url}`);
      }
      const total = Number(res.headers['content-length']) || 0;
      const out = fs.createWriteStream(tmp, { mode: 0o755 });
      await new Promise((resolve, reject) => {
        res.on('data', (chunk) => {
          hash.update(chunk);
          bytes += chunk.length;
          if (onProgress) onProgress(bytes, total);
        });
        res.on('error', reject);
        out.on('error', reject);
        out.on('finish', resolve);
        res.pipe(out);
      });
      const digest = hash.digest('hex');
      if (sha256 && digest !== sha256.toLowerCase()) {
        throw Object.assign(new Error(`SHA-256 不匹配：期望 ${sha256}，实际 ${digest}`), { code: 'CHECKSUM_MISMATCH' });
      }
      await fsp.rename(tmp, dest);
      return { path: dest, bytes, sha256: digest };
    } catch (err) {
      lastError = err;
      await fsp.rm(tmp, { force: true }).catch(() => {});
      if (err.code === 'CHECKSUM_MISMATCH') throw err; // never retry a bad payload
      if (attempt < retries) await new Promise((r) => setTimeout(r, 800 * (attempt + 1)));
    }
  }
  throw lastError;
}

module.exports = { getText, downloadFile };
