///|
/// EditTools — file editing tool provider (exact string replacement).
///
/// On native, IO via `@fs` (atomic temp+rename). On js, IO via
/// node:fs (`#module` bindings, atomic temp+rename). On wasm-gc, the tool is not
/// listed and execute raises `RuntimeError::InvocationFailed`.
///
/// Match contract: `old_text` must match the file content exactly and —
/// unless `replace_all` is set — uniquely. Ambiguous or missing matches are
/// model-visible `ToolReportedError`s that name the matching line numbers.
/// Line-number prefixes (`L12: `) that the model copied verbatim from read
/// output are stripped from `old_text` when the raw text does not match;
/// this is format hygiene for our own read format, not fuzzy matching.
pub(all) struct EditTools {
  // Shared read-before-modify ledger; None disables the gate (library use).
  freshness : @devkit.FreshnessGuard?
  // Resolves relative paths against the workspace root; None keeps legacy
  // behavior (relative paths land on the process working directory).
  anchor : @devkit.WorkspaceAnchor?
  // Optional delegated filesystem port (e.g. LayerFS / virtual workspace);
  // None uses target-local direct IO.
  fs : &@workspace.WorkspaceFs?
}

///|
/// Canonical constructor. Use this everywhere.
pub fn EditTools::EditTools(
  freshness? : @devkit.FreshnessGuard,
  anchor~ : @devkit.WorkspaceAnchor? = None,
  fs~ : &@workspace.WorkspaceFs? = None,
) -> EditTools {
  EditTools::{ freshness, anchor, fs, }
}

///|
/// File-system IO boundary for the `edit` tool.
///
/// `@fs` is native-only, so each target supplies its own adaptor. The shared
/// `execute_edit_impl` below talks only to this trait.
priv trait FsIo {
  /// Does the file exist? `false` = missing (recoverable); raise = IO error.
  async fn exists(self : Self, path : String) -> Bool raise @posoco.RuntimeError

  /// Stat the file for freshness tracking. Raise = IO error.
  async fn stat(self : Self, path : String) -> @devkit.FileStamp raise @posoco.RuntimeError

  /// Read the entire file as a UTF-8 string. Raise on IO or decode failure.
  async fn read_text(self : Self, path : String) -> String raise @posoco.RuntimeError

  /// Atomically write `content` (temp file + rename). Raise on IO failure.
  async fn write_atomic(self : Self, path : String, content : String) -> Unit raise @posoco.RuntimeError
}

///|
fn delegated_file_stamp(text : String) -> @devkit.FileStamp {
  let bytes = @utf8.encode(text)
  let mut hash : UInt64 = 14695981039346656037UL
  for b in bytes {
    hash = (hash ^ b.to_uint64()) * 1099511628211UL
  }
  {
    mtime_s: hash.reinterpret_as_int64(),
    mtime_ns: 0,
    size: bytes.length().to_int64(),
  }
}

///|
priv struct DelegatedFsIo {
  fs : &@workspace.WorkspaceFs
}

///|
impl FsIo for DelegatedFsIo with fn exists(self, path : String) -> Bool {
  self.fs.exists(path) catch {
    WorkspaceFsError(reason) => raise edit_failure("stat", path, reason)
  }
}

///|
impl FsIo for DelegatedFsIo with fn stat(self, path : String) -> @devkit.FileStamp {
  let text = self.fs.read_file(path) catch {
    WorkspaceFsError(reason) => raise edit_failure("stat", path, reason)
  }
  delegated_file_stamp(text)
}

///|
impl FsIo for DelegatedFsIo with fn read_text(self, path : String) -> String {
  self.fs.read_file(path) catch {
    WorkspaceFsError(reason) => raise edit_failure("read", path, reason)
  }
}

///|
impl FsIo for DelegatedFsIo with fn write_atomic(
  self,
  path : String,
  content : String,
) -> Unit {
  self.fs.write_file_atomic(path, content) catch {
    WorkspaceFsError(reason) => raise edit_failure("write", path, reason)
  }
}

