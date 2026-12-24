#!/usr/bin/env node
'use strict';

/**
 * Runtime BuildPlan consistency, MoonBit replacement provenance, bootstrap,
 * static SDK external-consumer link proof, and differential verification runner
 * for nodecute.
 *
 * Works both inside a standalone built `node` executable and inside an
 * embedded static `libnode.a` host (such as Node.js `embedtest`).
 *
 * Status taxonomy (strict):
 *   - PASS: verified active capability, provenance, external link, or differential parity
 *   - EXCLUDED: verified absent builtin / disabled codec matching BuildPlan
 *   - FAIL: mismatch, missing provenance, unexpected load, invalid plan, or drift
 *   - SKIPPED: check explicitly not applicable to this invocation mode
 */

const assert = require('node:assert/strict');
let nodeCrypto = null;
try {
  nodeCrypto = require('node:crypto');
} catch {
  nodeCrypto = null;
}
const fs = require('node:fs');
const Module = require('node:module');
const path = require('node:path');

const PINNED_UPSTREAM_TAG = 'v26.15.0';
const PINNED_UPSTREAM_COMMIT = 'd818f1a89471e73fe9d139b743784b7a9d24224c';

// Complete closed registry of nodecute v26.15.0 capabilities (mirrors core/capability/capability.mbt).
const KNOWN_CAPABILITIES = {
  core: { mandatory: true, requiredDeps: [], flag: null, patch: null },
  filesystem: { mandatory: true, requiredDeps: ['core'], flag: null, patch: null },
  networking: { mandatory: false, requiredDeps: ['core', 'dns'], flag: null, patch: null },
  dns: { mandatory: false, requiredDeps: ['core'], flag: null, patch: null },
  http: { mandatory: false, requiredDeps: ['core', 'networking'], flag: null, patch: null },
  http2: { mandatory: false, requiredDeps: ['core', 'networking', 'http', 'crypto', 'tls'], flag: null, patch: null },
  crypto: { mandatory: false, requiredDeps: ['core'], flag: '--without-ssl', patch: null },
  tls: { mandatory: false, requiredDeps: ['core', 'networking', 'crypto', 'http'], flag: '--without-ssl', patch: null },
  compression: { mandatory: false, requiredDeps: ['core'], flag: null, patch: null },
  brotli: { mandatory: false, requiredDeps: ['core', 'compression'], flag: '--without-brotli', patch: 'patches/v26.15.0/0003-without-zstd-brotli.patch' },
  zstd: { mandatory: false, requiredDeps: ['core', 'compression'], flag: '--without-zstd', patch: 'patches/v26.15.0/0003-without-zstd-brotli.patch' },
  workers: { mandatory: false, requiredDeps: ['core'], flag: null, patch: null },
  subprocess: { mandatory: false, requiredDeps: ['core'], flag: null, patch: null },
  inspector: { mandatory: false, requiredDeps: ['core', 'crypto'], flag: '--without-inspector', patch: null },
  intl: { mandatory: false, requiredDeps: ['core'], flag: '--without-intl', patch: null },
  sqlite: { mandatory: false, requiredDeps: ['core'], flag: '--without-sqlite', patch: null },
  ffi: { mandatory: false, requiredDeps: ['core'], flag: '--without-ffi', patch: null },
  amaro: { mandatory: false, requiredDeps: ['core'], flag: '--without-amaro', patch: null },
  sea: { mandatory: false, requiredDeps: ['core', 'lief'], flag: '--disable-single-executable-application', patch: null },
  lief: { mandatory: false, requiredDeps: ['core'], flag: '--without-lief', patch: null },
  npm: { mandatory: false, requiredDeps: ['core'], flag: '--without-npm', patch: null },
  snapshot: { mandatory: false, requiredDeps: ['core'], flag: '--without-node-snapshot', patch: null },
  code_cache: { mandatory: false, requiredDeps: ['core'], flag: '--without-node-code-cache', patch: null },
  wasi: { mandatory: false, requiredDeps: ['core'], flag: '--without-wasi', patch: 'patches/v26.15.0/0001-without-wasi.patch' },
};

const KNOWN_REPLACEMENTS = {
  diagnostics_channel: { upstream_path: 'lib/diagnostics_channel.js', moonbit_package: 'modules/diagnostics_channel', artifact_path: 'dist/modules/diagnostics_channel.js', capability: 'core' },
  path: { upstream_path: 'lib/path.js', moonbit_package: 'modules/path', artifact_path: 'dist/modules/path.js', capability: 'core' },
  punycode: { upstream_path: 'lib/punycode.js', moonbit_package: 'modules/punycode', artifact_path: 'dist/modules/punycode.js', capability: 'core' },
  querystring: { upstream_path: 'lib/querystring.js', moonbit_package: 'modules/querystring', artifact_path: 'dist/modules/querystring.js', capability: 'core' },
  string_decoder: { upstream_path: 'lib/string_decoder.js', moonbit_package: 'modules/string_decoder', artifact_path: 'dist/modules/string_decoder.js', capability: 'core' },
};

const REQUIRED_PLAN_KEYS = [
  'lockfile_version',
  'profile',
  'target',
  'build_mode',
  'upstream_tag',
  'upstream_commit',
  'configure_flags',
  'patches',
  'js2c_excludes',
  'moonbit_replacements',
  'included_capabilities',
  'excluded_capabilities',
  'implicitly_excluded_capabilities',
  'export_policy',
  'gc_sections',
  'lto',
  'compile_flags',
  'link_flags',
  'strip_binary',
];

const REQUIRED_DIFF_SECTIONS = [
  'punycode',
  'querystring',
  'pathPosix',
  'pathWin32',
  'stringDecoder',
  'diagnosticsChannel',
];

// Authoritative mapping from nodecute capability IDs to Node.js v26.15.0
// user-facing builtin module IDs.
const CAPABILITY_BUILTINS = {
  core: [
    'assert',
    'buffer',
    'diagnostics_channel',
    'events',
    'module',
    'os',
    'path',
    'punycode',
    'querystring',
    'stream',
    'string_decoder',
    'timers',
    'url',
    'util',
    'vm',
  ],
  filesystem: ['fs', 'fs/promises'],
  networking: ['net', 'dgram'],
  dns: ['dns', 'dns/promises'],
  http: ['http'],
  subprocess: ['child_process'],
  workers: ['worker_threads'],
  compression: ['zlib'],
  crypto: ['crypto'],
  tls: ['tls', 'https'],
  http2: ['http2'],
  inspector: ['inspector', 'inspector/promises'],
  wasi: ['wasi'],
  sqlite: ['sqlite'],
  ffi: ['ffi'],
};

const ZERO_SHA40 = '0'.repeat(40);
const VALID_TARGET_OS = new Set(['linux', 'darwin']);
const VALID_TARGET_ARCH = new Set(['amd64', 'x64', 'arm64', 'aarch64']);

// Mirror of core/capability/capability.mbt `js_modules` for strict js2c_excludes checks.
const CAPABILITY_JS_MODULES = {
  core: ['internal/bootstrap/node', 'internal/bootstrap/realm', 'buffer', 'events', 'stream', 'timers', 'url', 'module', 'path', 'util'],
  filesystem: ['fs', 'fs/promises'],
  networking: ['net', 'dgram'],
  dns: ['dns', 'dns/promises'],
  http: ['http', '_http_client', '_http_server', '_http_agent', '_http_common', '_http_incoming', '_http_outgoing'],
  http2: ['http2', 'internal/http2/core', 'internal/http2/compat', 'internal/http2/util'],
  crypto: ['crypto', 'crypto/promises'],
  tls: ['tls', 'https', '_tls_common', '_tls_wrap'],
  compression: ['zlib', 'zlib/iter'],
  workers: ['worker_threads'],
  subprocess: ['child_process'],
  inspector: ['inspector', 'inspector/promises'],
  sqlite: ['sqlite'],
  ffi: ['ffi'],
  sea: ['sea'],
  wasi: ['wasi'],
};

// Map excluded capabilities to their expected node_javascript.cc raw symbol names.
const EXCLUDED_JS2C_SYMBOLS = {
  wasi: ['wasi_raw'],
  sqlite: ['sqlite_raw'],
  ffi: ['ffi_raw'],
  inspector: ['inspector_raw'],
  crypto: ['crypto_raw'],
  tls: ['tls_raw', 'https_raw'],
  http2: ['http2_raw'],
};

const EXCLUDED_JS2C_FILE_IDS = {
  wasi_raw: 'wasi',
  sqlite_raw: 'sqlite',
  ffi_raw: 'ffi',
  inspector_raw: 'inspector',
  crypto_raw: 'crypto',
  tls_raw: 'tls',
  https_raw: 'https',
  http2_raw: 'http2',
};

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v);
}

function isLowerHex(s, len) {
  return typeof s === 'string' && s.length === len && /^[0-9a-f]+$/.test(s);
}

function isValidNonZeroHex(s, len) {
  return isLowerHex(s, len) && s !== '0'.repeat(len);
}

function hasBuiltinModule(id) {
  const list = Module.builtinModules;
  return list.includes(id) || list.includes('node:' + id);
}

const SHA256_K = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]);

function sha256Js(input) {
  const bytes = Buffer.isBuffer(input) ? input : Buffer.from(input);
  const len = bytes.length;
  const totalLen = Math.ceil((len + 9) / 64) * 64;
  const padded = new Uint8Array(totalLen);
  padded.set(bytes);
  padded[len] = 0x80;
  const bitLenHi = Math.floor(len / 0x20000000);
  const bitLenLo = (len << 3) >>> 0;
  const view = new DataView(padded.buffer);
  view.setUint32(totalLen - 8, bitLenHi, false);
  view.setUint32(totalLen - 4, bitLenLo, false);

  let h0 = 0x6a09e667;
  let h1 = 0xbb67ae85;
  let h2 = 0x3c6ef372;
  let h3 = 0xa54ff53a;
  let h4 = 0x510e527f;
  let h5 = 0x9b05688c;
  let h6 = 0x1f83d9ab;
  let h7 = 0x5be0cd19;

  const w = new Uint32Array(64);
  for (let offset = 0; offset < totalLen; offset += 64) {
    for (let i = 0; i < 16; i++) {
      w[i] = view.getUint32(offset + i * 4, false);
    }
    for (let i = 16; i < 64; i++) {
      const s0 =
        ((w[i - 15] >>> 7) | (w[i - 15] << 25)) ^
        ((w[i - 15] >>> 18) | (w[i - 15] << 14)) ^
        (w[i - 15] >>> 3);
      const s1 =
        ((w[i - 2] >>> 17) | (w[i - 2] << 15)) ^
        ((w[i - 2] >>> 19) | (w[i - 2] << 13)) ^
        (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
    }
    let a = h0;
    let b = h1;
    let c = h2;
    let d = h3;
    let e = h4;
    let f = h5;
    let g = h6;
    let h = h7;
    for (let i = 0; i < 64; i++) {
      const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
      const ch = (e & f) ^ (~e & g);
      const temp1 = (h + S1 + ch + SHA256_K[i] + w[i]) >>> 0;
      const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
      const maj = (a & b) ^ (a & c) ^ (b & c);
      const temp2 = (S0 + maj) >>> 0;
      h = g;
      g = f;
      f = e;
      e = (d + temp1) >>> 0;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) >>> 0;
    }
    h0 = (h0 + a) >>> 0;
    h1 = (h1 + b) >>> 0;
    h2 = (h2 + c) >>> 0;
    h3 = (h3 + d) >>> 0;
    h4 = (h4 + e) >>> 0;
    h5 = (h5 + f) >>> 0;
    h6 = (h6 + g) >>> 0;
    h7 = (h7 + h) >>> 0;
  }
  return [h0, h1, h2, h3, h4, h5, h6, h7]
    .map((x) => x.toString(16).padStart(8, '0'))
    .join('');
}

function sha256Hex(buf) {
  if (nodeCrypto) {
    return nodeCrypto.createHash('sha256').update(buf).digest('hex');
  }
  return sha256Js(buf);
}

function sha256File(filePath) {
  const buf = fs.readFileSync(filePath);
  return {
    sha256: sha256Hex(buf),
    bytes: buf.length,
  };
}

function hasValidExecutableMagic(buf) {
  if (!buf || buf.length < 4) return false;
  // ELF: 0x7f 'E' 'L' 'F'
  if (buf[0] === 0x7f && buf[1] === 0x45 && buf[2] === 0x4c && buf[3] === 0x46) return true;
  // Mach-O (32/64/fat)
  const magic = buf.readUInt32BE(0);
  if (
    magic === 0xfeedface ||
    magic === 0xcefaedfe ||
    magic === 0xfeedfacf ||
    magic === 0xcffaedfe ||
    magic === 0xcafebabe ||
    magic === 0xbebafeca
  ) {
    return true;
  }
  return false;
}

function hasValidArchiveMagic(buf) {
  if (!buf || buf.length < 8) return false;
  return buf.subarray(0, 8).toString('ascii') === '!<arch>\n';
}

function validateStringArray(val, fieldName, errors) {
  if (!Array.isArray(val)) {
    errors.push(`field '${fieldName}' must be an array of strings`);
    return [];
  }
  const seen = new Set();
  for (let i = 0; i < val.length; i++) {
    const item = val[i];
    if (typeof item !== 'string' || item.length === 0) {
      errors.push(`field '${fieldName}[${i}]' must be a non-empty string`);
    } else if (seen.has(item)) {
      errors.push(`duplicate entry '${item}' in '${fieldName}'`);
    } else {
      seen.add(item);
    }
  }
  return val;
}

function parseTargetTriple(target) {
  if (typeof target !== 'string' || target.length === 0) {
    return { ok: false, error: "field 'target' must be a non-empty string" };
  }
  const parts = target.split('-');
  if (parts.length !== 2) {
    return { ok: false, error: `invalid target triple '${target}' (expected '<os>-<arch>')` };
  }
  const [os, rawArch] = parts;
  if (!VALID_TARGET_OS.has(os)) {
    return { ok: false, error: `unsupported target os '${os}' in target '${target}'` };
  }
  if (!VALID_TARGET_ARCH.has(rawArch)) {
    return { ok: false, error: `unsupported target arch '${rawArch}' in target '${target}'` };
  }
  return { ok: true, os, rawArch, arch: normalizeArch(rawArch) };
}

function isSafeRelativePosixPath(rel) {
  if (typeof rel !== 'string' || rel.length === 0) return false;
  if (rel.startsWith('/') || rel.endsWith('/') || rel.includes('\\') || rel.includes('\0')) {
    return false;
  }
  if (/^[A-Za-z]:/.test(rel)) return false;
  const parts = rel.split('/');
  for (const part of parts) {
    if (part === '' || part === '.' || part === '..') return false;
  }
  return true;
}

function isPathInsideRoot(rootDir, absPath) {
  const rel = path.relative(path.resolve(rootDir), path.resolve(absPath));
  return rel !== '' && !rel.startsWith('..') && !path.isAbsolute(rel);
}

