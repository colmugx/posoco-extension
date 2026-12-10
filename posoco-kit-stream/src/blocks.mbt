///|
/// Block-level Dirty / Frozen incremental tracker for Markdown, Fenced Code,
/// and ```` ```openui ```` Gen UI blocks.
///
/// Closed blocks emit `frozen: true` once and never mutate again, allowing Go
/// renderers (MyGo / Bubble Tea) to cache layout & geometry for the entire
/// historical prefix while only repainting the single trailing dirty block.

///|
#derive(Eq, Debug)
pub(all) enum StreamBlockKind {
  Markdown
  Code(String)
  OpenUI
}

///|
pub extend StreamBlockKind with Eq::{equal, not_equal}

///|
pub extend StreamBlockKind with Debug::{to_repr}

///|
pub fn StreamBlockKind::kind_name(self : StreamBlockKind) -> String {
  match self {
    Markdown => "markdown"
    Code(_) => "code"
    OpenUI => "openui"
  }
}

///|
pub fn StreamBlockKind::lang(self : StreamBlockKind) -> String {
  match self {
    Code(l) => l
    _ => ""
  }
}

///|
pub(all) struct StreamBlockDelta {
  block_id : Int32
  kind : StreamBlockKind
  append : String
  frozen : Bool
  openui_stmts : Array[OpenUIStmt]
}

///|
pub fn StreamBlockDelta::to_json(self : StreamBlockDelta) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("block_id", Json::number(self.block_id.to_double())),
    ("kind", Json::string(self.kind.kind_name())),
    ("frozen", Json::boolean(self.frozen)),
  ])
  let lang = self.kind.lang()
  if !lang.is_empty() {
    m["lang"] = Json::string(lang)
  }
  if !self.append.is_empty() {
    m["append"] = Json::string(self.append)
  }
  if !self.openui_stmts.is_empty() {
    m["openui_stmts"] = Json::array(
      self.openui_stmts.map(fn(s) { s.to_json() }),
    )
  }
  Json::object(m)
}

///|
pub struct BlockTracker {
  priv mut next_block_id : Int32
  priv mut cur_block_id : Int32
  priv mut cur_kind : StreamBlockKind
  priv mut cur_has_content : Bool
  priv mut cur_line_emitted : Bool
  priv mut line_buf : String
  priv mut openui_parser : OpenUIStreamParser?
}

///|
pub fn BlockTracker::new() -> BlockTracker {
  {
    next_block_id: 1,
    cur_block_id: 0,
    cur_kind: Markdown,
    cur_has_content: false,
    cur_line_emitted: false,
    line_buf: "",
    openui_parser: None,
  }
}

///|
fn BlockTracker::start_block(
  self : BlockTracker,
  kind : StreamBlockKind,
) -> Unit {
  self.cur_block_id = self.next_block_id
  self.next_block_id += 1
  self.cur_kind = kind
  self.cur_has_content = false
  self.cur_line_emitted = false
  self.openui_parser = match kind {
    OpenUI => Some(OpenUIStreamParser::new())
    _ => None
  }
}

///|
fn parse_fence_open(line : String) -> StreamBlockKind? {
  let trimmed = line.trim().to_owned()
  if !trimmed.has_prefix("```") {
    return None
  }
  let rest = trimmed[3:].trim().to_owned().to_lower()
  if rest == "openui" || rest == "openui-lang" || rest == "ui" {
    Some(OpenUI)
  } else {
    Some(Code(rest))
  }
}

///|
fn is_fence_close(line : String) -> Bool {
  line.trim().to_owned() == "```"
}

///|
fn push_or_merge_delta(
  out : Array[StreamBlockDelta],
  delta : StreamBlockDelta,
) -> Unit {
  if out.length() > 0 {
    let last = out[out.length() - 1]
    if last.block_id == delta.block_id && last.kind == delta.kind {
      let merged_stmts = last.openui_stmts.copy()
      for st in delta.openui_stmts {
        merged_stmts.push(st)
      }
      out[out.length() - 1] = {
        block_id: last.block_id,
        kind: last.kind,
        append: last.append + delta.append,
        frozen: last.frozen || delta.frozen,
        openui_stmts: merged_stmts,
      }
      return
    }
  }
  out.push(delta)
}