///|
/// Shared tool list for the `edit` tool. Both native and js EditTools expose
/// the same tool definition; only the IO adaptor differs per target.
fn shared_list_tools() -> Array[@posoco.ToolDef] {
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("edit"),
      description="Exact text replacement in a fresh-read file. `old_text` must be unique unless `replace_all` is true; copied read line prefixes are accepted. For multiple changes to the same file, pass hunks (1-20 ordered replacements) instead of old_text/new_text/replace_all; all must match before one write.",
      input_schema=Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "path": Json::object({
            "type": Json::string("string"),
            "description": Json::string("File path"),
          }),
          "old_text": Json::object({
            "type": Json::string("string"),
            "description": Json::string("Exact text to replace"),
          }),
          "new_text": Json::object({
            "type": Json::string("string"),
            "description": Json::string("Replacement text"),
          }),
          "replace_all": Json::object({
            "type": Json::string("boolean"),
            "description": Json::string("Replace all matches; default false"),
          }),
          "hunks": Json::object({
            "type": Json::string("array"),
            "description": Json::string(
              "Ordered same-file replacements; mutually exclusive with top-level old_text/new_text/replace_all",
            ),
            "minItems": Json::number(1.0),
            "maxItems": Json::number(20.0),
            "items": Json::object({
              "type": Json::string("object"),
              "properties": Json::object({
                "old_text": Json::object({ "type": Json::string("string") }),
                "new_text": Json::object({ "type": Json::string("string") }),
                "replace_all": Json::object({ "type": Json::string("boolean") }),
              }),
              "required": Json::array([
                Json::string("old_text"),
                Json::string("new_text"),
              ]),
            }),
          }),
        }),
        "required": Json::array([Json::string("path")]),
      }),
      owner=@posoco.OwnerId::unchecked("posoco_ext_edit"),
      policy=@posoco.ExecutionPolicy::Exclusive,
      provenance=Some("posoco_ext_edit"),
    ),
  ]
}

///|
/// Extract a single replacement, shared by legacy and batched arguments.
fn extract_edit_hunk(
  args : Json,
) -> (String, String, Bool) raise @posoco.RuntimeError {
  match args {
    Object(obj) => {
      let o = match obj.get("old_text") {
        Some(String(s)) => s
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "edit: 'old_text' must be a string",
          )
        None =>
          raise @posoco.RuntimeError::UnknownTool("edit: missing 'old_text'")
      }
      let n = match obj.get("new_text") {
        Some(String(s)) => s
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "edit: 'new_text' must be a string",
          )
        None =>
          raise @posoco.RuntimeError::UnknownTool("edit: missing 'new_text'")
      }
      let ra = match obj.get("replace_all") {
        Some(True) => true
        Some(False) | None => false
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "edit: 'replace_all' must be boolean",
          )
      }
      (o, n, ra)
    }
    _ =>
      raise @posoco.RuntimeError::UnknownTool(
        "edit: arguments must be an object",
      )
  }
}

///|
/// Parse every hunk before doing any IO. Keep the original argument form.
fn extract_edit_args(
  args : Json,
) -> (String, Array[(String, String, Bool)], Bool) raise @posoco.RuntimeError {
  match args {
    Object(obj) => {
      let p = match obj.get("path") {
        Some(String(s)) => s
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "edit: 'path' must be a string",
          )
        None => raise @posoco.RuntimeError::UnknownTool("edit: missing 'path'")
      }
      match obj.get("hunks") {
        None => (p, [extract_edit_hunk(args)], false)
        Some(Array(hunks)) => {
          if obj.get("old_text") is Some(_) ||
            obj.get("new_text") is Some(_) ||
            obj.get("replace_all") is Some(_) {
            raise @posoco.RuntimeError::UnknownTool(
              "edit: hunks cannot be combined with old_text/new_text/replace_all",
            )
          }
          if hunks.length() == 0 || hunks.length() > 20 {
            raise @posoco.RuntimeError::UnknownTool(
              "edit: hunks must contain 1-20 replacements",
            )
          }
          let parsed : Array[(String, String, Bool)] = []
          for hunk in hunks {
            parsed.push(extract_edit_hunk(hunk))
          }
          (p, parsed, true)
        }
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "edit: hunks must be an array",
          )
      }
    }
    _ =>
      raise @posoco.RuntimeError::UnknownTool(
        "edit: arguments must be an object",
      )
  }
}

///|
/// Format an `edit` failure RuntimeError with sanitized path and the
/// underlying IO cause.

