///|
#borrow(msg)
extern "c" fn c_eprintln_utf8(msg : Bytes) -> Unit = "nodecute_eprintln_utf8"

///|
extern "c" fn c_exit(code : Int) -> Unit = "nodecute_exit"

///|
#borrow(path)
extern "c" fn c_is_dir_utf8(path : Bytes) -> Int = "nodecute_is_dir_utf8"

///|
#borrow(root)
extern "c" fn c_walk_dir_report_utf8(root : Bytes) -> Bytes = "nodecute_walk_dir_report_utf8"

///|
#borrow(path)
extern "c" fn c_read_file_report_bytes(path : Bytes) -> Bytes = "nodecute_read_file_report_bytes"

///|
fn read_u64_le(raw : Bytes, offset : Int) -> Int64 {
  let mut val = 0L
  let mut i = 0
  while i < 8 {
    val = val | (raw[offset + i].to_int64() << (i * 8))
    i += 1
  }
  val
}

///|
fn slice_bytes(raw : Bytes, start : Int) -> Bytes {
  let n = raw.length() - start
  if n <= 0 {
    return Bytes::make(0, b'\x00')
  }
  let out : FixedArray[Byte] = FixedArray::make(n, b'\x00')
  let mut i = 0
  while i < n {
    out[i] = raw[start + i]
    i += 1
  }
  Bytes::from_array(out)
}

///|
fn decode_read_report(raw : Bytes) -> (@analyze.ReadStatus, Bytes) {
  if raw.length() < 9 {
    return (
      ReadError("corrupt read status header from host stub"),
      Bytes::make(0, b'\x00'),
    )
  }
  let code = raw[0].to_int()
  let orig_size = read_u64_le(raw, 1)
  let payload = slice_bytes(raw, 9)
  let status : @analyze.ReadStatus = match code {
    0 => Complete
    1 => Truncated(orig_size, payload.length())
    2 => ReadError("fopen_failed")
    3 => ReadError("fstat_failed")
    4 => ReadError("short_read")
    5 => ReadError("oom")
    6 => ReadError("not_regular_file")
    other => ReadError("unknown_read_status_" + other.to_string())
  }
  (status, payload)
}

