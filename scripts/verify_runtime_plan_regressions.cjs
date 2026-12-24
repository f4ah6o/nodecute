#!/usr/bin/env node
'use strict';

/**
 * Comprehensive regression suite covering:
 *   1. Exact js2c symbol/registration matching (lookalike false-positives vs real leftover embeds)
 *   2. diff:pathWin32 same-cwd parity across 2 locations & mismatched-cwd rejection (no normalization)
 *   3. #14 fail-closed integration evidence & shared adoption verdict (including runtime FAIL, zero SHA, dirty, synthetic, partial, unknown replacement)
 *   4. #15 JS vs MoonBit validateBuildPlan parity on real `cute plan` outputs
 *   5. generate_sdk_manifest.cjs target OS/arch separation, SDK-root-relative export list, body mismatch rejection, and relocated consumer link arg resolution
 *   6. cute-emoon-dsh profile parity with Zstd included and no --without-zstd
 */

const assert = require('node:assert/strict');
const { execFileSync, spawnSync } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const {
  expectedExportListContent,
  parseJs2cEmbeddedModules,
  findJs2cSymbolHits,
  validateBuildPlan,
  collectDifferentialCorpus,
  emitIntegrationEvidence,
  runVerification,
} = require('./verify_runtime_plan.cjs');
const {
  stageSdk,
  resolveSdkLinkArgs,
} = require('./generate_sdk_manifest.cjs');

const REPO_ROOT = path.resolve(__dirname, '..');
const VALID_SHA40 = '903eb1233192aedcae85bd0f8698ba265febb7d1';
const VALID_SHA64 = 'a'.repeat(64);
const ZERO_SHA40 = '0'.repeat(40);

function findCuteBin() {
  const dir = path.join(REPO_ROOT, '_build/native/debug/build/cmd/cute');
  if (!fs.existsSync(dir)) {
    throw new Error(`cute binary directory not found: ${dir} (run moon build --target native cmd/cute)`);
  }
  const hit = fs.readdirSync(dir).find((f) => {
    const p = path.join(dir, f);
    const st = fs.statSync(p);
    return st.isFile() && (st.mode & 0o111) !== 0;
  });
  if (!hit) throw new Error(`no executable cute binary in ${dir}`);
  return path.join(dir, hit);
}