///|
/// Reduce a raised error rendering to the bare reason: unwrap a
/// `<Constructor>("payload")` shell (`OSError("...")`, `Fail("...")`, ...),
/// drop the internal operation prefix (`@fs.File::read(): Is a directory`
/// -> `Is a directory`), and cut node's appended syscall tail
/// (`EACCES: ..., open '/p'` -> `EACCES: ...`). Errno-style prefixes carry
/// signal and stay.
fn core_cause(cause : String) -> String {
  let mut text = cause
  if text.has_suffix("\")") {
    match text.find("(\"") {
      Some(pos) => {
        let head = text[:pos]
        let mut ident = head.length() > 0
        for ch in head {
          let ok = (ch >= 'a' && ch <= 'z') ||
            (ch >= 'A' && ch <= 'Z') ||
            (ch >= '0' && ch <= '9') ||
            ch == '_'
          if !ok {
            ident = false
            break
          }
        }
        if ident {
          text = text[pos + 2:text.length() - 2].to_owned()
        }
      }
      None => ()
    }
  }
  match text.find(": ") {
    Some(pos) => {
      let head = text[:pos]
      // `impl @io.BinaryReader for @fs.File: <reason>` and friends: the new
      // async stack wraps the OS reason in a trait-impl label the model has no
      // use for.
      if head.has_suffix(")") || head.contains("::") || head.has_prefix("impl ") {
        text = text[pos + 2:].to_owned()
      }
    }
    None => ()
  }
  for
    tag in [
      ", open '", ", stat '", ", lstat '", ", scandir '", ", readdir '", ", readlink '",
    ] {
    match text.find(tag) {
      Some(pos) => {
        text = text[:pos].to_owned()
        break
      }
      None => ()
    }
  }
  text
}

///|
fn edit_failure(
  stage : String,
  path : String,
  cause : String,
) -> @posoco.RuntimeError {
  @posoco.RuntimeError::InvocationFailed(
    "edit: \{stage} failed for '\{@devkit.sanitize_path(path)}': \{core_cause(cause)}",
  )
}

///|
fn replace_first(text : String, old : String, new : String) -> String {
  match text.find(old) {
    None => text
    Some(pos) => {
      let before = text[0:pos].to_owned()
      let after = text[pos + old.length():].to_owned()
      before + new + after
    }
  }
}

///|
/// All non-overlapping occurrences of `needle` in `content`, as
/// `(absolute char offset, 1-based line number)` pairs, in order.
fn find_occurrences(content : String, needle : String) -> Array[(Int32, Int32)] {
  let matches : Array[(Int32, Int32)] = []
  if needle.length() == 0 {
    return matches
  }
  let mut base = 0 // absolute offset the current search window starts at
  let mut counted = 0 // newlines counted up to this absolute offset
  let mut line = 1
  while true {
    match content[base:].find(needle) {
      None => break
      Some(rel) => {
        let abs = base + rel
        while counted < abs {
          if content[counted] == '\n' {
            line += 1
          }
          counted += 1
        }
        matches.push((abs, line))
        base = abs + needle.length()
      }
    }
  }
  matches
}

///|
/// Strip one read-tool line-number prefix. Accept the compact `<digits>|`
/// format and the legacy `L<digits>: ` format so old transcripts remain
/// usable after the read output migration.
fn strip_line_number_prefix(line : String) -> String? {
  lexmatch line {
    (re"^[0-9]+\|", after=rest) => Some(rest.to_owned())
    (re"^L[0-9]+: ", after=rest) => Some(rest.to_owned())
    _ => None
  }
}

///|
/// Strip current or legacy read prefixes from every non-empty line. Returns
/// None unless every non-empty line carries the prefix — the stripped text
/// is only trusted as a whole-block rewrite of our own read format.
fn strip_line_numbers_block(text : String) -> String? {
  let lines = text.split("\n").to_array()
  let stripped : Array[String] = []
  for line in lines {
    match strip_line_number_prefix(line.to_owned()) {
      Some(s) => stripped.push(s)
      None => if line.length() == 0 { stripped.push("") } else { return None }
    }
  }
  Some(stripped.join("\n"))
}

///|
/// Render "line(s) 3, 17, 42" from match lines, capped at five entries.
fn describe_match_lines(lines : Array[Int32]) -> String {
  let shown = if lines.length() > 5 { lines[0:5] } else { lines[:] }
  let rendered = [ for l in shown => "\{l}" ].join(", ")
  if lines.length() > 5 {
    "\{rendered}, …"
  } else {
    rendered
  }
}

