///|
/// Dependency edge classification between capabilities.
/// Why not a plain string list: upstream Node.js mixes hard compile-time links,
/// bootstrap-only pulls, and optional cross-cutting hooks (e.g. inspector -> http2),
/// which must stay distinct for conservative dependency resolution.
#derive(Eq, Debug)
pub(all) enum DepKind {
  Required
  Conditional
  Platform
  Bootstrap
  Dynamic
}

///|
/// Physical elimination support level for a capability against pinned upstream.
/// Why not a boolean removable flag: upstream flags like --without-sqlite remove
/// C++ and deps/sqlite while still embedding lib/sqlite.js via js2c unless
/// 0002-js2c-exclude-file.patch is also applied.
#derive(Eq, Debug)
pub(all) enum RemovalStatus {
  MandatoryBootstrap
  UpstreamNativeOnly(String)
  UpstreamFull(String)
  PatchFull(String, String)
  Unverified
}

///|
#derive(Eq, Debug)
pub(all) struct DepEdge {
  target : String
  kind : DepKind
}

///|
#derive(Eq, Debug)
pub(all) struct Capability {
  id : String
  summary : String
  mandatory : Bool
  removal : RemovalStatus
  native_deps : Array[String]
  cpp_bindings : Array[String]
  js_modules : Array[String]
  js2c_excludes : Array[String]
  deps : Array[DepEdge]
}

///|
#derive(Eq, Debug)
pub(all) struct Registry {
  upstream_tag : String
  upstream_commit : String
  capabilities : Array[Capability]
}

///|
pub fn Registry::find(self : Registry, id : String) -> Capability? {
  for cap in self.capabilities {
    if cap.id == id {
      return Some(cap)
    }
  }
  None
}

///|
pub fn Registry::mandatory_ids(self : Registry) -> Array[String] {
  let out : Array[String] = []
  for cap in self.capabilities {
    if cap.mandatory {
      out.push(cap.id)
    }
  }
  out.sort_by(fn(a, b) { a.lexical_compare(b) })
  out
}

///|
pub fn Registry::all_ids(self : Registry) -> Array[String] {
  let out : Array[String] = []
  for cap in self.capabilities {
    out.push(cap.id)
  }
  out.sort_by(fn(a, b) { a.lexical_compare(b) })
  out
}

///|
pub fn RemovalStatus::configure_flag(self : RemovalStatus) -> String? {
  match self {
    UpstreamNativeOnly(flag) | UpstreamFull(flag) | PatchFull(flag, _) =>
      Some(flag)
    MandatoryBootstrap | Unverified => None
  }
}

///|
fn req(target : String) -> DepEdge {
  { target, kind: Required }
}

///|
fn cond(target : String) -> DepEdge {
  { target, kind: Conditional }
}

