///|
#borrow(msg)
extern "c" fn c_eprintln_utf8(msg : Bytes) -> Unit = "nodecute_eprintln_utf8"

///|
extern "c" fn c_exit(code : Int) -> Unit = "nodecute_exit"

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
  println("")
  println("Built-in profiles: upstream-full, upstream-minimal, cute-minimal, cute-p1-minimal, cute-p1-libnode, cute-desktop, cute-emoon, cute-moonbit-minimal, cute-moonbit-libnode, cute-cli")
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
    other => fail_exit("Error: unknown command '" + other + "'")
  }
}
