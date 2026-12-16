///|
/// Directed dependency graph built from a capability registry.
/// Why not an adjacency matrix: capability counts are small (<100) and
/// string-keyed maps keep edge lookups readable and deterministic when sorted.
pub struct DepGraph {
  edges : Map[String, Array[String]]
}

///|
pub fn DepGraph::from_registry(reg : @capability.Registry) -> DepGraph {
  let edges : Map[String, Array[String]] = Map([])
  for cap in reg.capabilities {
    let deps : Array[String] = []
    for edge in cap.deps {
      match edge.kind {
        Required | Bootstrap | Platform => deps.push(edge.target)
        // Why not follow Conditional/Dynamic edges blindly: optional hooks
        // (such as inspector -> http2) should not force unrelated features
        // unless both are active.
        Conditional | Dynamic => ()
      }
    }
    deps.sort_by(fn(a, b) { a.lexical_compare(b) })
    edges.set(cap.id, deps)
  }
  { edges, }
}

///|
/// Compute the deterministic sorted transitive closure from `roots`.
pub fn DepGraph::transitive_closure(
  self : DepGraph,
  roots : Array[String],
) -> Array[String] {
  let visited : Map[String, Bool] = Map([])
  let queue : Array[String] = []
  for r in roots {
    if !visited.contains(r) {
      visited.set(r, true)
      queue.push(r)
    }
  }
  let mut idx = 0
  while idx < queue.length() {
    let cur = queue[idx]
    idx += 1
    match self.edges.get(cur) {
      Some(deps) =>
        for d in deps {
          if !visited.contains(d) {
            visited.set(d, true)
            queue.push(d)
          }
        }
      None => ()
    }
  }
  queue.sort_by(fn(a, b) { a.lexical_compare(b) })
  queue
}

///|
/// Find a shortest dependency path from `start` to `goal` for conflict diagnostics.
pub fn DepGraph::find_path(
  self : DepGraph,
  start : String,
  goal : String,
) -> Array[String]? {
  if start == goal {
    return Some([start])
  }
  let visited : Map[String, Bool] = Map([])
  let parent : Map[String, String] = Map([])
  let queue : Array[String] = [start]
  visited.set(start, true)
  let mut idx = 0
  while idx < queue.length() {
    let cur = queue[idx]
    idx += 1
    match self.edges.get(cur) {
      Some(deps) =>
        for d in deps {
          if !visited.contains(d) {
            visited.set(d, true)
            parent.set(d, cur)
            if d == goal {
              let path : Array[String] = [goal]
              let mut node = goal
              while parent.contains(node) {
                let p = parent.get(node).unwrap()
                path.push(p)
                node = p
              }
              path.rev_in_place()
              return Some(path)
            }
            queue.push(d)
          }
        }
      None => ()
    }
  }
  None
}
