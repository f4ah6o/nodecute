#!/usr/bin/env node
// Comprehensive tests for BuildPlan-driven js2c_overrides generation, 0/1/4/5
// module sets, A->B->A stale artifact cleanup, moon.work JS output resolution,
// sibling --source-root switching, negative override checks, and GC-independent
// diagnostics_channel differential parity against Node.js.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createRequire } from 'node:module';
import {
  findForbiddenUnicodePropertyEscapeRegexLiterals,
  verifyMoonbitOverrides,
} from './verify_moonbit_overrides.mjs';

const require = createRequire(import.meta.url);
const REPO_ROOT = resolve(import.meta.dirname, '..');

function makePlan(moduleIds) {
  return {
    profile: `test-${moduleIds.length}mod`,
    moonbit_replacements: [...moduleIds].sort().map(id => ({
      module: id,
      upstream_path: `lib/${id}.js`,
      moonbit_package: `modules/${id}`,
      artifact_path: `dist/modules/${id}.js`,
    })),
  };
}

function runBuilder(args, cwd = REPO_ROOT) {
  const res = spawnSync(
    'moon',
    ['run', join(REPO_ROOT, 'scripts/build_moonbit_modules.mbtx'), '--target', 'native', '--', ...args],
    { cwd, encoding: 'utf8', timeout: 120000 },
  );
  if (res.status !== 0) {
    throw new Error(`build_moonbit_modules.mbtx failed (rc=${res.status}):\nstdout:\n${res.stdout}\nstderr:\n${res.stderr}`);
  }
  return res.stdout;
}

