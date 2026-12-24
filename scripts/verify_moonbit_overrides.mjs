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
const REGEX_PRECEDING_KEYWORDS = new Set([
  'return',
  'case',
  'throw',
  'in',
  'instanceof',
  'typeof',
  'void',
  'delete',
  'new',
  'do',
  'else',
  'of',
  'yield',
  'await',
  'export',
  'default',
  'break',
  'continue',
  'debugger',
]);
const CONTROL_PAREN_KEYWORDS = new Set(['if', 'while', 'for', 'for await', 'with']);

/**
 * Lexically scan JavaScript source and return all parse-time RegExp literals
 * containing an unescaped `\p{` or `\P{` Unicode property escape (which fails
 * V8 parse/compile under `--without-intl`). Ignores comments, string literals,
 * template literal text, division operators, and escaped `\\p{` sequences.
 */
export function findForbiddenUnicodePropertyEscapeRegexLiterals(src) {
  const hits = [];
  const len = src.length;
  let i = 0;
  let line = 1;
  let lineStart = 0;
  let canStartRegex = true;
  let lastWord = '';
  let prevTokenDot = false;
  let awaitingJumpLabel = false;
  const parenStack = [];
  const templateBraceDepths = [];
  let braceDepth = 0;

  const isLineTerminator = ch => {
    const code = ch.charCodeAt(0);
    return code === 0x000A || code === 0x000D || code === 0x2028 || code === 0x2029;
  };
  const isWhiteSpace = ch => {
    const code = ch.charCodeAt(0);
    return (
      code === 0x0009 ||
      code === 0x000B ||
      code === 0x000C ||
      code === 0x0020 ||
      code === 0x00A0 ||
      code === 0xFEFF ||
      code === 0x1680 ||
      (code >= 0x2000 && code <= 0x200A) ||
      code === 0x202F ||
      code === 0x205F ||
      code === 0x3000
    );
  };
  const advanceNewline = () => {
    if (src[i] === '\r' && i + 1 < len && src[i + 1] === '\n') {
      i += 2;
    } else {
      i++;
    }
    line++;
    lineStart = i;
  };
  const isIdentStart = ch => {
    if (isWhiteSpace(ch) || isLineTerminator(ch)) return false;
    return (
      (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      ch === '_' ||
      ch === '$' ||
      ch.charCodeAt(0) >= 0x80
    );
  };
  const isIdentPart = ch => {
    if (isWhiteSpace(ch) || isLineTerminator(ch)) return false;
    return isIdentStart(ch) || (ch >= '0' && ch <= '9');
  };

  const scanTemplateChunk = () => {
    while (i < len) {
      const c = src[i];
      if (c === '\\') {
        if (i + 1 < len && isLineTerminator(src[i + 1])) {
          i++;
          advanceNewline();
        } else {
          i += 2;
        }
        continue;
      }
      if (c === '`') {
        i++;
        canStartRegex = false;
        lastWord = '';
        prevTokenDot = false;
        return;
      }
      if (c === '$' && i + 1 < len && src[i + 1] === '{') {
        i += 2;
        braceDepth++;
        templateBraceDepths.push(braceDepth);
        canStartRegex = true;
        lastWord = '';
        prevTokenDot = false;
        return;
      }
      if (isLineTerminator(c)) {
        awaitingJumpLabel = false;
        advanceNewline();
        continue;
      }
      i++;
    }
  };

  while (i < len) {
    const c = src[i];
    if (isLineTerminator(c)) {
      awaitingJumpLabel = false;
      advanceNewline();
      continue;
    }
    if (isWhiteSpace(c)) {
      i++;
      continue;
    }
    // Single-line comment
    if (c === '/' && i + 1 < len && src[i + 1] === '/') {
      i += 2;
      while (i < len && !isLineTerminator(src[i])) i++;
      continue;
    }
    // Block comment
    if (c === '/' && i + 1 < len && src[i + 1] === '*') {
      i += 2;
      while (i < len) {
        if (isLineTerminator(src[i])) {
          awaitingJumpLabel = false;
          advanceNewline();
          continue;
        }
        if (src[i] === '*' && i + 1 < len && src[i + 1] === '/') {
          i += 2;
          break;
        }
        i++;
      }
      continue;
    }
    // String literal
    if (c === '\'' || c === '"') {
      const quote = c;
      i++;
      while (i < len) {
        const sc = src[i];
        if (sc === '\\') {
          if (i + 1 < len && isLineTerminator(src[i + 1])) {
            i++;
            advanceNewline();
          } else {
            i += 2;
          }
          continue;
        }
        if (sc === quote) {
          i++;
          break;
        }
        if (sc === '\n' || sc === '\r') {
          advanceNewline();
          break;
        }
        if (sc === '\u2028' || sc === '\u2029') {
          advanceNewline();
          continue;
        }
        i++;
      }
      canStartRegex = false;
      lastWord = '';
      prevTokenDot = false;
      awaitingJumpLabel = false;
      continue;
    }
    // Template literal
    if (c === '`') {
      i++;
      prevTokenDot = false;
      awaitingJumpLabel = false;
      scanTemplateChunk();
      continue;
    }
    // RegExp literal vs division operator
    if (c === '/') {
      prevTokenDot = false;
      awaitingJumpLabel = false;
      if (canStartRegex) {
        const regexStart = i;
        i++;
        let inClass = false;
        let closed = false;
        while (i < len) {
          const rc = src[i];
          if (isLineTerminator(rc)) {
            // Not a valid RegExp literal; rewind as division
            i = regexStart + 1;
            break;
          }
          if (rc === '\\') {
            if (i + 1 < len && isLineTerminator(src[i + 1])) {
              i = regexStart + 1;
              break;
            }
            if (i + 2 < len && (src[i + 1] === 'p' || src[i + 1] === 'P') && src[i + 2] === '{') {
              hits.push({
                line,
                column: i - lineStart + 1,
                match: src.slice(i, i + 3),
              });
            }
            i += 2;
            continue;
          }
          if (rc === '[' && !inClass) {
            inClass = true;
            i++;
            continue;
          }
          if (rc === ']' && inClass) {
            inClass = false;
            i++;
            continue;
          }
          if (rc === '/' && !inClass) {
            i++;
            while (i < len && isIdentPart(src[i])) i++;
            closed = true;
            break;
          }
          i++;
        }
        canStartRegex = !closed;
        lastWord = '';
        continue;
      }
      // Division or /=
      i += (i + 1 < len && src[i + 1] === '=') ? 2 : 1;
      canStartRegex = true;
      lastWord = '';
      continue;
    }
    // Identifier / keyword
    if (isIdentStart(c)) {
      const start = i;
      i++;
      while (i < len && isIdentPart(src[i])) i++;
      const word = src.slice(start, i);
      const isMember = prevTokenDot;
      prevTokenDot = false;
      if (!isMember && awaitingJumpLabel) {
        awaitingJumpLabel = false;
        canStartRegex = true;
        lastWord = '';
      } else {
        awaitingJumpLabel = !isMember && (word === 'break' || word === 'continue');
        canStartRegex = !isMember && REGEX_PRECEDING_KEYWORDS.has(word);
        lastWord = !isMember && lastWord === 'for' && word === 'await'
          ? 'for await'
          : (isMember ? '' : word);
      }
      continue;
    }
    awaitingJumpLabel = false;
    // Number literal
    if (c >= '0' && c <= '9') {
      i++;
      while (i < len && (isIdentPart(src[i]) || src[i] === '.')) i++;
      canStartRegex = false;
      lastWord = '';
      prevTokenDot = false;
      continue;
    }
    // Member access (`.` / `?.`), spread (`...`), and leading-dot decimals (`.5`)
    if (c === '?' && i + 1 < len && src[i + 1] === '.' && !(i + 2 < len && src[i + 2] >= '0' && src[i + 2] <= '9')) {
      i += 2;
      canStartRegex = true;
      lastWord = '';
      prevTokenDot = true;
      continue;
    }
    if (c === '.') {
      if (i + 2 < len && src[i + 1] === '.' && src[i + 2] === '.') {
        i += 3;
        canStartRegex = true;
        lastWord = '';
        prevTokenDot = false;
        continue;
      }
      if (i + 1 < len && src[i + 1] >= '0' && src[i + 1] <= '9') {
        i += 2;
        while (i < len && (isIdentPart(src[i]) || src[i] === '.')) i++;
        canStartRegex = false;
        lastWord = '';
        prevTokenDot = false;
        continue;
      }
      i++;
      canStartRegex = true;
      lastWord = '';
      prevTokenDot = true;
      continue;
    }
    // Grouping / braces
    if (c === '(') {
      parenStack.push(CONTROL_PAREN_KEYWORDS.has(lastWord));
      canStartRegex = true;
      lastWord = '';
      prevTokenDot = false;
      i++;
      continue;
    }
    if (c === ')') {
      const isControl = parenStack.length > 0 ? parenStack.pop() : false;
      canStartRegex = isControl;
      lastWord = '';
      prevTokenDot = false;
      i++;
      continue;
    }
    if (c === '{') {
      braceDepth++;
      canStartRegex = true;
      lastWord = '';
      prevTokenDot = false;
      i++;
      continue;
    }
    if (c === '}') {
      if (templateBraceDepths.length > 0 && templateBraceDepths[templateBraceDepths.length - 1] === braceDepth) {
        templateBraceDepths.pop();
        braceDepth--;
        i++;
        prevTokenDot = false;
        scanTemplateChunk();
        continue;
      }
      if (braceDepth > 0) braceDepth--;
      canStartRegex = true;
      lastWord = '';
      prevTokenDot = false;
      i++;
      continue;
    }
    if (c === ']') {
      canStartRegex = false;
      lastWord = '';
      prevTokenDot = false;
      i++;
      continue;
    }
    if ((c === '+' || c === '-') && i + 1 < len && src[i + 1] === c) {
      i += 2;
      canStartRegex = false;
      lastWord = '';
      prevTokenDot = false;
      continue;
    }
    // All other punctuation/operators allow a following RegExp literal
    canStartRegex = true;
    lastWord = '';
    prevTokenDot = false;
    i++;
  }
  return hits;
}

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
    const propEscHits = findForbiddenUnicodePropertyEscapeRegexLiterals(src);
    if (propEscHits.length > 0) {
      const loc = propEscHits.map(h => `${h.match}@${h.line}:${h.column}`).join(', ');
      errors.push(`forbidden Unicode property escape regex literal found in ${jsPath}: ${loc}`);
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
