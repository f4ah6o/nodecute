///|
fn print_usage() -> Unit {
  println("cute — nodecute CLI (Node.js runtime specialization)")
  println("")
  println("Usage:")
  println("  cute list                 List capabilities and upstream removal status")
  println("  cute inspect <profile>    Resolve and inspect a built-in profile")
  println("  cute plan <profile>       Emit machine-readable JSON Build Plan")
  println("")
  println("Built-in profiles: upstream-full, upstream-minimal, cute-minimal, cute-desktop, cute-cli")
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
fn cmd_inspect(profile_name : String) -> Unit {
  let reg = @capability.v26_15_0_registry()
  match @plan.builtin_profile(profile_name) {
    None => println("Error: unknown profile '" + profile_name + "'")
    Some(prof) =>
      match @resolver.resolve(reg, prof) {
        Err(e) => println("Resolve error: " + e.message())
        Ok(res) => {
          println("Profile: " + res.profile_name)
          println("Upstream: " + res.upstream_tag + " (" + res.upstream_commit + ")")
          println("Included (" + res.included.length().to_string() + "): " + res.included.join(", "))
          println("Excluded (" + res.excluded.length().to_string() + "): " + res.excluded.join(", "))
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
fn main {
  let args = @env.args()
  if args.length() < 2 {
    print_usage()
    return
  }
  match args[1] {
    "list" => cmd_list()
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
    _ => print_usage()
  }
}