///|
/// Ingest a paced slice of characters and produce block-level dirty/frozen deltas.
/// Note: text inside `Markdown` and `Code` streams immediately for smooth typing,
/// EXCEPT lines starting with backticks which are buffered until `\n` to detect
/// ```` ```openui ```` / ```` ``` ```` fences cleanly without flashing raw backticks.
pub fn BlockTracker::push(
  self : BlockTracker,
  delta : String,
) -> Array[StreamBlockDelta] {
  if delta.is_empty() {
    return []
  }
  let out : Array[StreamBlockDelta] = []
  self.line_buf = self.line_buf + delta

  while !self.line_buf.is_empty() {
    let len = self.line_buf.length()
    let mut nl = -1
    for i in 0..<len {
      if self.line_buf.code_unit_at(i).to_int() == '\n'.to_int() {
        nl = i
        break
      }
    }

    if nl >= 0 {
      let line = self.line_buf[0:nl].to_owned()
      let line_with_nl = self.line_buf[0:nl + 1].to_owned()
      self.line_buf = self.line_buf[nl + 1:len].to_owned()
      if self.cur_line_emitted {
        // The prefix of this line was already streamed out on an earlier tick;
        // finish the line verbatim (preserving `\n`) without misclassifying the
        // trailing newline as a blank-line paragraph separator or fence.
        self.cur_line_emitted = false
        self.cur_has_content = true
        push_or_merge_delta(out, {
          block_id: self.cur_block_id,
          kind: self.cur_kind,
          append: line_with_nl,
          frozen: false,
          openui_stmts: [],
        })
      } else {
        self.handle_complete_line(line, line_with_nl, out)
      }
      continue
    }

    // No newline yet: hold back if we might be typing a fence (` ```... `)
    // or if we are inside an OpenUI block (line-atomic staging!).
    match self.cur_kind {
      OpenUI => break
      Code(_) => {
        if !self.cur_line_emitted {
          let trimmed_start = self.line_buf.trim_start().to_owned()
          if trimmed_start.has_prefix("`") && trimmed_start.length() <= 4 {
            break
          }
        }
        let chunk = self.line_buf
        self.line_buf = ""
        self.cur_has_content = true
        self.cur_line_emitted = true
        push_or_merge_delta(out, {
          block_id: self.cur_block_id,
          kind: self.cur_kind,
          append: chunk,
          frozen: false,
          openui_stmts: [],
        })
      }
      Markdown => {
        if !self.cur_line_emitted {
          let trimmed_start = self.line_buf.trim_start().to_owned()
          if trimmed_start.is_empty() ||
            (trimmed_start.has_prefix("`") && trimmed_start.length() <= 16) {
            break
          }
        }
        let chunk = self.line_buf
        self.line_buf = ""
        self.cur_has_content = true
        self.cur_line_emitted = true
        push_or_merge_delta(out, {
          block_id: self.cur_block_id,
          kind: Markdown,
          append: chunk,
          frozen: false,
          openui_stmts: [],
        })
      }
    }
  }
  out
}

///|
fn BlockTracker::handle_complete_line(
  self : BlockTracker,
  line : String,
  line_with_nl : String,
  out : Array[StreamBlockDelta],
) -> Unit {
  match self.cur_kind {
    OpenUI =>
      if is_fence_close(line) {
        let tail_stmts = match self.openui_parser {
          Some(p) => p.finish()
          None => []
        }
        push_or_merge_delta(out, {
          block_id: self.cur_block_id,
          kind: OpenUI,
          append: "",
          frozen: true,
          openui_stmts: tail_stmts,
        })
        self.start_block(Markdown)
      } else {
        let stmts = match self.openui_parser {
          Some(p) => p.push(line_with_nl)
          None => []
        }
        self.cur_has_content = true
        push_or_merge_delta(out, {
          block_id: self.cur_block_id,
          kind: OpenUI,
          append: line_with_nl,
          frozen: false,
          openui_stmts: stmts,
        })
      }
    Code(_) =>
      if is_fence_close(line) {
        push_or_merge_delta(out, {
          block_id: self.cur_block_id,
          kind: self.cur_kind,
          append: "",
          frozen: true,
          openui_stmts: [],
        })
        self.start_block(Markdown)
      } else {
        self.cur_has_content = true
        push_or_merge_delta(out, {
          block_id: self.cur_block_id,
          kind: self.cur_kind,
          append: line_with_nl,
          frozen: false,
          openui_stmts: [],
        })
      }
    Markdown =>
      match parse_fence_open(line) {
        Some(next_kind) => {
          if self.cur_has_content {
            push_or_merge_delta(out, {
              block_id: self.cur_block_id,
              kind: Markdown,
              append: "",
              frozen: true,
              openui_stmts: [],
            })
          }
          self.start_block(next_kind)
          // Immediately announce the new OpenUI block so the host can reserve
          // its container skeleton without waiting for the second line.
          if next_kind == OpenUI {
            push_or_merge_delta(out, {
              block_id: self.cur_block_id,
              kind: OpenUI,
              append: "",
              frozen: false,
              openui_stmts: [],
            })
          }
        }
        None =>
          if line.trim().is_empty() {
            if self.cur_has_content {
              push_or_merge_delta(out, {
                block_id: self.cur_block_id,
                kind: Markdown,
                append: "",
                frozen: true,
                openui_stmts: [],
              })
              self.start_block(Markdown)
            }
          } else {
            self.cur_has_content = true
            push_or_merge_delta(out, {
              block_id: self.cur_block_id,
              kind: Markdown,
              append: line_with_nl,
              frozen: false,
              openui_stmts: [],
            })
          }
      }
  }
}

///|
/// Freeze the final active block when the stream reaches Idle.
pub fn BlockTracker::finish(self : BlockTracker) -> Array[StreamBlockDelta] {
  let out : Array[StreamBlockDelta] = []
  if !self.line_buf.is_empty() {
    let rem = self.line_buf
    self.line_buf = ""
    if self.cur_line_emitted {
      self.cur_line_emitted = false
      self.cur_has_content = true
      push_or_merge_delta(out, {
        block_id: self.cur_block_id,
        kind: self.cur_kind,
        append: rem,
        frozen: false,
        openui_stmts: [],
      })
    } else {
      self.handle_complete_line(rem, rem, out)
    }
  }
  match self.cur_kind {
    OpenUI => {
      let tail = match self.openui_parser {
        Some(p) => p.finish()
        None => []
      }
      push_or_merge_delta(out, {
        block_id: self.cur_block_id,
        kind: OpenUI,
        append: "",
        frozen: true,
        openui_stmts: tail,
      })
    }
    _ =>
      if self.cur_has_content {
        push_or_merge_delta(out, {
          block_id: self.cur_block_id,
          kind: self.cur_kind,
          append: "",
          frozen: true,
          openui_stmts: [],
        })
      }
  }
  out
}
