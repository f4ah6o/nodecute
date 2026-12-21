#!/usr/bin/env node
'use strict';

/**
 * Runtime BuildPlan consistency, MoonBit replacement provenance, bootstrap,
 * and differential verification runner for nodecute.
 *
 * Works both inside a standalone built `node` executable and inside an
 * embedded static `libnode.a` host (such as Node.js `embedtest`).
 *
 * Status taxonomy (strict):
 *   - PASS: verified active capability, provenance, or differential parity
 *   - EXCLUDED: verified absent builtin / disabled codec matching BuildPlan
 *   - FAIL: mismatch, missing provenance, unexpected load, invalid plan, or drift
 *   - SKIPPED: check explicitly not applicable to this invocation mode
 */

const assert = require('node:assert/strict');
const crypto = require('node:crypto');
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
  'strip_binary',
];

const REQUIRED_DIFF_SECTIONS = [
  'punycode',
  'querystring',
  'pathPosix',
  'pathWin32',
  'stringDecoder',
];

// Authoritative mapping from nodecute capability IDs to Node.js v26.15.0
// user-facing builtin module IDs.
const CAPABILITY_BUILTINS = {
  core: [
    'assert',
    'buffer',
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

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v);
}

function hasBuiltinModule(id) {
  const list = Module.builtinModules;
  return list.includes(id) || list.includes('node:' + id);
}

