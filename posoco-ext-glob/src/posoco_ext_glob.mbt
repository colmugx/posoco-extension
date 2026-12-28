///|
/// GlobTools — file pattern matching tool provider.
///
/// Scans a directory tree and returns file paths (never directories)
/// matching a glob-like pattern, sorted by modification time (newest
/// first). Supports `*` (any chars in one segment) and `**` (recursive).
/// Hidden entries and `ignores` directories are pruned. On native, scanning
/// uses `@fs.walk`; on js, node:fs sync APIs. Both share the same
/// `@devkit.glob_match` engine. On wasm-gc, the tool is not listed and
/// execute raises `RuntimeError::InvocationFailed`.
pub(all) struct GlobTools {
  // Resolves the scan base against the workspace root; None leaves the base
  // on the process working directory.
  anchor : @devkit.WorkspaceAnchor?
  // Directory/file names pruned during traversal; defaults to
  // @devkit.default_ignore_patterns(). Hidden entries are always skipped.
  ignores : Array[String]
  // Optional delegated filesystem port (e.g. LayerFS / virtual workspace);
  // None uses target-local direct IO.
  fs : &@workspace.WorkspaceFs?
}

///|
/// Canonical constructor. Use this everywhere.
pub fn GlobTools::GlobTools(
  anchor~ : @devkit.WorkspaceAnchor? = None,
  ignores~ : Array[String] = @devkit.default_ignore_patterns(),
  fs~ : &@workspace.WorkspaceFs? = None,
) -> GlobTools {
  GlobTools::{ anchor, ignores, fs, }
}

///|
/// Default cap on returned paths when the call omits `limit`.
const GLOB_DEFAULT_LIMIT = 100

///|
/// Hard cap on model-visible path bytes.
const GLOB_BYTE_CAP = 40_000

///|
/// High-level glob search boundary.
///
/// Native implements this with `@fs.walk`; js with node:fs sync APIs. Both
/// match through the shared `@devkit.glob_match` engine. Both return file
/// paths only, sorted newest-first; the shared `execute_glob_impl` applies
/// the limit and formats the result identically regardless of engine.
priv trait GlobScanner {
  /// Scan `base` for file paths matching `pattern`, newest first. Raise on
  /// IO failure of the base itself; per-entry failures are skipped.
  async fn scan(self : Self, pattern : String, base : String) -> Array[String] raise @posoco.RuntimeError
}

///|
priv struct DelegatedGlobScanner {
  fs : &@workspace.WorkspaceFs
  ignores : Array[String]
}

///|
impl GlobScanner for DelegatedGlobScanner with fn scan(
  self : DelegatedGlobScanner,
  pattern : String,
  base : String,
) -> Array[String] {
  let matches : Array[String] = []
  self.fs.walk(base, async fn(dir : String, entries : Array[String]) {
    for entry in entries {
      if entry.has_prefix(".") {
        continue
      }
      let full = if dir == "." {
        entry
      } else if dir == "/" {
        "/\{entry}"
      } else {
        "\{dir}/\{entry}"
      }
      let rel = @devkit.relative_to_base(base, full)
      if @devkit.matches_ignore(rel, self.ignores) ||
        @devkit.has_hidden_segment(rel) {
        continue
      }
      let kind = self.fs.kind(full, follow_symlink=false) catch {
        _ => continue
      }
      match kind {
        @workspace.WorkspaceFileKind::Dir => continue
        _ => ()
      }
      if @devkit.glob_match(pattern, rel) {
        matches.push(full)
      }
    }
  }) catch {
    _ =>
      raise @posoco.RuntimeError::InvocationFailed(
        "glob: walk failed for '\{@devkit.sanitize_path(base)}'",
      )
  }
  matches.sort_by(fn(a, b) { a.compare(b) })
  matches
}

///|
fn shared_list_tools() -> Array[@posoco.ToolDef] {
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("glob"),
      description="Find files by glob pattern. Returns paths only, newest first; skips hidden/ignored entries. `limit` defaults to 100.",
      input_schema=Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "pattern": Json::object({
            "type": Json::string("string"),
            "description": Json::string("Glob pattern, e.g. '**/*.mbt'"),
          }),
          "path": Json::object({
            "type": Json::string("string"),
            "description": Json::string("Base path; default '.'"),
          }),
          "limit": Json::object({
            "type": Json::string("integer"),
            "description": Json::string("Returned path cap; default 100"),
          }),
        }),
        "required": Json::array([Json::string("pattern")]),
      }),
      owner=@posoco.OwnerId::unchecked("posoco_ext_glob"),
      policy=@posoco.ExecutionPolicy::Parallel,
      provenance=Some("posoco_ext_glob"),
    ),
  ]
}

