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

///|
test "path matchesGlob Unicode POSIX classes (Intl-free, posix & win32)" {
  for win in [false, true] {
    let prefix = if win { "C:\\dir\\" } else { "/dir/" }
    // C0.1 regression cases: modifier letters, CJK supplementary ideograph, Thai digit
    assert_true(@path.export_matches_glob(prefix + "々", prefix + "[[:alpha:]]", win))
    assert_true(@path.export_matches_glob(prefix + "ー", prefix + "[[:alpha:]]", win))
    assert_true(@path.export_matches_glob(prefix + "𠮷", prefix + "[[:alpha:]]", win))
    assert_true(@path.export_matches_glob(prefix + "๐", prefix + "[[:digit:]]", win))
    assert_false(@path.export_matches_glob(prefix + "๐", prefix + "[[:alpha:]]", win))
    assert_true(@path.export_matches_glob(prefix + "๐", prefix + "[[:alnum:]]", win))
    assert_true(@path.export_matches_glob(prefix + "𠮷", prefix + "[[:word:]]", win))
    // ASCII boundaries
    assert_true(@path.export_matches_glob(prefix + "A", prefix + "[[:upper:]]", win))
    assert_true(@path.export_matches_glob(prefix + "z", prefix + "[[:lower:]]", win))
    assert_true(@path.export_matches_glob(prefix + "9", prefix + "[[:digit:]]", win))
    assert_true(@path.export_matches_glob(prefix + "_", prefix + "[[:punct:]]", win))
    assert_true(@path.export_matches_glob(prefix + "_", prefix + "[[:word:]]", win))
    assert_true(@path.export_matches_glob(prefix + " ", prefix + "[[:blank:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\t", prefix + "[[:blank:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\u0000", prefix + "[[:cntrl:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\u007F", prefix + "[[:cntrl:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\u007F", prefix + "[[:ascii:]]", win))
    assert_false(@path.export_matches_glob(prefix + "\u0080", prefix + "[[:ascii:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\u0080", prefix + "[[:cntrl:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\u00A0", prefix + "[[:blank:]]", win))
    // BMP letters, Letter_Number (Nl), non-ASCII digits, punctuation
    assert_true(@path.export_matches_glob(prefix + "Ω", prefix + "[[:upper:]]", win))
    assert_true(@path.export_matches_glob(prefix + "ω", prefix + "[[:lower:]]", win))
    assert_true(@path.export_matches_glob(prefix + "Ⅰ", prefix + "[[:alpha:]]", win))
    assert_true(@path.export_matches_glob(prefix + "０", prefix + "[[:digit:]]", win))
    assert_true(@path.export_matches_glob(prefix + "٠", prefix + "[[:digit:]]", win))
    assert_true(@path.export_matches_glob(prefix + "०", prefix + "[[:digit:]]", win))
    assert_true(@path.export_matches_glob(prefix + "。", prefix + "[[:punct:]]", win))
    assert_true(@path.export_matches_glob(prefix + "﹏", prefix + "[[:word:]]", win))
    // Supplementary plane: mathematical letters, digits, emoji (So)
    assert_true(@path.export_matches_glob(prefix + "𝐀", prefix + "[[:upper:]]", win))
    assert_true(@path.export_matches_glob(prefix + "𝐚", prefix + "[[:lower:]]", win))
    assert_true(@path.export_matches_glob(prefix + "𝟎", prefix + "[[:digit:]]", win))
    assert_false(@path.export_matches_glob(prefix + "😀", prefix + "[[:alpha:]]", win))
    assert_false(@path.export_matches_glob(prefix + "😀", prefix + "[[:digit:]]", win))
    assert_false(@path.export_matches_glob(prefix + "😀", prefix + "[[:punct:]]", win))
    assert_true(@path.export_matches_glob(prefix + "😀", prefix + "[[:graph:]]", win))
    // Combining mark (Mn: U+0301) is not alpha/digit/punct/space, is graph
    assert_false(@path.export_matches_glob(prefix + "\u0301", prefix + "[[:alpha:]]", win))
    assert_false(@path.export_matches_glob(prefix + "\u0301", prefix + "[[:punct:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\u0301", prefix + "[[:graph:]]", win))
    // Unassigned code points (Cn -> category C): not alpha/graph, matches Node [:print:]
    assert_false(@path.export_matches_glob(prefix + "\u0378", prefix + "[[:alpha:]]", win))
    assert_false(@path.export_matches_glob(prefix + "\u0378", prefix + "[[:graph:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\u0378", prefix + "[[:print:]]", win))
    assert_false(@path.export_matches_glob(prefix + "\u{10FFFF}", prefix + "[[:graph:]]", win))
    assert_true(@path.export_matches_glob(prefix + "\u{10FFFF}", prefix + "[[:print:]]", win))
  }
}