function sha256File(filePath) {
  const buf = fs.readFileSync(filePath);
  return {
    sha256: crypto.createHash('sha256').update(buf).digest('hex'),
    bytes: buf.length,
  };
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
  if (typeof plan.target !== 'string' || plan.target.length === 0) {
    errors.push("field 'target' must be a non-empty string");
  }
  if (!['executable', 'libnode', 'libnode-static'].includes(plan.build_mode)) {
    errors.push(`unknown build_mode '${plan.build_mode}'`);
  }
  if (typeof plan.upstream_tag !== 'string' || plan.upstream_tag.length === 0) {
    errors.push("field 'upstream_tag' must be a non-empty string");
  }
  if (plan.upstream_commit !== PINNED_UPSTREAM_COMMIT) {
    errors.push(
      `upstream_commit mismatch: got '${plan.upstream_commit}', expected '${PINNED_UPSTREAM_COMMIT}'`,
    );
  }
  if (typeof plan.strip_binary !== 'boolean') {
    errors.push("field 'strip_binary' must be a boolean");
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

  // Validate moonbit_replacements array
  const replacements = Array.isArray(plan.moonbit_replacements) ? plan.moonbit_replacements : null;
  if (!replacements) {
    errors.push("field 'moonbit_replacements' must be an array");
  }

  // Stop further cross-checks if structural required fields are missing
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

  // Dependency closure & configure_flag conflicts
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

  // MoonBit replacements metadata consistency
  const seenReps = new Set();
  for (let i = 0; i < replacements.length; i++) {
    const rep = replacements[i];
    if (!isPlainObject(rep)) {
      errors.push(`moonbit_replacements[${i}] must be an object`);
      continue;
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
  }

  return errors;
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

  const out = {
    punycode: {},
    querystring: {},
    pathPosix: {},
    pathWin32: {},
    stringDecoder: {},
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

  // 3. path.posix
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

  // 4. Retained compression (gzip/deflate) sanity
  if (includedSet.has('compression')) {
    const zlib = require('node:zlib');
    const rt = zlib.gunzipSync(zlib.gzipSync(Buffer.from('nodecute-zlib-check'))).toString('utf8');
    if (process.versions.zlib && rt === 'nodecute-zlib-check') {
      record('zlib_gzip_roundtrip', 'runtime', 'PASS', `zlib=${process.versions.zlib}`);
    } else {
      record('zlib_gzip_roundtrip', 'runtime', 'FAIL', `zlib=${process.versions.zlib} rt=${rt}`);
    }
  }

  // 5. js2c generated file checks (fail-closed whenever js2c_excludes is non-empty)
  const js2cExcludes = Array.isArray(plan.js2c_excludes) ? plan.js2c_excludes : [];
  if (options.js2cFile) {
    if (!fs.existsSync(options.js2cFile)) {
      record('js2c_exists', 'physical_elimination', 'FAIL', `missing ${options.js2cFile}`);
    } else {
      const text = fs.readFileSync(options.js2cFile, 'utf8');
      if (text.length < 100000 || !text.includes('fs_raw')) {
        record('js2c_sanity', 'physical_elimination', 'FAIL', `invalid node_javascript.cc size=${text.length}`);
      } else {
        record('js2c_sanity', 'physical_elimination', 'PASS', `size=${text.length}`);
      }
      for (const cap of excludedSet) {
        const syms = EXCLUDED_JS2C_SYMBOLS[cap] || [];
        for (const sym of syms) {
          if (text.includes(sym)) {
            record(`js2c_excluded:${sym}`, 'physical_elimination', 'FAIL', `${sym} still embedded`);
          } else {
            record(`js2c_excluded:${sym}`, 'physical_elimination', 'EXCLUDED', 'absent from node_javascript.cc');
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

  // 6. Embedded MoonBit provenance verification inside compiled binary / libnode.a
  const replacements = Array.isArray(plan.moonbit_replacements) ? plan.moonbit_replacements : [];
  if (replacements.length > 0) {
    if (!options.binaryPath || !fs.existsSync(options.binaryPath)) {
      record('binary_provenance', 'moonbit_replacement', 'FAIL', `missing binaryPath=${options.binaryPath}`);
    } else {
      const binBuf = fs.readFileSync(options.binaryPath);
      if (binBuf.length === 0) {
        record('binary_provenance', 'moonbit_replacement', 'FAIL', 'empty binary');
      } else {
        for (const rep of replacements) {
          const marker = `nodecute:moonbit-module:${rep.module}`;
          if (binBuf.includes(Buffer.from(marker, 'ascii'))) {
            record(`provenance:${rep.module}`, 'moonbit_replacement', 'PASS', `embedded in ${path.basename(options.binaryPath)}`);
          } else {
            record(`provenance:${rep.module}`, 'moonbit_replacement', 'FAIL', `marker '${marker}' not found in ${options.binaryPath}`);
          }
        }
      }
    }
  }

  // 7. Strict differential verification against stock upstream Node.js v26.15.0 corpus
  const actualCorpus = collectDifferentialCorpus();
  const diffMeta = {
    expected_sha256: null,
    sections_verified: 0,
    cases_verified: 0,
    cases_total: 0,
  };
  for (const sec of REQUIRED_DIFF_SECTIONS) {
    diffMeta.cases_total += Object.keys(actualCorpus[sec]).length;
  }

  if (options.diffAgainst) {
    if (!fs.existsSync(options.diffAgainst)) {
      record('diff_corpus', 'differential', 'FAIL', `missing --diff-against file: ${options.diffAgainst}`);
    } else {
      const rawExpected = fs.readFileSync(options.diffAgainst);
      diffMeta.expected_sha256 = crypto.createHash('sha256').update(rawExpected).digest('hex');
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

  const report = {
    mode: options.mode || plan.build_mode || null,
    profile: plan.profile || null,
    node_version: process.version,
    diagnostic_partial: Boolean(options.diagnosticPartial),
    differential: diffMeta,
    counts,
    checks,
  };

  if (options.reportPath) {
    fs.writeFileSync(options.reportPath, JSON.stringify(report, null, 2) + '\n', 'utf8');
  }

  if (options.evidenceOut) {
    emitIntegrationEvidence(options, plan, report);
  }

  const partialBlocked = Boolean(options.diagnosticPartial) && !options.diffAgainst;
  const failed = counts.FAIL > 0 || counts.PASS === 0 || partialBlocked;
  if (failed) {
    for (const c of checks.filter((x) => x.status === 'FAIL')) {
      console.error(`  FAIL [${c.category}] ${c.id}: ${c.detail}`);
    }
    if (partialBlocked) {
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
        `diff=${diffMeta.cases_verified}/${diffMeta.cases_total}`,
    );
  }
  return report;
}

function normalizeArch(raw) {
  if (raw === 'amd64' || raw === 'x86_64' || raw === 'x64') return 'x64';
  if (raw === 'arm64' || raw === 'aarch64') return 'arm64';
  return raw;
}

function emitIntegrationEvidence(options, plan, report) {
  const artifacts = [];
  const reportName = options.reportPath ? path.basename(options.reportPath) : '';
  if (options.reportPath && fs.existsSync(options.reportPath)) {
    const h = sha256File(options.reportPath);
    artifacts.push({ name: reportName, sha256: h.sha256, bytes: h.bytes });
  }
  if (options.binaryPath && fs.existsSync(options.binaryPath)) {
    const h = sha256File(options.binaryPath);
    artifacts.push({ name: path.basename(options.binaryPath), sha256: h.sha256, bytes: h.bytes });
  }
  const byCategoryOk = (cat) => {
    const sub = report.checks.filter((c) => c.category === cat);
    if (sub.length === 0) return 'NOT_RUN';
    return sub.some((c) => c.status === 'FAIL') ? 'FAIL' : 'PASS';
  };
  const checks = [
    {
      id: 'nodecute.plan',
      status:
        byCategoryOk('plan') === 'PASS' && byCategoryOk('plan_consistency') === 'PASS'
          ? 'PASS'
          : 'FAIL',
      detail: `profile=${plan.profile} mode=${plan.build_mode} excluded=${report.counts.EXCLUDED}`,
      evidence: reportName,
    },
    {
      id: 'nodecute.bootstrap',
      status: byCategoryOk('bootstrap'),
      detail: `node=${process.version}`,
      evidence: reportName,
    },
    {
      id: 'nodecute.libnode.link',
      status: options.binaryPath && fs.existsSync(options.binaryPath) ? 'PASS' : 'NOT_RUN',
      detail: options.binaryPath ? path.basename(options.binaryPath) : 'no binary provided',
      evidence: options.binaryPath ? path.basename(options.binaryPath) : '',
    },
  ];
  if (Array.isArray(plan.moonbit_replacements) && plan.moonbit_replacements.length > 0) {
    checks.push({
      id: 'nodecute.modules.diff',
      status:
        byCategoryOk('differential') === 'PASS' && byCategoryOk('moonbit_replacement') === 'PASS'
          ? 'PASS'
          : 'FAIL',
      detail: `cases=${report.differential.cases_verified}/${report.differential.cases_total}`,
      evidence: reportName,
    });
  }
  const ev = {
    schemaVersion: 1,
    repository: 'f4ah6o/nodecute',
    sourceSha: options.sourceSha || '0000000000000000000000000000000000000000',
    dirty: Boolean(options.dirty),
    ...(options.dirty ? { diffDigest: options.diffDigest || '' } : {}),
    measured: !options.diagnosticPartial,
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
    },
    artifacts,
    checks,
  };
  fs.writeFileSync(options.evidenceOut, JSON.stringify(ev, null, 2) + '\n', 'utf8');
}

const VALUE_OPTIONS = {
  '--plan': 'planPath',
  '--binary': 'binaryPath',
  '--js2c-file': 'js2cFile',
  '--diff-against': 'diffAgainst',
  '--dump-diff': 'dumpDiff',
  '--report': 'reportPath',
  '--mode': 'mode',
  '--evidence-out': 'evidenceOut',
  '--source-sha': 'sourceSha',
  '--diff-digest': 'diffDigest',
};

const BOOL_OPTIONS = {
  '--diagnostic-partial': 'diagnosticPartial',
  '--dirty': 'dirty',
};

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
    const opts = parseCliArgs(process.argv.slice(2));
    if (opts.dumpDiff) {
      if (opts.planPath || opts.diffAgainst) {
        throw new Error('--dump-diff cannot be combined with --plan or --diff-against');
      }
      const corpus = collectDifferentialCorpus();
      fs.writeFileSync(opts.dumpDiff, JSON.stringify(corpus, null, 2) + '\n', 'utf8');
      console.log(`[nodecute-verify] wrote upstream differential baseline to ${opts.dumpDiff}`);
    } else {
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
  validateBuildPlan,
  collectDifferentialCorpus,
  runVerification,
  parseCliArgs,
};
