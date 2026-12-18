'use strict';
// Tailscale helpers: list the machines on the tailnet (via the local `tailscale` CLI)
// and find this machine's Tailscale IPv4 address.

const { execFile } = require('child_process');
const fs = require('fs');

const DEFAULT_PORT = 47810;

function candidateBins(platform = process.platform, env = process.env) {
  const list = [];
  if (env.BACKROOM_TAILSCALE_BIN) list.push(env.BACKROOM_TAILSCALE_BIN);
  if (platform === 'win32') {
    list.push('C:\\Program Files\\Tailscale\\tailscale.exe', 'C:\\Program Files (x86)\\Tailscale\\tailscale.exe', 'tailscale');
  } else if (platform === 'darwin') {
    list.push('/Applications/Tailscale.app/Contents/MacOS/Tailscale', '/usr/local/bin/tailscale', '/opt/homebrew/bin/tailscale', 'tailscale');
  } else {
    list.push('tailscale');
  }
  return list;
}

function ipv4Of(addrs) {
  const list = Array.isArray(addrs) ? addrs : [];
  return list.find((a) => /^100\.\d+\.\d+\.\d+$/.test(String(a))) || list.find((a) => /^\d+\.\d+\.\d+\.\d+$/.test(String(a))) || '';
}

function cleanName(node) {
  const h = (node && node.HostName) || '';
  if (h) return String(h);
  const dns = String((node && node.DNSName) || '');
  return dns.split('.')[0] || '';
}

// Parse `tailscale status --json` into { self, peers }. Missing or malformed input yields null.
function parseStatus(obj) {
  if (!obj || typeof obj !== 'object' || !obj.Self) return null;
  const self = {
    name: cleanName(obj.Self),
    dnsName: String(obj.Self.DNSName || '').replace(/\.$/, ''),
    os: String(obj.Self.OS || ''),
    ip: ipv4Of(obj.Self.TailscaleIPs),
  };
  const peersObj = obj.Peer && typeof obj.Peer === 'object' ? obj.Peer : {};
  const peers = Object.values(peersObj)
    .filter((p) => p && typeof p === 'object')
    .map((p) => ({
      id: ipv4Of(p.TailscaleIPs),
      name: cleanName(p),
      dnsName: String(p.DNSName || '').replace(/\.$/, ''),
      os: String(p.OS || ''),
      ip: ipv4Of(p.TailscaleIPs),
      online: !!p.Online,
    }))
    .filter((p) => p.ip);
  return { self, peers };
}

function execFileText(file, args, timeoutMs) {
  return new Promise((resolve, reject) => {
    execFile(file, args, { timeout: timeoutMs, maxBuffer: 4 * 1024 * 1024, windowsHide: true }, (err, stdout) => {
      if (err) reject(err);
      else resolve(String(stdout || ''));
    });
  });
}

async function runTailscale(args, { platform = process.platform, env = process.env, timeoutMs = 4000, run = execFileText } = {}) {
  let lastErr = null;
  for (const bin of candidateBins(platform, env)) {
    // Skip absolute paths that do not exist instead of spawning a failing process.
    if ((bin.includes('/') || bin.includes('\\')) && !fs.existsSync(bin)) continue;
    try {
      return await run(bin, args, timeoutMs);
    } catch (err) {
      lastErr = err;
    }
  }
  throw lastErr || new Error('tailscale is not installed');
}

async function getStatus(opts = {}) {
  try {
    const text = await runTailscale(['status', '--json'], opts);
    const parsed = parseStatus(JSON.parse(text));
    if (!parsed) return { self: null, peers: [], error: 'Tailscale returned no status' };
    return { ...parsed, error: null };
  } catch (err) {
    return { self: null, peers: [], error: err && err.message ? err.message : 'Tailscale is not available' };
  }
}

module.exports = { DEFAULT_PORT, parseStatus, ipv4Of, candidateBins, runTailscale, getStatus };