///|
/// Plan one exact replacement without touching disk. Batch hunks see the
/// in-memory result of earlier hunks; their line numbers refer to that state.
fn plan_edit_hunk(
  content : String,
  raw_path : String,
  old_text : String,
  new_text : String,
  all : Bool,
) -> Result[(String, Array[Int32], Bool), String] {
  let mut needle = old_text
  let mut matches = find_occurrences(content, needle)
  let mut stripped = false
  if matches.length() == 0 {
    // Fall back to our own read format: a block whose every non-empty line
    // carries an `L<n>: ` prefix is a verbatim copy of read output.
    match strip_line_numbers_block(old_text) {
      Some(candidate) => {
        let candidate_matches = find_occurrences(content, candidate)
        if candidate_matches.length() > 0 {
          needle = candidate
          matches = candidate_matches
          stripped = true
        }
      }
      None => ()
    }
  }
  if matches.length() == 0 {
    return Err("old_text not found; reread \{@devkit.sanitize_path(raw_path)}")
  }
  let match_lines = [ for m in matches => m.1 ]
  if matches.length() > 1 && !all {
    return Err(
      "\{matches.length()} matches lines=\{describe_match_lines(match_lines)}; add context or replace_all=true",
    )
  }
  let new_content = if all {
    content.replace_all(old=needle, new=new_text)
  } else {
    replace_first(content, needle, new_text)
  }
  Ok((new_content, match_lines, stripped))
}

///|
/// Shared `edit` execute logic. Target-agnostic; only the IO adaptor
/// differs. Uniqueness, prefix stripping, and the freshness gate are
/// business rules that live here.
async fn execute_edit_impl(
  io : &FsIo,
  freshness : @devkit.FreshnessGuard?,
  anchor : @devkit.WorkspaceAnchor?,
  call : @posoco.ToolCall,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let (raw_path, hunks, batched) = extract_edit_args(call.arguments)
  // The resolved path drives IO and the freshness ledger; messages echo the
  // argument as written so the anchor root never leaks into results.
  let path = match anchor {
    Some(anchor) => anchor.resolve(raw_path)
    None => raw_path
  }
  if !io.exists(path) {
    return @posoco.ToolOutcome::ToolReportedError(
      content="edit: not found: \{@devkit.sanitize_path(raw_path)}",
      structured=None,
    )
  }
  match freshness {
    Some(ledger) => {
      let stamp = io.stat(path)
      match ledger.check(path, Some(stamp)) {
        @devkit.Fresh => ()
        verdict =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="edit: refused: '\{@devkit.sanitize_path(raw_path)}' \{verdict.hint()}",
            structured=None,
          )
      }
    }
    None => ()
  }
  let mut content = io.read_text(path)
  let match_lines : Array[Int32] = []
  let mut stripped = false
  for i, hunk in hunks {
    let (old_text, new_text, all) = hunk
    match plan_edit_hunk(content, raw_path, old_text, new_text, all) {
      Ok((next, lines, did_strip)) => {
        content = next
        for line in lines {
          match_lines.push(line)
        }
        stripped = stripped || did_strip
      }
      Err(reason) => {
        let prefix = if batched { "edit: hunk \{i + 1}: " } else { "edit: " }
        return @posoco.ToolOutcome::ToolReportedError(
          content=prefix + reason,
          structured=None,
        )
      }
    }
  }
  io.write_atomic(path, content)
  // The edit changed the stamp: re-record so a follow-up edit of the same
  // file is not rejected as externally modified.
  match freshness {
    Some(ledger) => {
      let stamp = io.stat(path)
      ledger.note_read(path, stamp)
    }
    None => ()
  }
  @posoco.ToolOutcome::Success(
    content=if batched {
      "ok: \{match_lines.length()} matches across \{hunks.length()} hunks"
    } else {
      "ok: \{match_lines.length()} lines=\{describe_match_lines(match_lines)}"
    },
    structured=Some(
      Json::object({
        "count": Json::number(match_lines.length().to_double()),
        "lines": Json::array(
          match_lines.map(fn(line) { Json::number(line.to_double()) }),
        ),
        "stripped_read_prefix": Json::boolean(stripped),
      }),
    ),
  )
}
