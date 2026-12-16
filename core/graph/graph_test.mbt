///|
/// Verify transitive closure expands tls -> crypto, http, networking, dns, core
/// deterministically regardless of input order.
test "transitive_closure is complete and order-independent" {
  let reg = @capability.v26_15_0_registry()
  let g = @graph.DepGraph::from_registry(reg)
  let a = g.transitive_closure(["tls", "wasi"])
  let b = g.transitive_closure(["wasi", "tls"])
  assert_eq(a, b)
  assert_eq(a, ["core", "crypto", "dns", "http", "networking", "tls", "wasi"])
}

///|
/// Verify shortest dependency path reporting between tls and dns.
test "find_path reports concrete dependency chain" {
  let reg = @capability.v26_15_0_registry()
  let g = @graph.DepGraph::from_registry(reg)
  assert_eq(g.find_path("tls", "dns"), Some(["tls", "networking", "dns"]))
  assert_eq(g.find_path("wasi", "crypto"), None)
}
