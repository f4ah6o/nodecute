///|
/// Verify POSIX path normalize, join, resolve, dirname, basename, extname, and relative.
test "path posix operations match Node.js semantics" {
  assert_true(@path.posix_is_absolute("/foo/bar"))
  assert_false(@path.posix_is_absolute("foo/bar"))
  assert_eq(@path.posix_normalize("/foo/bar//baz/asdf/quux/.."), "/foo/bar/baz/asdf")
  assert_eq(@path.posix_normalize("foo/bar/../baz/"), "foo/baz/")
  assert_eq(@path.posix_normalize(""), ".")
  assert_eq(@path.posix_join(["/foo", "bar", "baz/asdf", "quux", ".."]), "/foo/bar/baz/asdf")
  assert_eq(@path.posix_resolve(["/foo/bar", "./baz"], "/cwd"), "/foo/bar/baz")
  assert_eq(@path.posix_resolve(["foo/bar", "baz"], "/cwd"), "/cwd/foo/bar/baz")
  assert_eq(@path.posix_dirname("/foo/bar/baz/asdf/quux"), "/foo/bar/baz/asdf")
  assert_eq(@path.posix_dirname("/foo"), "/")
  assert_eq(@path.posix_dirname("foo"), ".")
  assert_eq(@path.posix_basename("/foo/bar/baz.html", ""), "baz.html")
  assert_eq(@path.posix_basename("/foo/bar/baz.html", ".html"), "baz")
  assert_eq(@path.posix_extname("index.html"), ".html")
  assert_eq(@path.posix_extname("index.coffee.md"), ".md")
  assert_eq(@path.posix_extname(".index"), "")
  assert_eq(@path.posix_extname(".."), "")
  assert_eq(
    @path.posix_relative("/data/orandea/test/aaa", "/data/orandea/impl/bbb", "/"),
    "../../impl/bbb",
  )
}
