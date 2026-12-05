///|
/// Directory and file names the file tools (grep, glob) prune during
/// traversal. Covers VCS internals and the common build/vendor directories;
/// dot-prefixed entries are additionally caught by `has_hidden_segment`.
/// Hosts override per tool via each tool's constructor.
pub fn default_ignore_patterns() -> Array[String] {
  [
    ".git", ".hg", ".svn", "node_modules", "_build", "target", "dist", "__pycache__",
    ".venv",
  ]
}

///|
/// Does `path` match any ignore pattern? Same semantics as
/// `@workspace.matches_ignore` (kept dependency-free here): the path equals
/// the pattern, starts with `pattern + "/"`, or any path segment equals the
/// pattern. Patterns are plain names, no globs.
///
/// Optimized to avoid heap-allocating `pat + "/"` or re-splitting `path`
/// once per pattern.
pub fn matches_ignore(path : String, patterns : Array[String]) -> Bool {
  if patterns.is_empty() {
    return false
  }
  let n = path.length()
  for pat in patterns {
    let plen = pat.length()
    if plen <= n && path.has_prefix(pat) && (plen == n || path[plen] == '/') {
      return true
    }
  }
  for seg in path.split("/") {
    for pat in patterns {
      if seg == pat {
        return true
      }
    }
  }
  false
}

///|
/// Does any segment of `path` start with `.`? Mirrors ripgrep's default
/// hidden-entry skipping; callers apply it below the scan base only, so an
/// explicitly requested base like `.config/x` still searches.
pub fn has_hidden_segment(path : String) -> Bool {
  for seg in path.split("/") {
    if seg != "" && seg.has_prefix(".") {
      return true
    }
  }
  false
}

///|
/// Segment glob match: `*` matches any characters within one path segment,
/// `**` matches zero or more whole segments (a trailing `**` matches
/// everything remaining). Used for grep's `glob` file filter and ignore
/// handling; richer syntax (`?`, `{a,b}`, classes) is not supported.
pub fn glob_match(pattern : String, path : String) -> Bool {
  if !pattern.contains("/") && !path.contains("/") {
    return glob_seg_match(pattern[:], path[:])
  }
  glob_match_segments(
    pattern.split("/").to_array(),
    0,
    path.split("/").to_array(),
    0,
  )
}

///|
fn glob_match_segments(
  pat : Array[StringView],
  pi : Int32,
  path : Array[StringView],
  si : Int32,
) -> Bool {
  if pi >= pat.length() {
    return si >= path.length()
  }
  if pat[pi] == "**" {
    let mut next_pi = pi + 1
    while next_pi < pat.length() && pat[next_pi] == "**" {
      next_pi += 1
    }
    if next_pi == pat.length() {
      return true
    }
    let mut next = si
    while next <= path.length() {
      if glob_match_segments(pat, next_pi, path, next) {
        return true
      }
      next += 1
    }
    return false
  }
  if si >= path.length() {
    return false
  }
  if glob_seg_match(pat[pi], path[si]) {
    return glob_match_segments(pat, pi + 1, path, si + 1)
  }
  false
}

///|
/// Zero-allocation linear-time O(|pat| + |path|) two-pointer wildcard matcher
/// over UTF-16 code units, eliminating `Array[Char]` heap allocations and
/// exponential O(2^k) star backtracking.
fn glob_seg_match(pat_seg : StringView, path_seg : StringView) -> Bool {
  let plen = pat_seg.length()
  let tlen = path_seg.length()
  let mut pi = 0
  let mut ti = 0
  let mut star_pi = -1
  let mut star_ti = 0
  while ti < tlen {
    if pi < plen && pat_seg[pi] == '*' {
      while pi < plen && pat_seg[pi] == '*' {
        pi += 1
      }
      if pi == plen {
        return true
      }
      star_pi = pi
      star_ti = ti
    } else if pi < plen && pat_seg[pi] == path_seg[ti] {
      pi += 1
      ti += 1
    } else if star_pi >= 0 {
      star_ti += 1
      ti = star_ti
      pi = star_pi
    } else {
      return false
    }
  }
  while pi < plen && pat_seg[pi] == '*' {
    pi += 1
  }
  pi == plen
}
