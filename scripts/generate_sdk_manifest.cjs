#!/usr/bin/env node
'use strict';

/**
 * Stage a standalone static libnode SDK directory (lib/*.a + include/ + build-plan.json +
 * export list + sdk-manifest.json) from a nodecute static build so an independent empty
 * external consumer project can compile, link, boot, and verify from any relocated path
 * without touching the Node.js source tree.
 */

const { execFileSync } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const {
  validateBuildPlan,
  parseTargetTriple,
  normalizeArch,
  expectedExportListFilename,
  expectedExportListContent,
  matchesExportListContent,
  isSafeRelativePosixPath,
  isPathInsideRoot,
  containsAbsoluteBuildPath,
  computeSdkContentSha256,
} = require('./verify_runtime_plan.cjs');

function readArchiveMagic(filePath) {
  const fd = fs.openSync(filePath, 'r');
  try {
    const hdr = Buffer.alloc(8);
    const n = fs.readSync(fd, hdr, 0, 8, 0);
    return n === 8 ? hdr.toString('ascii') : '';
  } finally {
    fs.closeSync(fd);
  }
}

function isThinArchive(filePath) {
  return readArchiveMagic(filePath) === '!<thin>\n';
}

function hasRegularArchiveMagic(filePath) {
  return readArchiveMagic(filePath) === '!<arch>\n';
}

/**
 * Copy a regular static archive directly, or materialize a GNU thin archive
 * (`!<thin>\n`) into a self-contained regular (`!<arch>\n`) archive so the
 * staged SDK can be linked outside the Node.js build tree.
 */
function stageArchive(absSrc, absDst) {
  if (!isThinArchive(absSrc)) {
    fs.copyFileSync(absSrc, absDst);
    if (!hasRegularArchiveMagic(absDst)) {
      throw new Error(`staged archive is not a valid ar archive: ${absDst}`);
    }
    return false;
  }

  const listOut = execFileSync('ar', ['t', absSrc], {
    encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024,
  });
  const srcDir = path.dirname(absSrc);
  const members = listOut
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean)
    .map((m) => {
      if (fs.existsSync(m)) return m;
      const resolved = path.resolve(srcDir, m);
      if (fs.existsSync(resolved)) return resolved;
      throw new Error(`thin archive member not found for ${absSrc}: ${m}`);
    });

  fs.rmSync(absDst, { force: true });
  if (members.length === 0) {
    execFileSync('ar', ['rcsD', absDst]);
  } else {
    const rspPath = absDst + '.rsp';
    fs.writeFileSync(rspPath, members.join('\n') + '\n', 'utf8');
    try {
      execFileSync('ar', ['qcsD', absDst, '@' + rspPath], {
        maxBuffer: 64 * 1024 * 1024,
      });
    } finally {
      fs.rmSync(rspPath, { force: true });
    }
  }

  if (!hasRegularArchiveMagic(absDst)) {
    throw new Error(`materialized archive does not have !<arch> header: ${absDst}`);
  }
  return true;
}

function sha256File(filePath) {
  const buf = fs.readFileSync(filePath);
  return {
    sha256: crypto.createHash('sha256').update(buf).digest('hex'),
    bytes: buf.length,
  };
}

function copyTree(srcDir, dstDir) {
  if (!fs.existsSync(srcDir)) return;
  fs.mkdirSync(dstDir, { recursive: true });
  for (const entry of fs.readdirSync(srcDir, { withFileTypes: true })) {
    const srcPath = path.join(srcDir, entry.name);
    const dstPath = path.join(dstDir, entry.name);
    if (entry.isDirectory()) {
      copyTree(srcPath, dstPath);
    } else if (entry.isFile() && (entry.name.endsWith('.h') || entry.name.endsWith('.hpp'))) {
      fs.copyFileSync(srcPath, dstPath);
    }
  }
}