function runCute(cuteBin, args) {
  return spawnSync(cuteBin, args, { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
}

function buildSyntheticJs2c(extraDefs = '', extraMaps = '', extraRegs = '') {
  const pad = '// ' + 'x'.repeat(105000) + '\n';
  return [
    '#include "node_builtins.h"',
    pad,
    'namespace node { namespace builtins {',
    'static const uint8_t *fs_raw = reinterpret_cast<const uint8_t*>(R"JS2C1b732aee(static const uint8_t *inspector_raw = "fake"; static const uint8_t tls_raw[] = {1};)JS2C1b732aee");',
    'static StaticExternalOneByteResource fs_resource(fs_raw, 42, nullptr);',
    'static const uint8_t *internal_util_inspector_raw = reinterpret_cast<const uint8_t*>(R"JS2C1b732aee(ok)JS2C1b732aee");',
    'static StaticExternalOneByteResource internal_util_inspector_resource(internal_util_inspector_raw, 2, nullptr);',
    'static const uint8_t *dtls_raw = reinterpret_cast<const uint8_t*>(R"JS2C1b732aee(ok)JS2C1b732aee");',
    'static StaticExternalOneByteResource dtls_resource(dtls_raw, 2, nullptr);',
    'static const uint8_t *internal_dtls_dtls_raw = reinterpret_cast<const uint8_t*>(R"JS2C1b732aee(ok)JS2C1b732aee");',
    'static StaticExternalOneByteResource internal_dtls_dtls_resource(internal_dtls_dtls_raw, 2, nullptr);',
    extraDefs,
    'static const BuiltinSourceMap global_source_map {',
    '  {"fs", BuiltinSource{ "fs", UnionBytes(&fs_resource), BuiltinSourceType::kFunction} },',
    '  {"internal/util/inspector", BuiltinSource{ "internal/util/inspector", UnionBytes(&internal_util_inspector_resource), BuiltinSourceType::kFunction} },',
    '  {"dtls", BuiltinSource{ "dtls", UnionBytes(&dtls_resource), BuiltinSourceType::kFunction} },',
    '  {"internal/dtls/dtls", BuiltinSource{ "internal/dtls/dtls", UnionBytes(&internal_dtls_dtls_resource), BuiltinSourceType::kFunction} },',
    extraMaps,
    '};',
    'void RegisterExternalReferencesForInternalizedBuiltinCode(ExternalReferenceRegistry* registry) {',
    '  registry->Register(&fs_resource);',
    '  registry->Register(&internal_util_inspector_resource);',
    '  registry->Register(&dtls_resource);',
    '  registry->Register(&internal_dtls_dtls_resource);',
    extraRegs,
    '}',
    '} }',
  ].join('\n');
}

function testJs2cExactMatching(tmpDir) {
  const cleanText = buildSyntheticJs2c();
  const parsedClean = parseJs2cEmbeddedModules(cleanText);
  assert.equal(parsedClean.rawDefs.has('fs_raw'), true);
  assert.equal(parsedClean.rawDefs.has('internal_util_inspector_raw'), true);
  assert.equal(parsedClean.rawDefs.has('dtls_raw'), true);
  assert.equal(parsedClean.rawDefs.has('internal_dtls_dtls_raw'), true);
  // Lookalike raw names & JS string contents must NEVER match excluded symbols.
  assert.deepEqual(findJs2cSymbolHits(parsedClean, 'inspector_raw', 'inspector'), []);
  assert.deepEqual(findJs2cSymbolHits(parsedClean, 'tls_raw', 'tls'), []);
  assert.deepEqual(findJs2cSymbolHits(parsedClean, 'https_raw', 'https'), []);
  assert.deepEqual(findJs2cSymbolHits(parsedClean, 'wasi_raw', 'wasi'), []);
  assert.deepEqual(findJs2cSymbolHits(parsedClean, 'internal_inspector_network_raw', 'internal/inspector/network'), []);

  // Real leftover embeds MUST match across all js2c emission styles.
  const ptrInsp = parseJs2cEmbeddedModules(
    buildSyntheticJs2c('static const uint8_t *inspector_raw = reinterpret_cast<const uint8_t*>(R"JS2C1b732aee(x)JS2C1b732aee");'),
  );
  assert.ok(findJs2cSymbolHits(ptrInsp, 'inspector_raw', 'inspector').includes('raw_def:inspector_raw'));

  const arrTls = parseJs2cEmbeddedModules(
    buildSyntheticJs2c('static const uint8_t tls_raw[] = {\n 1, 2, 3\n};\n'),
  );
  assert.ok(findJs2cSymbolHits(arrTls, 'tls_raw', 'tls').includes('raw_def:tls_raw'));

  const u16Https = parseJs2cEmbeddedModules(
    buildSyntheticJs2c('static const uint16_t *https_raw = reinterpret_cast<const uint16_t*>(uR"JS2C1b732aee(x)JS2C1b732aee");'),
  );
  assert.ok(findJs2cSymbolHits(u16Https, 'https_raw', 'https').includes('raw_def:https_raw'));

  const mapInsp = parseJs2cEmbeddedModules(
    buildSyntheticJs2c(
      '',
      '  {"inspector", BuiltinSource{ "inspector", UnionBytes(&inspector_resource), BuiltinSourceType::kFunction} },',
    ),
  );
  assert.ok(findJs2cSymbolHits(mapInsp, 'inspector_raw', 'inspector').includes('source_map_key:inspector'));

  const regTls = parseJs2cEmbeddedModules(
    buildSyntheticJs2c('', '', '  registry->Register(&tls_resource);'),
  );
  assert.ok(findJs2cSymbolHits(regTls, 'tls_raw', 'tls').includes('register:tls_resource'));

  const internalInsp = parseJs2cEmbeddedModules(
    buildSyntheticJs2c(
      '',
      '  {"internal/inspector/network", BuiltinSource{ "internal/inspector/network", UnionBytes(&internal_inspector_network_resource), BuiltinSourceType::kFunction} },',
    ),
  );
  assert.ok(
    findJs2cSymbolHits(internalInsp, 'internal_inspector_network_raw', 'internal/inspector/network').includes(
      'source_map_key:internal/inspector/network',
    ),
  );

  // Also test full runVerification() js2c check on clean vs leftover files.
  const cleanFile = path.join(tmpDir, 'node_javascript_clean.cc');
  const dirtyFile = path.join(tmpDir, 'node_javascript_dirty.cc');
  fs.writeFileSync(cleanFile, cleanText);
  fs.writeFileSync(dirtyFile, buildSyntheticJs2c('', '', '  registry->Register(&inspector_resource);'));
  const planPath = path.join(tmpDir, 'plan_cute_emoon_dsh.json');
  const diffPath = path.join(tmpDir, 'diff.json');
  const repClean = runVerification({
    planPath,
    js2cFile: cleanFile,
    diffAgainst: diffPath,
    diagnosticPartial: true,
    throwOnFail: false,
  });
  process.exitCode = 0;
  assert.equal(repClean.checks.find((c) => c.id === 'js2c_excluded:inspector_raw').status, 'EXCLUDED');
  assert.equal(repClean.checks.find((c) => c.id === 'js2c_exclude_path:lib/internal/inspector/network.js').status, 'EXCLUDED');

  const repDirty = runVerification({
    planPath,
    js2cFile: dirtyFile,
    diffAgainst: diffPath,
    diagnosticPartial: true,
    throwOnFail: false,
  });
  process.exitCode = 0;
  assert.equal(repDirty.checks.find((c) => c.id === 'js2c_excluded:inspector_raw').status, 'FAIL');
  assert.equal(repDirty.adoption_allowed, false);
  assert.equal(repDirty.classification, 'diagnostic-only');
  console.log('PASS [regression]: js2c exact symbol/registration check (lookalikes EXCLUDED, real embeds FAIL)');
}

function testPathWin32SameAndMismatchedCwd(tmpDir) {
  const cwdAlpha = path.join(tmpDir, 'cwd-alpha');
  const cwdBeta = path.join(tmpDir, 'cwd-beta');
  fs.mkdirSync(cwdAlpha, { recursive: true });
  fs.mkdirSync(cwdBeta, { recursive: true });
  const script = path.join(REPO_ROOT, 'scripts/verify_runtime_plan.cjs');
  const diffAlpha = path.join(tmpDir, 'diff-alpha.json');
  const metaAlpha = path.join(tmpDir, 'diff-alpha.meta.json');
  const diffBeta = path.join(tmpDir, 'diff-beta.json');
  const metaBeta = path.join(tmpDir, 'diff-beta.meta.json');
  const planPath = path.join(tmpDir, 'plan_upstream_full.json');

  // Dump oracle in cwd-alpha and cwd-beta.
  execFileSync(process.execPath, [script, '--dump-diff', diffAlpha, '--dump-diff-meta', metaAlpha, '--cwd', cwdAlpha]);
  execFileSync(process.execPath, [script, '--dump-diff', diffBeta, '--dump-diff-meta', metaBeta, '--cwd', cwdBeta]);

  // Same cwd at location 1 -> diff_cwd & diff:pathWin32 MUST PASS (exit 0 required on pinned v26.15.0)
  const rAlpha = spawnSync(
    process.execPath,
    [script, '--plan', planPath, '--diff-against', diffAlpha, '--diff-meta', metaAlpha, '--cwd', cwdAlpha, '--report', path.join(tmpDir, 'rep-alpha.json')],
    { encoding: 'utf8' },
  );
  const alphaReport = JSON.parse(fs.readFileSync(path.join(tmpDir, 'rep-alpha.json'), 'utf8'));
  if (process.version === 'v26.15.0') {
    assert.equal(rAlpha.status, 0, rAlpha.stderr);
  } else {
    assert.notEqual(rAlpha.status, 0, 'non-pinned Node version must fail upstream_version');
    assert.equal(alphaReport.checks.find((c) => c.id === 'upstream_version').status, 'FAIL');
  }
  assert.equal(alphaReport.differential.oracle_cwd, cwdAlpha);
  assert.equal(alphaReport.differential.actual_cwd, cwdAlpha);
  assert.equal(alphaReport.checks.find((c) => c.id === 'diff_cwd').status, 'PASS');
  assert.equal(alphaReport.checks.find((c) => c.id === 'diff:pathWin32').status, 'PASS');

  // Same cwd at location 2 -> diff_cwd & diff:pathWin32 MUST PASS
  const rBeta = spawnSync(
    process.execPath,
    [script, '--plan', planPath, '--diff-against', diffBeta, '--diff-meta', metaBeta, '--cwd', cwdBeta, '--report', path.join(tmpDir, 'rep-beta.json')],
    { encoding: 'utf8' },
  );
  const betaReport = JSON.parse(fs.readFileSync(path.join(tmpDir, 'rep-beta.json'), 'utf8'));
  if (process.version === 'v26.15.0') {
    assert.equal(rBeta.status, 0, rBeta.stderr);
  } else {
    assert.notEqual(rBeta.status, 0, 'non-pinned Node version must fail upstream_version');
  }
  assert.equal(betaReport.checks.find((c) => c.id === 'diff_cwd').status, 'PASS');
  assert.equal(betaReport.checks.find((c) => c.id === 'diff:pathWin32').status, 'PASS');

  // Mismatched cwd (alpha oracle vs beta actual) -> MUST FAIL loudly without normalization
  const rMismatch = spawnSync(
    process.execPath,
    [script, '--plan', planPath, '--diff-against', diffAlpha, '--diff-meta', metaAlpha, '--cwd', cwdBeta, '--report', path.join(tmpDir, 'rep-mismatch.json')],
    { encoding: 'utf8' },
  );
  assert.notEqual(rMismatch.status, 0, 'mismatched cwd must fail');
  const mismatchReport = JSON.parse(fs.readFileSync(path.join(tmpDir, 'rep-mismatch.json'), 'utf8'));
  assert.equal(mismatchReport.checks.find((c) => c.id === 'diff_cwd').status, 'FAIL');
  assert.equal(mismatchReport.checks.find((c) => c.id === 'diff:pathWin32').status, 'FAIL');
  assert.equal(mismatchReport.adoption_allowed, false);
  assert.equal(mismatchReport.classification, 'diagnostic-only');
  console.log(`PASS [regression]: diff:pathWin32 passes under identical cwd (2 locations) and fails loudly on mismatched cwd (host=${process.version})`);
}

function testEvidenceFailClosed(tmpDir) {
  const planPath = path.join(tmpDir, 'plan_cute_emoon_dsh.json');
  const plan = JSON.parse(fs.readFileSync(planPath, 'utf8'));
  const expectedPlanSha = crypto.createHash('sha256').update(fs.readFileSync(planPath)).digest('hex');
  const reportPath = path.join(tmpDir, 'ev-rep.json');
  fs.writeFileSync(reportPath, '{}');

  // Exact #14 counterexample: plan, plan_consistency, bootstrap PASS, runtime zlib_gzip_roundtrip FAIL,
  // static link verified, no replacements.
  const evRuntimeFailPath = path.join(tmpDir, 'ev-runtime-fail.json');
  const evRuntimeFail = emitIntegrationEvidence(
    {
      planPath,
      reportPath,
      evidenceOut: evRuntimeFailPath,
      sourceSha: VALID_SHA40,
      mode: 'libnode-static',
    },
    plan,
    {
      mode: 'libnode-static',
      counts: { PASS: 3, FAIL: 1, EXCLUDED: 0, SKIPPED: 0 },
      differential: { cases_verified: 0, cases_total: 0, sections_verified: 0 },
      checks: [
        { id: 'plan_schema', category: 'plan', status: 'PASS', detail: 'ok' },
        { id: 'builtin_included:fs', category: 'plan_consistency', status: 'PASS', detail: 'ok' },
        { id: 'js2c_sanity', category: 'physical_elimination', status: 'PASS', detail: 'ok' },
        { id: 'upstream_version', category: 'bootstrap', status: 'PASS', detail: 'ok' },
        { id: 'zlib_gzip_roundtrip', category: 'runtime', status: 'FAIL', detail: 'boom' },
      ],
    },
    { sdk_manifest_verified: true, external_consumer_verified: true },
  );
  assert.equal(evRuntimeFail.metrics.fail, 1);
  assert.equal(evRuntimeFail.checks.find((c) => c.id === 'nodecute.bootstrap').status, 'FAIL');
  assert.equal(evRuntimeFail.metrics.adoptionAllowed, false);
  assert.equal(evRuntimeFail.metrics.classification, 'diagnostic-only');
  assert.equal(evRuntimeFail.metrics.buildPlanSha256, expectedPlanSha);

  // Positive control (valid measured clean non-zero SHA, all PASS)
  const evOk = emitIntegrationEvidence(
    {
      planPath,
      reportPath,
      evidenceOut: path.join(tmpDir, 'ev-ok.json'),
      sourceSha: VALID_SHA40,
      mode: 'libnode-static',
    },
    plan,
    {
      mode: 'libnode-static',
      counts: { PASS: 5, FAIL: 0, EXCLUDED: 1, SKIPPED: 0 },
      differential: { cases_verified: 10, cases_total: 10, sections_verified: 6 },
      checks: [
        { id: 'plan_schema', category: 'plan', status: 'PASS', detail: 'ok' },
        { id: 'builtin_included:fs', category: 'plan_consistency', status: 'PASS', detail: 'ok' },
        { id: 'js2c_sanity', category: 'physical_elimination', status: 'PASS', detail: 'ok' },
        { id: 'upstream_version', category: 'bootstrap', status: 'PASS', detail: 'ok' },
        { id: 'zlib_gzip_roundtrip', category: 'runtime', status: 'PASS', detail: 'ok' },
        { id: 'diff:punycode', category: 'differential', status: 'PASS', detail: 'ok' },
      ],
    },
    { sdk_manifest_verified: true, external_consumer_verified: true },
  );
  assert.equal(evOk.metrics.adoptionAllowed, true);
  assert.equal(evOk.metrics.classification, 'adoption-candidate');
  assert.equal(evOk.profile, 'cute-emoon-dsh');
  assert.equal(evOk.repository, 'f4ah6o/nodecute');

  // Zero SHA, dirty, synthetic, partial, missing provenance, incomplete differential sections MUST be diagnostic-only.
  for (const [label, optOverride, planOverride, diffSections] of [
    ['zero sourceSha', { sourceSha: ZERO_SHA40 }, plan, 6],
    ['missing sourceSha', { sourceSha: '' }, plan, 6],
    ['dirty tree', { sourceSha: VALID_SHA40, dirty: true, diffDigest: VALID_SHA64 }, plan, 6],
    ['synthetic', { sourceSha: VALID_SHA40, synthetic: true }, plan, 6],
    ['diagnosticPartial', { sourceSha: VALID_SHA40, diagnosticPartial: true }, plan, 6],
    [
      'unknown replacement',
      { sourceSha: VALID_SHA40 },
      { ...plan, moonbit_replacements: [{ module: 'bogus', upstream_path: 'lib/bogus.js', moonbit_package: 'x', artifact_path: 'y' }] },
      6,
    ],
    [
      'missing provenance',
      { sourceSha: VALID_SHA40 },
      { ...plan, moonbit_replacements: [{ module: 'path', upstream_path: 'lib/path.js', moonbit_package: 'modules/path', artifact_path: 'dist/modules/path.js' }] },
      6,
    ],
    [
      'incomplete 5/6 differential sections with replacement',
      { sourceSha: VALID_SHA40 },
      { ...plan, moonbit_replacements: [{ module: 'diagnostics_channel', upstream_path: 'lib/diagnostics_channel.js', moonbit_package: 'modules/diagnostics_channel', artifact_path: 'dist/modules/diagnostics_channel.js' }] },
      5,
    ],
  ]) {
    const ev = emitIntegrationEvidence(
      {
        planPath,
        reportPath,
        evidenceOut: path.join(tmpDir, 'ev-neg.json'),
        mode: 'libnode-static',
        ...optOverride,
      },
      planOverride,
      {
        mode: 'libnode-static',
        counts: { PASS: 5, FAIL: 0, EXCLUDED: 0, SKIPPED: 0 },
        differential: { cases_verified: 10, cases_total: 10, sections_verified: diffSections },
        checks: [
          { id: 'plan_schema', category: 'plan', status: 'PASS', detail: 'ok' },
          { id: 'builtin_included:fs', category: 'plan_consistency', status: 'PASS', detail: 'ok' },
          { id: 'js2c_sanity', category: 'physical_elimination', status: 'PASS', detail: 'ok' },
          { id: 'upstream_version', category: 'bootstrap', status: 'PASS', detail: 'ok' },
          { id: 'zlib_gzip_roundtrip', category: 'runtime', status: 'PASS', detail: 'ok' },
          { id: 'diff:punycode', category: 'differential', status: 'PASS', detail: 'ok' },
          { id: 'provenance:diagnostics_channel', category: 'moonbit_replacement', status: 'PASS', detail: 'ok' },
        ],
      },
      { sdk_manifest_verified: true, external_consumer_verified: true },
    );
    assert.equal(ev.metrics.adoptionAllowed, false, `${label} must set adoptionAllowed=false`);
    assert.equal(ev.metrics.classification, 'diagnostic-only', `${label} must be diagnostic-only`);
  }
  console.log('PASS [regression]: #14 evidence emission fails closed on runtime FAIL, zero SHA, dirty, synthetic, partial, unverified replacements, and 5/6 diff sections');
}

function testValidateBuildPlanParity(cuteBin, tmpDir) {
  const dshPlan = JSON.parse(fs.readFileSync(path.join(tmpDir, 'plan_cute_emoon_dsh.json'), 'utf8'));
  const mbPlan = JSON.parse(fs.readFileSync(path.join(tmpDir, 'plan_cute_moonbit_libnode.json'), 'utf8'));

  // Positive parity
  assert.deepEqual(validateBuildPlan(dshPlan), []);
  assert.deepEqual(validateBuildPlan(mbPlan), []);
  assert.equal(runCute(cuteBin, ['verify-plan', JSON.stringify(dshPlan)]).status, 0);
  assert.equal(runCute(cuteBin, ['verify-plan', JSON.stringify(mbPlan)]).status, 0);

  // Check cute-emoon-dsh matches emoon dsh_profile.py semantics
  assert.equal(dshPlan.profile, 'cute-emoon-dsh');
  assert.ok(dshPlan.included_capabilities.includes('zstd'));
  assert.ok(!dshPlan.excluded_capabilities.includes('zstd'));
  assert.ok(!dshPlan.configure_flags.includes('--without-zstd'));
  assert.ok(dshPlan.excluded_capabilities.includes('brotli'));
  assert.ok(dshPlan.configure_flags.includes('--without-brotli'));
  assert.deepEqual(dshPlan.moonbit_replacements, []);

  // Negative mutations: BOTH MoonBit `cute verify-plan` AND JS `validateBuildPlan` MUST reject!
  const mutations = [
    ['#15 compile_flags=[] link_flags=["-rdynamic"]', { ...dshPlan, compile_flags: [], link_flags: ['-rdynamic'] }],
    ['tag mismatch with pinned commit', { ...dshPlan, upstream_tag: 'v99.0.0' }],
    ['unknown target OS', { ...dshPlan, target: 'solaris-amd64' }],
    ['unsupported LTO mode', { ...dshPlan, lto: 'fat' }],
    ['lto full without --enable-lto', { ...dshPlan, lto: 'full', compile_flags: ['-ffunction-sections', '-fdata-sections', '-flto'], link_flags: ['-Wl,--gc-sections', '-Wl,--dynamic-list=nodecute-napi.dynamic-list', '-flto'] }],
    ['duplicate configure_flags', { ...dshPlan, configure_flags: [...dshPlan.configure_flags, '--enable-static'] }],
    ['duplicate link_flags', { ...dshPlan, link_flags: [...dshPlan.link_flags, '-Wl,--gc-sections'] }],
    ['missing link_flags', (() => { const c = { ...dshPlan }; delete c.link_flags; return c; })()],
    ['js2c_excludes collides with included fs', { ...dshPlan, js2c_excludes: [...dshPlan.js2c_excludes, 'lib/fs.js'] }],
    ['js2c_excludes collides with replaced path', { ...mbPlan, js2c_excludes: [...mbPlan.js2c_excludes, 'lib/path.js'] }],
    ['unknown field in moonbit_replacements[0]', { ...mbPlan, moonbit_replacements: [{ ...mbPlan.moonbit_replacements[0], extra: true }, ...mbPlan.moonbit_replacements.slice(1)] }],
  ];
  for (const [label, mutated] of mutations) {
    const jsErrs = validateBuildPlan(mutated);
    const mbtRes = runCute(cuteBin, ['verify-plan', JSON.stringify(mutated)]);
    assert.ok(jsErrs.length > 0, `JS validateBuildPlan failed to reject: ${label}`);
    assert.notEqual(mbtRes.status, 0, `MoonBit cute verify-plan failed to reject: ${label}`);
  }
  console.log(`PASS [regression]: #15 JS vs MoonBit validateBuildPlan parity verified across ${mutations.length} mutations`);
}

function testSdkManifestTargetAndRelocation(tmpDir) {
  const nodeSrc = path.join(tmpDir, 'fake-node-src');
  const outRel = path.join(nodeSrc, 'out/Release');
  fs.mkdirSync(path.join(outRel, 'obj'), { recursive: true });
  fs.mkdirSync(path.join(nodeSrc, 'src'), { recursive: true });
  fs.writeFileSync(path.join(nodeSrc, 'src/node.h'), '// node.h\n');
  fs.writeFileSync(path.join(nodeSrc, 'src/node_version.h'), '#define NODE_MAJOR_VERSION 26\n');
  const objA = path.join(outRel, 'obj/dummy.o');
  fs.writeFileSync(objA, 'fake-object');
  execFileSync('ar', ['rcs', path.join(outRel, 'obj/libnode.a'), objA]);
  const ninjaInputs = path.join(tmpDir, 'ninja-inputs.txt');
  const ninjaCmd = path.join(tmpDir, 'ninja-cmd.txt');
  fs.writeFileSync(ninjaInputs, 'obj/libnode.a\n');
  fs.writeFileSync(ninjaCmd, 'g++ obj/libnode.a -lpthread -ldl -lm\n');

  // 1. Linux x64 cute-emoon-dsh SDK -> relocate -> resolveSdkLinkArgs purely from relocated dir
  const dshPlanPath = path.join(tmpDir, 'plan_cute_emoon_dsh.json');
  const sdkOrig = path.join(tmpDir, 'sdk-orig');
  const sdkReloc = path.join(tmpDir, 'sdk-relocated');
  const { manifest: linuxManifest } = stageSdk({
    planPath: dshPlanPath,
    nodeSrc,
    ninjaInputs,
    ninjaLinkCmd: ninjaCmd,
    sdkOut: sdkOrig,
    abi: String(process.versions.modules),
    compiler: 'g++-13 (test)',
    linker: 'GNU ld (test)',
    ar: 'GNU ar (test)',
    ninja: '1.11.1',
    runner: 'ubuntu-24.04',
  });
  assert.equal(linuxManifest.os, 'linux');
  assert.equal(linuxManifest.arch, 'x64');
  assert.equal(linuxManifest.export_list_path, 'lib/nodecute-napi.dynamic-list');
  assert.equal(linuxManifest.build_plan_path, 'build-plan.json');
  assert.ok(Array.isArray(linuxManifest.header_files) && linuxManifest.header_files.length === 2);
  assert.equal(linuxManifest.build_provenance.header_file_count, 2);
  assert.equal(linuxManifest.build_provenance.archive_count, 1);
  assert.equal(linuxManifest.build_provenance.deterministic_order, true);
  assert.match(linuxManifest.build_provenance.sdk_content_sha256, /^[0-9a-f]{64}$/);

  fs.cpSync(sdkOrig, sdkReloc, { recursive: true });
  fs.rmSync(sdkOrig, { recursive: true, force: true });
  const linkInfo = resolveSdkLinkArgs(sdkReloc);
  assert.ok(linkInfo.exportListPath.startsWith(sdkReloc + path.sep));
  assert.ok(linkInfo.archives[0].startsWith(sdkReloc + path.sep));
  assert.ok(linkInfo.fullLinkArgs.includes(`-Wl,--dynamic-list=${linkInfo.exportListPath}`));

  // Verify runVerification preserves relative path `lib/libnode.a` and rejects tampered export-list / bad paths
  const relocManifestPath = path.join(sdkReloc, 'sdk-manifest.json');
  const relocManifestSha = crypto.createHash('sha256').update(fs.readFileSync(relocManifestPath)).digest('hex');
  const fakeExt = path.join(tmpDir, 'reloc-ext.json');
  fs.writeFileSync(
    fakeExt,
    JSON.stringify({
      sdk_manifest_sha256: relocManifestSha,
      binary_sha256: VALID_SHA64,
      binary_bytes: 1234,
      compile_ok: true,
      link_ok: true,
      boot_ok: true,
      builtins_ok: true,
      exit_code: 0,
      target_os: process.platform === 'darwin' ? 'darwin' : 'linux',
      target_arch: process.arch === 'arm64' ? 'arm64' : 'x64',
      profile: 'cute-emoon-dsh',
      node_version: process.version,
    }),
  );
  const diffPath = path.join(tmpDir, 'diff.json');
  const evRelocPath = path.join(tmpDir, 'ev-reloc.json');
  runVerification({
    planPath: dshPlanPath,
    binaryPath: path.join(sdkReloc, 'lib/libnode.a'),
    sdkManifest: relocManifestPath,
    sdkRoot: sdkReloc,
    externalConsumerResult: fakeExt,
    diffAgainst: diffPath,
    evidenceOut: evRelocPath,
    sourceSha: VALID_SHA40,
    synthetic: true,
    mode: 'libnode-static',
    throwOnFail: false,
  });
  process.exitCode = 0;
  const evReloc = JSON.parse(fs.readFileSync(evRelocPath, 'utf8'));
  assert.ok(evReloc.artifacts.some((a) => a.name === 'lib/libnode.a'), 'artifact must keep lib/libnode.a');
  assert.ok(
    evReloc.artifacts.some((a) => a.name === 'lib/nodecute-napi.dynamic-list'),
    'artifact must keep lib/nodecute-napi.dynamic-list',
  );
  assert.ok(evReloc.artifacts.some((a) => a.name === 'build-plan.json'), 'artifact must include build-plan.json');
  assert.equal(evReloc.metrics.buildPlanSha256, linuxManifest.build_plan_sha256);

  // Tampered export list body MUST fail validation
  const badExpDir = path.join(tmpDir, 'sdk-bad-export');
  fs.cpSync(sdkReloc, badExpDir, { recursive: true });
  fs.writeFileSync(path.join(badExpDir, 'lib/nodecute-napi.dynamic-list'), '{\n  *;\n};\n');
  assert.throws(() => resolveSdkLinkArgs(badExpDir), /export list body mismatch/);
  const repBadExp = runVerification({
    planPath: dshPlanPath,
    binaryPath: path.join(badExpDir, 'lib/libnode.a'),
    sdkManifest: path.join(badExpDir, 'sdk-manifest.json'),
    sdkRoot: badExpDir,
    diffAgainst: diffPath,
    diagnosticPartial: true,
    mode: 'libnode-static',
    throwOnFail: false,
  });
  process.exitCode = 0;
  assert.ok(repBadExp.checks.some((c) => c.status === 'FAIL' && c.detail.includes('export list body mismatch')));

  // Relative path traversal in export_list_path MUST fail validation
  const badPathDir = path.join(tmpDir, 'sdk-bad-path');
  fs.cpSync(sdkReloc, badPathDir, { recursive: true });
  const badPathManifest = JSON.parse(fs.readFileSync(path.join(badPathDir, 'sdk-manifest.json'), 'utf8'));
  badPathManifest.export_list_path = '../escape.dynamic-list';
  fs.writeFileSync(path.join(badPathDir, 'sdk-manifest.json'), JSON.stringify(badPathManifest));
  assert.throws(() => resolveSdkLinkArgs(badPathDir), /invalid export_list_path/);

  // Missing --export-list file MUST throw loudly
  assert.throws(
    () =>
      stageSdk({
        planPath: dshPlanPath,
        nodeSrc,
        ninjaInputs,
        ninjaLinkCmd: ninjaCmd,
        sdkOut: path.join(tmpDir, 'sdk-missing-exp'),
        exportList: path.join(tmpDir, 'does-not-exist.dynamic-list'),
        abi: String(process.versions.modules),
      }),
    /--export-list file not found/,
  );

  // 2. Cross-target check: darwin-arm64 plan on Linux x64 host MUST emit darwin/arm64 & Mach-O export list
  const dshPlan = JSON.parse(fs.readFileSync(dshPlanPath, 'utf8'));
  const darwinPlan = {
    ...dshPlan,
    profile: 'cute-darwin-dsh',
    target: 'darwin-arm64',
    link_flags: ['-Wl,-dead_strip', '-Wl,-exported_symbols_list,nodecute-napi.exported-symbols'],
  };
  const darwinPlanPath = path.join(tmpDir, 'plan_darwin.json');
  fs.writeFileSync(darwinPlanPath, JSON.stringify(darwinPlan, null, 2));
  const sdkDarwin = path.join(tmpDir, 'sdk-darwin');
  const { manifest: darwinManifest } = stageSdk({
    planPath: darwinPlanPath,
    nodeSrc,
    ninjaInputs,
    ninjaLinkCmd: ninjaCmd,
    sdkOut: sdkDarwin,
    abi: String(process.versions.modules),
  });
  assert.equal(darwinManifest.os, 'darwin');
  assert.equal(darwinManifest.arch, 'arm64');
  assert.equal(darwinManifest.export_list_path, 'lib/nodecute-napi.exported-symbols');
  assert.equal(
    fs.readFileSync(path.join(sdkDarwin, darwinManifest.export_list_path), 'utf8'),
    expectedExportListContent('darwin', 'napi-only'),
  );
  // Conflicting --target-os MUST fail loudly
  assert.throws(
    () =>
      stageSdk({
        planPath: darwinPlanPath,
        nodeSrc,
        ninjaInputs,
        ninjaLinkCmd: ninjaCmd,
        sdkOut: path.join(tmpDir, 'sdk-conflict'),
        targetOs: 'linux',
        abi: String(process.versions.modules),
      }),
    /--target-os 'linux' conflicts/,
  );
  console.log('PASS [regression]: SDK manifest target OS/arch separation, relocation, export-list body, and relative-path checks');
}

function testSdkContractIntegrity(tmpDir) {
  const nodeSrc = path.join(tmpDir, 'fake-node-c1');
  const outRel = path.join(nodeSrc, 'out/Release');
  fs.mkdirSync(path.join(outRel, 'obj'), { recursive: true });
  fs.mkdirSync(path.join(nodeSrc, 'src'), { recursive: true });
  fs.mkdirSync(path.join(nodeSrc, 'deps/v8/include/cppgc'), { recursive: true });
  fs.writeFileSync(path.join(nodeSrc, 'src/node.h'), '// node.h\n');
  fs.writeFileSync(path.join(nodeSrc, 'src/node_version.h'), '#define NODE_MAJOR_VERSION 26\n');
  fs.writeFileSync(path.join(nodeSrc, 'deps/v8/include/v8.h'), '// v8.h\n');
  fs.writeFileSync(path.join(nodeSrc, 'deps/v8/include/cppgc/allocation.h'), '// allocation.h\n');

  const objA = path.join(outRel, 'obj/a.o');
  const objB = path.join(outRel, 'obj/b.o');
  fs.writeFileSync(objA, 'fake-object-a');
  fs.writeFileSync(objB, 'fake-object-b');
  execFileSync('ar', ['rcs', path.join(outRel, 'obj/libnode.a'), objA]);
  execFileSync('ar', ['rcs', path.join(outRel, 'obj/libv8_base.a'), objB]);
  const ninjaInputs = path.join(tmpDir, 'c1-ninja-inputs.txt');
  const ninjaCmd = path.join(tmpDir, 'c1-ninja-cmd.txt');
  fs.writeFileSync(ninjaInputs, 'obj/libnode.a\nobj/libv8_base.a\n');
  fs.writeFileSync(ninjaCmd, 'g++ obj/libnode.a obj/libv8_base.a -lpthread -ldl -lm\n');

  const dshPlanPath = path.join(tmpDir, 'plan_cute_emoon_dsh.json');
  const diffPath = path.join(tmpDir, 'diff.json');
  const sdkBase = path.join(tmpDir, 'sdk-c1-base');
  const { manifest: baseManifest } = stageSdk({
    planPath: dshPlanPath,
    nodeSrc,
    ninjaInputs,
    ninjaLinkCmd: ninjaCmd,
    sdkOut: sdkBase,
    abi: String(process.versions.modules),
    compiler: 'g++-13',
    linker: 'ld 2.42',
    ar: 'ar 2.42',
    ninja: '1.11.1',
    runner: 'ubuntu-24.04',
  });
  assert.equal(baseManifest.header_files.length, 4);
  assert.equal(baseManifest.archives.length, 2);

  function runSdkCheck(sdkDir) {
    const rep = runVerification({
      planPath: dshPlanPath,
      binaryPath: path.join(sdkDir, 'lib/libnode.a'),
      sdkManifest: path.join(sdkDir, 'sdk-manifest.json'),
      sdkRoot: sdkDir,
      diffAgainst: diffPath,
      diagnosticPartial: true,
      mode: 'libnode-static',
      throwOnFail: false,
    });
    process.exitCode = 0;
    return rep.checks.filter((c) => c.category === 'libnode_link' && c.status === 'FAIL').map((c) => c.detail);
  }

  // Positive control: relocated copy passes with 0 libnode_link failures
  const sdkClean = path.join(tmpDir, 'sdk-c1-clean');
  fs.cpSync(sdkBase, sdkClean, { recursive: true });
  assert.deepEqual(runSdkCheck(sdkClean), []);

  // 1. Missing header
  const sdkMissingHdr = path.join(tmpDir, 'sdk-c1-missing-hdr');
  fs.cpSync(sdkBase, sdkMissingHdr, { recursive: true });
  fs.rmSync(path.join(sdkMissingHdr, 'include/cppgc/allocation.h'));
  const missHdrFails = runSdkCheck(sdkMissingHdr);
  assert.ok(missHdrFails.some((d) => d.includes('missing staged header on disk')), `expected missing header error, got: ${missHdrFails}`);

  // 2. 1-byte modified header
  const sdkModHdr = path.join(tmpDir, 'sdk-c1-mod-hdr');
  fs.cpSync(sdkBase, sdkModHdr, { recursive: true });
  const hdrPath = path.join(sdkModHdr, 'include/node.h');
  const hdrBuf = fs.readFileSync(hdrPath);
  hdrBuf[0] ^= 0x01;
  fs.writeFileSync(hdrPath, hdrBuf);
  const modHdrFails = runSdkCheck(sdkModHdr);
  assert.ok(modHdrFails.some((d) => d.includes('staged header') && d.includes('hash/bytes mismatch')), `expected header hash mismatch, got: ${modHdrFails}`);

  // 3. 1-byte modified archive (preserve !<arch>\n header, flip last byte)
  const sdkModArc = path.join(tmpDir, 'sdk-c1-mod-arc');
  fs.cpSync(sdkBase, sdkModArc, { recursive: true });
  const arcPath = path.join(sdkModArc, 'lib/libv8_base.a');
  const arcBuf = fs.readFileSync(arcPath);
  arcBuf[arcBuf.length - 1] ^= 0x01;
  fs.writeFileSync(arcPath, arcBuf);
  const modArcFails = runSdkCheck(sdkModArc);
  assert.ok(modArcFails.some((d) => d.includes('staged archive') && d.includes('hash/bytes mismatch')), `expected archive hash mismatch, got: ${modArcFails}`);

  // 4. Unrecorded extra header under include/
  const sdkExtraHdr = path.join(tmpDir, 'sdk-c1-extra-hdr');
  fs.cpSync(sdkBase, sdkExtraHdr, { recursive: true });
  fs.writeFileSync(path.join(sdkExtraHdr, 'include/untracked_extra.h'), '// extra\n');
  const extraHdrFails = runSdkCheck(sdkExtraHdr);
  assert.ok(extraHdrFails.some((d) => d.includes('unrecorded extra header file')), `expected unrecorded extra header error, got: ${extraHdrFails}`);

  // 5. Duplicate paths in header_files & link_order
  const sdkDup = path.join(tmpDir, 'sdk-c1-dup');
  fs.cpSync(sdkBase, sdkDup, { recursive: true });
  const dupMan = JSON.parse(fs.readFileSync(path.join(sdkDup, 'sdk-manifest.json'), 'utf8'));
  dupMan.header_files.push({ ...dupMan.header_files[0] });
  dupMan.link_order.push(dupMan.link_order[0]);
  fs.writeFileSync(path.join(sdkDup, 'sdk-manifest.json'), JSON.stringify(dupMan));
  const dupFails = runSdkCheck(sdkDup);
  assert.ok(dupFails.some((d) => d.includes('duplicate header_files')), `expected duplicate header_files error, got: ${dupFails}`);
  assert.ok(dupFails.some((d) => d.includes('duplicate entry') && d.includes('link_order')), `expected duplicate link_order error, got: ${dupFails}`);
  assert.throws(() => resolveSdkLinkArgs(sdkDup), /duplicate archive relative path in link_order/);

  // 6. ABI mismatch
  const sdkAbi = path.join(tmpDir, 'sdk-c1-abi');
  fs.cpSync(sdkBase, sdkAbi, { recursive: true });
  const abiMan = JSON.parse(fs.readFileSync(path.join(sdkAbi, 'sdk-manifest.json'), 'utf8'));
  abiMan.abi = '999';
  fs.writeFileSync(path.join(sdkAbi, 'sdk-manifest.json'), JSON.stringify(abiMan));
  const abiFails = runSdkCheck(sdkAbi);
  assert.ok(abiFails.some((d) => d.includes('sdk-manifest abi')), `expected ABI mismatch error, got: ${abiFails}`);

  // 7. Link-order mismatch (same archive set, swapped order)
  const sdkOrder = path.join(tmpDir, 'sdk-c1-order');
  fs.cpSync(sdkBase, sdkOrder, { recursive: true });
  const orderMan = JSON.parse(fs.readFileSync(path.join(sdkOrder, 'sdk-manifest.json'), 'utf8'));
  orderMan.link_order = [orderMan.link_order[1], orderMan.link_order[0]];
  fs.writeFileSync(path.join(sdkOrder, 'sdk-manifest.json'), JSON.stringify(orderMan));
  const orderFails = runSdkCheck(sdkOrder);
  assert.ok(orderFails.some((d) => d.includes('link_order order mismatch')), `expected link_order order mismatch, got: ${orderFails}`);
  assert.throws(() => resolveSdkLinkArgs(sdkOrder), /link_order does not match archives order/);

  // 8. Absolute build-path leak in flags / system_libs
  const sdkLeak = path.join(tmpDir, 'sdk-c1-leak');
  fs.cpSync(sdkBase, sdkLeak, { recursive: true });
  const leakMan = JSON.parse(fs.readFileSync(path.join(sdkLeak, 'sdk-manifest.json'), 'utf8'));
  leakMan.system_libs.push('-L/tmp/leaked-build-dir');
  fs.writeFileSync(path.join(sdkLeak, 'sdk-manifest.json'), JSON.stringify(leakMan));
  const leakFails = runSdkCheck(sdkLeak);
  assert.ok(leakFails.some((d) => d.includes('absolute build path leak')), `expected absolute build path leak error, got: ${leakFails}`);
  assert.throws(() => resolveSdkLinkArgs(sdkLeak), /absolute build path leak/);

  console.log('PASS [regression]: R6 C1 SDK contract integrity (missing/modified/extra header, modified archive, duplicates, ABI, link-order, path leak)');
}

function main() {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'nodecute-reg-'));
  try {
    const cuteBin = findCuteBin();
    for (const prof of ['upstream-full', 'cute-emoon-dsh', 'cute-moonbit-libnode']) {
      const res = runCute(cuteBin, ['plan', prof]);
      assert.equal(res.status, 0, res.stderr);
      fs.writeFileSync(path.join(tmpDir, `plan_${prof.replace(/-/g, '_')}.json`), res.stdout);
    }
    fs.writeFileSync(path.join(tmpDir, 'diff.json'), JSON.stringify(collectDifferentialCorpus(), null, 2));

    testJs2cExactMatching(tmpDir);
    testPathWin32SameAndMismatchedCwd(tmpDir);
    testEvidenceFailClosed(tmpDir);
    testValidateBuildPlanParity(cuteBin, tmpDir);
    testSdkManifestTargetAndRelocation(tmpDir);
    testSdkContractIntegrity(tmpDir);

    console.log('ALL REGRESSION CHECKS PASSED (6 suites)');
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

main();