const work = mkdtempSync(join(tmpdir(), 'nodecute-overrides-test-'));
try {
  const outDir = join(work, 'out');
  const writePlan = (name, mods) => {
    const p = join(work, `${name}.json`);
    writeFileSync(p, JSON.stringify(makePlan(mods), null, 2) + '\n');
    return { path: p, plan: makePlan(mods) };
  };

  // Load real BuildPlans generated from repository profiles via cute CLI (4-mod & 5-mod)
  execFileSync('moon', ['build', '--target', 'native', 'cmd/cute'], { cwd: REPO_ROOT, stdio: 'pipe' });
  const cuteBin = execFileSync(
    'bash',
    ['-c', "find _build/native/debug/build/cmd/cute -maxdepth 1 -type f -executable | head -n 1"],
    { cwd: REPO_ROOT, encoding: 'utf8' },
  ).trim();
  assert.ok(cuteBin, 'expected built cute binary');

  const plan4Text = execFileSync(cuteBin, ['plan-toml', readFileSync(join(REPO_ROOT, 'profiles/cute-moonbit-minimal.toml'), 'utf8')], {
    cwd: REPO_ROOT,
    encoding: 'utf8',
  });
  const plan5Text = execFileSync(cuteBin, ['plan-toml', readFileSync(join(REPO_ROOT, 'profiles/cute-moonbit-diagnostics.toml'), 'utf8')], {
    cwd: REPO_ROOT,
    encoding: 'utf8',
  });
  const plan4 = JSON.parse(plan4Text);
  const plan5 = JSON.parse(plan5Text);
  const plan4Path = join(work, 'plan-4mod.json');
  const plan5Path = join(work, 'plan-5mod.json');
  writeFileSync(plan4Path, plan4Text);
  writeFileSync(plan5Path, plan5Text);
  assert.equal(plan4.moonbit_replacements.length, 4);
  assert.equal(plan5.moonbit_replacements.length, 5);

  const plan0 = writePlan('plan-0mod', []);
  const plan1 = writePlan('plan-1mod', ['diagnostics_channel']);

  // 1. Sequence 5 -> 0 -> 1 -> 4 -> 5 in the SAME outDir (proves stale JS & override cleanup)
  const sequence = [
    ['5-mod (initial)', plan5Path, plan5, 5],
    ['0-mod (cleanup)', plan0.path, plan0.plan, 0],
    ['1-mod (diagnostics_channel only)', plan1.path, plan1.plan, 1],
    ['4-mod (cute-moonbit-minimal)', plan4Path, plan4, 4],
    ['5-mod (restore)', plan5Path, plan5, 5],
  ];
  const nodeDcProbe = require('node:diagnostics_channel');
  const hasNode26Dc = typeof nodeDcProbe.boundedChannel === 'function';
  if (!hasNode26Dc) {
    console.log(`SKIPPED: host Node ${process.version} lacks diagnostics_channel.boundedChannel/withStoreScope; full diagnostics_channel --verify runs on Node v26.15.0 CI`);
  }

  for (const [label, planPath, planObj, expectedCount] of sequence) {
    const includesDc = planObj.moonbit_replacements.some(r => r.module === 'diagnostics_channel');
    const args = ['--plan', planPath, '--out', outDir, '--source-root', REPO_ROOT];
    if (!includesDc || hasNode26Dc) args.push('--verify');
    runBuilder(args);
    const check = verifyMoonbitOverrides({ plan: planObj, outDir });
    assert.equal(check.ok, true, `${label}: ${JSON.stringify(check.errors)}`);
    assert.equal(check.declared.length, expectedCount, label);
    assert.equal(check.actualJs.length, expectedCount, label);
    assert.equal(check.overrides.length, expectedCount, label);
    const jsFiles = readdirSync(outDir).filter(f => f.endsWith('.js')).sort();
    assert.equal(jsFiles.length, expectedCount, `${label} stale JS left behind: ${jsFiles}`);
    const overrideLines = readFileSync(join(outDir, 'js2c_overrides.txt'), 'utf8')
      .split(/\r?\n/)
      .filter(Boolean);
    assert.equal(overrideLines.length, expectedCount, `${label} override line count mismatch`);
    console.log(`PASS: ${label} (${expectedCount} modules)`);
  }

  // 2. Synthetic Ninja graph reconciliation (positive + undeclared leak negative)
  const goodNinja = join(work, 'good.ninja');
  writeFileSync(
    goodNinja,
    plan4.moonbit_replacements.map(r => `build out/${r.module}: js2c ${join(outDir, `${r.module}.js`)}`).join('\n') + '\n',
  );
  assert.equal(verifyMoonbitOverrides({ plan: plan4, outDir: (() => {
    const d4 = join(work, 'out4');
    runBuilder(['--plan', plan4Path, '--out', d4, '--source-root', REPO_ROOT]);
    writeFileSync(
      goodNinja,
      plan4.moonbit_replacements.map(r => `build out/${r.module}: js2c ${join(d4, `${r.module}.js`)}`).join('\n') + '\n',
    );
    return d4;
  })(), ninjaPath: goodNinja }).ok, true);

  const leakyNinja = join(work, 'leaky.ninja');
  const d4 = join(work, 'out4');
  writeFileSync(
    leakyNinja,
    readFileSync(goodNinja, 'utf8') + `build out/diagnostics_channel: js2c ${join(d4, 'diagnostics_channel.js')}\n`,
  );
  const ninjaLeakRes = verifyMoonbitOverrides({ plan: plan4, outDir: d4, ninjaPath: leakyNinja });
  assert.equal(ninjaLeakRes.ok, false, 'undeclared override in Ninja must FAIL');
  assert.ok(ninjaLeakRes.errors.some(e => e.includes('undeclared override leaked into Ninja graph')));

  // 3. Negative checks: extra JS file, extra override line, missing marker, unknown/duplicate module
  const negDir = join(work, 'neg');
  cpSync(d4, negDir, { recursive: true });
  writeFileSync(join(negDir, 'diagnostics_channel.js'), '/* nodecute:moonbit-module:diagnostics_channel */\nmodule.exports={};\n');
  const extraJsRes = verifyMoonbitOverrides({ plan: plan4, outDir: negDir });
  assert.equal(extraJsRes.ok, false);
  assert.ok(extraJsRes.errors.some(e => e.includes('extra undeclared generated JS file')));

  const negOvr = join(work, 'neg-overrides.txt');
  writeFileSync(
    negOvr,
    readFileSync(join(d4, 'js2c_overrides.txt'), 'utf8') + `lib/diagnostics_channel.js=${join(negDir, 'diagnostics_channel.js')}\n`,
  );
  const extraOvrRes = verifyMoonbitOverrides({ plan: plan4, outDir: negDir, overridesPath: negOvr });
  assert.equal(extraOvrRes.ok, false);
  assert.ok(extraOvrRes.errors.some(e => e.includes('extra override in js2c_overrides.txt')));

  const noMarkerDir = join(work, 'nomarker');
  cpSync(d4, noMarkerDir, { recursive: true });
  writeFileSync(join(noMarkerDir, 'path.js'), 'module.exports = {};\n');
  assert.equal(verifyMoonbitOverrides({ plan: plan4, outDir: noMarkerDir }).ok, false);

  // 3b. C0.3: Lexical detector tests for forbidden /\p{...}/ and /\P{...}/ RegExp literals
  // Extract the embedded detector from build_moonbit_modules.mbtx so BOTH detectors
  // are verified against the exact same ECMAScript lexical fixture matrix.
  const mbtxSrc = readFileSync(join(REPO_ROOT, 'scripts/build_moonbit_modules.mbtx'), 'utf8');
  const mbtxLines = mbtxSrc.split(/\r?\n/);
  const fnStartIdx = mbtxLines.findIndex(l => l.includes('function findForbiddenPropEscRegexLiterals(src)'));
  assert.ok(fnStartIdx >= 0, 'expected embedded findForbiddenPropEscRegexLiterals in build_moonbit_modules.mbtx');
  const fnBodyLines = [];
  for (let li = fnStartIdx; li < mbtxLines.length; li++) {
    const stripped = mbtxLines[li].replace(/^\s*#\|/, '');
    fnBodyLines.push(stripped);
    if (stripped === '}') break;
  }
  const embeddedFindForbidden = new Function(`${fnBodyLines.join('\n')}\nreturn findForbiddenPropEscRegexLiterals;`)();

  const allEcmaWhiteSpace = [
    '\u0009', '\u000B', '\u000C', '\u0020', '\u00A0', '\uFEFF', '\u1680',
    '\u2000', '\u2001', '\u2002', '\u2003', '\u2004', '\u2005', '\u2006',
    '\u2007', '\u2008', '\u2009', '\u200A', '\u202F', '\u205F', '\u3000',
  ];
  const allEcmaLineTerminators = ['\u000A', '\u000D', '\r\n', '\u2028', '\u2029'];

  const negativeSamples = [
    'const r = /\\p{Lu}/u;',
    'const r = /\\P{Nd}/u;',
    'const r = /\\p{Lu}/v;',
    'const r = /[\\p{L}\\p{Nl}]/u;',
    'const r = /[/]\\p{Lu}/u;',
    'function f(s) { return /\\p{Letter}/u.test(s); }',
    'if (ok) /\\P{P}/u.test(s);',
    'const s = `${/\\p{Nd}/u.test(x)}`;',
    'const s = `${`inner ${/\\p{Lu}/u.test(x)}`}`;',
    'const s = `${ { a: 1 } && /\\p{Lu}/u.test(x)}`;',
    'const 日本語 = /\\p{Lu}/u;',
    'const π = 1; const r = /\\p{Lu}/u;',
    'while (ok) { break\n/\\p{Lu}/u.test(s); }',
    'while (ok) { continue\n/\\P{Nd}/u.test(s); }',
    'label: while (true) { break label\n/\\p{Lu}/u.test(x); }',
    'label: while (true) { continue label\n/\\P{Nd}/u.test(x); }',
    'async function f() { for await (const x of xs)\n/\\p{Lu}/u.test(x); }',
    'async function f() { for /* c */ await (const x of xs) /\\P{Nd}/u.test(x); }',
    'debugger\n/\\p{Lu}/u.test(s);',
    'const x = a ? .5 : /\\p{Lu}/u;',
    ...allEcmaWhiteSpace.map(ws => `const r =${ws}/\\p{Lu}/u;`),
    ...allEcmaWhiteSpace.map(ws => `function f(){return${ws}/\\P{Nd}/u;}`),
    ...allEcmaLineTerminators.map(lt => `const r =${lt}/\\p{Lu}/u;`),
    ...allEcmaLineTerminators.map(lt => `function f(){return${lt}/\\p{Lu}/u;}`),
    ...allEcmaLineTerminators.map(lt => `if (ok)${lt}/\\p{Lu}/u.test(s);`),
    ...allEcmaLineTerminators.map(lt => `// comment${lt}const r = /\\p{Lu}/u;`),
  ];
  for (const sample of negativeSamples) {
    const hitsMain = findForbiddenUnicodePropertyEscapeRegexLiterals(sample);
    const hitsEmbedded = embeddedFindForbidden(sample);
    assert.ok(hitsMain.length > 0, `verify_moonbit_overrides expected hit for: ${JSON.stringify(sample)}`);
    assert.ok(hitsEmbedded.length > 0, `build_moonbit_modules expected hit for: ${JSON.stringify(sample)}`);
  }
  const positiveSamples = [
    "const s = '\\\\p{Lu}';",
    'const s = "\\\\P{Nd}";',
    'const s = "\\u2028/\\p{Lu}/u";',
    'const s = "\\u2029/\\P{Nd}/u";',
    'const s = `\\\\p{Lu} ${a / b}`;',
    '// /\\p{Lu}/u\nconst x = a / b;',
    '/* /\\P{Nd}/u */\nconst y = (a + b) / c;',
    'const escapedBackslash = /\\\\p{Lu}/;',
    'const dyn = new RegExp("\\\\p{Lu}", "u");',
    'const arr = [1]; const z = arr[0] / 2;',
    'const 日本語 = 10; const y = 日本語 / 2;',
    'const π = 3.14; const half = π / 2;',
    'const invalidLtInRegex1 = /a\u2028\\p{Lu}/u;',
    'const invalidLtInRegex2 = /a\u2029\\p{Lu}/u;',
    'const divAfterMemberKeyword = obj.return / 2 / \\p{Lu} / 3;',
    'const divAfterOptMemberKeyword = obj?.return / 2 / \\P{Nd} / 3;',
    'const divAfterMemberControl = obj.if(a) / 2 / \\p{Lu} / 3;',
    'const divAfterOptMemberControl = obj?.while(a) / 2 / \\p{Lu} / 3;',
    'const divAfterLeadingDotDecimal = .5 / 2 / \\p{Lu} / 3;',
    'async function f() { const z = await (x) / 2 / \\p{Lu} / 3; }',
    'while (true) { break\nlabel / 2 / \\p{Lu} / 3; }',
  ];
  for (const sample of positiveSamples) {
    const hitsMain = findForbiddenUnicodePropertyEscapeRegexLiterals(sample);
    const hitsEmbedded = embeddedFindForbidden(sample);
    assert.equal(hitsMain.length, 0, `verify_moonbit_overrides false positive for ${JSON.stringify(sample)}: ${JSON.stringify(hitsMain)}`);
    assert.equal(hitsEmbedded.length, 0, `build_moonbit_modules false positive for ${JSON.stringify(sample)}: ${JSON.stringify(hitsEmbedded)}`);
  }
  // Verify line/column tracking across CRLF, U+2028, and U+2029
  const ltLineHits = findForbiddenUnicodePropertyEscapeRegexLiterals('const a = 1;\r\nconst b = 2;\u2028const c = /\\p{Lu}/u;');
  assert.equal(ltLineHits.length, 1);
  assert.equal(ltLineHits[0].line, 3);
  const badPropDir = join(work, 'badprop');
  cpSync(d4, badPropDir, { recursive: true });
  writeFileSync(
    join(badPropDir, 'path.js'),
    '/* nodecute:moonbit-module:path */\nconst bad = /\\p{Lu}/u;\nmodule.exports = { bad };\n',
  );
  const badPropRes = verifyMoonbitOverrides({ plan: plan4, outDir: badPropDir });
  assert.equal(badPropRes.ok, false, 'real /\\p{...}/ regex literal must fail verifyMoonbitOverrides');
  assert.ok(badPropRes.errors.some(e => e.includes('forbidden Unicode property escape regex literal')));
  writeFileSync(
    join(badPropDir, 'path.js'),
    '/* nodecute:moonbit-module:path */\nconst bad = /\\P{Nd}/u;\nmodule.exports = { bad };\n',
  );
  const badPropUpperRes = verifyMoonbitOverrides({ plan: plan4, outDir: badPropDir });
  assert.equal(badPropUpperRes.ok, false, 'real /\\P{...}/ regex literal must fail verifyMoonbitOverrides');
  console.log('PASS: C0.3 lexical /\\p{...}/ and /\\P{...}/ detector (negative + positive)');

  const badModRes = spawnSync(
    'moon',
    ['run', join(REPO_ROOT, 'scripts/build_moonbit_modules.mbtx'), '--target', 'native', '--', '--modules', 'path,nonexistent', '--out', join(work, 'bad')],
    { cwd: REPO_ROOT, encoding: 'utf8' },
  );
  assert.notEqual(badModRes.status, 0, 'unknown module must fail loudly');

  const dupModRes = spawnSync(
    'moon',
    ['run', join(REPO_ROOT, 'scripts/build_moonbit_modules.mbtx'), '--target', 'native', '--', '--modules', 'path,path', '--out', join(work, 'dup')],
    { cwd: REPO_ROOT, encoding: 'utf8' },
  );
  assert.notEqual(dupModRes.status, 0, 'duplicate module must fail loudly');

  // 4. moon.work workspace JS output resolution AND sibling --source-root switching
  const ws = join(work, 'ws');
  const sibA = join(ws, 'nodecute');
  const sibB = join(ws, 'other-nodecute');
  mkdirSync(join(ws, 'peer'), { recursive: true });
  writeFileSync(join(ws, 'peer/moon.mod'), 'name = "t/peer"\nversion = "0.1.0"\n');
  writeFileSync(join(ws, 'moon.work'), 'members = ["./peer", "./nodecute"]\n');
  const copyMinimal = dst => {
    mkdirSync(dst, { recursive: true });
    for (const item of ['moon.mod', 'modules', 'core', 'profiles', 'scripts']) {
      cpSync(join(REPO_ROOT, item), join(dst, item), { recursive: true });
    }
  };
  copyMinimal(sibA);
  const wsOut = join(work, 'ws-out');
  const wsArgs = ['--plan', plan1.path, '--out', wsOut, '--source-root', sibA];
  if (hasNode26Dc) wsArgs.push('--verify');
  runBuilder(wsArgs, ws);
  assert.equal(existsSync(join(ws, '_build')), false, 'workspace parent _build must NOT be used');
  assert.equal(verifyMoonbitOverrides({ plan: plan1.plan, outDir: wsOut }).ok, true);

  // Sibling switch: modify diagnostics_channel.mbt comment/marker-visible return value in sibB
  copyMinimal(sibB);
  const dcMbtPath = join(sibB, 'modules/diagnostics_channel/diagnostics_channel.mbt');
  const origDcMbt = readFileSync(dcMbtPath, 'utf8');
  writeFileSync(
    dcMbtPath,
    origDcMbt.replace('0 => "tracing:" + base + ":start"', '0 => "tracing:" + base + ":start" /* sibB-marker */'),
  );
  const sibOutA = join(work, 'sib-a-out');
  const sibOutB = join(work, 'sib-b-out');
  // Actually add a distinct exported literal change in sibB to prove output bytes update
  writeFileSync(
    dcMbtPath,
    origDcMbt.replace('pub fn is_valid_bounded_event_key(key : String) -> Bool {', 'pub fn sib_b_tag() -> String { "SIB_B_UNIQUE" }\npub fn is_valid_bounded_event_key(key : String) -> Bool {'),
  );
  runBuilder(['--plan', plan1.path, '--out', sibOutA, '--source-root', sibA]);
  runBuilder(['--plan', plan1.path, '--out', sibOutB, '--source-root', sibB]);
  const aHash = verifyMoonbitOverrides({ plan: plan1.plan, outDir: sibOutA }).fileHashes.diagnostics_channel.sha256;
  const bSrc = readFileSync(join(sibOutB, 'diagnostics_channel.js'), 'utf8');
  const bHash = verifyMoonbitOverrides({ plan: plan1.plan, outDir: sibOutB }).fileHashes.diagnostics_channel.sha256;
  assert.ok(aHash && bHash);
  // Check sibling switch updated generated JS when source changes (or even if DCE stripped unused fn, verify manifest source_root changed)
  const manifestA = JSON.parse(readFileSync(join(sibOutA, 'js2c_overrides.manifest.json'), 'utf8'));
  const manifestB = JSON.parse(readFileSync(join(sibOutB, 'js2c_overrides.manifest.json'), 'utf8'));
  assert.notEqual(manifestA.source_root, manifestB.source_root);
  // Also mutate an actually exported string literal to prove JS bytes physically change!
  writeFileSync(
    dcMbtPath,
    origDcMbt.replace('"tracing:" + base + ":start"', '"tracing-sibB:" + base + ":start"'),
  );
  runBuilder(['--plan', plan1.path, '--out', sibOutA, '--source-root', sibB]);
  const switchedSrc = readFileSync(join(sibOutA, 'diagnostics_channel.js'), 'utf8');
  assert.ok(switchedSrc.includes('tracing-sibB:'), 'switching --source-root to sibling checkout must update generated JS');
  console.log('PASS: moon.work isolation & sibling --source-root switch');

  // 5. Direct GC-independent diagnostics_channel JS + MoonBit parity checks (empty string, dup sub, store, trace)
  const dcPath = join(outDir, 'diagnostics_channel.js');
  const nodeDc = require('node:diagnostics_channel');
  const mbtDc = require(dcPath);
  const { AsyncLocalStorage } = require('node:async_hooks');
  const runEdge = dc => {
    const empty = dc.channel('');
    const other = dc.channel('other-after-empty');
    const log = [];
    const fn = (m, n) => log.push([m, n]);
    const init = [dc.hasSubscribers(''), empty.hasSubscribers];
    dc.subscribe('', fn);
    empty.subscribe(fn);
    empty.publish('e1');
    const active = [dc.hasSubscribers(''), empty.hasSubscribers];
    const u1 = dc.unsubscribe('', fn);
    const u2 = empty.unsubscribe(fn);
    const u3 = empty.unsubscribe(fn);
    const afterEmpty = [dc.hasSubscribers(''), empty.hasSubscribers];
    other.subscribe(fn);
    const crossCheck = [dc.hasSubscribers(''), dc.hasSubscribers('other-after-empty')];
    other.unsubscribe(fn);
    const store = new AsyncLocalStorage();
    const sCh = dc.channel('dup-store-check');
    sCh.bindStore(store, d => ({ v: d + 1 }));
    sCh.bindStore(store, d => ({ v: d + 10 })); // transform replacement
    const storeVal = sCh.runStores(5, () => store.getStore());
    const ub1 = sCh.unbindStore(store);
    const ub2 = sCh.unbindStore(store);
    return { init, active, log, u1, u2, u3, afterEmpty, crossCheck, storeVal, ub1, ub2 };
  };
  assert.deepEqual(runEdge(mbtDc), runEdge(nodeDc));
  console.log('PASS: diagnostics_channel empty-string, duplicate sub/unsub, and store re-bind parity');
  console.log('ALL nodecute override & diagnostics_channel verification tests PASSED');
} finally {
  rmSync(work, { recursive: true, force: true });
}
