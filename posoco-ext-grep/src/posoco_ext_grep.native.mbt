///|
priv struct NativeGrepSearcher {
  ignores : Array[String]
}

///|
/// Kind of `path`, or None when the stat fails (vanished or unreadable).
async fn grep_file_kind(path : String) -> @fs.FileKind? {
  Some(@fs.kind(path) catch { _ => return None })
}

///|
/// Decoded text of `path`, or None when reading or decoding fails.
async fn grep_file_text(path : String) -> String? {
  let data = @fs.read_binary(path) catch { _ => return None }
  Some(@utf8.decode(data) catch { _ => return None })
}

///|
/// Filter `file_glob` against the base-relative path: a glob containing "/"
/// must match the whole relative path; a bare name pattern (e.g. "*.mbt")
/// matches the basename at any depth (rg --glob parity).
fn file_glob_matches(file_glob : String, rel : String) -> Bool {
  if file_glob.contains("/") {
    return @devkit.glob_match(file_glob, rel)
  }
  let mut last = rel
  let mut start = 0
  match rel.rev_find("/") {
    Some(idx) => {
      start = idx + 1
      last = rel[start:].to_owned()
    }
    None => ()
  }
  @devkit.glob_match(file_glob, last)
}

///|
/// Walk sequentially for deterministic file grouping. The shared collector
/// retains bounded output while continuing to count all matches.
impl GrepSearcher for NativeGrepSearcher with fn search(
  self : NativeGrepSearcher,
  pattern : String,
  base : String,
  file_glob : String,
  case_insensitive : Bool,
  use_regex : Bool,
  mode : GrepOutputMode,
  max_matches : Int32,
  path_mapper : GrepPathMapper,
) -> GrepSearchResult {
  let state = new_grep_search_state(mode, max_matches, path_mapper)
  let match_line = grep_line_matcher(pattern, case_insensitive, use_regex)
  @fs.walk(
    base,
    (dir : String, entries : Array[String]) => {
      for entry in entries {
        let full = if dir == "." { entry } else { "\{dir}/\{entry}" }
        if entry.has_prefix(".") {
          continue
        }
        let rel = @devkit.relative_to_base(base, full)
        if @devkit.matches_ignore(rel, self.ignores) {
          continue
        }
        let kind = grep_file_kind(full)
        if kind is None || kind is Some(@fs.FileKind::Directory) {
          continue
        }
        if file_glob != "" && !file_glob_matches(file_glob, rel) {
          continue
        }
        if is_binary_extension(full) {
          continue
        }
        let content = grep_file_text(full)
        if content is None {
          continue
        }
        let text = content.unwrap()
        if looks_binary(text) {
          continue
        }
        let mut line_num = 0
        for line in text.split("\n") {
          line_num += 1
          if match_line(line) {
            grep_record_match(state, full, line_num, line.to_owned())
          }
        }
      }
    },
    exclude=dir => {
      let rel = @devkit.relative_to_base(base, dir)
      rel != "" &&
      (
        @devkit.has_hidden_segment(rel) ||
        @devkit.matches_ignore(rel, self.ignores)
      )
    },
    max_concurrency=1,
  ) catch {
    _ =>
      raise @posoco.RuntimeError::InvocationFailed(
        "grep: walk failed for '\{@devkit.sanitize_path(base)}'",
      )
  }
  finish_grep_search(state)
}

///|
pub impl @posoco.ToolProvider for GrepTools with fn list_tools(
  _self : GrepTools,
) -> Array[@posoco.ToolDef] {
  shared_list_tools()
}

///|
pub extend GrepTools with @posoco.ToolProvider::{list_tools}

///|
/// Execute the `grep` tool on native. Business logic lives in the shared
/// `execute_grep_impl`; this method only supplies the walk-based searcher.
pub impl @posoco.ToolProvider for GrepTools with fn execute(
  self : GrepTools,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let call : @posoco.ToolCall = {
    call_id: ctx.call_id,
    name: ctx.name,
    arguments: ctx.arguments,
  }
  let searcher : &GrepSearcher = match self.fs {
    Some(wfs) =>
      DelegatedGrepSearcher::{ fs: wfs, ignores: self.ignores, }
      as &GrepSearcher
    None => NativeGrepSearcher::{ ignores: self.ignores, } as &GrepSearcher
  }
  execute_grep_impl(searcher, self.anchor, call)
}
