///|
/// Verified Pure MoonBit replacement module targeting a Node.js built-in module
/// inside libnode (embedded via js2c override into node_javascript.cc).
#derive(Eq, Debug)
pub(all) struct MoonBitModule {
  id : String
  upstream_lib_path : String
  moonbit_package : String
  artifact_path : String
  capability : String
  summary : String
  exports : Array[String]
}

///|
#derive(Eq, Debug)
pub(all) struct ReplaceRegistry {
  upstream_tag : String
  modules : Array[MoonBitModule]
}

///|
pub fn ReplaceRegistry::find(
  self : ReplaceRegistry,
  id : String,
) -> MoonBitModule? {
  for m in self.modules {
    if m.id == id {
      return Some(m)
    }
  }
  None
}

///|
pub fn ReplaceRegistry::all_ids(self : ReplaceRegistry) -> Array[String] {
  let out : Array[String] = []
  for m in self.modules {
    out.push(m.id)
  }
  out.sort_by(fn(a, b) { a.lexical_compare(b) })
  out
}

///|
/// Verified Pure MoonBit replacement modules for Node.js v26.15.0 libnode.
/// Why a closed verified registry: replacing a libnode builtin requires
/// differential compatibility verification against upstream Node.js so
/// bootstrap and user code never encounter silent behavioral drift.
pub fn v26_15_0_replacements() -> ReplaceRegistry {
  {
    upstream_tag: "v26.15.0",
    modules: [
      {
        id: "diagnostics_channel",
        upstream_lib_path: "lib/diagnostics_channel.js",
        moonbit_package: "modules/diagnostics_channel",
        artifact_path: "dist/modules/diagnostics_channel.js",
        capability: "core",
        summary: "Named diagnostics pub/sub channels, TracingChannel, and BoundedChannel with O(1) zero-subscriber fast path",
        exports: [
          "channel", "hasSubscribers", "subscribe", "unsubscribe",
          "tracingChannel", "boundedChannel", "Channel", "TracingChannel",
          "BoundedChannel",
        ],
      },
      {
        id: "path",
        upstream_lib_path: "lib/path.js",
        moonbit_package: "modules/path",
        artifact_path: "dist/modules/path.js",
        capability: "core",
        summary: "POSIX and Win32 path operations (normalize, join, resolve, dirname, basename, extname, relative, parse, format)",
        exports: [
          "resolve", "normalize", "isAbsolute", "join", "relative", "dirname",
          "basename", "extname", "parse", "format", "toNamespacedPath", "sep",
          "delimiter", "posix", "win32",
        ],
      },
      {
        id: "punycode",
        upstream_lib_path: "lib/punycode.js",
        moonbit_package: "modules/punycode",
        artifact_path: "dist/modules/punycode.js",
        capability: "core",
        summary: "RFC 3492 Punycode / IDNA domain encoder and decoder (encode, decode, toASCII, toUnicode, ucs2)",
        exports: [
          "version", "ucs2", "decode", "encode", "toASCII", "toUnicode",
        ],
      },
      {
        id: "querystring",
        upstream_lib_path: "lib/querystring.js",
        moonbit_package: "modules/querystring",
        artifact_path: "dist/modules/querystring.js",
        capability: "core",
        summary: "URL query string parser and serializer (parse, decode, stringify, encode, escape, unescape, unescapeBuffer)",
        exports: [
          "parse", "decode", "stringify", "encode", "escape", "unescape",
          "unescapeBuffer",
        ],
      },
      {
        id: "string_decoder",
        upstream_lib_path: "lib/string_decoder.js",
        moonbit_package: "modules/string_decoder",
        artifact_path: "dist/modules/string_decoder.js",
        capability: "core",
        summary: "Streaming multi-byte Buffer-to-String decoder (StringDecoder: utf8, utf16le, base64, base64url, latin1, ascii, hex)",
        exports: ["StringDecoder"],
      },
    ],
  }
}