function containsAbsoluteBuildPath(token) {
  if (typeof token !== 'string' || token.length === 0) return false;
  if (token.startsWith('/') || /^[A-Za-z]:[\\/]/.test(token)) return true;
  if (/(?:^|[=,:])(?:\/|[A-Za-z]:[\\/])/.test(token)) return true;
  if (/^-(?:I|L|isystem|iquote|idirafter|sysroot|rpath)\//.test(token)) return true;
  if (/(?:^|[^A-Za-z0-9_])\/(?:home|Users|tmp|var|mnt|runner|workspace|working_dir|github|private|opt)\//.test(token)) {
    return true;
  }
  return false;
}

function listFilesRecursivePosix(rootDir, subDir) {
  const base = path.join(rootDir, subDir);
  const out = [];
  function walk(dir) {
    if (!fs.existsSync(dir)) return;
    const entries = fs.readdirSync(dir, { withFileTypes: true });
    entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
    for (const entry of entries) {
      const abs = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        walk(abs);
      } else if (entry.isFile()) {
        out.push(path.relative(rootDir, abs).split(path.sep).join('/'));
      }
    }
  }
  walk(base);
  out.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  return out;
}

function computeSdkContentSha256(manifest) {
  const headerFiles = Array.isArray(manifest.header_files)
    ? [...manifest.header_files]
        .map((h) => ({
          relative_path: String(h.relative_path || ''),
          bytes: Number(h.bytes || 0),
          sha256: String(h.sha256 || ''),
        }))
        .sort((a, b) => (a.relative_path < b.relative_path ? -1 : a.relative_path > b.relative_path ? 1 : 0))
    : [];
  const archives = Array.isArray(manifest.archives)
    ? manifest.archives.map((a) => ({
        relative_path: String(a.relative_path || ''),
        bytes: Number(a.bytes || 0),
        sha256: String(a.sha256 || ''),
      }))
    : [];
  const canonical = {
    schemaVersion: manifest.schemaVersion,
    profile: manifest.profile,
    build_mode: manifest.build_mode,
    target: manifest.target,
    os: manifest.os,
    arch: manifest.arch,
    abi: String(manifest.abi || ''),
    upstream_tag: manifest.upstream_tag,
    upstream_commit: manifest.upstream_commit,
    export_policy: manifest.export_policy,
    gc_sections: Boolean(manifest.gc_sections),
    lto: manifest.lto,
    build_plan_sha256: manifest.build_plan_sha256 || '',
    export_list_sha256: manifest.export_list_sha256 || '',
    configure_flags: Array.isArray(manifest.configure_flags) ? manifest.configure_flags : [],
    patches: Array.isArray(manifest.patches) ? manifest.patches : [],
    compile_flags: Array.isArray(manifest.compile_flags) ? manifest.compile_flags : [],
    link_flags: Array.isArray(manifest.link_flags) ? manifest.link_flags : [],
    system_libs: Array.isArray(manifest.system_libs) ? manifest.system_libs : [],
    link_order: Array.isArray(manifest.link_order) ? manifest.link_order : [],
    header_files: headerFiles,
    archives,
  };
  return sha256Hex(Buffer.from(JSON.stringify(canonical), 'utf8'));
}

function expectedExportListFilename(targetOs, exportPolicy) {
  if (exportPolicy !== 'napi-only') return '';
  return targetOs === 'darwin' ? 'nodecute-napi.exported-symbols' : 'nodecute-napi.dynamic-list';
}

function expectedExportListContent(targetOs, exportPolicy) {
  if (targetOs === 'darwin') {
    if (exportPolicy === 'napi-only') {
      return (
        '# Generated by nodecute (export_policy = "napi-only")\n' +
        '# Exposes only main and Node-API (N-API) entry points for -Wl,-dead_strip.\n' +
        '_main\n' +
        '_napi_*\n' +
        '_node_api_*\n' +
        '_node_module_register\n'
      );
    }
    if (exportPolicy === 'none') {
      return '# Generated by nodecute (export_policy = "none")\n_main\n';
    }
    return null;
  }
  if (exportPolicy === 'napi-only') {
    return (
      '/* Generated by nodecute (export_policy = "napi-only") */\n' +
      '/* Exposes only Node-API (N-API) and addon registration entry points */\n' +
      '/* so -Wl,--gc-sections can eliminate unused C++ symbols in libnode.a. */\n' +
      '{\n' +
      '  napi_*;\n' +
      '  node_api_*;\n' +
      '  node_module_register;\n' +
      '};\n'
    );
  }
  if (exportPolicy === 'none') {
    return (
      '/* Generated by nodecute (export_policy = "none") */\n' +
      '/* No dynamic symbols exported from the host executable. */\n' +
      '{\n' +
      '};\n'
    );
  }
  return null;
}

function matchesExportListContent(actualText, targetOs, exportPolicy) {
  const expected = expectedExportListContent(targetOs, exportPolicy);
  if (expected === null || typeof actualText !== 'string') return false;
  const normActual = actualText.replace(/\r\n/g, '\n');
  if (!normActual.endsWith('\n')) return false;
  // Allow either exact single trailing newline (direct emit_*) or double trailing newline (CLI println).
  return normActual.replace(/\n+$/, '\n') === expected;
}

function computeCompileFlags(gcSections, ltoMode) {
  const out = [];
  if (gcSections) {
    out.push('-ffunction-sections', '-fdata-sections');
  }
  if (ltoMode === 'thin') out.push('-flto=thin');
  else if (ltoMode === 'full') out.push('-flto');
  return out;
}

function computeLinkFlags(target, exportPolicy, gcSections, ltoMode) {
  const out = [];
  const isDarwin = typeof target === 'string' && target.startsWith('darwin-');
  if (gcSections) {
    out.push(isDarwin ? '-Wl,-dead_strip' : '-Wl,--gc-sections');
  }
  if (exportPolicy === 'full') {
    if (!isDarwin) out.push('-rdynamic');
  } else if (exportPolicy === 'napi-only') {
    out.push(
      isDarwin
        ? '-Wl,-exported_symbols_list,nodecute-napi.exported-symbols'
        : '-Wl,--dynamic-list=nodecute-napi.dynamic-list',
    );
  }
  if (ltoMode === 'thin') out.push('-flto=thin');
  else if (ltoMode === 'full') out.push('-flto');
  return out;
}

