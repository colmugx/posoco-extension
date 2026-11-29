///|
pub extend JsonlSessionStore with @posoco.SessionPort::{
  read_range,
  list,
  delete,
  supports_search,
  search,
}

///|
/// Keep these operations in the same journal namespace as load and save.
fn managed_journal_path(root : String, id : String) -> Result[String, String] {
  if id.contains("\u0000") {
    return Err("session id must not contain a NUL character")
  }
  validate_session_id(id).map(fn(_) { jsonl_session_path(root, id) })
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn read_range(
  self,
  id : String,
  from_index : Int32,
  limit : Int32,
) -> @posoco.SessionSlice raise @posoco.SessionError {
  if id.contains("\u0000") {
    raise @posoco.SessionError::Load(
      "jsonl: session id must not contain a NUL character",
    )
  }
  let session = self.load(id)
  let total = session.messages.length()
  let start = from_index.max(0).min(total)
  let count = limit.max(0).min(total - start)
  {
    total_messages: total,
    from_index: start,
    messages: session.messages[start:start + count].to_owned(),
  }
}

///|
/// Read the first non-empty line, not the transcript. Use the same metadata
/// parser as load, including its empty-file and non-object-header semantics.
pub impl @posoco.SessionPort for JsonlSessionStore with fn list(
  self,
  limit? : Int32,
) -> Array[@posoco.SessionItem] raise @posoco.SessionError {
  let items : Array[@posoco.SessionItem] = []
  let cap = limit.unwrap_or(2147483647)
  if cap <= 0 {
    return items
  }
  for id in self.list_ids() {
    let path = jsonl_session_path(self.root_dir, id)
    guard journal_kind(path) is Regular else { continue }
    guard read_journal_header(path) is Some(header) else { continue }
    let metadata = decode_journal(header).metadata
    items.push({ id, metadata, })
    if items.length() >= cap {
      break
    }
  }
  items
}

///|
/// Companions, directories and other sessions are not part of deletion.
pub impl @posoco.SessionPort for JsonlSessionStore with fn delete(
  self,
  id : String,
) -> Unit raise @posoco.SessionError {
  let path = match managed_journal_path(self.root_dir, id) {
    Ok(path) => path
    Err(reason) => raise @posoco.SessionError::Save("jsonl: " + reason)
  }
  self.lock_write()
  defer self.unlock_write()
  let kind = journal_kind(path) catch {
    e => raise @posoco.SessionError::Save("jsonl: delete: " + e.to_string())
  }
  match kind {
    Missing => ()
    Regular | Link => remove_journal(path)
    Other =>
      raise @posoco.SessionError::Save("jsonl: not a journal file " + path)
  }
  if self.current_id == Some(id) {
    self.current_id = None
  }
  if self.written_session_id == Some(id) {
    self.written_session_id = None
    self.written_stamp = None
  }
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn supports_search(
  _self,
) -> Bool {
  true
}

///|
const MAX_SEARCH_SNIPPET_CHARS : Int32 = 600

///|
/// One hit per matching message, in journal ID then canonical message order.
/// Do not use physical JSONL line offsets: load ignores blank lines and
/// a torn final record, and read_range addresses the loaded transcript.
pub impl @posoco.SessionPort for JsonlSessionStore with fn search(
  self,
  query~ : String,
  exclude_session_id? : String,
  top_k? : Int32,
) -> Array[@posoco.SessionSearchHit] raise @posoco.SessionError {
  let hits : Array[@posoco.SessionSearchHit] = []
  let needle = query.trim().to_lower()
  let cap = top_k.unwrap_or(20)
  if needle.is_empty() || cap <= 0 {
    return hits
  }
  for id in self.list_ids() {
    if exclude_session_id == Some(id) ||
      !(journal_kind(jsonl_session_path(self.root_dir, id)) is Regular) {
      continue
    }
    let session = self.load(id)
    for index, message in session.messages {
      if journal_search_snippet(message, needle) is Some(snippet) {
        hits.push({ session_id: id, message_index: index, snippet, })
        if hits.length() >= cap {
          return hits
        }
      }
    }
  }
  hits
}

///|
/// Recognize the user-shaped memory, context, task, wakeup and compaction
/// records persisted by the core and extensions (no separate role on disk).
fn synthetic_journal_text(text : StringView) -> Bool {
  if text.has_prefix(@posoco.MEMORY_INBOUND_LEAD) ||
    text.has_prefix("[posoco-wakeup ") ||
    text.has_prefix("[posoco-wakeup]") ||
    text.has_prefix("[posoco-task-outcome ") ||
    text.has_prefix(
      "Previous context has been compacted. Here is the summary of the earlier conversation:",
    ) ||
    text.has_prefix(
      "This session continues from a previous conversation that was compacted. Summary of the earlier work:",
    ) {
    return true
  }
  if text.has_prefix("##") {
    let heading = text.exact_view(start=2).trim_start()
    if heading == "Memory" ||
      (
        heading.has_prefix("Memory") &&
        heading.exact_view(start="Memory".length()).iter().next() is Some(c) &&
        c.is_whitespace()
      ) {
      return true
    }
  }
  if text.has_prefix("<") &&
    text.find_by(c => c == '>' || c.is_whitespace()) is Some(end) {
    let tag = text.exact_view(start=1, end~)
    return tag.length() > "-context".length() && tag.has_suffix("-context")
  }
  false
}

///|
fn journal_search_snippet(
  message : @posoco.Message,
  needle : StringView,
) -> String? {
  let content = match message {
    UserMessage(content~) | AssistantMessage(content~, ..) => content
    // System instructions and tool traffic are not conversation text.
    SystemMessage(..) | ToolMessage(..) => return None
  }
  let parts : Array[String] = []
  for block in content {
    // In particular, do not stringify reasoning, calls or image payloads.
    guard block is Text(text) else { continue }
    let text = text.trim()
    if text.is_empty() {
      continue
    }
    if synthetic_journal_text(text) {
      return None
    }
    let folded = text.to_lower()
    if folded.contains("data:") && folded.contains(";base64,") {
      continue
    }
    parts.push(text.to_owned())
  }
  let text = parts.join("\n")
  guard text.to_lower().find(needle) is Some(match_offset) else { return None }
  // String::to_lower folds ASCII only, so its offsets also address the
  // original string. Use character boundaries around the first match.
  let start = text.offset_of_nth_char(-100, end=match_offset).unwrap_or(0)
  let end = text
    .offset_of_nth_char(MAX_SEARCH_SNIPPET_CHARS, start~)
    .unwrap_or(text.length())
  Some(text.exact_view(start~, end~).trim().to_owned())
}
