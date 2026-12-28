///|
/// ReadTools — file reading tool provider.
///
/// On native, reads via `@fs` with line streaming (lines before `offset` are
/// never materialized). On js (bun), reads via node:fs. On wasm-gc,
/// the tool is not listed and execute raises `RuntimeError::InvocationFailed`.
///
/// `fs` injects a `WorkspaceFs` as the content source: when `Some`, file
/// content (and the existence check) ride the injected implementation —
/// `read_file` is the delegation seam and may return unsaved-buffer state —
/// while the freshness `stat` stays on the target-local filesystem so
/// recorded stamps remain comparable with the local write/edit tools.
/// `None` (the default) is direct target-local IO.
///
/// Output contract: lines are prefixed `<line>|` (1-indexed, no padding),
/// long lines are truncated with a short marker, and reads cut by the
/// line/byte caps end with a compact continuation footer. Successful
/// reads record a `FileStamp` in the injected `FreshnessGuard` (if any) so
/// the write/edit tools can refuse stale modifications.
pub(all) struct ReadTools {
  // Shared read-before-modify ledger; None disables recording (library use).
  freshness : @devkit.FreshnessGuard?
  // Resolves relative paths against the workspace root; None keeps relative
  // paths landing on the process working directory.
  anchor : @devkit.WorkspaceAnchor?
  // Content source for reads; None = target-local direct IO.
  fs : &@workspace.WorkspaceFs?
  // When true, freshness stamps are computed from delegated `fs.read_file`
  // content (for full virtual filesystems like LayerFS) instead of local stat.
  delegated_freshness : Bool
}

///|
/// `freshness` is optional: without it the tool still reads, it just does
/// not participate in freshness tracking.
pub fn ReadTools::ReadTools(
  freshness? : @devkit.FreshnessGuard,
  anchor~ : @devkit.WorkspaceAnchor? = None,
  fs~ : &@workspace.WorkspaceFs? = None,
  delegated_freshness~ : Bool = false,
) -> ReadTools {
  ReadTools::{ freshness, anchor, fs, delegated_freshness, }
}

///|
/// Default max lines per read.
const READ_DEFAULT_LIMIT = 400

///|
/// Max characters per output line before truncation (char-boundary safe).
const READ_LINE_CHAR_CAP = 1200

///|
/// Max formatted bytes per read result before the page is cut.
const READ_BYTE_CAP = 40_000

///|
/// A window of lines plus file totals. `lines` carries normalized text
/// (no newline terminators, trailing `\r` stripped); `total_lines` counts
/// every line in the file so callers can render "N more lines" footers.
priv struct LinePage {
  lines : Array[String]
  total_lines : Int32
  total_bytes : Int64
}

///|
/// File-system IO boundary for the `read` tool.
///
/// `@fs` is native-only, so each target supplies its own adaptor. The shared
/// `execute_read_impl` below talks only to this trait, keeping the business
/// rules (paging, caps, formatting, freshness) in one place.
priv trait FsIo {
  /// Does the file exist? `false` = missing (recoverable); raise = IO error.
  async fn exists(self : Self, path : String) -> Bool raise @posoco.RuntimeError

  /// Stat the file for freshness tracking. Raise = IO error.
  async fn stat(self : Self, path : String) -> @devkit.FileStamp raise @posoco.RuntimeError

  /// Return the 0-based window `[skip, skip+take)` of lines. Adaptors must
  /// count every line in the file (streaming on native) even past the window.
  async fn read_lines(self : Self, path : String, skip : Int32, take : Int32) -> LinePage raise @posoco.RuntimeError

  /// Whole-file base64 payload for image attachments (native reads bytes;
  /// js reads through the host). Raise = IO error.
  async fn read_image_base64(self : Self, path : String) -> String raise @posoco.RuntimeError

  /// Return the last `take` lines of the file (tail window).
  async fn read_last_lines(self : Self, path : String, take : Int32) -> LinePage raise @posoco.RuntimeError
}

///|
/// FsIo adaptor serving file content through an injected `WorkspaceFs`
/// (editor delegation). `read_file` is the delegation seam; `exists` also
/// rides the injected implementation (the production delegate passes it
/// through locally anyway). `stat` stays on the target-local filesystem:
/// `WorkspaceFs` exposes no mtime/size, and freshness stamps must remain
/// comparable with the local write/edit tools.
priv struct DelegatedFsIo {
  fs : &@workspace.WorkspaceFs
  direct : &FsIo
  delegated_freshness : Bool
}