///|
/// Verified capability registry for upstream Node.js v26.15.0 (d818f1a89471e73fe9d139b743784b7a9d24224c).
pub fn v26_15_0_registry() -> Registry {
  {
    upstream_tag: "v26.15.0",
    upstream_commit: "d818f1a89471e73fe9d139b743784b7a9d24224c",
    capabilities: [
      {
        id: "core",
        summary: "V8, libuv event loop, bootstrap, buffer, events, stream, timers, url, module",
        mandatory: true,
        removal: MandatoryBootstrap,
        native_deps: ["deps/v8", "deps/uv", "deps/ada", "deps/simdjson", "deps/merve", "deps/nbytes"],
        cpp_bindings: ["builtins", "buffer", "contextify", "errors", "modules", "module_wrap", "timers", "url", "uv", "v8"],
        js_modules: ["internal/bootstrap/node", "internal/bootstrap/realm", "buffer", "events", "stream", "timers", "url", "module", "path", "util"],
        js2c_excludes: [],
        deps: [],
      },
      {
        id: "filesystem",
        summary: "fs and fs/promises (coupled to CJS/ESM module loader in bootstrap)",
        mandatory: true,
        removal: MandatoryBootstrap,
        native_deps: ["deps/uv"],
        cpp_bindings: ["fs", "fs_dir", "fs_event_wrap"],
        js_modules: ["fs", "fs/promises"],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "networking",
        summary: "TCP/IPC/UDP sockets (net, dgram)",
        mandatory: false,
        removal: Unverified,
        native_deps: ["deps/uv"],
        cpp_bindings: ["tcp_wrap", "pipe_wrap", "udp_wrap", "stream_wrap"],
        js_modules: ["net", "dgram"],
        js2c_excludes: [],
        deps: [req("core"), req("dns")],
      },
      {
        id: "dns",
        summary: "DNS resolution via c-ares",
        mandatory: false,
        removal: Unverified,
        native_deps: ["deps/cares"],
        cpp_bindings: ["cares_wrap"],
        js_modules: ["dns", "dns/promises"],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "http",
        summary: "HTTP/1.1 parser and client/server via llhttp",
        mandatory: false,
        removal: Unverified,
        native_deps: ["deps/llhttp"],
        cpp_bindings: ["http_parser"],
        js_modules: ["http", "_http_client", "_http_server", "_http_agent", "_http_common", "_http_incoming", "_http_outgoing"],
        js2c_excludes: [],
        deps: [req("core"), req("networking")],
      },
      {
        id: "http2",
        summary: "HTTP/2 via nghttp2 (requires OpenSSL/TLS; disabled under --without-ssl)",
        mandatory: false,
        removal: Unverified,
        native_deps: ["deps/nghttp2"],
        cpp_bindings: ["http2"],
        js_modules: ["http2", "internal/http2/core", "internal/http2/compat", "internal/http2/util"],
        js2c_excludes: [],
        // Why required crypto/tls edges: upstream --without-ssl disables HTTP/2
        // builtins (lib/http2.js, lib/internal/http2/{core,compat}.js) and TLS ALPN,
        // so http2 must implicitly cascade-exclude whenever crypto/tls is excluded.
        deps: [req("core"), req("networking"), req("http"), req("crypto"), req("tls")],
      },
      {
        id: "crypto",
        summary: "OpenSSL cryptographic primitives",
        mandatory: false,
        removal: UpstreamNativeOnly("--without-ssl"),
        native_deps: ["deps/openssl", "deps/ncrypto"],
        cpp_bindings: ["crypto"],
        js_modules: ["crypto", "crypto/promises"],
        js2c_excludes: [
          "lib/_tls_common.js",
          "lib/_tls_wrap.js",
          "lib/crypto.js",
          "lib/crypto/promises.js",
          "lib/http2.js",
          "lib/https.js",
          "lib/internal/crypto/",
          "lib/internal/debugger/",
          "lib/internal/http2/compat.js",
          "lib/internal/http2/core.js",
          "lib/internal/tls/",
          "lib/tls.js",
        ],
        deps: [req("core")],
      },
      {
        id: "tls",
        summary: "TLS and HTTPS layered over OpenSSL and HTTP",
        mandatory: false,
        removal: UpstreamNativeOnly("--without-ssl"),
        native_deps: ["deps/openssl"],
        cpp_bindings: ["tls_wrap"],
        js_modules: ["tls", "https", "_tls_common", "_tls_wrap"],
        js2c_excludes: [
          "lib/_tls_common.js",
          "lib/_tls_wrap.js",
          "lib/https.js",
          "lib/internal/tls/",
          "lib/tls.js",
        ],
        deps: [req("core"), req("networking"), req("crypto"), req("http")],
      },
      {
        id: "compression",
        summary: "Core zlib (gzip/deflate/inflate) compression streams",
        mandatory: false,
        removal: Unverified,
        native_deps: ["deps/zlib"],
        cpp_bindings: ["zlib"],
        js_modules: ["zlib", "zlib/iter"],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "brotli",
        summary: "Brotli compression codec inside node:zlib (deps/brotli)",
        mandatory: false,
        removal: PatchFull("--without-brotli", "patches/v26.15.0/0003-without-zstd-brotli.patch"),
        native_deps: ["deps/brotli"],
        cpp_bindings: ["zlib:brotli"],
        js_modules: [],
        js2c_excludes: [],
        deps: [req("core"), req("compression")],
      },
      {
        id: "zstd",
        summary: "Zstd compression codec inside node:zlib (deps/zstd)",
        mandatory: false,
        removal: PatchFull("--without-zstd", "patches/v26.15.0/0003-without-zstd-brotli.patch"),
        native_deps: ["deps/zstd"],
        cpp_bindings: ["zlib:zstd"],
        js_modules: [],
        js2c_excludes: [],
        deps: [req("core"), req("compression")],
      },
      {
        id: "workers",
        summary: "worker_threads multi-isolate execution",
        mandatory: false,
        removal: Unverified,
        native_deps: ["deps/uv"],
        cpp_bindings: ["worker", "messaging"],
        js_modules: ["worker_threads"],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "subprocess",
        summary: "child_process spawning",
        mandatory: false,
        removal: Unverified,
        native_deps: ["deps/uv"],
        cpp_bindings: ["process_wrap", "spawn_sync"],
        js_modules: ["child_process"],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "inspector",
        summary: "V8 inspector protocol and CPU/heap profiler",
        mandatory: false,
        removal: UpstreamNativeOnly("--without-inspector"),
        native_deps: ["deps/inspector_protocol"],
        cpp_bindings: ["inspector", "profiler"],
        js_modules: ["inspector", "inspector/promises"],
        js2c_excludes: [
          "lib/inspector.js",
          "lib/inspector/promises.js",
          "lib/internal/inspector/network.js",
          "lib/internal/inspector/network_http.js",
          "lib/internal/inspector/network_http2.js",
          "lib/internal/inspector/network_resources.js",
          "lib/internal/inspector/network_undici.js",
          "lib/internal/inspector/webstorage.js",
          "lib/internal/inspector_async_hook.js",
          "lib/internal/inspector_network_tracking.js",
        ],
        deps: [req("core"), req("crypto"), cond("http2")],
      },
      {
        id: "intl",
        summary: "ICU internationalization data and APIs",
        mandatory: false,
        removal: UpstreamFull("--without-intl"),
        native_deps: ["deps/icu-small"],
        cpp_bindings: ["icu"],
        js_modules: [],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "sqlite",
        summary: "Built-in node:sqlite and Web Storage backed by SQLite",
        mandatory: false,
        removal: UpstreamNativeOnly("--without-sqlite"),
        native_deps: ["deps/sqlite"],
        cpp_bindings: ["sqlite", "webstorage"],
        js_modules: ["sqlite"],
        js2c_excludes: ["lib/internal/inspector/webstorage.js", "lib/sqlite.js"],
        deps: [req("core")],
      },
      {
        id: "ffi",
        summary: "Experimental node:ffi backed by libffi",
        mandatory: false,
        removal: UpstreamNativeOnly("--without-ffi"),
        native_deps: ["deps/libffi"],
        cpp_bindings: ["ffi"],
        js_modules: ["ffi"],
        js2c_excludes: [
          "lib/ffi.js",
          "lib/internal/ffi-shared-buffer.js",
          "lib/internal/ffi/fast-api.js",
        ],
        deps: [req("core")],
      },
      {
        id: "amaro",
        summary: "Bundled TypeScript type stripping via Amaro",
        mandatory: false,
        removal: UpstreamFull("--without-amaro"),
        native_deps: ["deps/amaro"],
        cpp_bindings: [],
        js_modules: [],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "sea",
        summary: "Single Executable Application support (postject + LIEF)",
        mandatory: false,
        removal: UpstreamNativeOnly("--disable-single-executable-application"),
        native_deps: ["deps/postject", "deps/LIEF"],
        cpp_bindings: ["sea"],
        js_modules: ["sea"],
        js2c_excludes: [],
        deps: [req("core"), req("lief")],
      },
      {
        id: "lief",
        summary: "LIEF executable format instrumentation library",
        mandatory: false,
        removal: UpstreamFull("--without-lief"),
        native_deps: ["deps/LIEF"],
        cpp_bindings: [],
        js_modules: [],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "npm",
        summary: "Bundled npm CLI package manager",
        mandatory: false,
        removal: UpstreamFull("--without-npm"),
        native_deps: ["deps/npm"],
        cpp_bindings: [],
        js_modules: [],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "snapshot",
        summary: "Embedded V8 startup snapshot blob",
        mandatory: false,
        removal: UpstreamFull("--without-node-snapshot"),
        native_deps: [],
        cpp_bindings: ["mksnapshot"],
        js_modules: [],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "code_cache",
        summary: "Embedded V8 bytecode cache for JS builtins",
        mandatory: false,
        removal: UpstreamFull("--without-node-code-cache"),
        native_deps: [],
        cpp_bindings: [],
        js_modules: [],
        js2c_excludes: [],
        deps: [req("core")],
      },
      {
        id: "wasi",
        summary: "WASI Preview 1 runtime (lib/wasi.js + src/node_wasi.cc + deps/uvwasi)",
        mandatory: false,
        removal: PatchFull("--without-wasi", "patches/v26.15.0/0001-without-wasi.patch"),
        native_deps: ["deps/uvwasi"],
        cpp_bindings: ["wasi"],
        js_modules: ["wasi"],
        js2c_excludes: ["lib/wasi.js"],
        deps: [req("core")],
      },
    ],
  }
}

///|
pub fn RemovalStatus::label(self : RemovalStatus) -> String {
  match self {
    MandatoryBootstrap => "mandatory-bootstrap"
    UpstreamNativeOnly(flag) => "upstream-native-only(" + flag + ")"
    UpstreamFull(flag) => "upstream-full(" + flag + ")"
    PatchFull(flag, patch) => "patch-full(" + flag + ", " + patch + ")"
    Unverified => "unverified"
  }
}
