#!/usr/bin/env node
// Standalone verifier comparing declared BuildPlan.moonbit_replacements against:
// 1. generated JS files in --out-dir (exact set, no missing, no extra stale files)
// 2. js2c_overrides.txt (exact key/value set, no duplicates, no extra overrides)
// 3. provenance markers (nodecute:moonbit-module:<id>) & no \p{...}/\P{...} literals
// 4. optional Ninja build file (--ninja <build.ninja>): confirms every declared
//    override path appears as a js2c input and no undeclared module override leaks in.
import { createHash } from 'node:crypto';
import { existsSync, readdirSync, readFileSync, realpathSync } from 'node:fs';
import { resolve, join } from 'node:path';
import { parseArgs } from 'node:util';

const KNOWN_MODULES = new Set([
  'diagnostics_channel',
  'path',
  'punycode',
  'querystring',
  'string_decoder',
]);
const PROP_ESC_RE = new RegExp('\\\\[pP]\\{');

export function verifyMoonbitOverrides({
  plan,
  outDir,
  overridesPath = null,
  ninjaPath = null,
}) {
  const errors = [];
  const resolvedOut = resolve(outDir);
  const resolvedOverrides = overridesPath ? resolve(overridesPath) : join(resolvedOut, 'js2c_overrides.txt');

  if (!plan || typeof plan !== 'object' || !Array.isArray(plan.moonbit_replacements)) {
    return { ok: false, errors: ['plan.moonbit_replacements must be an array'], declared: [], overrides: [] };
  }

  const declaredIds = [];
  const seenDeclared = new Set();
  for (let i = 0; i < plan.moonbit_replacements.length; i++) {
    const rep = plan.moonbit_replacements[i];
    const id = rep && (rep.module || rep.module_id);
    const upstreamPath = rep && rep.upstream_path;
    if (typeof id !== 'string' || !KNOWN_MODULES.has(id)) {
      errors.push(`unknown or invalid replacement module at index ${i}: ${JSON.stringify(id)}`);
      continue;
    }
    if (seenDeclared.has(id)) {
      errors.push(`duplicate replacement module in plan: ${id}`);
      continue;
    }
    if (upstreamPath !== `lib/${id}.js`) {
      errors.push(`unexpected upstream_path for ${id}: expected lib/${id}.js, got ${JSON.stringify(upstreamPath)}`);
    }
    seenDeclared.add(id);
    declaredIds.push(id);
  }
  declaredIds.sort();

  // 1. Check generated JS files in outDir (exact match with declaredIds; no stale files)
  const actualJsIds = [];
  if (!existsSync(resolvedOut)) {
    if (declaredIds.length > 0) {
      errors.push(`missing output directory: ${resolvedOut}`);
    }
  } else {
    for (const entry of readdirSync(resolvedOut).sort()) {
      if (!entry.endsWith('.js')) continue;
      const modId = entry.slice(0, -3);
      if (KNOWN_MODULES.has(modId)) {
        actualJsIds.push(modId);
      } else {
        errors.push(`unexpected extra generated JS file in ${resolvedOut}: ${entry}`);
      }
    }
  }
  for (const id of declaredIds) {
    if (!actualJsIds.includes(id)) {
      errors.push(`missing generated JS file for declared module: ${id}.js`);
    }
  }
  for (const id of actualJsIds) {
    if (!seenDeclared.has(id)) {
      errors.push(`extra undeclared generated JS file present (stale output?): ${id}.js`);
    }
  }

  // 2. Parse and reconcile js2c_overrides.txt
  const overrides = [];
  const seenOverrideKeys = new Set();
  if (!existsSync(resolvedOverrides)) {
    errors.push(`missing js2c_overrides file: ${resolvedOverrides}`);
  } else {
    const raw = readFileSync(resolvedOverrides, 'utf8');
    const lines = raw.split(/\r?\n/).filter(line => line.length > 0);
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const eq = line.indexOf('=');
      if (eq <= 0) {
        errors.push(`malformed js2c_overrides.txt line ${i + 1}: ${JSON.stringify(line)}`);
        continue;
      }
      const key = line.slice(0, eq);
      const val = line.slice(eq + 1);
      if (seenOverrideKeys.has(key)) {
        errors.push(`duplicate key in js2c_overrides.txt: ${key}`);
        continue;
      }
      seenOverrideKeys.add(key);
      if (!key.startsWith('lib/') || !key.endsWith('.js')) {
        errors.push(`invalid override key in js2c_overrides.txt: ${key}`);
        continue;
      }
      const modId = key.slice(4, -3);
      if (!KNOWN_MODULES.has(modId)) {
        errors.push(`unknown module in js2c_overrides.txt: ${key}`);
      }
      if (!seenDeclared.has(modId)) {
        errors.push(`extra override in js2c_overrides.txt not declared in BuildPlan: ${key}`);
      }
      const expectedPath = join(resolvedOut, `${modId}.js`);
      if (!existsSync(val)) {
        errors.push(`override target file does not exist for ${key}: ${val}`);
      } else if (existsSync(expectedPath) && realpathSync(val) !== realpathSync(expectedPath)) {
        errors.push(`override target mismatch for ${key}: ${val} != ${expectedPath}`);
      }
      overrides.push({ key, module: modId, path: val });
    }
  }
  for (const id of declaredIds) {
    if (!seenOverrideKeys.has(`lib/${id}.js`)) {
      errors.push(`missing override entry in js2c_overrides.txt for declared module: lib/${id}.js`);
    }
  }

  // 3. Check provenance markers and --without-intl property-escape safety
  const fileHashes = {};
  for (const id of actualJsIds) {
    const jsPath = join(resolvedOut, `${id}.js`);
    const buf = readFileSync(jsPath);
    const src = buf.toString('utf8');
    fileHashes[id] = {
      sha256: createHash('sha256').update(buf).digest('hex'),
      bytes: buf.length,
    };
    const marker = `nodecute:moonbit-module:${id}`;
    if (!src.includes(marker)) {
      errors.push(`missing provenance marker '${marker}' in ${jsPath}`);
    }
    if (PROP_ESC_RE.test(src)) {
      errors.push(`forbidden Unicode property escape literal found in ${jsPath}`);
    }
    // Check for foreign module marker leakage inside this file
    for (const other of KNOWN_MODULES) {
      if (other !== id && src.includes(`nodecute:moonbit-module:${other}`)) {
        errors.push(`unexpected foreign provenance marker 'nodecute:moonbit-module:${other}' in ${jsPath}`);
      }
    }
  }

  // 4. Optional Ninja build graph reconciliation
  if (ninjaPath) {
    const resolvedNinja = resolve(ninjaPath);
    if (!existsSync(resolvedNinja)) {
      errors.push(`missing ninja file: ${resolvedNinja}`);
    } else {
      const ninja = readFileSync(resolvedNinja, 'utf8');
      for (const id of declaredIds) {
        const expectedTarget = join(resolvedOut, `${id}.js`);
        if (!ninja.includes(expectedTarget)) {
          errors.push(`declared override missing from Ninja graph ${resolvedNinja}: ${expectedTarget}`);
        }
      }
      for (const modId of KNOWN_MODULES) {
        if (seenDeclared.has(modId)) continue;
        const forbiddenTarget = join(resolvedOut, `${modId}.js`);
        if (ninja.includes(forbiddenTarget)) {
          errors.push(`undeclared override leaked into Ninja graph ${resolvedNinja}: ${forbiddenTarget}`);
        }
      }
    }
  }

  return {
    ok: errors.length === 0,
    declared: declaredIds,
    actualJs: actualJsIds,
    overrides,
    fileHashes,
    errors,
  };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const { values } = parseArgs({
    options: {
      plan: { type: 'string' },
      'out-dir': { type: 'string', default: 'dist/modules' },
      overrides: { type: 'string' },
      ninja: { type: 'string' },
    },
  });
  if (!values.plan) {
    console.error('Usage: verify_moonbit_overrides.mjs --plan <build-plan.json> [--out-dir dist/modules] [--overrides <path>] [--ninja <build.ninja>]');
    process.exit(2);
  }
  const plan = JSON.parse(readFileSync(resolve(values.plan), 'utf8'));
  const res = verifyMoonbitOverrides({
    plan,
    outDir: values['out-dir'],
    overridesPath: values.overrides || null,
    ninjaPath: values.ninja || null,
  });
  console.log(JSON.stringify(res, null, 2));
  if (!res.ok) process.exit(1);
}