///|
impl FsIo for DelegatedFsIo with fn exists(self, path : String) -> Bool {
  self.fs.exists(path) catch {
    WorkspaceFsError(reason) => raise read_failure("stat", path, reason)
  }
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
impl FsIo for DelegatedFsIo with fn stat(self, path : String) -> @devkit.FileStamp {
  if self.delegated_freshness {
    let text = self.fs.read_file(path) catch {
      WorkspaceFsError(reason) => raise read_failure("stat", path, reason)
    }
    delegated_file_stamp(text)
  } else {
    self.direct.stat(path)
  }
}

///|
/// Whole-text read through the injected fs, then windowed in memory. The
/// delegate owns content fidelity (unsaved buffers included); failures map
/// to the shared `read` stage.
async fn delegated_read_page(
  fs : &@workspace.WorkspaceFs,
  path : String,
) -> LinePage raise @posoco.RuntimeError {
  let text = fs.read_file(path) catch {
    WorkspaceFsError(reason) => raise read_failure("read", path, reason)
  }
  let lines = split_file_lines(text)
  let total_bytes = @utf8.encode(text).length()
  { lines, total_lines: lines.length(), total_bytes: total_bytes.to_int64(), }
}

///|
impl FsIo for DelegatedFsIo with fn read_lines(
  self,
  path : String,
  skip : Int32,
  take : Int32,
) -> LinePage {
  let page = delegated_read_page(self.fs, path)
  let window : Array[String] = []
  for i in 0..<page.total_lines {
    if i >= skip && window.length() < take {
      window.push(page.lines[i])
    }
  }
  {
    lines: window,
    total_lines: page.total_lines,
    total_bytes: page.total_bytes,
  }
}

///|
impl FsIo for DelegatedFsIo with fn read_last_lines(
  self,
  path : String,
  take : Int32,
) -> LinePage {
  let page = delegated_read_page(self.fs, path)
  let take_eff = if take < page.total_lines { take } else { page.total_lines }
  {
    lines: page.lines[page.total_lines - take_eff:].to_owned(),
    total_lines: page.total_lines,
    total_bytes: page.total_bytes,
  }
}

///|
impl FsIo for DelegatedFsIo with fn read_image_base64(self, path : String) -> String {
  self.direct.read_image_base64(path)
}

///|
/// Inline image cap, mirroring the cetas-js attachment limit: larger images
/// bloat both the request and the session JSONL; ask for a crop/downscale.
const READ_IMAGE_MAX_BYTES : Int32 = 5 * 1024 * 1024

///|
/// Image extensions the read tool attaches for vision (`None` = not an
/// image; text paging applies).
fn image_mime(path : String) -> String? {
  let lower = path.to_lower()
  if lower.has_suffix(".png") {
    Some("image/png")
  } else if lower.has_suffix(".jpg") || lower.has_suffix(".jpeg") {
    Some("image/jpeg")
  } else if lower.has_suffix(".gif") {
    Some("image/gif")
  } else if lower.has_suffix(".webp") {
    Some("image/webp")
  } else {
    None
  }
}

///|
/// Shared tool list for the `read` tool. Both native and js ReadTools expose
/// the same tool definition; only the IO adaptor differs per target.
fn shared_list_tools() -> Array[@posoco.ToolDef] {
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("read"),
      description="Read numbered file lines as `line|text`. `offset` is 1-based (negative reads tail); `limit` defaults to 400. Truncated pages report `next=N`. Image files (png/jpg/gif/webp, ≤5 MB) attach inline for vision instead. Records freshness for write/edit.",
      input_schema=Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "path": Json::object({
            "type": Json::string("string"),
            "description": Json::string("File path"),
          }),
          "offset": Json::object({
            "type": Json::string("integer"),
            "description": Json::string(
              "1-based start line; negative reads from file end",
            ),
          }),
          "limit": Json::object({
            "type": Json::string("integer"),
            "description": Json::string("Max lines; default 400"),
          }),
        }),
        "required": Json::array([Json::string("path")]),
      }),
      owner=@posoco.OwnerId::unchecked("posoco_ext_read"),
      policy=@posoco.ExecutionPolicy::Parallel,
      provenance=Some("posoco_ext_read"),
    ),
  ]
}