function collectHeaderFiles(sdkRoot, incDir) {
  const results = [];
  function walk(dir) {
    if (!fs.existsSync(dir)) return;
    const entries = fs.readdirSync(dir, { withFileTypes: true });
    entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
    for (const entry of entries) {
      const abs = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        walk(abs);
      } else if (entry.isFile()) {
        const rel = path.relative(sdkRoot, abs).split(path.sep).join('/');
        const { sha256, bytes } = sha256File(abs);
        results.push({ relative_path: rel, bytes, sha256 });
      }
    }
  }
  walk(incDir);
  results.sort((a, b) => (a.relative_path < b.relative_path ? -1 : a.relative_path > b.relative_path ? 1 : 0));
  return results;
}

/**
 * Resolve target OS and arch strictly from plan.target (never silently falling back
 * to host process.platform / process.arch). Optional explicit overrides must agree.
 */
function resolveTargetPlatform(plan, opts = {}) {
  const parsed = parseTargetTriple(plan.target);
  if (!parsed.ok) {
    throw new Error(`invalid plan.target: ${parsed.error}`);
  }
  if (opts.targetOs && opts.targetOs !== parsed.os) {
    throw new Error(`--target-os '${opts.targetOs}' conflicts with plan.target os '${parsed.os}'`);
  }
  if (opts.targetArch) {
    const normOverride = normalizeArch(opts.targetArch);
    if (normOverride !== parsed.arch) {
      throw new Error(`--target-arch '${opts.targetArch}' conflicts with plan.target arch '${parsed.arch}'`);
    }
  }
  return { os: parsed.os, arch: parsed.arch };
}

/**
 * Resolve complete C++ compile and link arguments purely from a (possibly relocated)
 * SDK directory's sdk-manifest.json. All archive, include, and export-list paths are
 * resolved strictly relative to sdkRoot and checked against traversal.
 */
