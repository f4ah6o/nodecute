#!/usr/bin/env node
'use strict';

/**
 * Stage a standalone static libnode SDK directory (lib/*.a + include/ + sdk-manifest.json)
 * from a nodecute static build so an independent empty external consumer project
 * can compile, link, boot, and verify without touching the Node.js source tree.
 */

const { execFileSync } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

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

function normalizeArch(raw) {
  if (raw === 'amd64' || raw === 'x86_64' || raw === 'x64') return 'x64';
  if (raw === 'arm64' || raw === 'aarch64') return 'arm64';
  return raw;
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
    else throw new Error(`unknown option ${k}`);
  }
  return opts;
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const plan = JSON.parse(fs.readFileSync(opts.planPath, 'utf8'));
  const outRelease = path.join(opts.nodeSrc, 'out', 'Release');
  const inputsRaw = fs.readFileSync(opts.ninjaInputs, 'utf8').split(/\r?\n/).filter(Boolean);
  const linkCmdRaw = fs.existsSync(opts.ninjaLinkCmd)
    ? fs.readFileSync(opts.ninjaLinkCmd, 'utf8')
    : '';

  const sdkLibDir = path.join(opts.sdkOut, 'lib');
  const sdkIncDir = path.join(opts.sdkOut, 'include');
  fs.rmSync(opts.sdkOut, { recursive: true, force: true });
  fs.mkdirSync(sdkLibDir, { recursive: true });
  fs.mkdirSync(sdkIncDir, { recursive: true });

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
  for (const fallback of ['-lpthread', '-ldl', '-lm']) {
    if (!seenLibs.has(fallback)) {
      seenLibs.add(fallback);
      systemLibs.push(fallback);
    }
  }

  const headers = ['include/node.h', 'include/node_version.h', 'include/v8.h', 'include/uv.h'].filter(
    (h) => fs.existsSync(path.join(opts.sdkOut, h)),
  );

  // Stage linker export list (e.g. nodecute-napi.dynamic-list) when provided or required by export_policy
  let exportListRelPath = null;
  const exportPolicy = plan.export_policy || 'full';
  if (opts.exportList && fs.existsSync(opts.exportList)) {
    const base = path.basename(opts.exportList);
    exportListRelPath = path.posix.join('lib', base);
    fs.copyFileSync(opts.exportList, path.join(opts.sdkOut, exportListRelPath));
  } else if (exportPolicy === 'napi-only') {
    const isDarwin = process.platform === 'darwin';
    const fname = isDarwin ? 'nodecute-napi.exported-symbols' : 'nodecute-napi.dynamic-list';
    exportListRelPath = path.posix.join('lib', fname);
    const content = isDarwin
      ? '# Generated by nodecute (export_policy = "napi-only")\n_main\n_napi_*\n_node_api_*\n_node_module_register\n'
      : '/* Generated by nodecute (export_policy = "napi-only") */\n{\n  napi_*;\n  node_api_*;\n  node_module_register;\n};\n';
    fs.writeFileSync(path.join(opts.sdkOut, exportListRelPath), content, 'utf8');
  }

  const manifest = {
    schemaVersion: 1,
    profile: plan.profile,
    build_mode: plan.build_mode,
    target: plan.target,
    os: process.platform === 'darwin' ? 'darwin' : 'linux',
    arch: normalizeArch(process.arch),
    abi: String(opts.abi || process.versions.modules || ''),
    upstream_tag: plan.upstream_tag,
    upstream_commit: plan.upstream_commit,
    configure_flags: plan.configure_flags,
    patches: plan.patches,
    export_policy: exportPolicy,
    gc_sections: Boolean(plan.gc_sections),
    lto: plan.lto || 'none',
    compile_flags: Array.isArray(plan.compile_flags) ? plan.compile_flags : [],
    link_flags: Array.isArray(plan.link_flags) ? plan.link_flags : [],
    ...(exportListRelPath ? { export_list_path: exportListRelPath } : {}),
    headers,
    link_order: linkOrder,
    system_libs: systemLibs,
    archives,
    archive_mapping: archiveMapping,
  };

  const manifestPath = path.join(opts.sdkOut, 'sdk-manifest.json');
  fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + '\n', 'utf8');
  console.log(
    `[nodecute-sdk] staged ${archives.length} archives (${materializedThinCount} thin materialized) + ${headers.length} key headers -> ${manifestPath}`,
  );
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
};
