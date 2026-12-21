///|
/// Verify POSIX and Win32 path operations and matchesGlob match Node.js v26.15.0 semantics.
test "path posix operations match Node.js semantics" {
  assert_true(@path.export_absolute("/foo/bar", false))
  assert_false(@path.export_absolute("foo/bar", false))
  assert_eq(@path.export_normalize("/foo/bar//baz/asdf/quux/..", false), "/foo/bar/baz/asdf")
  assert_eq(@path.export_normalize("foo/bar/../baz/", false), "foo/baz/")
  assert_eq(@path.export_normalize("", false), ".")
  assert_eq(@path.export_join(["/foo", "bar", "baz/asdf", "quux", ".."], false), "/foo/bar/baz/asdf")
  assert_eq(@path.export_dirname("/foo/bar/baz/asdf/quux", false), "/foo/bar/baz/asdf")
  assert_eq(@path.export_dirname("/foo", false), "/")
  assert_eq(@path.export_dirname("foo", false), ".")
  assert_eq(@path.export_basename("/foo/bar/baz.html", "", false), "baz.html")
  assert_eq(@path.export_basename("/foo/bar/baz.html", ".html", false), "baz")
  assert_eq(@path.export_extname("index.html", false), ".html")
  assert_eq(@path.export_extname("index.coffee.md", false), ".md")
  assert_eq(@path.export_extname(".index", false), "")
  assert_eq(@path.export_extname("..", false), "")
  assert_eq(
    @path.export_relative("/data/orandea/test/aaa", "/data/orandea/impl/bbb", false),
    "../../impl/bbb",
  )
  assert_true(@path.export_matches_glob("/foo/bar/baz.js", "/foo/**/*.js", false))
  assert_false(@path.export_matches_glob("/foo/bar/baz.ts", "/foo/**/*.js", false))
  assert_true(@path.export_matches_glob("/日本語/ファイル.js", "/日本語/*.js", false))
  assert_true(@path.export_matches_glob("/café/Été.txt", "/café/[[:upper:]]*.txt", false))
  assert_true(@path.export_matches_glob("/mañana/año.js", "/mañana/[[:lower:]]*.js", false))
}

///|
test "path win32 operations handle drives, UNC, mixed slashes, and glob" {
  assert_true(@path.export_absolute("C:\\foo\\bar", true))
  assert_true(@path.export_absolute("\\\\server\\share\\file", true))
  assert_false(@path.export_absolute("C:foo\\bar", true))
  assert_eq(@path.export_normalize("C:\\temp\\\\foo\\bar\\..\\", true), "C:\\temp\\foo\\")
  assert_eq(@path.export_normalize("C:////temp\\\\/\\/\\/foo/bar", true), "C:\\temp\\foo\\bar")
  assert_eq(@path.export_join(["C:\\foo", "bar", "baz\\.."], true), "C:\\foo\\bar")
  assert_eq(@path.export_dirname("C:\\foo\\bar\\baz.txt", true), "C:\\foo\\bar")
  assert_eq(@path.export_basename("C:\\foo\\bar\\baz.txt", ".txt", true), "baz")
  assert_eq(@path.export_namespaced("C:\\foo\\bar", "C:\\foo\\bar"), "\\\\?\\C:\\foo\\bar")
  assert_eq(@path.export_namespaced("\\\\server\\share\\a", "\\\\server\\share\\a"), "\\\\?\\UNC\\server\\share\\a")
  assert_true(@path.export_matches_glob("C:\\foo\\bar.js", "c:\\foo\\*.js", true))
}