function resolveSdkLinkArgs(sdkRootInput) {
  const sdkRoot = path.resolve(sdkRootInput);
  const manifestPath = path.join(sdkRoot, 'sdk-manifest.json');
  if (!fs.existsSync(manifestPath)) {
    throw new Error(`missing sdk-manifest.json in ${sdkRoot}`);
  }
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
  if (!manifest || manifest.schemaVersion !== 1) {
    throw new Error(`unsupported sdk-manifest.json schemaVersion in ${manifestPath}`);
  }

  const parsedTarget = parseTargetTriple(manifest.target);
  if (!parsedTarget.ok) {
    throw new Error(`invalid manifest.target: ${parsedTarget.error}`);
  }
  if (manifest.os !== parsedTarget.os || manifest.arch !== parsedTarget.arch) {
    throw new Error(
      `manifest os/arch (${manifest.os}/${manifest.arch}) conflicts with target '${manifest.target}'`,
    );
  }

  const includeDir = path.join(sdkRoot, 'include');
  const compileFlags = Array.isArray(manifest.compile_flags) ? [...manifest.compile_flags] : [];
  const rawLinkFlags = Array.isArray(manifest.link_flags) ? [...manifest.link_flags] : [];
  for (const flag of compileFlags) {
    if (containsAbsoluteBuildPath(flag)) {
      throw new Error(`absolute build path leak in sdk-manifest compile_flags: '${flag}'`);
    }
  }
  for (const flag of rawLinkFlags) {
    if (containsAbsoluteBuildPath(flag)) {
      throw new Error(`absolute build path leak in sdk-manifest link_flags: '${flag}'`);
    }
  }

  if (Array.isArray(manifest.headers)) {
    for (const h of manifest.headers) {
      if (!isSafeRelativePosixPath(h)) {
        throw new Error(`invalid header path in sdk-manifest: '${h}'`);
      }
      const absHdr = path.resolve(sdkRoot, h);
      if (!isPathInsideRoot(sdkRoot, absHdr) || !fs.existsSync(absHdr)) {
        throw new Error(`header missing or escapes sdkRoot: ${absHdr}`);
      }
    }
  }

  let resolvedExportList = null;
  if (manifest.export_policy === 'napi-only') {
    const expectedRel = path.posix.join('lib', expectedExportListFilename(manifest.os, 'napi-only'));
    if (!isSafeRelativePosixPath(manifest.export_list_path)) {
      throw new Error(`invalid export_list_path in sdk-manifest: '${manifest.export_list_path}'`);
    }
    if (manifest.export_list_path !== expectedRel) {
      throw new Error(
        `export_list_path '${manifest.export_list_path}' != expected '${expectedRel}' for ${manifest.os}/napi-only`,
      );
    }
    resolvedExportList = path.resolve(sdkRoot, manifest.export_list_path);
    if (!isPathInsideRoot(sdkRoot, resolvedExportList) || !fs.existsSync(resolvedExportList)) {
      throw new Error(`export list missing or escapes sdkRoot: ${resolvedExportList}`);
    }
    const expText = fs.readFileSync(resolvedExportList, 'utf8');
    if (!matchesExportListContent(expText, manifest.os, 'napi-only')) {
      throw new Error(`export list body mismatch in ${resolvedExportList}`);
    }
  } else if (Object.prototype.hasOwnProperty.call(manifest, 'export_list_path')) {
    throw new Error(`unexpected export_list_path for export_policy '${manifest.export_policy}'`);
  }

  const linkFlags = rawLinkFlags.map((flag) => {
    if (flag === '-Wl,--dynamic-list=nodecute-napi.dynamic-list') {
      if (!resolvedExportList) throw new Error('manifest link_flags references dynamic-list without export_list_path');
      return `-Wl,--dynamic-list=${resolvedExportList}`;
    }
    if (flag === '-Wl,-exported_symbols_list,nodecute-napi.exported-symbols') {
      if (!resolvedExportList) {
        throw new Error('manifest link_flags references exported_symbols_list without export_list_path');
      }
      return `-Wl,-exported_symbols_list,${resolvedExportList}`;
    }
    return flag;
  });

  if (!Array.isArray(manifest.link_order) || manifest.link_order.length === 0) {
    throw new Error('sdk-manifest link_order must be non-empty');
  }
  const seenLinkOrder = new Set();
  const archives = manifest.link_order.map((rel) => {
    if (!isSafeRelativePosixPath(rel)) {
      throw new Error(`invalid archive relative path in link_order: '${rel}'`);
    }
    if (seenLinkOrder.has(rel)) {
      throw new Error(`duplicate archive relative path in link_order: '${rel}'`);
    }
    seenLinkOrder.add(rel);
    const abs = path.resolve(sdkRoot, rel);
    if (!isPathInsideRoot(sdkRoot, abs) || !fs.existsSync(abs)) {
      throw new Error(`archive missing or escapes sdkRoot: ${abs}`);
    }
    return abs;
  });
  if (Array.isArray(manifest.archives)) {
    const archiveRelOrder = manifest.archives.map((a) => a && a.relative_path);
    if (
      archiveRelOrder.length !== manifest.link_order.length ||
      archiveRelOrder.some((rel, idx) => rel !== manifest.link_order[idx])
    ) {
      throw new Error('sdk-manifest link_order does not match archives order');
    }
  }
  const systemLibs = Array.isArray(manifest.system_libs) ? [...manifest.system_libs] : [];
  for (const lib of systemLibs) {
    if (containsAbsoluteBuildPath(lib)) {
      throw new Error(`absolute build path leak in sdk-manifest system_libs: '${lib}'`);
    }
  }
  const groupedArchives =
    manifest.os === 'darwin'
      ? [...archives, ...systemLibs]
      : ['-Wl,--start-group', ...archives, '-Wl,--end-group', ...systemLibs];

  return {
    sdkRoot,
    manifestPath,
    os: manifest.os,
    arch: manifest.arch,
    profile: manifest.profile,
    includeDir,
    compileFlags: [`-I${includeDir}`, ...compileFlags],
    linkFlags,
    archives,
    systemLibs,
    exportListPath: resolvedExportList,
    fullLinkArgs: [...linkFlags, ...groupedArchives],
  };
}