function arraysEqual(a, b) {
  if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function matchesJs2cExclude(libPath, excludes) {
  for (const ex of excludes) {
    if (ex.endsWith('/')) {
      if (libPath.startsWith(ex)) return true;
    } else if (libPath === ex) {
      return true;
    }
  }
  return false;
}

/**
 * Strip C++ raw string literals (e.g. R"JS2C1b732aee(...)JS2C1b732aee"),
 * line comments, and block comments in O(N) time so JS source text embedded
 * inside node_javascript.cc cannot spoof C++ declarations or registrations.
 */
function stripJs2cRawStringsAndComments(text) {
  const out = [];
  const n = text.length;
  let i = 0;
  while (i < n) {
    const ch = text[i];
    if (ch === '/' && i + 1 < n && text[i + 1] === '/') {
      const nl = text.indexOf('\n', i + 2);
      i = nl === -1 ? n : nl;
      continue;
    }
    if (ch === '/' && i + 1 < n && text[i + 1] === '*') {
      const end = text.indexOf('*/', i + 2);
      out.push(' ');
      i = end === -1 ? n : end + 2;
      continue;
    }
    if (
      (ch === 'R' || (ch === 'u' && i + 1 < n && text[i + 1] === 'R')) &&
      text[ch === 'R' ? i + 1 : i + 2] === '"'
    ) {
      const qIdx = ch === 'R' ? i + 1 : i + 2;
      const openParen = text.indexOf('(', qIdx + 1);
      if (openParen !== -1 && openParen - qIdx <= 32) {
        const delim = text.slice(qIdx + 1, openParen);
        if (/^[A-Za-z0-9_]*$/.test(delim)) {
          const closeSeq = ')' + delim + '"';
          const closeIdx = text.indexOf(closeSeq, openParen + 1);
          if (closeIdx !== -1) {
            out.push('""');
            i = closeIdx + closeSeq.length;
            continue;
          }
        }
      }
    }
    out.push(ch);
    i += 1;
  }
  return out.join('');
}

/**
 * Parse generated node_javascript.cc strictly according to Node.js v26.15.0
 * tools/js2c.cc emission templates: raw definitions, StaticExternal*Resource
 * declarations, BuiltinSourceMap keys, and registry->Register(...) calls.
 */
function parseJs2cEmbeddedModules(text) {
  const cleaned = stripJs2cRawStringsAndComments(text);
  const rawDefs = new Set();
  const resourceDefs = new Map();
  const sourceMapKeys = new Map();
  const sourceMapVars = new Set();
  const registeredResources = new Set();

  const rawRe = /\bstatic\s+const\s+uint(?:8|16)_t\s*(?:\*\s*)?([A-Za-z0-9_]+_raw)(?:\s*\[\s*\])?\s*=/g;
  for (let m = rawRe.exec(cleaned); m !== null; m = rawRe.exec(cleaned)) {
    rawDefs.add(m[1]);
  }

  const resRe = /\bstatic\s+StaticExternal(?:One|Two)ByteResource\s+([A-Za-z0-9_]+_resource)\s*\(\s*([A-Za-z0-9_]+_raw)\s*,/g;
  for (let m = resRe.exec(cleaned); m !== null; m = resRe.exec(cleaned)) {
    resourceDefs.set(m[1], m[2]);
  }

  const mapRe = /\{\s*"([^"]+)"\s*,\s*BuiltinSource\s*\{\s*"([^"]+)"\s*,\s*UnionBytes\(\s*&([A-Za-z0-9_]+_resource)\s*\)/g;
  for (let m = mapRe.exec(cleaned); m !== null; m = mapRe.exec(cleaned)) {
    const fileId = m[1];
    const resName = m[3];
    sourceMapKeys.set(fileId, resName);
    sourceMapVars.add(resName);
  }

  const regRe = /\bregistry->Register\(\s*&([A-Za-z0-9_]+_resource)\s*\)\s*;/g;
  for (let m = regRe.exec(cleaned); m !== null; m = regRe.exec(cleaned)) {
    registeredResources.add(m[1]);
  }

  return { rawDefs, resourceDefs, sourceMapKeys, sourceMapVars, registeredResources };
}

function findJs2cSymbolHits(parsed, rawSym, fileId) {
  const hits = [];
  const baseVar = rawSym.endsWith('_raw') ? rawSym.slice(0, -4) : rawSym;
  const resSym = baseVar + '_resource';
  if (parsed.rawDefs.has(rawSym)) hits.push(`raw_def:${rawSym}`);
  if (parsed.resourceDefs.has(resSym)) hits.push(`resource_def:${resSym}`);
  if (parsed.sourceMapVars.has(resSym)) hits.push(`source_map_resource:${resSym}`);
  if (fileId && parsed.sourceMapKeys.has(fileId)) hits.push(`source_map_key:${fileId}`);
  if (parsed.registeredResources.has(resSym)) hits.push(`register:${resSym}`);
  return hits;
}

/**
 * Strictly validate a BuildPlan JSON object against the v26.15.0 lockfile schema
 * and consistency invariants (mirrors core/plan/plan.mbt::from_json_string).
 */
function validateBuildPlan(plan) {
  const errors = [];
  if (!isPlainObject(plan)) {
    return ['BuildPlan JSON root must be an object'];
  }

  const allowedKeys = new Set(REQUIRED_PLAN_KEYS);
  for (const k of Object.keys(plan)) {
    if (!allowedKeys.has(k)) {
      errors.push(`unknown top-level BuildPlan field '${k}'`);
    }
  }
  for (const k of REQUIRED_PLAN_KEYS) {
    if (!Object.prototype.hasOwnProperty.call(plan, k)) {
      errors.push(`missing required BuildPlan field '${k}'`);
    }
  }

  if (plan.lockfile_version !== 1) {
    errors.push(`lockfile_version must be 1 (got ${JSON.stringify(plan.lockfile_version)})`);
  }
  if (typeof plan.profile !== 'string' || plan.profile.length === 0) {
    errors.push("field 'profile' must be a non-empty string");
  }
  const targetInfo = parseTargetTriple(plan.target);
  if (!targetInfo.ok) {
    errors.push(targetInfo.error);
  }
  if (!['executable', 'libnode', 'libnode-static'].includes(plan.build_mode)) {
    errors.push(`unknown build_mode '${plan.build_mode}'`);
  }
  // Pin the exact (upstream_tag, upstream_commit) pair.
  if (plan.upstream_tag !== PINNED_UPSTREAM_TAG) {
    errors.push(
      `upstream_tag mismatch: got '${plan.upstream_tag}', expected '${PINNED_UPSTREAM_TAG}'`,
    );
  }
  if (plan.upstream_commit !== PINNED_UPSTREAM_COMMIT) {
    errors.push(
      `upstream_commit mismatch: got '${plan.upstream_commit}', expected '${PINNED_UPSTREAM_COMMIT}'`,
    );
  }
  if (typeof plan.strip_binary !== 'boolean') {
    errors.push("field 'strip_binary' must be a boolean");
  }
  if (!['none', 'napi-only', 'full'].includes(plan.export_policy)) {
    errors.push(`unknown export_policy '${plan.export_policy}'`);
  }
  if (typeof plan.gc_sections !== 'boolean') {
    errors.push("field 'gc_sections' must be a boolean");
  }
  if (!['none', 'thin', 'full'].includes(plan.lto)) {
    errors.push(`unknown lto mode '${plan.lto}'`);
  }

  const configureFlags = validateStringArray(plan.configure_flags, 'configure_flags', errors);
  const patches = validateStringArray(plan.patches, 'patches', errors);
  const js2cExcludes = validateStringArray(plan.js2c_excludes, 'js2c_excludes', errors);
  const included = validateStringArray(plan.included_capabilities, 'included_capabilities', errors);
  const excluded = validateStringArray(plan.excluded_capabilities, 'excluded_capabilities', errors);
  const implicitExcluded = validateStringArray(
    plan.implicitly_excluded_capabilities,
    'implicitly_excluded_capabilities',
    errors,
  );
  const compileFlags = validateStringArray(plan.compile_flags, 'compile_flags', errors);
  const linkFlags = validateStringArray(plan.link_flags, 'link_flags', errors);

  // Validate moonbit_replacements array
  const replacements = Array.isArray(plan.moonbit_replacements) ? plan.moonbit_replacements : null;
  if (!replacements) {
    errors.push("field 'moonbit_replacements' must be an array");
  }

  // Stop further cross-checks if structural required fields are missing or malformed
  if (errors.length > 0) {
    return errors;
  }

  const includedSet = new Set(included);
  const excludedSet = new Set(excluded);

  for (const cap of included) {
    if (!Object.prototype.hasOwnProperty.call(KNOWN_CAPABILITIES, cap)) {
      errors.push(`unknown capability '${cap}' in included_capabilities`);
    }
    if (excludedSet.has(cap)) {
      errors.push(`capability '${cap}' appears in both included and excluded lists`);
    }
  }
  for (const cap of excluded) {
    if (!Object.prototype.hasOwnProperty.call(KNOWN_CAPABILITIES, cap)) {
      errors.push(`unknown capability '${cap}' in excluded_capabilities`);
    } else if (KNOWN_CAPABILITIES[cap].mandatory) {
      errors.push(`mandatory capability '${cap}' cannot appear in excluded_capabilities`);
    }
  }
  for (const cap of implicitExcluded) {
    if (!Object.prototype.hasOwnProperty.call(KNOWN_CAPABILITIES, cap)) {
      errors.push(`unknown capability '${cap}' in implicitly_excluded_capabilities`);
    }
    if (!excludedSet.has(cap)) {
      errors.push(`implicitly excluded capability '${cap}' is missing from excluded_capabilities`);
    }
  }
  for (const [capId, meta] of Object.entries(KNOWN_CAPABILITIES)) {
    const inInc = includedSet.has(capId);
    const inExc = excludedSet.has(capId);
    if (!inInc && !inExc) {
      errors.push(`capability '${capId}' is neither included nor excluded`);
    }
    if (meta.mandatory && !inInc) {
      errors.push(`mandatory capability '${capId}' is missing from included_capabilities`);
    }
  }

  // Dependency closure, configure_flag conflicts, and js2c_excludes collisions
  const flagSet = new Set(configureFlags);
  for (const cap of included) {
    const meta = KNOWN_CAPABILITIES[cap];
    if (!meta) continue;
    for (const dep of meta.requiredDeps) {
      if (!includedSet.has(dep)) {
        errors.push(`included capability '${cap}' depends on excluded capability '${dep}'`);
      }
    }
    if (meta.flag && flagSet.has(meta.flag)) {
      errors.push(`included capability '${cap}' conflicts with configure flag '${meta.flag}'`);
    }
    const jsMods = CAPABILITY_JS_MODULES[cap] || [];
    for (const modName of jsMods) {
      const libPath = `lib/${modName}.js`;
      if (matchesJs2cExclude(libPath, js2cExcludes)) {
        errors.push(`included capability '${cap}' has builtin module '${libPath}' excluded by js2c_excludes`);
      }
    }
  }
  for (const cap of excluded) {
    const meta = KNOWN_CAPABILITIES[cap];
    if (!meta) continue;
    if (meta.flag && !flagSet.has(meta.flag)) {
      errors.push(`excluded capability '${cap}' is missing required configure flag '${meta.flag}'`);
    }
    if (meta.patch && !patches.includes(meta.patch)) {
      errors.push(`excluded capability '${cap}' is missing required patch '${meta.patch}'`);
    }
  }

  // Patch stack ordering & required patches
  for (let i = 1; i < patches.length; i++) {
    if (patches[i - 1] > patches[i]) {
      errors.push(`patches are not in canonical ascending order: '${patches[i - 1]}' before '${patches[i]}'`);
    }
  }
  if (js2cExcludes.length > 0 && !patches.includes('patches/v26.15.0/0002-js2c-exclude-file.patch')) {
    errors.push('js2c_excludes is non-empty but 0002-js2c-exclude-file.patch is missing');
  }
  if (replacements.length > 0 && !patches.includes('patches/v26.15.0/0004-js2c-override-file.patch')) {
    errors.push('moonbit_replacements is non-empty but 0004-js2c-override-file.patch is missing');
  }

  // Build mode vs link flags
  const hasShared = flagSet.has('--shared');
  const hasStatic = flagSet.has('--enable-static');
  if (plan.build_mode === 'executable' && (hasShared || hasStatic)) {
    errors.push("build_mode 'executable' forbids --shared and --enable-static");
  } else if (plan.build_mode === 'libnode' && (!hasShared || hasStatic)) {
    errors.push("build_mode 'libnode' requires --shared and forbids --enable-static");
  } else if (plan.build_mode === 'libnode-static' && (!hasStatic || hasShared)) {
    errors.push("build_mode 'libnode-static' requires --enable-static and forbids --shared");
  }

  // LTO flag consistency & recomputed compile_flags / link_flags (parity with core/plan/plan.mbt)
  const hasEnableLto = flagSet.has('--enable-lto');
  if (plan.lto === 'full' && !hasEnableLto) {
    errors.push("lto 'full' requires --enable-lto in configure_flags");
  } else if (plan.lto !== 'full' && hasEnableLto) {
    errors.push(`lto '${plan.lto}' forbids --enable-lto in configure_flags`);
  }
  const expectedCompile = computeCompileFlags(plan.gc_sections, plan.lto);
  if (!arraysEqual(compileFlags, expectedCompile)) {
    errors.push(
      `compile_flags mismatch: got [${compileFlags.join(', ')}], expected [${expectedCompile.join(', ')}]`,
    );
  }
  const expectedLink = computeLinkFlags(plan.target, plan.export_policy, plan.gc_sections, plan.lto);
  if (!arraysEqual(linkFlags, expectedLink)) {
    errors.push(
      `link_flags mismatch: got [${linkFlags.join(', ')}], expected [${expectedLink.join(', ')}]`,
    );
  }

  // Intl flags consistency
  const hasWithoutIntl = flagSet.has('--without-intl');
  const hasWithIntl = configureFlags.some((f) => f.startsWith('--with-intl='));
  if (hasWithoutIntl && hasWithIntl) {
    errors.push('configure_flags contains both --without-intl and --with-intl=*');
  }
  if (excludedSet.has('intl') && hasWithIntl) {
    errors.push("excluded capability 'intl' conflicts with --with-intl=*");
  }
  if (includedSet.has('intl') && hasWithoutIntl) {
    errors.push("included capability 'intl' conflicts with --without-intl");
  }

  // MoonBit replacements metadata consistency (including unknown fields & js2c_excludes collision)
  const allowedRepKeys = new Set(['module', 'upstream_path', 'moonbit_package', 'artifact_path']);
  const seenReps = new Set();
  for (let i = 0; i < replacements.length; i++) {
    const rep = replacements[i];
    if (!isPlainObject(rep)) {
      errors.push(`moonbit_replacements[${i}] must be an object`);
      continue;
    }
    for (const k of Object.keys(rep)) {
      if (!allowedRepKeys.has(k)) {
        errors.push(`unknown field '${k}' in moonbit_replacements[${i}]`);
      }
    }
    for (const reqKey of allowedRepKeys) {
      if (!Object.prototype.hasOwnProperty.call(rep, reqKey)) {
        errors.push(`missing required field '${reqKey}' in moonbit_replacements[${i}]`);
      } else if (typeof rep[reqKey] !== 'string' || rep[reqKey].length === 0) {
        errors.push(`field '${reqKey}' in moonbit_replacements[${i}] must be a non-empty string`);
      }
    }
    const modId = rep.module;
    if (typeof modId !== 'string' || !Object.prototype.hasOwnProperty.call(KNOWN_REPLACEMENTS, modId)) {
      errors.push(`unknown moonbit replacement module '${modId}'`);
      continue;
    }
    if (seenReps.has(modId)) {
      errors.push(`duplicate moonbit replacement module '${modId}'`);
      continue;
    }
    seenReps.add(modId);
    const expected = KNOWN_REPLACEMENTS[modId];
    if (rep.upstream_path !== expected.upstream_path) {
      errors.push(`moonbit replacement '${modId}' upstream_path mismatch`);
    }
    if (rep.moonbit_package !== expected.moonbit_package) {
      errors.push(`moonbit replacement '${modId}' moonbit_package mismatch`);
    }
    if (rep.artifact_path !== expected.artifact_path) {
      errors.push(`moonbit replacement '${modId}' artifact_path mismatch`);
    }
    if (!includedSet.has(expected.capability)) {
      errors.push(`moonbit replacement '${modId}' belongs to excluded capability '${expected.capability}'`);
    }
    if (typeof rep.upstream_path === 'string' && matchesJs2cExclude(rep.upstream_path, js2cExcludes)) {
      errors.push(`moonbit replacement '${modId}' target '${rep.upstream_path}' is excluded by js2c_excludes`);
    }
  }

  return errors;
}

function normalizeArch(raw) {
  if (raw === 'amd64' || raw === 'x86_64' || raw === 'x64') return 'x64';
  if (raw === 'arm64' || raw === 'aarch64') return 'arm64';
  return raw;
}

function validateSdkAndExternalConsumer(options, plan, record) {
  const runtimeOs = process.platform === 'darwin' ? 'darwin' : 'linux';
  const runtimeArch = normalizeArch(process.arch);
  const targetInfo = parseTargetTriple(plan.target);
  const meta = {
    sdk_manifest_verified: false,
    external_consumer_verified: false,
    sdk_manifest_sha256: null,
    external_consumer_result: null,
    embedtest_result: null,
    export_list_rel_path: null,
    build_plan_rel_path: null,
    sdk_root_resolved: null,
    manifest_archives: [],
  };

  if (options.embedtestResult && fs.existsSync(options.embedtestResult)) {
    try {
      meta.embedtest_result = JSON.parse(fs.readFileSync(options.embedtestResult, 'utf8'));
    } catch (e) {
      record('embedtest_result', 'libnode_link', 'FAIL', `invalid --embedtest-result JSON: ${e.message}`);
    }
  }

  if (!options.sdkManifest) {
    record(
      'sdk_manifest',
      'libnode_link',
      options.diagnosticPartial ? 'SKIPPED' : 'FAIL',
      '--sdk-manifest <path> is required for libnode-static verification',
    );
    return meta;
  }
  if (!fs.existsSync(options.sdkManifest)) {
    record('sdk_manifest', 'libnode_link', 'FAIL', `missing --sdk-manifest file: ${options.sdkManifest}`);
    return meta;
  }

  let manifest;
  let manifestHash;
  try {
    manifestHash = sha256File(options.sdkManifest);
    meta.sdk_manifest_sha256 = manifestHash.sha256;
    manifest = JSON.parse(fs.readFileSync(options.sdkManifest, 'utf8'));
  } catch (e) {
    record('sdk_manifest', 'libnode_link', 'FAIL', `failed to parse sdk-manifest: ${e.message}`);
    return meta;
  }

  const sdkRoot = path.resolve(options.sdkRoot || path.dirname(path.resolve(options.sdkManifest)));
  meta.sdk_root_resolved = sdkRoot;

  const sdkErrors = [];
  if (!isPlainObject(manifest)) {
    sdkErrors.push('sdk-manifest root must be an object');
  } else {
    if (manifest.schemaVersion !== 1) sdkErrors.push('schemaVersion must be 1');
    if (manifest.profile !== plan.profile) {
      sdkErrors.push(`sdk-manifest profile '${manifest.profile}' != plan.profile '${plan.profile}'`);
    }
    if (manifest.build_mode !== 'libnode-static' || manifest.build_mode !== plan.build_mode) {
      sdkErrors.push(`sdk-manifest build_mode '${manifest.build_mode}' != 'libnode-static'`);
    }
    if (manifest.target !== plan.target) {
      sdkErrors.push(`sdk-manifest target '${manifest.target}' != plan.target '${plan.target}'`);
    }
    if (targetInfo.ok) {
      if (manifest.os !== targetInfo.os) {
        sdkErrors.push(`sdk-manifest os '${manifest.os}' != target os '${targetInfo.os}'`);
      }
      if (manifest.arch !== targetInfo.arch) {
        sdkErrors.push(`sdk-manifest arch '${manifest.arch}' != target arch '${targetInfo.arch}'`);
      }
    }
    if (manifest.os !== runtimeOs) {
      sdkErrors.push(`sdk-manifest os '${manifest.os}' != runtime os '${runtimeOs}'`);
    }
    if (manifest.arch !== runtimeArch) {
      sdkErrors.push(`sdk-manifest arch '${manifest.arch}' != runtime arch '${runtimeArch}'`);
    }
    if (String(manifest.abi || '') !== String(process.versions.modules || '')) {
      sdkErrors.push(`sdk-manifest abi '${manifest.abi}' != runtime modules ABI '${process.versions.modules}'`);
    }
    if (manifest.upstream_tag !== plan.upstream_tag || manifest.upstream_commit !== plan.upstream_commit) {
      sdkErrors.push('sdk-manifest upstream pin mismatch');
    }
    if (!arraysEqual(manifest.configure_flags, plan.configure_flags)) {
      sdkErrors.push('sdk-manifest configure_flags mismatch');
    }
    if (!arraysEqual(manifest.patches, plan.patches)) {
      sdkErrors.push('sdk-manifest patches mismatch');
    }

    // Export policy, gc_sections, LTO, and exact compile/link flag parity
    if (manifest.export_policy !== plan.export_policy) {
      sdkErrors.push(`sdk-manifest export_policy '${manifest.export_policy}' != plan.export_policy '${plan.export_policy}'`);
    }
    if (manifest.gc_sections !== plan.gc_sections) {
      sdkErrors.push(`sdk-manifest gc_sections '${manifest.gc_sections}' != plan.gc_sections '${plan.gc_sections}'`);
    }
    if (manifest.lto !== plan.lto) {
      sdkErrors.push(`sdk-manifest lto '${manifest.lto}' != plan.lto '${plan.lto}'`);
    }
    if (!arraysEqual(manifest.compile_flags, plan.compile_flags)) {
      sdkErrors.push('sdk-manifest compile_flags mismatch');
    }
    if (!arraysEqual(manifest.link_flags, plan.link_flags)) {
      sdkErrors.push('sdk-manifest link_flags mismatch');
    }
    if (Array.isArray(manifest.compile_flags)) {
      for (const flag of manifest.compile_flags) {
        if (containsAbsoluteBuildPath(flag)) {
          sdkErrors.push(`absolute build path leak in sdk-manifest compile_flags: '${flag}'`);
        }
      }
    }
    if (Array.isArray(manifest.link_flags)) {
      for (const flag of manifest.link_flags) {
        if (containsAbsoluteBuildPath(flag)) {
          sdkErrors.push(`absolute build path leak in sdk-manifest link_flags: '${flag}'`);
        }
      }
    }

    // Validate export_list_path and file body strictly relative to sdkRoot
    const expOs = targetInfo.ok ? targetInfo.os : manifest.os;
    if (plan.export_policy === 'napi-only') {
      const expectedFile = expectedExportListFilename(expOs, 'napi-only');
      const expectedRel = path.posix.join('lib', expectedFile);
      if (typeof manifest.export_list_path !== 'string' || manifest.export_list_path.length === 0) {
        sdkErrors.push("sdk-manifest missing required 'export_list_path' for export_policy 'napi-only'");
      } else if (!isSafeRelativePosixPath(manifest.export_list_path)) {
        sdkErrors.push(`sdk-manifest export_list_path '${manifest.export_list_path}' must be a safe relative POSIX path`);
      } else if (manifest.export_list_path !== expectedRel) {
        sdkErrors.push(
          `sdk-manifest export_list_path '${manifest.export_list_path}' != expected '${expectedRel}'`,
        );
      } else {
        const expAbs = path.resolve(sdkRoot, manifest.export_list_path);
        if (!isPathInsideRoot(sdkRoot, expAbs)) {
          sdkErrors.push(`sdk-manifest export_list_path escapes sdkRoot: '${manifest.export_list_path}'`);
        } else if (!fs.existsSync(expAbs)) {
          sdkErrors.push(`missing export list file on disk: ${expAbs}`);
        } else {
          const expBuf = fs.readFileSync(expAbs);
          const expText = expBuf.toString('utf8');
          if (!matchesExportListContent(expText, expOs, 'napi-only')) {
            sdkErrors.push(`export list body mismatch in '${manifest.export_list_path}' for ${expOs}/napi-only`);
          }
          if (Object.prototype.hasOwnProperty.call(manifest, 'export_list_sha256')) {
            const actualSha = sha256Hex(expBuf);
            if (!isValidNonZeroHex(manifest.export_list_sha256, 64) || manifest.export_list_sha256 !== actualSha) {
              sdkErrors.push(`export list sha256 mismatch for '${manifest.export_list_path}'`);
            }
          }
          if (Object.prototype.hasOwnProperty.call(manifest, 'export_list_bytes')) {
            if (manifest.export_list_bytes !== expBuf.length) {
              sdkErrors.push(`export list bytes mismatch for '${manifest.export_list_path}'`);
            }
          }
          meta.export_list_rel_path = manifest.export_list_path;
        }
      }
    } else if (Object.prototype.hasOwnProperty.call(manifest, 'export_list_path')) {
      sdkErrors.push(
        `sdk-manifest must not define export_list_path for export_policy '${plan.export_policy}'`,
      );
    }

    // Verify optional embedded build-plan snapshot if recorded in sdk-manifest
    if (Object.prototype.hasOwnProperty.call(manifest, 'build_plan_path')) {
      if (!isSafeRelativePosixPath(manifest.build_plan_path)) {
        sdkErrors.push(`sdk-manifest build_plan_path '${manifest.build_plan_path}' must be a safe relative POSIX path`);
      } else {
        const bpAbs = path.resolve(sdkRoot, manifest.build_plan_path);
        if (!isPathInsideRoot(sdkRoot, bpAbs) || !fs.existsSync(bpAbs)) {
          sdkErrors.push(`sdk-manifest build_plan_path missing or escapes sdkRoot: '${manifest.build_plan_path}'`);
        } else {
          const bpHash = sha256File(bpAbs);
          if (manifest.build_plan_sha256 && bpHash.sha256 !== manifest.build_plan_sha256) {
            sdkErrors.push('sdk-manifest build_plan_sha256 does not match staged build-plan file');
          }
          if (options.planPath && fs.existsSync(options.planPath)) {
            const actualPlanHash = sha256File(options.planPath);
            if (bpHash.sha256 !== actualPlanHash.sha256) {
              sdkErrors.push('staged build-plan in SDK does not match --plan file bytes');
            }
          }
          meta.build_plan_rel_path = manifest.build_plan_path;
        }
      }
    } else if (
      Object.prototype.hasOwnProperty.call(manifest, 'build_plan_sha256') &&
      options.planPath &&
      fs.existsSync(options.planPath)
    ) {
      const actualPlanHash = sha256File(options.planPath);
      if (manifest.build_plan_sha256 !== actualPlanHash.sha256) {
        sdkErrors.push('sdk-manifest build_plan_sha256 does not match --plan file bytes');
      }
    }

    if (!Array.isArray(manifest.headers) || manifest.headers.length === 0) {
      sdkErrors.push('sdk-manifest headers must be non-empty');
    } else {
      const seenHeaders = new Set();
      for (const h of manifest.headers) {
        if (!isSafeRelativePosixPath(h)) {
          sdkErrors.push(`invalid relative header path in sdk-manifest: '${h}'`);
        } else if (seenHeaders.has(h)) {
          sdkErrors.push(`duplicate header entry in sdk-manifest: '${h}'`);
        } else {
          seenHeaders.add(h);
          const absHdr = path.resolve(sdkRoot, h);
          if (!isPathInsideRoot(sdkRoot, absHdr)) {
            sdkErrors.push(`header path escapes sdkRoot: '${h}'`);
          } else if (!fs.existsSync(absHdr)) {
            sdkErrors.push(`missing key header on disk: '${h}'`);
          }
        }
      }
    }

    if (Object.prototype.hasOwnProperty.call(manifest, 'header_files')) {
      if (!Array.isArray(manifest.header_files) || manifest.header_files.length === 0) {
        sdkErrors.push('sdk-manifest header_files must be a non-empty array');
      } else {
        const seenHeaderFiles = new Set();
        let prevPath = '';
        for (const hf of manifest.header_files) {
          if (
            !isPlainObject(hf) ||
            !isSafeRelativePosixPath(hf.relative_path) ||
            !hf.relative_path.startsWith('include/') ||
            !isValidNonZeroHex(hf.sha256, 64) ||
            typeof hf.bytes !== 'number' ||
            hf.bytes < 0
          ) {
            sdkErrors.push(`invalid header_files entry in sdk-manifest: ${JSON.stringify(hf)}`);
            continue;
          }
          if (seenHeaderFiles.has(hf.relative_path)) {
            sdkErrors.push(`duplicate header_files relative_path in sdk-manifest: '${hf.relative_path}'`);
            continue;
          }
          if (prevPath !== '' && prevPath > hf.relative_path) {
            sdkErrors.push(`header_files not in deterministic ascending order: '${prevPath}' before '${hf.relative_path}'`);
          }
          prevPath = hf.relative_path;
          seenHeaderFiles.add(hf.relative_path);
          const absHf = path.resolve(sdkRoot, hf.relative_path);
          if (!isPathInsideRoot(sdkRoot, absHf)) {
            sdkErrors.push(`header_files path escapes sdkRoot: '${hf.relative_path}'`);
            continue;
          }
          if (!fs.existsSync(absHf)) {
            sdkErrors.push(`missing staged header on disk: '${hf.relative_path}'`);
            continue;
          }
          const hBuf = fs.readFileSync(absHf);
          const hSha = sha256Hex(hBuf);
          if (hBuf.length !== hf.bytes || hSha !== hf.sha256) {
            sdkErrors.push(
              `staged header '${hf.relative_path}' hash/bytes mismatch: actual=${hSha} (${hBuf.length}B), manifest=${hf.sha256} (${hf.bytes}B)`,
            );
          }
        }
        const diskHeaders = listFilesRecursivePosix(sdkRoot, 'include');
        for (const dh of diskHeaders) {
          if (!seenHeaderFiles.has(dh)) {
            sdkErrors.push(`unrecorded extra header file under include/: '${dh}'`);
          }
        }
        if (Array.isArray(manifest.headers)) {
          for (const kh of manifest.headers) {
            if (!seenHeaderFiles.has(kh)) {
              sdkErrors.push(`key header '${kh}' missing from header_files`);
            }
          }
        }
      }
    }

    const linkOrderSet = new Set();
    if (!Array.isArray(manifest.link_order) || manifest.link_order.length === 0) {
      sdkErrors.push('sdk-manifest link_order must be non-empty');
    } else {
      for (const lo of manifest.link_order) {
        if (!isSafeRelativePosixPath(lo)) {
          sdkErrors.push(`invalid relative link_order path in sdk-manifest: '${lo}'`);
        } else if (linkOrderSet.has(lo)) {
          sdkErrors.push(`duplicate entry '${lo}' in sdk-manifest link_order`);
        } else {
          linkOrderSet.add(lo);
        }
      }
    }

    if (!Array.isArray(manifest.system_libs) || manifest.system_libs.length === 0) {
      sdkErrors.push('sdk-manifest system_libs must be non-empty');
    } else {
      validateStringArray(manifest.system_libs, 'sdk-manifest.system_libs', sdkErrors);
      for (const lib of manifest.system_libs) {
        if (containsAbsoluteBuildPath(lib)) {
          sdkErrors.push(`absolute build path leak in sdk-manifest system_libs: '${lib}'`);
        }
      }
    }
    if (!Array.isArray(manifest.archives) || manifest.archives.length === 0) {
      sdkErrors.push('sdk-manifest archives must be non-empty');
    }
    if (!Array.isArray(manifest.archive_mapping) || manifest.archive_mapping.length === 0) {
      sdkErrors.push('sdk-manifest archive_mapping must be non-empty');
    }

    let matchedBinaryLibnode = false;
    let binInfo = null;
    if (options.binaryPath && fs.existsSync(options.binaryPath)) {
      const binBuf = fs.readFileSync(options.binaryPath);
      if (binBuf.length === 0) {
        sdkErrors.push('binaryPath is empty (0 bytes)');
      } else if (!hasValidArchiveMagic(binBuf)) {
        sdkErrors.push(`binaryPath '${options.binaryPath}' is not a valid static ar archive`);
      } else {
        binInfo = {
          sha256: sha256Hex(binBuf),
          bytes: binBuf.length,
        };
      }
    } else {
      sdkErrors.push(`missing static archive binaryPath=${options.binaryPath}`);
    }

    const archivePaths = new Set();
    if (Array.isArray(manifest.archives)) {
      for (const a of manifest.archives) {
        if (!isPlainObject(a) || !a.relative_path || !isValidNonZeroHex(a.sha256, 64) || !(a.bytes > 0)) {
          sdkErrors.push(`invalid archive entry in sdk-manifest: ${JSON.stringify(a)}`);
          continue;
        }
        if (!isSafeRelativePosixPath(a.relative_path)) {
          sdkErrors.push(`invalid relative archive path in sdk-manifest: '${a.relative_path}'`);
          continue;
        }
        if (archivePaths.has(a.relative_path)) {
          sdkErrors.push(`duplicate archive relative_path in sdk-manifest: '${a.relative_path}'`);
          continue;
        }
        archivePaths.add(a.relative_path);
        const abs = path.resolve(sdkRoot, a.relative_path);
        if (!isPathInsideRoot(sdkRoot, abs)) {
          sdkErrors.push(`archive path escapes sdkRoot: '${a.relative_path}'`);
          continue;
        }
        if (!fs.existsSync(abs)) {
          sdkErrors.push(`missing staged archive on disk: ${abs}`);
          continue;
        }
        const buf = fs.readFileSync(abs);
        if (!hasValidArchiveMagic(buf)) {
          sdkErrors.push(`staged archive '${a.relative_path}' is not a valid ar archive`);
          continue;
        }
        const actualSha = sha256Hex(buf);
        if (buf.length !== a.bytes || actualSha !== a.sha256) {
          sdkErrors.push(
            `staged archive '${a.relative_path}' hash/bytes mismatch: actual=${actualSha} (${buf.length}B), manifest=${a.sha256} (${a.bytes}B)`,
          );
        }
        meta.manifest_archives.push({
          logical_name: a.logical_name,
          relative_path: a.relative_path,
          abs_path: abs,
          sha256: actualSha,
          bytes: buf.length,
        });
        if (a.logical_name === 'libnode.a' && binInfo && actualSha === binInfo.sha256 && buf.length === binInfo.bytes) {
          matchedBinaryLibnode = true;
        }
      }
      for (const lo of linkOrderSet) {
        if (!archivePaths.has(lo)) {
          sdkErrors.push(`sdk-manifest link_order entry '${lo}' not found in archives`);
        }
      }
      for (const ap of archivePaths) {
        if (!linkOrderSet.has(ap)) {
          sdkErrors.push(`sdk-manifest archive '${ap}' missing from link_order`);
        }
      }
      if (Array.isArray(manifest.link_order)) {
        const archiveRelOrder = manifest.archives.map((a) => a && a.relative_path);
        if (
          archiveRelOrder.length === manifest.link_order.length &&
          !arraysEqual(archiveRelOrder, manifest.link_order)
        ) {
          sdkErrors.push('sdk-manifest link_order order mismatch with archives');
        }
      }
    }
    if (Object.prototype.hasOwnProperty.call(manifest, 'build_provenance')) {
      const bp = manifest.build_provenance;
      if (!isPlainObject(bp)) {
        sdkErrors.push('sdk-manifest build_provenance must be an object');
      } else {
        if (bp.deterministic_order !== true) {
          sdkErrors.push('sdk-manifest build_provenance.deterministic_order must be true');
        }
        if (bp.upstream_tag !== plan.upstream_tag || bp.upstream_commit !== plan.upstream_commit) {
          sdkErrors.push('sdk-manifest build_provenance upstream pin mismatch');
        }
        if (Array.isArray(manifest.header_files) && bp.header_file_count !== manifest.header_files.length) {
          sdkErrors.push(
            `sdk-manifest build_provenance.header_file_count (${bp.header_file_count}) != header_files.length (${manifest.header_files.length})`,
          );
        }
        if (Array.isArray(manifest.archives) && bp.archive_count !== manifest.archives.length) {
          sdkErrors.push(
            `sdk-manifest build_provenance.archive_count (${bp.archive_count}) != archives.length (${manifest.archives.length})`,
          );
        }
        const expectedContentSha = computeSdkContentSha256(manifest);
        if (!isValidNonZeroHex(bp.sdk_content_sha256, 64) || bp.sdk_content_sha256 !== expectedContentSha) {
          sdkErrors.push(
            `sdk-manifest build_provenance.sdk_content_sha256 mismatch: got '${bp.sdk_content_sha256}', expected '${expectedContentSha}'`,
          );
        }
        meta.sdk_content_sha256 = expectedContentSha;
      }
    }
    if (binInfo && !matchedBinaryLibnode) {
      sdkErrors.push('binaryPath libnode.a does not match any libnode.a entry (by exact sha256+bytes) in sdk-manifest');
    }
    if (Array.isArray(manifest.archive_mapping)) {
      const seenConsumer = new Set();
      for (const m of manifest.archive_mapping) {
        if (
          !isPlainObject(m) ||
          !isSafeRelativePosixPath(m.nodecute_path) ||
          !isSafeRelativePosixPath(m.consumer_path) ||
          !isValidNonZeroHex(m.sha256, 64)
        ) {
          sdkErrors.push(`invalid archive_mapping entry: ${JSON.stringify(m)}`);
        } else if (seenConsumer.has(m.consumer_path)) {
          sdkErrors.push(`duplicate archive_mapping consumer_path '${m.consumer_path}'`);
        } else {
          seenConsumer.add(m.consumer_path);
        }
      }
    }
  }

  if (sdkErrors.length > 0) {
    for (let i = 0; i < sdkErrors.length; i++) {
      record(`sdk_manifest:${i}`, 'libnode_link', 'FAIL', sdkErrors[i]);
    }
  } else {
    meta.sdk_manifest_verified = true;
    record(
      'sdk_manifest',
      'libnode_link',
      'PASS',
      `archives=${manifest.archives.length} abi=${manifest.abi} sha256=${manifestHash.sha256.slice(0, 12)}`,
    );
  }

  // Validate independent external consumer link/boot/builtin/exit-0 proof
  if (!options.externalConsumerResult) {
    record(
      'external_consumer',
      'libnode_link',
      options.diagnosticPartial ? 'SKIPPED' : 'FAIL',
      '--external-consumer-result <path> is required for libnode-static verification',
    );
    return meta;
  }
  if (!fs.existsSync(options.externalConsumerResult)) {
    record(
      'external_consumer',
      'libnode_link',
      'FAIL',
      `missing --external-consumer-result file: ${options.externalConsumerResult}`,
    );
    return meta;
  }

  let ext;
  try {
    ext = JSON.parse(fs.readFileSync(options.externalConsumerResult, 'utf8'));
    meta.external_consumer_result = ext;
  } catch (e) {
    record('external_consumer', 'libnode_link', 'FAIL', `invalid external consumer JSON: ${e.message}`);
    return meta;
  }

  const extErrors = [];
  if (!isPlainObject(ext)) {
    extErrors.push('external consumer result root must be an object');
  } else {
    if (ext.sdk_manifest_sha256 !== manifestHash.sha256) {
      extErrors.push(
        `external consumer sdk_manifest_sha256 '${ext.sdk_manifest_sha256}' != '${manifestHash.sha256}'`,
      );
    }
    if (!isValidNonZeroHex(ext.binary_sha256, 64)) {
      extErrors.push('external consumer binary_sha256 must be non-zero 64-char hex');
    }
    if (!(typeof ext.binary_bytes === 'number' && ext.binary_bytes > 0)) {
      extErrors.push('external consumer binary_bytes must be positive');
    }
    if (ext.compile_ok !== true) extErrors.push('external consumer compile_ok is not true');
    if (ext.link_ok !== true) extErrors.push('external consumer link_ok is not true');
    if (ext.boot_ok !== true) extErrors.push('external consumer boot_ok is not true');
    if (ext.builtins_ok !== true) extErrors.push('external consumer builtins_ok is not true');
    if (ext.exit_code !== 0) extErrors.push(`external consumer exited with code ${ext.exit_code}`);
    if (ext.target_os !== runtimeOs) extErrors.push(`external consumer target_os '${ext.target_os}' != '${runtimeOs}'`);
    if (ext.target_arch !== runtimeArch) {
      extErrors.push(`external consumer target_arch '${ext.target_arch}' != '${runtimeArch}'`);
    }
    if (ext.profile !== plan.profile) {
      extErrors.push(`external consumer profile '${ext.profile}' != '${plan.profile}'`);
    }
    if (ext.node_version !== plan.upstream_tag) {
      extErrors.push(`external consumer node_version '${ext.node_version}' != '${plan.upstream_tag}'`);
    }
  }

  if (extErrors.length > 0) {
    for (let i = 0; i < extErrors.length; i++) {
      record(`external_consumer:${i}`, 'libnode_link', 'FAIL', extErrors[i]);
    }
  } else {
    meta.external_consumer_verified = true;
    record(
      'external_consumer',
      'libnode_link',
      'PASS',
      `linked+booted+exit=0 binary=${ext.binary_bytes}B sha256=${ext.binary_sha256.slice(0, 12)}`,
    );
  }

  return meta;
}

/**
 * Compute deterministic differential corpus outputs across all 4 MoonBit
 * replacement modules (`path`, `punycode`, `querystring`, `string_decoder`).
 * Run identically on stock upstream Node.js v26.15.0 and on MoonBit-replaced
 * `node` / `libnode.a` runtimes.
 */
function collectDifferentialCorpus() {
  const modPath = require('node:path');
  const modPuny = require('node:punycode');
  const modQs = require('node:querystring');
  const modSd = require('node:string_decoder');
  const modDc = require('node:diagnostics_channel');

  const out = {
    punycode: {},
    querystring: {},
    pathPosix: {},
    pathWin32: {},
    stringDecoder: {},
    diagnosticsChannel: {},
  };

  // 1. punycode
  for (const s of ['mañana', '☃-⌘', '日本語', 'abc', '']) {
    const enc = modPuny.encode(s);
    out.punycode['enc:' + s] = [enc, modPuny.decode(enc)];
  }
  for (const d of ['mañana.com', '☃-⌘.com', '日本語.jp', 'user@mañana.com', 'example.com']) {
    const asc = modPuny.toASCII(d);
    out.punycode['dom:' + d] = [asc, modPuny.toUnicode(asc)];
  }

  // 2. querystring (including C1.9 edge cases)
  for (const s of ['hello world!', 'a=1&b=2', '日本語', '🚀✨', 'foo+bar%20baz', 'bad%ZZesc', 'trail%2']) {
    out.querystring['esc:' + s] = modQs.escape(s);
    out.querystring['unesc_t:' + s] = modQs.unescape(s, true);
    out.querystring['unesc_f:' + s] = modQs.unescape(s, false);
    out.querystring['buf_t:' + s] = Array.from(modQs.unescapeBuffer(s, true));
    out.querystring['buf_f:' + s] = Array.from(modQs.unescapeBuffer(s, false));
  }
  for (const broken of ['%E2%82%41', '%F0%9F%98%41', '%C0%AF', 'a+b%ZZ', 'a+b%20c']) {
    out.querystring['broken_t:' + broken] = modQs.unescape(broken, true);
    out.querystring['broken_f:' + broken] = modQs.unescape(broken, false);
  }
  out.querystring.parse_basic = Object.assign({}, modQs.parse('foo=bar&abc=xyz&abc=123&empty='));
  out.querystring.parse_emoji_sep = Object.assign(
    {},
    modQs.parse('k1🎯v1🚀k2🎯日本語🚀emoji🎯🎉', '🚀', '🎯'),
  );
  out.querystring.parse_maxkeys_empty = Object.assign(
    {},
    modQs.parse('&&a=1&b=2', '&', '=', { maxKeys: 3 }),
  );
  out.querystring.parse_maxkeys_all_empty = Object.assign(
    {},
    modQs.parse('&&&a=1', '&', '=', { maxKeys: 2 }),
  );
  out.querystring.parse_leading_amp_maxkeys1 = Object.assign(
    {},
    modQs.parse('&k=1', '&', '=', { maxKeys: 1 }),
  );
  out.querystring.parse_double_amp_maxkeys2 = Object.assign(
    {},
    modQs.parse('a=1&&b=2', '&', '=', { maxKeys: 2 }),
  );
  out.querystring.parse_maxkeys_zero = Object.assign(
    {},
    modQs.parse('a=1&b=2&c=3', '&', '=', { maxKeys: 0 }),
  );
  out.querystring.parse_maxkeys_neg = Object.assign(
    {},
    modQs.parse('a=1&b=2&c=3', '&', '=', { maxKeys: -1 }),
  );
  out.querystring.parse_overlap_sep_eq = Object.assign(
    {},
    modQs.parse('aaa==bbb===ccc==ddd', '===', '=='),
  );
  out.querystring.parse_custom_decoder = Object.assign(
    {},
    modQs.parse('a=x&b=y', '&', '=', { decodeURIComponent: (s) => s.toUpperCase() }),
  );
  let customThrowMsg = 'NO_THROW';
  try {
    modQs.parse('a=1', '&', '=', {
      decodeURIComponent: () => {
        throw new Error('custom_decoder_boom');
      },
    });
  } catch (e) {
    customThrowMsg = e && e.message ? e.message : String(e);
  }
  out.querystring.parse_custom_decoder_throw = customThrowMsg;
  out.querystring.stringify_basic = modQs.stringify({
    foo: 'bar',
    baz: ['qux', 'quux'],
    corge: '',
    n: 42n,
  });
  let loneSurrogateCode = 'NO_THROW';
  try {
    modQs.escape('\uD800');
  } catch (e) {
    loneSurrogateCode = e && e.code ? e.code : String(e);
  }
  out.querystring.lone_surrogate = loneSurrogateCode;

  // 3. path.posix (including non-ASCII glob parity)
  for (const p of ['/foo/bar//baz/asdf/quux/..', 'foo/bar/../baz/', '', '/', '/a/b/c.tar.gz', '.hidden', '..', '/..']) {
    const parsed = modPath.posix.parse(p);
    out.pathPosix[p] = {
      normalize: modPath.posix.normalize(p),
      isAbsolute: modPath.posix.isAbsolute(p),
      dirname: modPath.posix.dirname(p),
      basename: modPath.posix.basename(p),
      extname: modPath.posix.extname(p),
      parse: parsed,
      format: modPath.posix.format(parsed),
    };
  }
  out.pathPosix.join = modPath.posix.join('/foo', 'bar', 'baz/asdf', 'quux', '..');
  out.pathPosix.resolve = modPath.posix.resolve('/foo/bar', './baz');
  out.pathPosix.relative = modPath.posix.relative('/data/orandea/test/aaa', '/data/orandea/impl/bbb');
  out.pathPosix.glob_t = modPath.posix.matchesGlob('/foo/bar/baz.js', '/foo/**/*.js');
  out.pathPosix.glob_f = modPath.posix.matchesGlob('/foo/bar/baz.ts', '/foo/**/*.js');
  out.pathPosix.glob_unicode_jp = modPath.posix.matchesGlob('/日本語/ファイル.js', '/日本語/*.js');
  out.pathPosix.glob_unicode_upper = modPath.posix.matchesGlob('/café/Été.txt', '/café/[[:upper:]]*.txt');
  out.pathPosix.glob_unicode_lower = modPath.posix.matchesGlob('/mañana/año.js', '/mañana/[[:lower:]]*.js');
  out.pathPosix.glob_unicode_alpha_iter = modPath.posix.matchesGlob('々', '[[:alpha:]]');
  out.pathPosix.glob_unicode_alpha_prolong = modPath.posix.matchesGlob('ー', '[[:alpha:]]');
  out.pathPosix.glob_unicode_alpha_supp = modPath.posix.matchesGlob('𠮷', '[[:alpha:]]');
  out.pathPosix.glob_unicode_digit_thai = modPath.posix.matchesGlob('๐', '[[:digit:]]');
  out.pathPosix.glob_unicode_supp_upper = modPath.posix.matchesGlob('𝐀', '[[:upper:]]');
  out.pathPosix.glob_unicode_supp_lower = modPath.posix.matchesGlob('𝐚', '[[:lower:]]');
  out.pathPosix.glob_unicode_supp_digit = modPath.posix.matchesGlob('𝟎', '[[:digit:]]');
  out.pathPosix.glob_unicode_combining_mark = modPath.posix.matchesGlob('\u0301', '[[:alpha:]]');
  out.pathPosix.glob_unicode_punct_cjk = modPath.posix.matchesGlob('。', '[[:punct:]]');
  out.pathPosix.glob_unicode_unassigned = modPath.posix.matchesGlob('\u0378', '[[:alnum:]]');
  out.pathPosix.glob_unicode_emoji = modPath.posix.matchesGlob('😀', '[[:alpha:]]');
  out.pathPosix.glob_unicode_boundary_7f = modPath.posix.matchesGlob('\u007F', '[[:cntrl:]]');
  out.pathPosix.glob_unicode_boundary_80 = modPath.posix.matchesGlob('\u0080', '[[:cntrl:]]');
  out.pathPosix.glob_unicode_boundary_a0 = modPath.posix.matchesGlob('\u00A0', '[[:space:]]');

  // 4. path.win32
  for (const p of ['C:\\temp\\\\foo\\bar\\..\\', '\\\\server\\share\\dir\\file.txt', 'C:foo\\bar', '', '\\', 'foo\\bar.tar.gz']) {
    const parsed = modPath.win32.parse(p);
    out.pathWin32[p] = {
      normalize: modPath.win32.normalize(p),
      isAbsolute: modPath.win32.isAbsolute(p),
      dirname: modPath.win32.dirname(p),
      basename: modPath.win32.basename(p),
      extname: modPath.win32.extname(p),
      parse: parsed,
      format: modPath.win32.format(parsed),
      namespaced: modPath.win32.toNamespacedPath(p),
    };
  }
  out.pathWin32.join = modPath.win32.join('C:\\foo', 'bar', 'baz\\..');
  out.pathWin32.resolve = modPath.win32.resolve('C:\\foo\\bar', '..\\baz');
  out.pathWin32.relative = modPath.win32.relative('C:\\orandea\\test\\aaa', 'C:\\orandea\\impl\\bbb');
  out.pathWin32.glob = modPath.win32.matchesGlob('C:\\foo\\bar.js', 'c:\\foo\\*.js');
  out.pathWin32.glob_unicode_alpha_iter = modPath.win32.matchesGlob('々', '[[:alpha:]]');
  out.pathWin32.glob_unicode_alpha_prolong = modPath.win32.matchesGlob('ー', '[[:alpha:]]');
  out.pathWin32.glob_unicode_alpha_supp = modPath.win32.matchesGlob('𠮷', '[[:alpha:]]');
  out.pathWin32.glob_unicode_digit_thai = modPath.win32.matchesGlob('๐', '[[:digit:]]');
  out.pathWin32.glob_unicode_supp_upper = modPath.win32.matchesGlob('𝐀', '[[:upper:]]');
  out.pathWin32.glob_unicode_combining_mark = modPath.win32.matchesGlob('\u0301', '[[:alpha:]]');
  out.pathWin32.glob_unicode_punct_cjk = modPath.win32.matchesGlob('。', '[[:punct:]]');
  out.pathWin32.glob_unicode_unassigned = modPath.win32.matchesGlob('\u0378', '[[:alnum:]]');

  // 5. string_decoder (including C1.10 edge cases)
  function runStream(enc, buf, step) {
    const dec = new modSd.StringDecoder(enc);
    const trace = [];
    for (let i = 0; i < buf.length; i += step) {
      const slice = buf.subarray(i, i + step);
      const text = dec.write(slice);
      const active = dec.lastTotal - dec.lastNeed;
      trace.push([
        text,
        dec.lastNeed,
        dec.lastTotal,
        Array.from(dec.lastChar.subarray(0, active)),
      ]);
    }
    trace.push([dec.end(), dec.lastNeed, dec.lastTotal, []]);
    return { encoding: dec.encoding, trace };
  }

  const utf8Sample = Buffer.from('Hello ¢ € 日本語 😀🚀!', 'utf8');
  for (const step of [1, 2, 3]) {
    out.stringDecoder['utf8_' + step] = runStream('utf8', utf8Sample, step);
  }
  out.stringDecoder.utf8_invalid_1 = runStream(
    'UTF-8',
    Buffer.from([0xE6, 0x97, 0x41, 0xF0, 0x9F, 0x98, 0xE2, 0x82, 0x41]),
    1,
  );
  out.stringDecoder.utf16le_1 = runStream('utf16le', Buffer.from('Hello 日本語 😀!', 'utf16le'), 1);
  const binSample = Buffer.from([0x00, 0x41, 0x7F, 0x80, 0xC1, 0xFB, 0xFF]);
  for (const enc of ['base64', 'base64url', 'latin1', 'ascii', 'hex']) {
    out.stringDecoder[enc + '_2'] = runStream(enc, binSample, 2);
  }
  const textDec = new modSd.StringDecoder('utf8');
  textDec.write(Buffer.from([0xE2]));
  out.stringDecoder.text_reset = [
    textDec.text(Buffer.from('xxhi'), 2),
    textDec.lastNeed,
    textDec.lastTotal,
  ];
  const e3TextDec = new modSd.StringDecoder('utf8');
  e3TextDec.write(Buffer.from([0xE3]));
  out.stringDecoder.e3_then_text0 = [
    e3TextDec.text(Buffer.from([0x81, 0x82]), 0),
    e3TextDec.lastNeed,
    e3TextDec.lastTotal,
  ];
  const e3WriteDec = new modSd.StringDecoder('utf8');
  e3WriteDec.write(Buffer.from([0xE3]));
  out.stringDecoder.e3_then_write = [
    e3WriteDec.write(Buffer.from([0x81, 0x82])),
    e3WriteDec.lastNeed,
    e3WriteDec.lastTotal,
  ];
  const rawAb = new ArrayBuffer(16);
  const u8 = new Uint8Array(rawAb);
  u8.set(Buffer.from('xx日本語yy'));
  const dv = new DataView(rawAb, 2, 9);
  const dvDec = new modSd.StringDecoder('utf8');
  out.stringDecoder.dataview_and_reuse = [
    dvDec.write(Buffer.alloc(0)),
    dvDec.write(dv),
    dvDec.end(),
    dvDec.write(u8.subarray(2, 5)),
    dvDec.end(),
  ];

  // 6. diagnostics_channel (channel, pub/sub, TracingChannel, BoundedChannel)
  {
    const chName = 'nodecute.diff.dc.basic';
    const ch = modDc.channel(chName);
    const events = [];
    const onMsg = (msg, name) => events.push([name, msg]);
    const beforeSub = [modDc.hasSubscribers(chName), ch.hasSubscribers];
    modDc.subscribe(chName, onMsg);
    const duringSub = [modDc.hasSubscribers(chName), ch.hasSubscribers];
    ch.publish({ v: 1 });
    const unsub1 = modDc.unsubscribe(chName, onMsg);
    const unsub2 = modDc.unsubscribe(chName, onMsg);
    ch.publish({ v: 2 });
    const afterSub = [modDc.hasSubscribers(chName), ch.hasSubscribers];
    out.diagnosticsChannel.basic = { beforeSub, duringSub, events, unsub1, unsub2, afterSub };

    const tc = modDc.tracingChannel('nodecute.diff.tc');
    const tcLog = [];
    const tcSubs = {
      start(ctx) { tcLog.push(['start', ctx.op]); },
      end(ctx) { tcLog.push(['end', ctx.op, ctx.result === undefined ? null : ctx.result, ctx.error ? ctx.error.message : null]); },
      error(ctx) { tcLog.push(['error', ctx.op, ctx.error.message]); },
    };
    const tcBefore = tc.hasSubscribers;
    tc.subscribe(tcSubs);
    const tcDuring = tc.hasSubscribers;
    const syncRet = tc.traceSync((a, b) => a + b, { op: 'add' }, null, 20, 22);
    let syncErr = null;
    try {
      tc.traceSync(() => { throw new Error('sync_boom'); }, { op: 'fail' });
    } catch (e) {
      syncErr = e.message;
    }
    const tcUnsub = tc.unsubscribe(tcSubs);
    out.diagnosticsChannel.tracingSync = {
      names: [tc.start.name, tc.end.name, tc.asyncStart.name, tc.asyncEnd.name, tc.error.name],
      tcBefore,
      tcDuring,
      syncRet,
      syncErr,
      tcLog,
      tcUnsub,
      tcAfter: tc.hasSubscribers,
    };

    const cbLog = [];
    const cbSubs = {
      start(ctx) { cbLog.push(['start', ctx.op]); },
      end(ctx) { cbLog.push(['end', ctx.op]); },
      asyncStart(ctx) { cbLog.push(['asyncStart', ctx.op, ctx.result === undefined ? null : ctx.result, ctx.error ? ctx.error.message : null]); },
      asyncEnd(ctx) { cbLog.push(['asyncEnd', ctx.op, ctx.result === undefined ? null : ctx.result]); },
      error(ctx) { cbLog.push(['error', ctx.op, ctx.error.message]); },
    };
    tc.subscribe(cbSubs);
    let cbVal = null;
    tc.traceCallback(
      (x, cb) => { cb(null, x * 2); },
      1,
      { op: 'cb_ok' },
      null,
      21,
      (err, res) => { cbVal = [err, res]; },
    );
    tc.unsubscribe(cbSubs);
    out.diagnosticsChannel.tracingCallback = { cbVal, cbLog };
  }

  return out;
}

function runVerification(options) {
  const checks = [];
  function record(id, category, status, detail) {
    checks.push({ id, category, status, detail });
  }

  if (!options.planPath) {
    throw new Error('--plan <path> is required');
  }
  if (!fs.existsSync(options.planPath)) {
    throw new Error(`plan file not found: ${options.planPath}`);
  }
  const plan = JSON.parse(fs.readFileSync(options.planPath, 'utf8'));
  const planErrors = validateBuildPlan(plan);
  if (planErrors.length > 0) {
    for (let i = 0; i < planErrors.length; i++) {
      record(`plan_schema:${i}`, 'plan', 'FAIL', planErrors[i]);
    }
  } else {
    record('plan_schema', 'plan', 'PASS', `profile=${plan.profile} mode=${plan.build_mode}`);
  }

  const effectiveMode = options.mode || plan.build_mode || null;

  // Explicit --mode must match plan.build_mode
  if (options.mode && plan.build_mode && options.mode !== plan.build_mode) {
    record(
      'mode_consistency',
      'plan',
      'FAIL',
      `--mode=${options.mode} conflicts with plan.build_mode=${plan.build_mode}`,
    );
  } else if (options.mode && !['executable', 'libnode', 'libnode-static'].includes(options.mode)) {
    record('mode_consistency', 'plan', 'FAIL', `unknown --mode=${options.mode}`);
  } else if (plan.build_mode) {
    record('mode_consistency', 'plan', 'PASS', `mode=${plan.build_mode}`);
  }

  // Binary format sanity check (reject fake/empty files such as build-plan.json)
  if (options.binaryPath) {
    if (!fs.existsSync(options.binaryPath)) {
      record('binary_format', 'bootstrap', 'FAIL', `missing binaryPath=${options.binaryPath}`);
    } else {
      const binBuf = fs.readFileSync(options.binaryPath);
      if (binBuf.length === 0) {
        record('binary_format', 'bootstrap', 'FAIL', 'binaryPath is empty (0 bytes)');
      } else if (effectiveMode === 'executable' && !hasValidExecutableMagic(binBuf)) {
        record(
          'binary_format',
          'bootstrap',
          'FAIL',
          `binaryPath '${options.binaryPath}' is not a valid ELF/Mach-O executable`,
        );
      } else if (effectiveMode === 'libnode-static' && !hasValidArchiveMagic(binBuf)) {
        record(
          'binary_format',
          'bootstrap',
          'FAIL',
          `binaryPath '${options.binaryPath}' is not a valid static ar archive`,
        );
      } else {
        record('binary_format', 'bootstrap', 'PASS', `format ok (${binBuf.length} bytes)`);
      }
    }
  }

  // 1. Upstream version pin parity
  if (typeof plan.upstream_tag === 'string' && process.version === plan.upstream_tag) {
    record('upstream_version', 'bootstrap', 'PASS', process.version);
  } else {
    record('upstream_version', 'bootstrap', 'FAIL', `got ${process.version}, expected ${plan.upstream_tag}`);
  }

  // 2. BuildPlan.included_capabilities vs runtime module.builtinModules
  const includedSet = new Set(Array.isArray(plan.included_capabilities) ? plan.included_capabilities : []);
  const excludedSet = new Set(Array.isArray(plan.excluded_capabilities) ? plan.excluded_capabilities : []);

  for (const cap of includedSet) {
    if (!Object.prototype.hasOwnProperty.call(KNOWN_CAPABILITIES, cap)) {
      record(`cap_unknown:${cap}`, 'plan_consistency', 'FAIL', `unknown included capability '${cap}'`);
      continue;
    }
    const mods = CAPABILITY_BUILTINS[cap];
    if (!mods) {
      if (cap === 'intl') {
        if (process.versions.icu) {
          record('cap_included:intl', 'plan_consistency', 'PASS', `icu=${process.versions.icu}`);
        } else {
          record('cap_included:intl', 'plan_consistency', 'FAIL', 'intl included in BuildPlan but process.versions.icu is missing');
        }
      } else if (cap === 'brotli') {
        if (process.versions.brotli) {
          record('cap_included:brotli', 'plan_consistency', 'PASS', `brotli=${process.versions.brotli}`);
        } else {
          record('cap_included:brotli', 'plan_consistency', 'FAIL', 'brotli included in BuildPlan but process.versions.brotli is missing');
        }
      } else if (cap === 'zstd') {
        if (process.versions.zstd) {
          record('cap_included:zstd', 'plan_consistency', 'PASS', `zstd=${process.versions.zstd}`);
        } else {
          record('cap_included:zstd', 'plan_consistency', 'FAIL', 'zstd included in BuildPlan but process.versions.zstd is missing');
        }
      }
      continue;
    }
    for (const modId of mods) {
      const listed = hasBuiltinModule(modId);
      let loaded = false;
      let loadErr = '';
      try {
        require('node:' + modId);
        loaded = true;
      } catch (e) {
        loadErr = e && e.code ? e.code : String(e);
      }
      if (listed && loaded) {
        record(`builtin_included:${modId}`, 'plan_consistency', 'PASS', `cap=${cap}`);
      } else {
        record(
          `builtin_included:${modId}`,
          'plan_consistency',
          'FAIL',
          `cap=${cap} listed=${listed} loaded=${loaded} err=${loadErr}`,
        );
      }
    }
  }

  // 3. BuildPlan.excluded_capabilities vs runtime module.builtinModules & codecs
  for (const cap of excludedSet) {
    if (!Object.prototype.hasOwnProperty.call(KNOWN_CAPABILITIES, cap)) {
      record(`cap_unknown:${cap}`, 'plan_consistency', 'FAIL', `unknown excluded capability '${cap}'`);
      continue;
    }
    const mods = CAPABILITY_BUILTINS[cap];
    if (mods) {
      for (const modId of mods) {
        const listed = hasBuiltinModule(modId);
        let threwExpected = false;
        let actualErr = 'LOADED_UNEXPECTEDLY';
        try {
          require('node:' + modId);
        } catch (e) {
          actualErr = e && e.code ? e.code : String(e);
          if (actualErr === 'ERR_UNKNOWN_BUILTIN_MODULE' || actualErr === 'ERR_NO_CRYPTO') {
            threwExpected = true;
          }
        }
        if (!listed && threwExpected) {
          record(`builtin_excluded:${modId}`, 'plan_consistency', 'EXCLUDED', `cap=${cap} err=${actualErr}`);
        } else {
          record(
            `builtin_excluded:${modId}`,
            'plan_consistency',
            'FAIL',
            `cap=${cap} listed=${listed} err=${actualErr}`,
          );
        }
      }
    }

    if (cap === 'wasi') {
      if (!process.versions.uvwasi) {
        record('version_excluded:uvwasi', 'plan_consistency', 'EXCLUDED', 'process.versions.uvwasi absent');
      } else {
        record('version_excluded:uvwasi', 'plan_consistency', 'FAIL', `unexpected uvwasi=${process.versions.uvwasi}`);
      }
    } else if (cap === 'brotli') {
      const zlib = require('node:zlib');
      let errCode = 'NO_THROW';
      try {
        zlib.brotliCompressSync(Buffer.from('test'));
      } catch (e) {
        errCode = e && e.code ? e.code : String(e);
      }
      if (!process.versions.brotli && errCode === 'ERR_BROTLI_DISABLED') {
        record('codec_excluded:brotli', 'plan_consistency', 'EXCLUDED', errCode);
      } else {
        record('codec_excluded:brotli', 'plan_consistency', 'FAIL', `versions.brotli=${process.versions.brotli} err=${errCode}`);
      }
    } else if (cap === 'zstd') {
      const zlib = require('node:zlib');
      let errCode = 'NO_THROW';
      try {
        zlib.zstdCompressSync(Buffer.from('test'));
      } catch (e) {
        errCode = e && e.code ? e.code : String(e);
      }
      if (!process.versions.zstd && errCode === 'ERR_ZSTD_DISABLED') {
        record('codec_excluded:zstd', 'plan_consistency', 'EXCLUDED', errCode);
      } else {
        record('codec_excluded:zstd', 'plan_consistency', 'FAIL', `versions.zstd=${process.versions.zstd} err=${errCode}`);
      }
    } else if (cap === 'intl') {
      if (!process.versions.icu) {
        record('version_excluded:icu', 'plan_consistency', 'EXCLUDED', 'process.versions.icu absent');
      } else {
        record('version_excluded:icu', 'plan_consistency', 'FAIL', `unexpected icu=${process.versions.icu}`);
      }
    } else if (cap === 'crypto') {
      if (!process.versions.openssl) {
        record('version_excluded:openssl', 'plan_consistency', 'EXCLUDED', 'process.versions.openssl absent');
      } else {
        record('version_excluded:openssl', 'plan_consistency', 'FAIL', `unexpected openssl=${process.versions.openssl}`);
      }
    }
  }

  // 4. Retained compression (gzip/deflate, plus zstd/brotli when included) sanity
  if (includedSet.has('compression')) {
    const zlib = require('node:zlib');
    const rt = zlib.gunzipSync(zlib.gzipSync(Buffer.from('nodecute-zlib-check'))).toString('utf8');
    if (process.versions.zlib && rt === 'nodecute-zlib-check') {
      record('zlib_gzip_roundtrip', 'runtime', 'PASS', `zlib=${process.versions.zlib}`);
    } else {
      record('zlib_gzip_roundtrip', 'runtime', 'FAIL', `zlib=${process.versions.zlib} rt=${rt}`);
    }
  }
  if (includedSet.has('zstd')) {
    const zlib = require('node:zlib');
    try {
      const sample = Buffer.from(JSON.stringify({ session: 'nodecute-dsh-zstd' }) + '\n');
      const compressed = zlib.zstdCompressSync(sample, {
        params: { [zlib.constants.ZSTD_c_checksumFlag]: 1 },
      });
      const rt = zlib.zstdDecompressSync(compressed);
      if (process.versions.zstd && Buffer.compare(rt, sample) === 0) {
        record('zlib_zstd_roundtrip', 'runtime', 'PASS', `zstd=${process.versions.zstd}`);
      } else {
        record('zlib_zstd_roundtrip', 'runtime', 'FAIL', `zstd=${process.versions.zstd} mismatch`);
      }
    } catch (e) {
      record('zlib_zstd_roundtrip', 'runtime', 'FAIL', `zstd error: ${e && e.code ? e.code : String(e)}`);
    }
  }
  if (includedSet.has('brotli')) {
    const zlib = require('node:zlib');
    try {
      const sample = Buffer.from('nodecute-brotli-check');
      const rt = zlib.brotliDecompressSync(zlib.brotliCompressSync(sample)).toString('utf8');
      if (process.versions.brotli && rt === 'nodecute-brotli-check') {
        record('zlib_brotli_roundtrip', 'runtime', 'PASS', `brotli=${process.versions.brotli}`);
      } else {
        record('zlib_brotli_roundtrip', 'runtime', 'FAIL', `brotli=${process.versions.brotli} rt=${rt}`);
      }
    } catch (e) {
      record('zlib_brotli_roundtrip', 'runtime', 'FAIL', `brotli error: ${e && e.code ? e.code : String(e)}`);
    }
  }

  // 5. js2c generated file checks (exact C++ declaration / registration matching, fail-closed)
  const js2cExcludes = Array.isArray(plan.js2c_excludes) ? plan.js2c_excludes : [];
  if (options.js2cFile) {
    if (!fs.existsSync(options.js2cFile)) {
      record('js2c_exists', 'physical_elimination', 'FAIL', `missing ${options.js2cFile}`);
    } else {
      const text = fs.readFileSync(options.js2cFile, 'utf8');
      const parsedJs2c = parseJs2cEmbeddedModules(text);
      if (
        text.length < 100000 ||
        !parsedJs2c.rawDefs.has('fs_raw') ||
        !parsedJs2c.sourceMapKeys.has('fs') ||
        !parsedJs2c.registeredResources.has('fs_resource')
      ) {
        record(
          'js2c_sanity',
          'physical_elimination',
          'FAIL',
          `invalid node_javascript.cc size=${text.length} fs_raw=${parsedJs2c.rawDefs.has('fs_raw')} fs_map=${parsedJs2c.sourceMapKeys.has('fs')} fs_reg=${parsedJs2c.registeredResources.has('fs_resource')}`,
        );
      } else {
        record(
          'js2c_sanity',
          'physical_elimination',
          'PASS',
          `size=${text.length} raw_defs=${parsedJs2c.rawDefs.size} source_map=${parsedJs2c.sourceMapKeys.size}`,
        );
      }
      for (const cap of excludedSet) {
        const syms = EXCLUDED_JS2C_SYMBOLS[cap] || [];
        for (const sym of syms) {
          const fileId = EXCLUDED_JS2C_FILE_IDS[sym] || null;
          const hits = findJs2cSymbolHits(parsedJs2c, sym, fileId);
          if (hits.length > 0) {
            record(`js2c_excluded:${sym}`, 'physical_elimination', 'FAIL', `${sym} still embedded (${hits.join(', ')})`);
          } else {
            record(`js2c_excluded:${sym}`, 'physical_elimination', 'EXCLUDED', 'absent from exact js2c declarations and registrations');
          }
        }
      }
      // Also verify every concrete path/prefix in plan.js2c_excludes is absent from BuiltinSourceMap & rawDefs.
      for (const ex of js2cExcludes) {
        if (!ex.startsWith('lib/')) continue;
        const inner = ex.slice(4);
        if (ex.endsWith('/')) {
          const matchedKeys = [];
          for (const key of parsedJs2c.sourceMapKeys.keys()) {
            if (key.startsWith(inner)) matchedKeys.push(key);
          }
          if (matchedKeys.length > 0) {
            record(
              `js2c_exclude_path:${ex}`,
              'physical_elimination',
              'FAIL',
              `excluded prefix '${ex}' still has embedded builtin(s): ${matchedKeys.join(', ')}`,
            );
          } else {
            record(`js2c_exclude_path:${ex}`, 'physical_elimination', 'EXCLUDED', 'prefix absent from BuiltinSourceMap');
          }
        } else if (inner.endsWith('.js') || inner.endsWith('.mjs')) {
          const fileId = inner.replace(/\.(m?js)$/, '');
          const rawSym = fileId.replace(/[.\-/]/g, '_') + '_raw';
          const hits = findJs2cSymbolHits(parsedJs2c, rawSym, fileId);
          if (hits.length > 0) {
            record(
              `js2c_exclude_path:${ex}`,
              'physical_elimination',
              'FAIL',
              `excluded file '${ex}' still embedded (${hits.join(', ')})`,
            );
          } else {
            record(`js2c_exclude_path:${ex}`, 'physical_elimination', 'EXCLUDED', 'absent from exact js2c declarations and registrations');
          }
        }
      }
    }
  } else if (js2cExcludes.length > 0) {
    record(
      'js2c_checks',
      'physical_elimination',
      'FAIL',
      '--js2c-file is required when plan.js2c_excludes is non-empty',
    );
  } else {
    record('js2c_checks', 'physical_elimination', 'SKIPPED', 'plan.js2c_excludes is empty');
  }

  // 6. Embedded MoonBit provenance verification inside compiled binary / static SDK archives
  const replacements = Array.isArray(plan.moonbit_replacements) ? plan.moonbit_replacements : [];
  if (replacements.length > 0) {
    if (!options.binaryPath || !fs.existsSync(options.binaryPath)) {
      record('binary_provenance', 'moonbit_replacement', 'FAIL', `missing binaryPath=${options.binaryPath}`);
    } else {
      const binBuf = fs.readFileSync(options.binaryPath);
      if (binBuf.length === 0) {
        record('binary_provenance', 'moonbit_replacement', 'FAIL', 'empty binary');
      } else {
        const scanTargets = [{ name: path.basename(options.binaryPath), buf: binBuf }];
        // In Node.js v26.15.0 static builds, node_javascript.o lives in libnode_base.a
        // while libnode.a holds node_snapshot_stub.o; include staged libnode_base.a from sdk-manifest.
        if (effectiveMode === 'libnode-static' && options.sdkManifest && fs.existsSync(options.sdkManifest)) {
          try {
            const sdkRoot = options.sdkRoot || path.dirname(path.resolve(options.sdkManifest));
            const manifest = JSON.parse(fs.readFileSync(options.sdkManifest, 'utf8'));
            if (Array.isArray(manifest.archives)) {
              const baseEntry = manifest.archives.find((a) => a && a.logical_name === 'libnode_base.a');
              if (baseEntry && baseEntry.relative_path) {
                const basePath = path.join(sdkRoot, baseEntry.relative_path);
                if (fs.existsSync(basePath)) {
                  scanTargets.push({ name: 'libnode_base.a', buf: fs.readFileSync(basePath) });
                }
              }
            }
          } catch {
            // sdk-manifest errors are reported by validateSdkAndExternalConsumer below
          }
        }
        for (const rep of replacements) {
          const marker = `nodecute:moonbit-module:${rep.module}`;
          const markerBuf = Buffer.from(marker, 'ascii');
          const hit = scanTargets.find((t) => t.buf.includes(markerBuf));
          if (hit) {
            record(`provenance:${rep.module}`, 'moonbit_replacement', 'PASS', `embedded in ${hit.name}`);
          } else {
            record(
              `provenance:${rep.module}`,
              'moonbit_replacement',
              'FAIL',
              `marker '${marker}' not found in ${scanTargets.map((t) => t.name).join(', ')}`,
            );
          }
        }
      }
    }
  }

  // 7. Static SDK & independent external consumer verification (libnode-static only)
  let linkMeta = {
    sdk_manifest_verified: false,
    external_consumer_verified: false,
    sdk_manifest_sha256: null,
    external_consumer_result: null,
    embedtest_result: null,
  };
  if (effectiveMode === 'libnode-static') {
    linkMeta = validateSdkAndExternalConsumer(options, plan, record);
  } else {
    record(
      'libnode_static_link',
      'libnode_link',
      'SKIPPED',
      `mode=${effectiveMode} does not perform static libnode SDK linking`,
    );
  }

  // 8. Strict differential verification against stock upstream Node.js v26.15.0 corpus
  const actualCwd = process.cwd();
  const actualCorpus = collectDifferentialCorpus();
  const diffMeta = {
    expected_sha256: null,
    sections_verified: 0,
    cases_verified: 0,
    cases_total: 0,
    actual_cwd: actualCwd,
    actual_argv: process.argv.slice(),
    actual_env: {
      PWD: process.env.PWD || null,
      LANG: process.env.LANG || null,
      LC_ALL: process.env.LC_ALL || null,
      TZ: process.env.TZ || null,
    },
    oracle_cwd: null,
    oracle_argv: null,
    oracle_env: null,
  };
  for (const sec of REQUIRED_DIFF_SECTIONS) {
    diffMeta.cases_total += Object.keys(actualCorpus[sec]).length;
  }

  if (options.diffMeta) {
    if (!fs.existsSync(options.diffMeta)) {
      record('diff_meta', 'differential', 'FAIL', `missing --diff-meta file: ${options.diffMeta}`);
    } else {
      try {
        const expMeta = JSON.parse(fs.readFileSync(options.diffMeta, 'utf8'));
        if (!isPlainObject(expMeta) || typeof expMeta.cwd !== 'string' || expMeta.cwd.length === 0) {
          record('diff_meta', 'differential', 'FAIL', 'invalid --diff-meta JSON (missing non-empty cwd)');
        } else {
          diffMeta.oracle_cwd = expMeta.cwd;
          diffMeta.oracle_argv = Array.isArray(expMeta.argv) ? expMeta.argv : null;
          diffMeta.oracle_env = isPlainObject(expMeta.env) ? expMeta.env : null;
          if (expMeta.cwd === actualCwd) {
            record('diff_cwd', 'differential', 'PASS', `cwd=${actualCwd}`);
          } else {
            record(
              'diff_cwd',
              'differential',
              'FAIL',
              `oracle cwd '${expMeta.cwd}' != actual cwd '${actualCwd}' (no path normalization applied)`,
            );
          }
        }
      } catch (e) {
        record('diff_meta', 'differential', 'FAIL', `invalid --diff-meta JSON: ${e.message}`);
      }
    }
  }

  if (options.diffAgainst) {
    if (!fs.existsSync(options.diffAgainst)) {
      record('diff_corpus', 'differential', 'FAIL', `missing --diff-against file: ${options.diffAgainst}`);
    } else {
      const rawExpected = fs.readFileSync(options.diffAgainst);
      diffMeta.expected_sha256 = sha256Hex(rawExpected);
      const expectedCorpus = JSON.parse(rawExpected.toString('utf8'));
      if (!isPlainObject(expectedCorpus)) {
        record('diff_corpus', 'differential', 'FAIL', 'expected differential corpus root must be a JSON object');
      } else {
        const expectedKeys = Object.keys(expectedCorpus);
        for (const k of expectedKeys) {
          if (!REQUIRED_DIFF_SECTIONS.includes(k)) {
            record(`diff_extra:${k}`, 'differential', 'FAIL', `unexpected extra section '${k}' in expected corpus`);
          }
        }
        for (const section of REQUIRED_DIFF_SECTIONS) {
          if (!Object.prototype.hasOwnProperty.call(expectedCorpus, section)) {
            record(`diff:${section}`, 'differential', 'FAIL', `missing required section '${section}' in expected corpus`);
            continue;
          }
          const expSec = expectedCorpus[section];
          const actSec = actualCorpus[section];
          if (!isPlainObject(expSec)) {
            record(`diff:${section}`, 'differential', 'FAIL', `expected section '${section}' must be an object`);
            continue;
          }
          const expCaseKeys = Object.keys(expSec);
          const actCaseKeys = Object.keys(actSec);
          if (expCaseKeys.length === 0) {
            record(`diff:${section}`, 'differential', 'FAIL', `expected section '${section}' is empty (0 cases)`);
            continue;
          }
          const missingKeys = actCaseKeys.filter((k) => !Object.prototype.hasOwnProperty.call(expSec, k));
          const extraKeys = expCaseKeys.filter((k) => !Object.prototype.hasOwnProperty.call(actSec, k));
          if (missingKeys.length > 0 || extraKeys.length > 0) {
            record(
              `diff:${section}`,
              'differential',
              'FAIL',
              `case key mismatch: missing=[${missingKeys.join(',')}] extra=[${extraKeys.join(',')}]`,
            );
            continue;
          }
          try {
            assert.deepEqual(actSec, expSec);
            diffMeta.sections_verified += 1;
            diffMeta.cases_verified += expCaseKeys.length;
            record(
              `diff:${section}`,
              'differential',
              'PASS',
              `${expCaseKeys.length}/${actCaseKeys.length} cases 100% parity with upstream ${PINNED_UPSTREAM_TAG}`,
            );
          } catch (err) {
            record(`diff:${section}`, 'differential', 'FAIL', err.message);
          }
        }
      }
    }
  } else if (options.diagnosticPartial) {
    record('diff_corpus', 'differential', 'SKIPPED', '--diff-against omitted in --diagnostic-partial mode');
  } else {
    record('diff_corpus', 'differential', 'FAIL', '--diff-against <path> is required (pass --diagnostic-partial for diagnostic-only runs)');
  }

  const counts = { PASS: 0, FAIL: 0, EXCLUDED: 0, SKIPPED: 0 };
  for (const c of checks) {
    counts[c.status] = (counts[c.status] || 0) + 1;
  }

  const buildPlanSha256 = sha256File(options.planPath).sha256;
  const report = {
    mode: effectiveMode,
    profile: plan.profile || null,
    node_version: process.version,
    build_plan_sha256: buildPlanSha256,
    diagnostic_partial: Boolean(options.diagnosticPartial),
    synthetic: Boolean(options.synthetic),
    differential: diffMeta,
    sdk_manifest_verified: linkMeta.sdk_manifest_verified,
    external_consumer: linkMeta.external_consumer_result,
    embedtest: linkMeta.embedtest_result,
    counts,
    checks,
  };

  const verdict = computeAdoptionVerdict(options, plan, report, linkMeta);
  report.adoption_allowed = verdict.adoptionAllowed;
  report.classification = verdict.classification;
  report.adoption_reasons = verdict.adoptionReasons;

  if (options.reportPath) {
    fs.writeFileSync(options.reportPath, JSON.stringify(report, null, 2) + '\n', 'utf8');
  }

  if (options.evidenceOut) {
    emitIntegrationEvidence(options, plan, report, linkMeta, verdict);
  }

  if (verdict.failed) {
    for (const c of checks.filter((x) => x.status === 'FAIL')) {
      console.error(`  FAIL [${c.category}] ${c.id}: ${c.detail}`);
    }
    if (verdict.partialBlocked) {
      console.error('  FAIL [diagnostic] partial diagnostic run cannot return overall success');
    }
    process.exitCode = 1;
    if (options.throwOnFail) {
      throw new Error(`nodecute verification failed with ${counts.FAIL} failures`);
    }
  } else {
    console.log(
      `[nodecute-verify] profile=${report.profile} mode=${report.mode} ` +
        `PASS=${counts.PASS} EXCLUDED=${counts.EXCLUDED} SKIPPED=${counts.SKIPPED} FAIL=${counts.FAIL} ` +
        `diff=${diffMeta.cases_verified}/${diffMeta.cases_total} classification=${verdict.classification}`,
    );
  }
  return report;
}

function categoryStatus(checks, cat) {
  const sub = checks.filter((c) => c.category === cat);
  if (sub.length === 0) return 'NOT_RUN';
  if (sub.some((c) => c.status === 'FAIL')) return 'FAIL';
  if (sub.every((c) => c.status === 'SKIPPED')) return 'SKIP';
  if (sub.some((c) => c.status === 'PASS' || c.status === 'EXCLUDED')) return 'PASS';
  return 'NOT_RUN';
}

/**
 * Single shared fail-closed verdict evaluator used by both runVerification()
 * and emitIntegrationEvidence(). Any check failure (including runtime,
 * differential, physical elimination, or unknown replacement provenance),
 * partial/synthetic/dirty run, or missing/zero sourceSha blocks adoption.
 */
function computeAdoptionVerdict(options, plan, report, linkMeta) {
  const safeChecks = Array.isArray(report.checks) ? report.checks : [];
  const counts = report.counts || { PASS: 0, FAIL: 0, EXCLUDED: 0, SKIPPED: 0 };
  const safeLinkMeta = linkMeta || {
    sdk_manifest_verified: Boolean(report.sdk_manifest_verified),
    external_consumer_verified: Boolean(report.external_consumer && report.external_consumer.exit_code === 0),
  };
  const reasons = [];

  const planOk = categoryStatus(safeChecks, 'plan');
  const consistencyOk = categoryStatus(safeChecks, 'plan_consistency');
  const physOk = categoryStatus(safeChecks, 'physical_elimination');
  const runtimeOk = categoryStatus(safeChecks, 'runtime');
  const diffOk = categoryStatus(safeChecks, 'differential');
  const provOk = categoryStatus(safeChecks, 'moonbit_replacement');
  const bootstrapRaw = categoryStatus(safeChecks, 'bootstrap');

  const needsPhys = Array.isArray(plan.js2c_excludes) && plan.js2c_excludes.length > 0;
  let planCheckStatus = 'FAIL';
  if (planOk === 'PASS' && consistencyOk === 'PASS' && (!needsPhys || physOk === 'PASS')) {
    planCheckStatus = 'PASS';
  }

  const replacements = Array.isArray(plan.moonbit_replacements) ? plan.moonbit_replacements : [];
  const hasReplacements = replacements.length > 0;

  let modulesDiffStatus = null;
  let unknownOrMissingProv = [];
  if (hasReplacements) {
    for (const rep of replacements) {
      if (!isPlainObject(rep) || !Object.prototype.hasOwnProperty.call(KNOWN_REPLACEMENTS, rep.module)) {
        unknownOrMissingProv.push(`unknown:${rep && rep.module}`);
        continue;
      }
      const provHit = safeChecks.find(
        (c) => c.id === `provenance:${rep.module}` && c.category === 'moonbit_replacement' && c.status === 'PASS',
      );
      if (!provHit) {
        unknownOrMissingProv.push(`missing_provenance:${rep.module}`);
      }
    }
    const diffMeta = report.differential || {};
    const allDiffMatched =
      diffOk === 'PASS' &&
      provOk === 'PASS' &&
      unknownOrMissingProv.length === 0 &&
      diffMeta.sections_verified === REQUIRED_DIFF_SECTIONS.length &&
      diffMeta.cases_verified > 0 &&
      diffMeta.cases_verified === diffMeta.cases_total;
    modulesDiffStatus = allDiffMatched ? 'PASS' : 'FAIL';
  }

  // Reflect runtime failures (and unmapped category failures such as differential when no replacements)
  // directly into nodecute.bootstrap so required check consumers always see FAIL.
  const failedRuntimeIds = safeChecks
    .filter((c) => c.category === 'runtime' && c.status === 'FAIL')
    .map((c) => c.id);
  const failedUnmappedDiffIds = !hasReplacements
    ? safeChecks.filter((c) => c.category === 'differential' && c.status === 'FAIL').map((c) => c.id)
    : [];
  const failedOtherIds = safeChecks
    .filter(
      (c) =>
        c.status === 'FAIL' &&
        !['plan', 'plan_consistency', 'physical_elimination', 'bootstrap', 'runtime', 'libnode_link', 'differential', 'moonbit_replacement'].includes(c.category),
    )
    .map((c) => c.id);

  let bootstrapStatus = bootstrapRaw;
  if (
    bootstrapRaw === 'FAIL' ||
    runtimeOk === 'FAIL' ||
    failedRuntimeIds.length > 0 ||
    failedUnmappedDiffIds.length > 0 ||
    failedOtherIds.length > 0
  ) {
    bootstrapStatus = 'FAIL';
  }

  let linkStatus;
  let linkDetail;
  if (report.mode === 'libnode-static') {
    if (safeLinkMeta.sdk_manifest_verified && safeLinkMeta.external_consumer_verified) {
      linkStatus = 'PASS';
      linkDetail = 'sdk-manifest + empty external consumer linked/booted/exit=0';
    } else if (options.diagnosticPartial && !options.sdkManifest && !options.externalConsumerResult) {
      linkStatus = 'NOT_RUN';
      linkDetail = 'NOT_RUN: static SDK / external consumer omitted in --diagnostic-partial mode';
    } else {
      linkStatus = 'FAIL';
      linkDetail = `sdk_manifest_ok=${Boolean(safeLinkMeta.sdk_manifest_verified)} external_consumer_ok=${Boolean(safeLinkMeta.external_consumer_verified)}`;
    }
  } else {
    linkStatus = 'SKIP';
    linkDetail = `SKIPPED: mode=${report.mode} does not perform static libnode linking`;
  }

  const partialBlocked = Boolean(options.diagnosticPartial) && !options.diffAgainst;
  const anyCheckFail = safeChecks.some((c) => c.status === 'FAIL');
  const failCount = Number(counts.FAIL || 0);
  const passCount = Number(counts.PASS || 0);

  if (failCount > 0 || anyCheckFail) reasons.push(`fail_count=${failCount}`);
  if (passCount === 0) reasons.push('no_passing_checks');
  if (partialBlocked) reasons.push('partial_diagnostic_without_diff');
  if (options.diagnosticPartial || report.diagnostic_partial) reasons.push('diagnostic_partial');
  if (options.synthetic || report.synthetic) reasons.push('synthetic');
  if (options.dirty) {
    reasons.push('dirty_working_tree');
    if (!isValidNonZeroHex(options.diffDigest, 64)) {
      reasons.push('missing_or_invalid_diff_digest');
    }
  }
  if (!isValidNonZeroHex(options.sourceSha, 40)) {
    reasons.push('missing_or_zero_source_sha');
  }
  if (planCheckStatus !== 'PASS') reasons.push(`nodecute.plan=${planCheckStatus}`);
  if (bootstrapStatus !== 'PASS') reasons.push(`nodecute.bootstrap=${bootstrapStatus}`);
  if (report.mode === 'libnode-static' && linkStatus !== 'PASS') {
    reasons.push(`nodecute.libnode.link=${linkStatus}`);
  }
  if (hasReplacements && modulesDiffStatus !== 'PASS') {
    reasons.push(`nodecute.modules.diff=${modulesDiffStatus}`);
  }
  if (unknownOrMissingProv.length > 0) {
    reasons.push(`unverified_replacements=[${unknownOrMissingProv.join(',')}]`);
  }

  const failed =
    failCount > 0 ||
    anyCheckFail ||
    passCount === 0 ||
    partialBlocked ||
    planCheckStatus === 'FAIL' ||
    bootstrapStatus === 'FAIL' ||
    (report.mode === 'libnode-static' && linkStatus !== 'PASS' && !options.diagnosticPartial) ||
    (hasReplacements && modulesDiffStatus === 'FAIL');
  const adoptionAllowed = reasons.length === 0;
  const classification = adoptionAllowed ? 'adoption-candidate' : 'diagnostic-only';

  return {
    failed,
    partialBlocked,
    adoptionAllowed,
    classification,
    adoptionReasons: reasons,
    planCheckStatus,
    bootstrapStatus,
    failedRuntimeIds,
    failedUnmappedDiffIds,
    failedOtherIds,
    linkStatus,
    linkDetail,
    modulesDiffStatus,
    hasReplacements,
    unknownOrMissingProv,
  };
}

function emitIntegrationEvidence(options, plan, report, linkMeta, precomputedVerdict) {
  const verdict = precomputedVerdict || computeAdoptionVerdict(options, plan, report, linkMeta);
  const safeLinkMeta = linkMeta || {};
  const sdkRoot = safeLinkMeta.sdk_root_resolved || (options.sdkRoot ? path.resolve(options.sdkRoot) : null);

  const artifacts = [];
  const addedNames = new Set();
  function resolveArtifactName(filePath, explicitName) {
    if (explicitName) return explicitName.split(path.sep).join('/');
    if (sdkRoot) {
      const abs = path.resolve(filePath);
      if (isPathInsideRoot(sdkRoot, abs)) {
        return path.relative(sdkRoot, abs).split(path.sep).join('/');
      }
    }
    return path.basename(filePath);
  }
  function addArtifact(filePath, explicitName) {
    if (!filePath || !fs.existsSync(filePath)) return '';
    const name = resolveArtifactName(filePath, explicitName);
    if (!addedNames.has(name)) {
      const h = sha256File(filePath);
      artifacts.push({ name, sha256: h.sha256, bytes: h.bytes });
      addedNames.add(name);
    }
    return name;
  }

  const reportName = addArtifact(options.reportPath);
  const planArtName = addArtifact(options.planPath, 'build-plan.json');
  addArtifact(options.binaryPath);
  const manifestName = addArtifact(options.sdkManifest);
  if (sdkRoot && safeLinkMeta.export_list_rel_path) {
    addArtifact(path.join(sdkRoot, safeLinkMeta.export_list_rel_path), safeLinkMeta.export_list_rel_path);
  }
  const extConsumerName = addArtifact(options.externalConsumerResult);
  addArtifact(options.embedtestResult);

  const primaryEvidence = reportName || manifestName || planArtName || '';
  const linkEvidence =
    verdict.linkStatus === 'PASS'
      ? extConsumerName || manifestName || primaryEvidence
      : primaryEvidence;

  const physOk = categoryStatus(report.checks || [], 'physical_elimination');
  const bootstrapDetailParts = [`node=${process.version}`];
  if (verdict.failedRuntimeIds.length > 0) {
    bootstrapDetailParts.push(`failed_runtime=[${verdict.failedRuntimeIds.join(',')}]`);
  }
  if (verdict.failedUnmappedDiffIds.length > 0) {
    bootstrapDetailParts.push(`failed_diff=[${verdict.failedUnmappedDiffIds.join(',')}]`);
  }
  if (verdict.failedOtherIds.length > 0) {
    bootstrapDetailParts.push(`failed_other=[${verdict.failedOtherIds.join(',')}]`);
  }

  const checks = [
    {
      id: 'nodecute.plan',
      status: verdict.planCheckStatus,
      detail: `profile=${plan.profile} mode=${plan.build_mode} excluded=${report.counts.EXCLUDED} physical_elimination=${physOk}`,
      evidence: primaryEvidence,
    },
    {
      id: 'nodecute.bootstrap',
      status: verdict.bootstrapStatus,
      detail: bootstrapDetailParts.join(' '),
      evidence: primaryEvidence,
    },
    {
      id: 'nodecute.libnode.link',
      status: verdict.linkStatus,
      detail: verdict.linkDetail,
      evidence: linkEvidence,
    },
  ];
  if (verdict.hasReplacements) {
    const provSuffix =
      verdict.unknownOrMissingProv.length > 0
        ? ` unverified=[${verdict.unknownOrMissingProv.join(',')}]`
        : '';
    checks.push({
      id: 'nodecute.modules.diff',
      status: verdict.modulesDiffStatus,
      detail: `cases=${report.differential.cases_verified}/${report.differential.cases_total} sections=${report.differential.sections_verified}/${REQUIRED_DIFF_SECTIONS.length}${provSuffix}`,
      evidence: primaryEvidence,
    });
  }

  const buildPlanSha256 =
    report.build_plan_sha256 ||
    (options.planPath && fs.existsSync(options.planPath) ? sha256File(options.planPath).sha256 : null);

  const ev = {
    schemaVersion: 1,
    repository: 'f4ah6o/nodecute',
    sourceSha: options.sourceSha || ZERO_SHA40,
    ...(options.prHeadSha ? { prHeadSha: options.prHeadSha } : {}),
    ...(options.runId ? { runId: String(options.runId) } : {}),
    ...(options.runAttempt ? { runAttempt: String(options.runAttempt) } : {}),
    dirty: Boolean(options.dirty),
    ...(options.dirty ? { diffDigest: options.diffDigest || '' } : {}),
    measured: !options.diagnosticPartial && !options.synthetic && !report.diagnostic_partial && !report.synthetic,
    os: process.platform === 'darwin' ? 'darwin' : 'linux',
    arch: normalizeArch(process.arch),
    toolchain: {
      node: process.version,
    },
    profile: plan.profile || 'unknown',
    dependencies: {
      nodejs: `${plan.upstream_tag}@${plan.upstream_commit}`,
    },
    metrics: {
      pass: report.counts.PASS,
      excluded: report.counts.EXCLUDED,
      skipped: report.counts.SKIPPED,
      fail: report.counts.FAIL,
      diff_cases_verified: report.differential.cases_verified,
      diff_cases_total: report.differential.cases_total,
      sdk_manifest_verified: Boolean(safeLinkMeta.sdk_manifest_verified),
      external_consumer_verified: Boolean(safeLinkMeta.external_consumer_verified),
      adoptionAllowed: verdict.adoptionAllowed,
      classification: verdict.classification,
      adoptionReasons: verdict.adoptionReasons,
      ...(buildPlanSha256 ? { buildPlanSha256 } : {}),
      ...(safeLinkMeta.sdk_content_sha256 ? { sdkContentSha256: safeLinkMeta.sdk_content_sha256 } : {}),
    },
    artifacts,
    checks,
  };
  fs.writeFileSync(options.evidenceOut, JSON.stringify(ev, null, 2) + '\n', 'utf8');
  return ev;
}

const VALUE_OPTIONS = {
  '--plan': 'planPath',
  '--binary': 'binaryPath',
  '--js2c-file': 'js2cFile',
  '--diff-against': 'diffAgainst',
  '--diff-meta': 'diffMeta',
  '--dump-diff': 'dumpDiff',
  '--dump-diff-meta': 'dumpDiffMeta',
  '--cwd': 'cwd',
  '--report': 'reportPath',
  '--mode': 'mode',
  '--evidence-out': 'evidenceOut',
  '--source-sha': 'sourceSha',
  '--pr-head-sha': 'prHeadSha',
  '--run-id': 'runId',
  '--run-attempt': 'runAttempt',
  '--diff-digest': 'diffDigest',
  '--sdk-manifest': 'sdkManifest',
  '--sdk-root': 'sdkRoot',
  '--external-consumer-result': 'externalConsumerResult',
  '--embedtest-result': 'embedtestResult',
};

const BOOL_OPTIONS = {
  '--diagnostic-partial': 'diagnosticPartial',
  '--dirty': 'dirty',
  '--synthetic': 'synthetic',
};

const PATH_OPTION_KEYS = [
  'planPath',
  'binaryPath',
  'js2cFile',
  'diffAgainst',
  'diffMeta',
  'dumpDiff',
  'dumpDiffMeta',
  'reportPath',
  'evidenceOut',
  'sdkManifest',
  'sdkRoot',
  'externalConsumerResult',
  'embedtestResult',
];

function resolveOptionPaths(opts) {
  const out = { ...opts };
  for (const key of PATH_OPTION_KEYS) {
    if (out[key]) {
      out[key] = path.resolve(out[key]);
    }
  }
  if (out.cwd) {
    out.cwd = path.resolve(out.cwd);
  }
  return out;
}

function parseCliArgs(argv) {
  const opts = {};
  const seen = new Set();
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (Object.prototype.hasOwnProperty.call(VALUE_OPTIONS, arg)) {
      if (seen.has(arg)) {
        throw new Error(`duplicate option: ${arg}`);
      }
      seen.add(arg);
      const val = argv[++i];
      if (val === undefined || val === '' || val.startsWith('--')) {
        throw new Error(`option ${arg} requires a value`);
      }
      opts[VALUE_OPTIONS[arg]] = val;
    } else if (Object.prototype.hasOwnProperty.call(BOOL_OPTIONS, arg)) {
      if (seen.has(arg)) {
        throw new Error(`duplicate option: ${arg}`);
      }
      seen.add(arg);
      opts[BOOL_OPTIONS[arg]] = true;
    } else {
      throw new Error(`unknown or unexpected CLI argument: ${arg}`);
    }
  }
  return opts;
}

if (require.main === module) {
  try {
    const opts = resolveOptionPaths(parseCliArgs(process.argv.slice(2)));
    if (opts.dumpDiff) {
      if (opts.planPath || opts.diffAgainst) {
        throw new Error('--dump-diff cannot be combined with --plan or --diff-against');
      }
      if (opts.cwd) {
        process.chdir(opts.cwd);
      }
      const corpus = collectDifferentialCorpus();
      fs.writeFileSync(opts.dumpDiff, JSON.stringify(corpus, null, 2) + '\n', 'utf8');
      if (opts.dumpDiffMeta) {
        const meta = {
          schemaVersion: 1,
          cwd: process.cwd(),
          argv: process.argv.slice(),
          node_version: process.version,
          platform: process.platform,
          arch: normalizeArch(process.arch),
          env: {
            PWD: process.env.PWD || null,
            LANG: process.env.LANG || null,
            LC_ALL: process.env.LC_ALL || null,
            TZ: process.env.TZ || null,
          },
        };
        fs.writeFileSync(opts.dumpDiffMeta, JSON.stringify(meta, null, 2) + '\n', 'utf8');
      }
      console.log(`[nodecute-verify] wrote upstream differential baseline to ${opts.dumpDiff}`);
    } else {
      if (opts.cwd) {
        process.chdir(opts.cwd);
      }
      runVerification(opts);
    }
  } catch (err) {
    console.error(`[nodecute-verify] error: ${err && err.message ? err.message : String(err)}`);
    process.exit(1);
  }
}

module.exports = {
  PINNED_UPSTREAM_TAG,
  PINNED_UPSTREAM_COMMIT,
  REQUIRED_DIFF_SECTIONS,
  parseTargetTriple,
  normalizeArch,
  isSafeRelativePosixPath,
  isPathInsideRoot,
  containsAbsoluteBuildPath,
  listFilesRecursivePosix,
  computeSdkContentSha256,
  expectedExportListFilename,
  expectedExportListContent,
  matchesExportListContent,
  computeCompileFlags,
  computeLinkFlags,
  parseJs2cEmbeddedModules,
  findJs2cSymbolHits,
  validateBuildPlan,
  collectDifferentialCorpus,
  computeAdoptionVerdict,
  emitIntegrationEvidence,
  runVerification,
  parseCliArgs,
  resolveOptionPaths,
  categoryStatus,
  sha256Js,
};