///|
/// Extract `(path, offset?, limit?)` from ToolCall arguments. Typed errors on
/// wrong types; value validation (nonzero offset, positive limit) happens in
/// `execute_read_impl` so those messages live next to the paging logic.
fn extract_read_args(
  args : Json,
) -> (String, Int32?, Int32?) raise @posoco.RuntimeError {
  match args {
    Object(obj) => {
      let path = match obj.get("path") {
        Some(String(p)) => p
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "read: 'path' must be a string",
          )
        None => raise @posoco.RuntimeError::UnknownTool("read: missing 'path'")
      }
      let offset = match obj.get("offset") {
        Some(Number(n, ..)) => Some(n.to_int())
        Some(Null) | None => None
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "read: 'offset' must be an integer",
          )
      }
      let limit = match obj.get("limit") {
        Some(Number(n, ..)) => Some(n.to_int())
        Some(Null) | None => None
        Some(_) =>
          raise @posoco.RuntimeError::UnknownTool(
            "read: 'limit' must be an integer",
          )
      }
      (path, offset, limit)
    }
    _ =>
      raise @posoco.RuntimeError::UnknownTool(
        "read: arguments must be an object",
      )
  }
}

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
      if head.has_suffix(")") || head.contains("::") {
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
/// Format a `read` failure RuntimeError with sanitized path and the
/// underlying IO cause.
fn read_failure(
  stage : String,
  path : String,
  cause : String,
) -> @posoco.RuntimeError {
  @posoco.RuntimeError::InvocationFailed(
    "read: \{stage} failed for '\{@devkit.sanitize_path(path)}': \{core_cause(cause)}",
  )
}

///|
/// Strip one trailing `\r` left by CRLF line endings.
fn strip_trailing_cr(s : String) -> String {
  if s.length() > 0 && s[s.length() - 1] == '\r' {
    s[:s.length() - 1].to_owned()
  } else {
    s
  }
}

///|
/// Split decoded text into normalized lines: split on `\n`, strip one
/// trailing `\r` per line, drop the phantom empty line produced by a final
/// newline. An empty text yields zero lines. Shared by the whole-file
/// read paths so js and delegated reads agree with the native streaming
/// line counter.
fn split_file_lines(text : String) -> Array[String] {
  let raw = text.split("\n").to_array()
  let has_final_newline = text.length() > 0 && text[text.length() - 1] == '\n'
  let effective = if has_final_newline && raw.length() > 0 {
    raw.length() - 1
  } else {
    raw.length()
  }
  let lines : Array[String] = []
  for i in 0..<effective {
    lines.push(strip_trailing_cr(raw[i].to_owned()))
  }
  lines
}

///|
/// Truncate `s` to at most `cap` characters, cutting at a char boundary.
fn truncate_chars(s : String, cap : Int32) -> String {
  if s.length() <= cap {
    return s
  }
  let out = StringBuilder()
  let mut count = 0
  for c in s {
    if count == cap {
      break
    }
    out.write_char(c)
    count += 1
  }
  out.to_string()
}

///|
/// Render up to `cap_bytes` of compact `n|text` lines.
///
/// Returns the body, the number of lines actually returned, and whether the
/// byte cap cut the page short. Prefixes and truncation markers count
/// toward the byte budget so the result is bounded by
/// `cap_bytes` plus one final line.
fn format_read_page(
  lines : Array[String],
  start_line : Int32,
  cap_bytes : Int32,
) -> (String, Int32, Bool) {
  let out = StringBuilder()
  let mut returned = 0
  let mut bytes = 0
  let mut byte_cut = false
  for i, raw in lines {
    let rendered = if raw.length() > READ_LINE_CHAR_CAP {
      "\{start_line + i}|\{truncate_chars(raw, READ_LINE_CHAR_CAP)}…[cut]"
    } else {
      "\{start_line + i}|\{raw}"
    }
    let line_bytes = @utf8.encode(rendered).length()
    if returned > 0 && bytes + line_bytes > cap_bytes {
      byte_cut = true
      break
    }
    if returned > 0 {
      out.write_char('\n')
    }
    out.write_string(rendered)
    bytes += line_bytes
    returned += 1
  }
  (out.to_string(), returned, byte_cut)
}

///|
/// Shared `read` execute logic. Target-agnostic; only the IO adaptor differs.
/// The resolved `path` is used for filesystem access and freshness keys;
/// model-facing messages and the structured `path` echo the argument as
/// written, so the anchor root never leaks into results.
async fn execute_read_impl(
  io : &FsIo,
  freshness : @devkit.FreshnessGuard?,
  anchor : @devkit.WorkspaceAnchor?,
  call : @posoco.ToolCall,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let (raw_path, offset_opt, limit_opt) = extract_read_args(call.arguments)
  let path = match anchor {
    Some(anchor) => anchor.resolve(raw_path)
    None => raw_path
  }
  match offset_opt {
    Some(0) =>
      raise @posoco.RuntimeError::UnknownTool("read: 'offset' must be nonzero")
    _ => ()
  }
  match limit_opt {
    Some(l) if l <= 0 =>
      raise @posoco.RuntimeError::UnknownTool("read: 'limit' must be > 0")
    _ => ()
  }
  // exists() returns false for a missing file (recoverable → message);
  // it raises RuntimeError only on a genuine IO error (permission, etc).
  if !io.exists(path) {
    return @posoco.ToolOutcome::ToolReportedError(
      content="read: not found: \{@devkit.sanitize_path(raw_path)}",
      structured=None,
    )
  }
  let stamp = io.stat(path)
  // Image files attach whole (base64, size-capped) so vision models can see
  // them; text paging never applies and offset/limit are ignored.
  match image_mime(raw_path) {
    Some(mime) => {
      if stamp.size.to_int() > READ_IMAGE_MAX_BYTES {
        return @posoco.ToolOutcome::ToolReportedError(
          content="read: '\{@devkit.sanitize_path(raw_path)}' is \{stamp.size} bytes; the inline image cap is \{READ_IMAGE_MAX_BYTES} bytes — crop or downscale it first",
          structured=None,
        )
      }
      let data = io.read_image_base64(path)
      match freshness {
        Some(g) => g.note_read(path, stamp)
        None => ()
      }
      return @posoco.ToolOutcome::SuccessWithAttachments(
        content="[image \{@devkit.sanitize_path(raw_path)} — \{mime}, \{stamp.size} bytes, attached for vision]",
        structured=Some(
          Json::object({
            "path": Json::string(raw_path),
            "media_type": Json::string(mime),
            "bytes": Json::number(stamp.size.to_double()),
          }),
        ),
        attachments=[@posoco.Content::Image(media_type=mime, data~)],
      )
    }
    None => ()
  }
  let limit = match limit_opt {
    Some(l) => l
    None => READ_DEFAULT_LIMIT
  }
  let (page, start_line) = match offset_opt {
    None | Some(1) => {
      let p = io.read_lines(path, 0, limit)
      (p, 1)
    }
    Some(n) if n > 1 => {
      let p = io.read_lines(path, n - 1, limit)
      (p, n)
    }
    Some(n) => {
      // Negative offset: the last |n| lines, capped by limit.
      let take = if -n < limit { -n } else { limit }
      let p = io.read_last_lines(path, take)
      let start = p.total_lines - p.lines.length() + 1
      (p, start)
    }
  }
  if page.total_lines == 0 {
    let content = "(empty)"
    match freshness {
      Some(g) => g.note_read(path, stamp)
      None => ()
    }
    return @posoco.ToolOutcome::Success(content~, structured=None)
  }
  if offset_opt is Some(n) && n > 1 && n > page.total_lines {
    return @posoco.ToolOutcome::ToolReportedError(
      content="read: offset \{n} is past the end of the file (\{page.total_lines} lines)",
      structured=None,
    )
  }
  let (body, returned, byte_cut) = format_read_page(
    page.lines,
    start_line,
    READ_BYTE_CAP,
  )
  let end_line = start_line + returned - 1
  let more = page.total_lines - end_line
  let mut content = body
  if byte_cut || more > 0 {
    content = "\{content}\n… +\{more} lines; next=\{end_line + 1}"
  }
  match freshness {
    Some(g) => g.note_read(path, stamp)
    None => ()
  }
  @posoco.ToolOutcome::Success(
    content~,
    structured=Some(
      Json::object({
        "path": Json::string(raw_path),
        "start_line": Json::number(start_line.to_double()),
        "end_line": Json::number(end_line.to_double()),
        "total_lines": Json::number(page.total_lines.to_double()),
        "returned_lines": Json::number(returned.to_double()),
        "truncated": Json::boolean(byte_cut || more > 0),
      }),
    ),
  )
}
