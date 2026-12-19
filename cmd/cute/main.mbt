///|
fn print_usage() -> Unit {
  println("cute — nodecute CLI (Node.js runtime specialization & MoonBit module replacement)")
  println("")
  println("Usage:")
  println("  cute list                    List capabilities and upstream removal status")
  println("  cute modules                 List verified MoonBit replacement modules for libnode")
  println("  cute inspect <profile>       Resolve and inspect a built-in profile")
  println("  cute plan <profile>          Emit machine-readable JSON Build Plan / Lockfile")
  println("  cute plan-toml <toml-text>   Parse cute.toml text and emit JSON Build Plan")
  println("")
  println("Built-in profiles: upstream-full, upstream-minimal, cute-minimal, cute-p1-minimal, cute-p1-libnode, cute-desktop, cute-emoon, cute-moonbit-libnode, cute-cli")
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
    None => println("Error: unknown profile '" + profile_name + "'")
    Some(prof) =>
      match @resolver.resolve(reg, prof) {
        Err(e) => println("Resolve error: " + e.message())
        Ok(res) => {
          let mode = if res.static_lib { "libnode-static" } else if res.shared { "libnode" } else { "executable" }
          println("Profile: " + res.profile_name + " (" + res.target + ", " + mode + ")")
          println("Upstream: " + res.upstream_tag + " (" + res.upstream_commit + ")")
          println("Included (" + res.included.length().to_string() + "): " + res.included.join(", "))
          println("Excluded (" + res.excluded.length().to_string() + "): " + res.excluded.join(", "))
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
    None => println("Error: unknown profile '" + profile_name + "'")
    Some(prof) =>
      match @resolver.resolve(reg, prof) {
        Err(e) => println("Resolve error: " + e.message())
        Ok(res) => {
          let bp = @plan.build_plan(reg, res)
          println(bp.to_json_string())
        }
      }
  }
}

///|
fn cmd_plan_toml(toml_text : String) -> Unit {
  let reg = @capability.v26_15_0_registry()
  match @plan.plan_from_toml(reg, toml_text, "custom") {
    Err(msg) => println("Error: " + msg)
    Ok(bp) => println(bp.to_json_string())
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
    "list" => cmd_list()
    "modules" => cmd_modules()
    "inspect" =>
      if args.length() >= 3 {
        cmd_inspect(args[2])
      } else {
        println("Usage: cute inspect <profile>")
      }
    "plan" =>
      if args.length() >= 3 {
        cmd_plan(args[2])
      } else {
        println("Usage: cute plan <profile>")
      }
    "plan-toml" =>
      if args.length() >= 3 {
        cmd_plan_toml(args[2])
      } else {
        println("Usage: cute plan-toml <toml-text>")
      }
    _ => print_usage()
  }
}
