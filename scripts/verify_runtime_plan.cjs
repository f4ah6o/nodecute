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
 *   - FAIL: mismatch, missing provenance, unexpected load, or behavioral drift
 *   - SKIPPED: check explicitly not applicable to this invocation mode
 */

const assert = require('node:assert/strict');
const fs = require('node:fs');
const Module = require('node:module');
const path = require('node:path');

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

function hasBuiltinModule(id) {
  const list = Module.builtinModules;
  return list.includes(id) || list.includes('node:' + id);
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

  // 2. querystring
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

  // 5. string_decoder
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
  const plan = JSON.parse(fs.readFileSync(options.planPath, 'utf8'));
  if (plan.lockfile_version !== 1) {
    record('plan_schema', 'plan', 'FAIL', `unexpected lockfile_version=${plan.lockfile_version}`);
  } else {
    record('plan_schema', 'plan', 'PASS', `profile=${plan.profile} mode=${plan.build_mode}`);
  }

  // 1. Upstream version pin parity
  if (process.version === plan.upstream_tag) {
    record('upstream_version', 'bootstrap', 'PASS', process.version);
  } else {
    record('upstream_version', 'bootstrap', 'FAIL', `got ${process.version}, expected ${plan.upstream_tag}`);
  }

  // 2. BuildPlan.included_capabilities vs runtime module.builtinModules
  const includedSet = new Set(plan.included_capabilities || []);
  const excludedSet = new Set(plan.excluded_capabilities || []);

  for (const cap of includedSet) {
    const mods = CAPABILITY_BUILTINS[cap];
    if (!mods) {
      if (cap === 'intl') {
        if (process.versions.icu) {
          record('cap_included:intl', 'plan_consistency', 'PASS', `icu=${process.versions.icu}`);
        } else {
          record('cap_included:intl', 'plan_consistency', 'FAIL', 'intl included in BuildPlan but process.versions.icu is missing');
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

  // 5. js2c generated file checks (fail-closed)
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
  } else {
    record('js2c_checks', 'physical_elimination', 'SKIPPED', '--js2c-file not provided');
  }

  // 6. Embedded MoonBit provenance verification inside compiled binary / libnode.a
  const replacements = plan.moonbit_replacements || [];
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

  // 7. Differential verification against stock upstream Node.js v26.15.0 corpus
  const actualCorpus = collectDifferentialCorpus();
  if (options.diffAgainst) {
    const expectedCorpus = JSON.parse(fs.readFileSync(options.diffAgainst, 'utf8'));
    for (const section of Object.keys(expectedCorpus)) {
      try {
        assert.deepEqual(actualCorpus[section], expectedCorpus[section]);
        record(`diff:${section}`, 'differential', 'PASS', '100% parity with upstream v26.15.0');
      } catch (err) {
        record(`diff:${section}`, 'differential', 'FAIL', err.message);
      }
    }
  } else {
    record('diff_corpus', 'differential', 'SKIPPED', '--diff-against not provided');
  }

  const counts = { PASS: 0, FAIL: 0, EXCLUDED: 0, SKIPPED: 0 };
  for (const c of checks) {
    counts[c.status] = (counts[c.status] || 0) + 1;
  }

  const report = {
    mode: options.mode || plan.build_mode,
    profile: plan.profile,
    node_version: process.version,
    counts,
    checks,
  };

  if (options.reportPath) {
    fs.writeFileSync(options.reportPath, JSON.stringify(report, null, 2) + '\n', 'utf8');
  }

  console.log(
    `[nodecute-verify] profile=${report.profile} mode=${report.mode} ` +
      `PASS=${counts.PASS} EXCLUDED=${counts.EXCLUDED} SKIPPED=${counts.SKIPPED} FAIL=${counts.FAIL}`,
  );
  if (counts.FAIL > 0 || counts.PASS === 0) {
    for (const c of checks.filter((x) => x.status === 'FAIL')) {
      console.error(`  FAIL [${c.category}] ${c.id}: ${c.detail}`);
    }
    process.exitCode = 1;
    if (options.throwOnFail) {
      throw new Error(`nodecute verification failed with ${counts.FAIL} failures`);
    }
  }
  return report;
}

function parseCliArgs(argv) {
  const opts = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--plan') opts.planPath = argv[++i];
    else if (arg === '--binary') opts.binaryPath = argv[++i];
    else if (arg === '--js2c-file') opts.js2cFile = argv[++i];
    else if (arg === '--diff-against') opts.diffAgainst = argv[++i];
    else if (arg === '--dump-diff') opts.dumpDiff = argv[++i];
    else if (arg === '--report') opts.reportPath = argv[++i];
    else if (arg === '--mode') opts.mode = argv[++i];
  }
  return opts;
}

if (require.main === module) {
  const opts = parseCliArgs(process.argv.slice(2));
  if (opts.dumpDiff) {
    const corpus = collectDifferentialCorpus();
    fs.writeFileSync(opts.dumpDiff, JSON.stringify(corpus, null, 2) + '\n', 'utf8');
    console.log(`[nodecute-verify] wrote upstream differential baseline to ${opts.dumpDiff}`);
  } else {
    runVerification(opts);
  }
}

module.exports = {
  collectDifferentialCorpus,
  runVerification,
};