function parseArgs(argv) {
  const opts = {};
  for (let i = 0; i < argv.length; i++) {
    const k = argv[i];
    const v = argv[++i];
    if (!v) throw new Error(`missing value for ${k}`);
    if (k === '--plan') opts.planPath = v;
    else if (k === '--node-src') opts.nodeSrc = v;
    else if (k === '--ninja-inputs') opts.ninjaInputs = v;
    else if (k === '--ninja-link-cmd') opts.ninjaLinkCmd = v;
    else if (k === '--sdk-out') opts.sdkOut = v;
    else if (k === '--abi') opts.abi = v;
    else if (k === '--export-list') opts.exportList = v;
    else if (k === '--target-os') opts.targetOs = v;
    else if (k === '--target-arch') opts.targetArch = v;
    else if (k === '--compiler') opts.compiler = v;
    else if (k === '--linker') opts.linker = v;
    else if (k === '--ar') opts.ar = v;
    else if (k === '--ninja') opts.ninja = v;
    else if (k === '--runner') opts.runner = v;
    else if (k === '--print-link-args') opts.printLinkArgs = v;
    else throw new Error(`unknown option ${k}`);
  }
  return opts;
}

function stageSdk(opts) {
  const planBuf = fs.readFileSync(opts.planPath);
  const plan = JSON.parse(planBuf.toString('utf8'));
  const planErrors = validateBuildPlan(plan);
  if (planErrors.length > 0) {
    throw new Error(`invalid BuildPlan '${opts.planPath}': ${planErrors.join('; ')}`);
  }
  if (plan.build_mode !== 'libnode-static') {
    throw new Error(`generate_sdk_manifest requires build_mode='libnode-static', got '${plan.build_mode}'`);
  }

  const targetPlatform = resolveTargetPlatform(plan, opts);
  const outRelease = path.join(opts.nodeSrc, 'out', 'Release');
  const inputsRaw = fs.readFileSync(opts.ninjaInputs, 'utf8').split(/\r?\n/).filter(Boolean);
  const linkCmdRaw = opts.ninjaLinkCmd && fs.existsSync(opts.ninjaLinkCmd)
    ? fs.readFileSync(opts.ninjaLinkCmd, 'utf8')
    : '';

  const sdkLibDir = path.join(opts.sdkOut, 'lib');
  const sdkIncDir = path.join(opts.sdkOut, 'include');
  fs.rmSync(opts.sdkOut, { recursive: true, force: true });
  fs.mkdirSync(sdkLibDir, { recursive: true });
  fs.mkdirSync(sdkIncDir, { recursive: true });

  // Copy exact raw BuildPlan snapshot into SDK root so consumers can verify plan bytes.
  const buildPlanRelPath = 'build-plan.json';
  const buildPlanDst = path.join(opts.sdkOut, buildPlanRelPath);
  fs.writeFileSync(buildPlanDst, planBuf);
  const buildPlanHash = {
    sha256: crypto.createHash('sha256').update(planBuf).digest('hex'),
    bytes: planBuf.length,
  };

  // Copy public C/C++ headers required for `#include "node.h"`
  for (const hdr of [
    'node.h',
    'node_api.h',
    'node_api_types.h',
    'node_buffer.h',
    'node_object_wrap.h',
    'node_version.h',
    'js_native_api.h',
    'js_native_api_types.h',
  ]) {
    const srcHdr = path.join(opts.nodeSrc, 'src', hdr);
    if (fs.existsSync(srcHdr)) {
      fs.copyFileSync(srcHdr, path.join(sdkIncDir, hdr));
    }
  }
  copyTree(path.join(opts.nodeSrc, 'deps', 'v8', 'include'), sdkIncDir);
  copyTree(path.join(opts.nodeSrc, 'deps', 'uv', 'include'), sdkIncDir);

  // Collect unique .a archives from Ninja inputs in deterministic order
  const archiveRelPaths = [];
  const seen = new Set();
  for (const line of inputsRaw) {
    const trimmed = line.trim();
    if (trimmed.endsWith('.a') && !seen.has(trimmed)) {
      seen.add(trimmed);
      archiveRelPaths.push(trimmed);
    }
  }

  // Order archives according to the actual Ninja link command when present
  const linkTokens = linkCmdRaw.split(/\s+/).filter(Boolean);
  const linkOrdered = [];
  const added = new Set();
  for (const tok of linkTokens) {
    if (tok.endsWith('.a') && seen.has(tok) && !added.has(tok)) {
      added.add(tok);
      linkOrdered.push(tok);
    }
  }
  for (const rel of archiveRelPaths) {
    if (!added.has(rel)) {
      added.add(rel);
      linkOrdered.push(rel);
    }
  }

  const archives = [];
  const archiveMapping = [];
  const linkOrder = [];
  const usedNames = new Map();
  let materializedThinCount = 0;

  for (const rel of linkOrdered) {
    const absSrc = path.join(outRelease, rel);
    if (!fs.existsSync(absSrc)) {
      throw new Error(`archive listed in ninja inputs does not exist: ${absSrc}`);
    }
    const base = path.basename(rel);
    const count = usedNames.get(base) || 0;
    usedNames.set(base, count + 1);
    const stagedName = count === 0 ? base : `${rel.replace(/[^a-zA-Z0-9._-]/g, '_')}`;
    const relOut = path.posix.join('lib', stagedName);
    const absDst = path.join(opts.sdkOut, relOut);
    if (stageArchive(absSrc, absDst)) {
      materializedThinCount += 1;
    }
    const { sha256, bytes } = sha256File(absDst);
    archives.push({
      logical_name: base,
      relative_path: relOut,
      source_path: rel,
      bytes,
      sha256,
    });
    linkOrder.push(relOut);
    if (base === 'libnode.a' || base === 'libnode_base.a') {
      archiveMapping.push({
        nodecute_path: rel,
        consumer_path: relOut,
        sha256,
      });
    }
  }

  // Extract system libraries (-l...) from link command
  const systemLibs = [];
  const seenLibs = new Set();
  for (const tok of linkTokens) {
    if ((tok.startsWith('-l') || tok === '-pthread') && !seenLibs.has(tok)) {
      seenLibs.add(tok);
      systemLibs.push(tok);
    }
  }
  const fallbackLibs = targetPlatform.os === 'darwin' ? ['-lpthread', '-lm'] : ['-lpthread', '-ldl', '-lm'];
  for (const fallback of fallbackLibs) {
    if (!seenLibs.has(fallback)) {
      seenLibs.add(fallback);
      systemLibs.push(fallback);
    }
  }

  const headers = ['include/node.h', 'include/node_version.h', 'include/v8.h', 'include/uv.h'].filter(
    (h) => fs.existsSync(path.join(opts.sdkOut, h)),
  );
  const headerFiles = collectHeaderFiles(opts.sdkOut, sdkIncDir);

  // Stage linker export list using target OS (never host process.platform).
  let exportListRelPath = null;
  let exportListHash = null;
  const exportPolicy = plan.export_policy;
  if (opts.exportList) {
    if (!fs.existsSync(opts.exportList)) {
      throw new Error(`--export-list file not found: ${opts.exportList}`);
    }
    if (exportPolicy !== 'napi-only') {
      throw new Error(`--export-list is forbidden when plan.export_policy='${exportPolicy}'`);
    }
    const expectedName = expectedExportListFilename(targetPlatform.os, 'napi-only');
    const actualBase = path.basename(opts.exportList);
    if (actualBase !== expectedName) {
      throw new Error(
        `--export-list filename '${actualBase}' does not match expected '${expectedName}' for target os '${targetPlatform.os}'`,
      );
    }
    const expText = fs.readFileSync(opts.exportList, 'utf8');
    if (!matchesExportListContent(expText, targetPlatform.os, 'napi-only')) {
      throw new Error(`--export-list body mismatch for ${targetPlatform.os}/napi-only`);
    }
    exportListRelPath = path.posix.join('lib', expectedName);
    const dst = path.join(opts.sdkOut, exportListRelPath);
    fs.copyFileSync(opts.exportList, dst);
    exportListHash = sha256File(dst);
  } else if (exportPolicy === 'napi-only') {
    const fname = expectedExportListFilename(targetPlatform.os, 'napi-only');
    const content = expectedExportListContent(targetPlatform.os, 'napi-only');
    exportListRelPath = path.posix.join('lib', fname);
    const dst = path.join(opts.sdkOut, exportListRelPath);
    fs.writeFileSync(dst, content, 'utf8');
    exportListHash = sha256File(dst);
  }

  const manifest = {
    schemaVersion: 1,
    profile: plan.profile,
    build_mode: plan.build_mode,
    target: plan.target,
    os: targetPlatform.os,
    arch: targetPlatform.arch,
    abi: String(opts.abi || process.versions.modules || ''),
    upstream_tag: plan.upstream_tag,
    upstream_commit: plan.upstream_commit,
    configure_flags: plan.configure_flags,
    patches: plan.patches,
    export_policy: exportPolicy,
    gc_sections: plan.gc_sections,
    lto: plan.lto,
    compile_flags: plan.compile_flags,
    link_flags: plan.link_flags,
    build_plan_path: buildPlanRelPath,
    build_plan_sha256: buildPlanHash.sha256,
    build_plan_bytes: buildPlanHash.bytes,
    ...(exportListRelPath
      ? {
          export_list_path: exportListRelPath,
          export_list_sha256: exportListHash.sha256,
          export_list_bytes: exportListHash.bytes,
        }
      : {}),
    headers,
    header_files: headerFiles,
    link_order: linkOrder,
    system_libs: systemLibs,
    archives,
    archive_mapping: archiveMapping,
  };
  const sdkContentSha256 = computeSdkContentSha256(manifest);
  manifest.build_provenance = {
    compiler: opts.compiler || null,
    linker: opts.linker || null,
    ar: opts.ar || null,
    ninja: opts.ninja || null,
    runner: opts.runner || null,
    upstream_tag: plan.upstream_tag,
    upstream_commit: plan.upstream_commit,
    configure_flags: plan.configure_flags,
    compile_flags: plan.compile_flags,
    link_flags: plan.link_flags,
    deterministic_order: true,
    header_file_count: headerFiles.length,
    archive_count: archives.length,
    materialized_thin_archives: materializedThinCount,
    sdk_content_sha256: sdkContentSha256,
  };

  const manifestPath = path.join(opts.sdkOut, 'sdk-manifest.json');
  fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + '\n', 'utf8');
  console.log(
    `[nodecute-sdk] staged ${archives.length} archives (${materializedThinCount} thin materialized) + ${headerFiles.length} headers (${headers.length} key) sdk_content_sha256=${sdkContentSha256.slice(0, 12)} (target=${targetPlatform.os}/${targetPlatform.arch}) -> ${manifestPath}`,
  );
  return { manifest, manifestPath };
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.printLinkArgs) {
    console.log(JSON.stringify(resolveSdkLinkArgs(opts.printLinkArgs), null, 2));
    return;
  }
  stageSdk(opts);
}

if (require.main === module) {
  try {
    main();
  } catch (err) {
    console.error(`[nodecute-sdk] error: ${err && err.message ? err.message : String(err)}`);
    process.exit(1);
  }
}

module.exports = {
  isThinArchive,
  hasRegularArchiveMagic,
  stageArchive,
  resolveTargetPlatform,
  resolveSdkLinkArgs,
  stageSdk,
};