///|
fn decode_utf8_lossy(raw : Bytes) -> String {
  let buf = StringBuilder()
  let n = raw.length()
  let mut i = 0
  while i < n {
    let b0 = raw[i].to_int()
    if b0 < 0x80 {
      buf.write_char(Int::unsafe_to_char(b0))
      i += 1
    } else if (b0 & 0xE0) == 0xC0 && i + 1 < n {
      let b1 = raw[i + 1].to_int()
      if (b1 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
        buf.write_char(Int::unsafe_to_char(cp))
        i += 2
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else if (b0 & 0xF0) == 0xE0 && i + 2 < n {
      let b1 = raw[i + 1].to_int()
      let b2 = raw[i + 2].to_int()
      if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
        if cp >= 0xD800 && cp <= 0xDFFF {
          buf.write_char('\u{FFFD}')
        } else {
          buf.write_char(Int::unsafe_to_char(cp))
        }
        i += 3
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else if (b0 & 0xF8) == 0xF0 && i + 3 < n {
      let b1 = raw[i + 1].to_int()
      let b2 = raw[i + 2].to_int()
      let b3 = raw[i + 3].to_int()
      if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x07) << 18) |
          ((b1 & 0x3F) << 12) |
          ((b2 & 0x3F) << 6) |
          (b3 & 0x3F)
        if cp <= 0x10FFFF {
          buf.write_char(Int::unsafe_to_char(cp))
        } else {
          buf.write_char('\u{FFFD}')
        }
        i += 4
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else {
      buf.write_char('\u{FFFD}')
      i += 1
    }
  }
  buf.to_string()
}

///|
fn eprintln(msg : String) -> Unit {
  c_eprintln_utf8(@utf8.encode(msg))
}

///|
fn fail_exit(msg : String) -> Unit {
  eprintln(msg)
  c_exit(1)
}

///|
fn print_usage() -> Unit {
  println("cute — nodecute CLI (Node.js runtime specialization & MoonBit module replacement)")
  println("")
  println("Usage:")
  println("  cute list                        List capabilities and upstream removal status")
  println("  cute modules                     List verified MoonBit replacement modules for libnode")
  println("  cute inspect <profile>           Resolve and inspect a built-in profile")
  println("  cute plan <profile>              Emit machine-readable JSON Build Plan / Lockfile")
  println("  cute plan-toml <toml-text>       Parse cute.toml text and emit JSON Build Plan")
  println("  cute verify-plan <plan-json>     Strictly validate a BuildPlan JSON lockfile")
  println("  cute emit-exports <elf|macho> <policy>  Emit linker export list (none | napi-only)")
  println("  cute analyze <app-dir> [--profile-name <name>] [--json] [--allow-incomplete]  Analyze app and emit conservative cute.toml")
  println("")
  println("Built-in profiles: upstream-full, upstream-minimal, cute-minimal, cute-p1-minimal, cute-p1-libnode, cute-desktop, cute-emoon, cute-emoon-dsh, cute-moonbit-minimal, cute-moonbit-libnode, cute-cli")
}

///|
fn cmd_list() -> Unit {
  let reg = @capability.v26_15_0_registry()
  println("Upstream: Node.js " + reg.upstream_tag + " (" + reg.upstream_commit + ")")
  for cap in reg.capabilities {
    println("  " + cap.id + " | " + cap.removal.label() + " | " + cap.summary)
  }
}

///|
fn cmd_modules() -> Unit {
  let rep = @replace.v26_15_0_replacements()
  println("MoonBit Replacement Modules (Node.js " + rep.upstream_tag + " libnode):")
  for m in rep.modules {
    println(
      "  " +
      m.id +
      " | " +
      m.upstream_lib_path +
      " <- " +
      m.moonbit_package +
      " | " +
      m.summary,
    )
  }
}

///|
fn cmd_inspect(profile_name : String) -> Unit {
  let reg = @capability.v26_15_0_registry()
  match @plan.builtin_profile(profile_name) {
    None => fail_exit("Error: unknown profile '" + profile_name + "'")
    Some(prof) =>
      match @resolver.resolve(reg, prof) {
        Err(e) => fail_exit("Resolve error: " + e.message())
        Ok(res) => {
          let bp = @plan.build_plan(reg, res)
          match bp.verify_consistency(reg) {
            Err(errs) =>
              fail_exit("BuildPlan consistency error: " + errs.join("; "))
            Ok(_) => ()
          }
          let mode = if res.static_lib { "libnode-static" } else if res.shared { "libnode" } else { "executable" }
          println("Profile: " + res.profile_name + " (" + res.target + ", " + mode + ")")
          println("Upstream: " + res.upstream_tag + " (" + res.upstream_commit + ")")
          println(
            "Link Policy: export_policy=" +
            bp.export_policy +
            " gc_sections=" +
            bp.gc_sections.to_string() +
            " lto=" +
            bp.lto,
          )
          println("Included (" + res.included.length().to_string() + "): " + res.included.join(", "))
          println("Excluded (" + res.excluded.length().to_string() + "): " + res.excluded.join(", "))
          if res.implicitly_excluded.length() > 0 {
            println(
              "Implicitly Excluded (" +
              res.implicitly_excluded.length().to_string() +
              "): " +
              res.implicitly_excluded.join(", "),
            )
          }
          if res.replace_modules.length() > 0 {
            println(
              "MoonBit Replaced (" +
              res.replace_modules.length().to_string() +
              "): " +
              res.replace_modules.join(", "),
            )
          }
        }
      }
  }
}

///|
fn cmd_plan(profile_name : String) -> Unit {
  let reg = @capability.v26_15_0_registry()
  match @plan.builtin_profile(profile_name) {
    None => fail_exit("Error: unknown profile '" + profile_name + "'")
    Some(prof) =>
      match @resolver.resolve(reg, prof) {
        Err(e) => fail_exit("Resolve error: " + e.message())
        Ok(res) => {
          let bp = @plan.build_plan(reg, res)
          match bp.verify_consistency(reg) {
            Err(errs) =>
              fail_exit("BuildPlan consistency error: " + errs.join("; "))
            Ok(_) => println(bp.to_json_string())
          }
        }
      }
  }
}

///|
fn cmd_plan_toml(toml_text : String) -> Unit {
  let reg = @capability.v26_15_0_registry()
  match @plan.plan_from_toml(reg, toml_text, "custom") {
    Err(msg) => fail_exit("Error: " + msg)
    Ok(bp) => println(bp.to_json_string())
  }
}

///|
fn cmd_verify_plan(plan_json : String) -> Unit {
  let reg = @capability.v26_15_0_registry()
  match @plan.BuildPlan::from_json_string(plan_json, reg) {
    Err(errs) => fail_exit("Error: invalid BuildPlan: " + errs.join("; "))
    Ok(bp) =>
      println(
        "OK: profile=" +
        bp.profile_name +
        " mode=" +
        bp.build_mode +
        " included=" +
        bp.included_capabilities.length().to_string() +
        " excluded=" +
        bp.excluded_capabilities.length().to_string() +
        " replacements=" +
        bp.moonbit_replacements.length().to_string(),
      )
  }
}

///|
fn cmd_emit_exports(format : String, policy : String) -> Unit {
  let res = match format {
    "elf" => @plan.emit_elf_dynamic_list(policy)
    "macho" => @plan.emit_macho_exported_symbols_list(policy)
    other =>
      Err("unknown export format '" + other + "' (expected \"elf\" or \"macho\")")
  }
  match res {
    Ok(text) => println(text)
    Err(msg) => fail_exit("Error: " + msg)
  }
}

///|
fn cmd_analyze(args : Array[String]) -> Unit {
  let mut app_dir = ""
  let mut profile_name = ""
  let mut emit_json = false
  let mut allow_incomplete = false
  let mut i = 2
  while i < args.length() {
    let arg = args[i]
    if arg == "--app-dir" {
      if i + 1 >= args.length() {
        fail_exit("Error: --app-dir requires a directory path")
      }
      app_dir = args[i + 1]
      i += 2
    } else if arg == "--profile-name" {
      if i + 1 >= args.length() {
        fail_exit("Error: --profile-name requires a value")
      }
      profile_name = args[i + 1]
      i += 2
    } else if arg == "--json" {
      emit_json = true
      i += 1
    } else if arg == "--allow-incomplete" {
      allow_incomplete = true
      i += 1
    } else if arg.has_prefix("-") {
      fail_exit("Error: unknown option '" + arg + "' for 'analyze'")
    } else if app_dir.length() == 0 {
      app_dir = arg
      i += 1
    } else {
      fail_exit("Error: unexpected argument '" + arg + "' for 'analyze'")
    }
  }
  if app_dir.length() == 0 {
    fail_exit("Usage: cute analyze <app-dir> [--profile-name <name>] [--json] [--allow-incomplete]")
  }
  if c_is_dir_utf8(@utf8.encode(app_dir)) == 0 {
    fail_exit("Error: directory not found: '" + app_dir + "'")
  }

  let listing = decode_utf8_lossy(c_walk_dir_report_utf8(@utf8.encode(app_dir)))
  let vfiles : Array[@analyze.VirtualFile] = []
  let incomplete_inputs : Array[@analyze.IncompleteInput] = []
  for part in listing.split("\n") {
    let line = part.to_owned()
    if line.length() == 0 {
      continue
    }
    let cols : Array[String] = []
    for c in line.split("\t") {
      cols.push(c.to_owned())
    }
    if cols.length() < 2 {
      incomplete_inputs.push({
        path: ".",
        kind: WalkError,
        detail: "malformed walk entry: " + line,
      })
      continue
    }
    let tag = cols[0]
    let rel = cols[1]
    let detail = if cols.length() >= 3 { cols[2] } else { tag }
    match tag {
      "D" =>
        incomplete_inputs.push({
          path: rel,
          kind: DepthLimitExceeded,
          detail,
        })
      "S" | "E" =>
        incomplete_inputs.push({
          path: rel,
          kind: WalkError,
          detail,
        })
      "F" => {
        let full_path = app_dir + "/" + rel
        let (read_status, payload) = decode_read_report(
          c_read_file_report_bytes(@utf8.encode(full_path)),
        )
        if rel.has_suffix(".node") {
          let hint = @analyze.scan_addon_hints(payload)
          vfiles.push(@analyze.VirtualFile::addon(rel, hint, read_status))
        } else {
          vfiles.push({
            path: rel,
            source: decode_utf8_lossy(payload),
            is_native_addon: false,
            addon_undefined_symbols: [],
            read_status,
            addon_hint: None,
          })
        }
      }
      _ =>
        incomplete_inputs.push({
          path: rel,
          kind: WalkError,
          detail: "unknown walk record tag '" + tag + "'",
        })
    }
  }

  let reg = @capability.v26_15_0_registry()
  let report = match @analyze.analyze_project(
    reg,
    vfiles,
    profile_name,
    "linux",
    "amd64",
    "libnode-static",
    incomplete_inputs~,
  ) {
    Ok(r) => r
    Err(msg) => {
      fail_exit("Error: " + msg)
      return
    }
  }

  if emit_json {
    for w in report.warnings {
      eprintln("warning: " + w)
    }
    println(report.to_json_string())
    if !report.is_complete && !allow_incomplete {
      c_exit(1)
    }
  } else {
    for w in report.warnings {
      eprintln("warning: " + w)
    }
    if !report.is_complete && !allow_incomplete {
      fail_exit(
        "Error: incomplete analysis input detected; refusing to emit trimmed cute.toml (re-run with --allow-incomplete to inspect conservative fallback profile)",
      )
    }
    println(report.to_toml())
  }
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    print_usage()
    return
  }
  match args[1] {
    "-h" | "--help" | "help" => print_usage()
    "list" =>
      if args.length() == 2 {
        cmd_list()
      } else {
        fail_exit("Error: unexpected argument '" + args[2] + "' for 'list'")
      }
    "modules" =>
      if args.length() == 2 {
        cmd_modules()
      } else {
        fail_exit("Error: unexpected argument '" + args[2] + "' for 'modules'")
      }
    "inspect" =>
      if args.length() == 3 {
        cmd_inspect(args[2])
      } else {
        fail_exit("Usage: cute inspect <profile>")
      }
    "plan" =>
      if args.length() == 3 {
        cmd_plan(args[2])
      } else {
        fail_exit("Usage: cute plan <profile>")
      }
    "plan-toml" =>
      if args.length() == 3 {
        cmd_plan_toml(args[2])
      } else {
        fail_exit("Usage: cute plan-toml <toml-text>")
      }
    "verify-plan" =>
      if args.length() == 3 {
        cmd_verify_plan(args[2])
      } else {
        fail_exit("Usage: cute verify-plan <plan-json>")
      }
    "emit-exports" =>
      if args.length() == 4 {
        cmd_emit_exports(args[2], args[3])
      } else {
        fail_exit("Usage: cute emit-exports <elf|macho> <none|napi-only>")
      }
    "analyze" => cmd_analyze(args)
    other => fail_exit("Error: unknown command '" + other + "'")
  }
}