///|
/// Extract `(pattern, base, limit)` from ToolCall arguments. `base`
/// defaults to "."; `limit` defaults to 100 and must be positive.
fn extract_glob_args(
  args : Json,
) -> (String, String, Int32) raise @posoco.RuntimeError {
  match args {
    Object(obj) => {
      let p = match obj.get("pattern") {
        Some(String(s)) => s
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "glob: 'pattern' must be a string",
          )
        None =>
          raise @posoco.RuntimeError::UnknownTool("glob: missing 'pattern'")
      }
      let b = match obj.get("path") {
        Some(String(s)) => s
        None => "."
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "glob: 'path' must be a string",
          )
      }
      let limit = match obj.get("limit") {
        None | Some(Null) => GLOB_DEFAULT_LIMIT
        Some(Number(n, ..)) => {
          let v = n.to_int()
          if v <= 0 {
            raise @posoco.RuntimeError::UnknownTool("glob: 'limit' must be > 0")
          }
          v
        }
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "glob: 'limit' must be an integer",
          )
      }
      (p, b, limit)
    }
    _ =>
      raise @posoco.RuntimeError::UnknownTool(
        "glob: arguments must be an object",
      )
  }
}

///|
fn glob_summary(count : Int32) -> String {
  if count == 0 {
    "no files"
  } else {
    "\{count} files"
  }
}

///|
/// Structured payload for observers/UIs; never sent to the model. Carries
/// the reserved `summary` field plus the total file count and truncation
/// flag.
fn glob_structured(count : Int32, truncated : Bool) -> Json {
  Json::object(
    Map::from_array([
      ("summary", Json::string(glob_summary(count))),
      ("count", Json::number(count.to_double())),
      ("truncated", Json::boolean(truncated)),
    ]),
  )
}

///|
/// Shared `glob` execute logic. Target-agnostic; only the scanner differs.
///
/// When anchored, the scan runs in the resolved directory and results are
/// re-anchored relative to the scan base (the js scanner's native format),
/// so the workspace root never leaks into model-visible output.
async fn execute_glob_impl(
  scanner : &GlobScanner,
  anchor : @devkit.WorkspaceAnchor?,
  call : @posoco.ToolCall,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let (pattern, raw_base, limit) = extract_glob_args(call.arguments)
  let matches = match anchor {
    Some(anchor) => {
      let resolved = anchor.resolve(raw_base)
      let found = scanner.scan(pattern, resolved) catch {
        _ =>
          raise @posoco.RuntimeError::InvocationFailed(
            "glob: scan failed for '\{@devkit.sanitize_path(raw_base)}'",
          )
      }
      let prefix = if resolved == "/" { "/" } else { "\{resolved}/" }
      [
        for m in found => glob_strip_prefix(@devkit.strip_dot_prefix(m), prefix)
      ]
    }
    None =>
      [
        for m in scanner.scan(pattern, raw_base) => @devkit.strip_dot_prefix(m)
      ]
  }
  let total = matches.length()
  let max_entries = if total < limit { total } else { limit }
  let builder = StringBuilder()
  let mut shown = 0
  let mut bytes = 0
  for i in 0..<max_entries {
    let path = matches[i]
    let path_bytes = @utf8.encode(path).length() + 1
    if shown > 0 && bytes + path_bytes > GLOB_BYTE_CAP {
      break
    }
    builder.write_string(path)
    builder.write_char('\n')
    bytes += path_bytes
    shown += 1
  }
  let truncated = shown < total
  let mut content = if shown == 0 {
    "(no files)"
  } else {
    builder.to_string().trim_end(chars="\n").to_owned()
  }
  if truncated {
    content = "\{content}\n… +\{total - shown} files"
  }
  @posoco.ToolOutcome::Success(
    content~,
    structured=Some(glob_structured(total, truncated)),
  )
}

///|
/// Drop `prefix` from `s` when present; on an impossible slice boundary the
/// string passes through unchanged.
fn glob_strip_prefix(s : String, prefix : String) -> String {
  if !s.has_prefix(prefix) {
    return s
  }
  s[prefix.length():].to_owned()
}
