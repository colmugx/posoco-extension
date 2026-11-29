///|
/// jsonl_session.js.mbt — JS target implementation.
///
/// node:fs sync APIs bound with `#module` and injected into the inline-JS
/// wrappers as values (pattern follows posoco-ext-workspace fs_port.js.mbt /
/// moonbitlang/x/fs/fs_js.mbt). Unlike Bun.write, writeFileSync does not
/// create parent directories, so every write ensures the store root first.

///|
/// Persistent JSONL-backed session store (bun runtime).
pub(all) struct JsonlSessionStore {
  root_dir : String
  /// The cross-extension event capability this store publishes status on and
  /// observes the ext-llm selection through. Injected by the host
  /// (`system.publisher(owner~)`) or resolved from the process default system
  /// at construction; `None` means "no channel", which keeps every
  /// publication and observation a silent no-op.
  events : @posoco.Events?
  /// Id of the session this store last persisted successfully; the /name
  /// command targets it, so slash consumers need no explicit session id.
  mut current_id : String?
  /// Latest ext-llm selection observed on the event channel; `None` = no
  /// observation, in which case persisted metadata is never decorated.
  mut observed_selection : (String, String?)?
  /// Selection already reflected in the persisted metadata line, so the
  /// append fast path only rewrites line 1 after an observed change.
  mut written_selection : (String, String?)?
  mut observed_selection_v2 : SessionSelectionV2?
  mut written_selection_v2 : SessionSelectionV2?
  mut written_session_id : String?
  priv mut written_stamp : String?
  /// The active manager is read through its neutral control contract.
  selection_control : &@modelmgmt.ModelManagerControl?
  mut selection_revision : Int64
  /// Directory this bucket belongs to, when the store was bound through
  /// `of_project`; recorded in each session's metadata line (see
  /// `session_cwd.mbt`).
  cwd : String?
}

///|
pub fn JsonlSessionStore::JsonlSessionStore(
  root_dir : String,
  /// Host-minted owner-bound capability (`system.publisher(owner~)`). Absent,
  /// the store falls back to the process default system registered before
  /// construction.
  events? : @posoco.Events,
  selection_control~ : &@modelmgmt.ModelManagerControl? = None,
  cwd~ : String? = None,
) -> JsonlSessionStore {
  let events = resolve_session_events(events)
  let store : JsonlSessionStore = {
    root_dir,
    events,
    current_id: None,
    observed_selection: None,
    written_selection: None,
    observed_selection_v2: None,
    written_selection_v2: None,
    written_session_id: None,
    written_stamp: None,
    selection_control,
    selection_revision: 0L,
    cwd,
  }
  store.subscribe_model_selection()
  store
}

///|
fn JsonlSessionStore::lock_write(_self : JsonlSessionStore) -> Unit {
  ()
}

///|
fn JsonlSessionStore::unlock_write(_self : JsonlSessionStore) -> Unit {
  ()
}

///|
#module("node:fs")
extern "js" fn fs_read_text_sync(path : String, encoding : String) -> String = "readFileSync"

///|
#module("node:fs")
extern "js" fn fs_mkdir_sync(path : String, options : Bool) -> Unit = "mkdirSync"

///|
#module("node:fs")
extern "js" fn fs_mkdir_sync(path : String, recursive : Bool) -> Unit = "mkdirSync"

///|
#module("node:fs")
extern "js" fn fs_append_file_sync(path : String, data : String) -> Unit = "appendFileSync"

///|
#module("node:fs")
extern "js" fn fs_unlink_sync(path : String) -> Unit = "unlinkSync"

///|
/// Opaque ok/content results: "" cannot double as a failure sentinel
/// (empty session files are valid content).
#external
priv type JsTextResult

///|
#external
priv type JsWriteResult

///|
extern "js" fn JsTextResult::is_ok(self : Self) -> Bool =
  #| (res) => res.ok

///|
extern "js" fn JsTextResult::content(self : Self) -> String =
  #| (res) => res.content

///|
extern "js" fn JsWriteResult::is_ok(self : Self) -> Bool =
  #| (res) => res.ok

///|
extern "js" fn JsWriteResult::content(self : Self) -> String =
  #| (res) => res.content

///|
extern "js" fn js_read_text_ffi(
  read_text : (String, String) -> String,
  path : String,
  flags : String,
  mode : Int32,
) -> Int32 = "openSync"

///|
#module("node:fs")
extern "js" fn fs_close_sync(fd : Int32) -> Unit = "closeSync"

///|
#module("node:fs")
extern "js" fn fs_write_sync(fd : Int32, text : String) -> Unit = "writeFileSync"

///|
#module("node:fs")
extern "js" fn fs_rename_sync(from : String, to_ : String) -> Unit = "renameSync"

///|
#module("node:fs")
extern "js" fn fs_unlink_sync(path : String) -> Unit = "unlinkSync"

///|
#module("node:fs")
extern "js" fn fs_stat_sync(path : String, options : Bool) -> Json = "statSync"

///|
#external
priv type JsJournalResult

///|
extern "js" fn JsJournalResult::code(self : Self) -> Int32 =
  #| (res) => res.code

///|
extern "js" fn JsJournalResult::text(self : Self) -> String =
  #| (res) => res.text

///|
extern "js" fn js_read_journal(
  read : (String, String) -> String,
  path : String,
) -> JsJournalResult =
  #| (read, path) => {
  #|   try { return { code: 0, text: read(path, "utf8") }; }
  #|   catch (error) { return { code: error?.code === "ENOENT" ? 1 : 2, text: String(error) }; }
  #| }

///|
fn read_journal(path : String) -> String? raise @posoco.SessionError {
  let res = js_read_journal(fs_read_text_sync, path)
  match res.code() {
    0 => Some(res.text())
    1 => None
    _ =>
      raise @posoco.SessionError::Load(
        "jsonl: failed to read " + path + ": " + res.text(),
      )
  }
}

///|
extern "js" fn js_journal_stamp(
  stat : (String, Bool) -> Json,
  path : String,
) -> String =
  #| (stat, path) => {
  #|   try {
  #|     const { ino, size, ctimeNs } = stat(path, { bigint: true });
  #|     return `${ino}:${size}:${ctimeNs}`;
  #|   } catch { return ""; }
  #| }

///|
fn journal_stamp(path : String) -> String? {
  match js_journal_stamp(fs_stat_sync, path) {
    "" => None
    stamp => Some(stamp)
  }
}

///|
extern "js" fn js_ensure_root(
  mkdir : (String, Bool) -> Unit,
  root : String,
) -> String =
  #| (mkdir, root) => {
  #|   try { mkdir(root, { recursive: true }); return ""; }
  #|   catch (error) { return String(error); }
  #| }

///|
fn JsonlSessionStore::ensure_root_dir(
  self : JsonlSessionStore,
) -> Unit raise @posoco.SessionError {
  let error = js_ensure_root(fs_mkdir_sync, self.root_dir)
  if error != "" {
    raise @posoco.SessionError::Save(
      "jsonl: failed to create root " + self.root_dir + ": " + error,
    )
  }
}

///|
extern "js" fn js_replace_journal(
  open : (String, String, Int32) -> Int32,
  close : (Int32) -> Unit,
  write : (Int32, String) -> Unit,
  rename : (String, String) -> Unit,
  unlink : (String) -> Unit,
  path : String,
  text : String,
) -> String =
  #| (open, close, write, rename, unlink, path, text) => {
  #|   const tmp = `${path}.tmp-${process.pid}-${Date.now()}-${Math.random().toString(16).slice(2)}`;
  #|   let owned = false;
  #|   try {
  #|     const fd = open(tmp, "wx", 0o600);
  #|     owned = true;
  #|     try { write(fd, text); } finally { close(fd); }
  #|     rename(tmp, path);
  #|     return "";
  #|   } catch (error) {
  #|     if (owned) {
  #|       try { unlink(tmp); }
  #|       catch (cleanup) { return `${error}; staging cleanup: ${cleanup}`; }
  #|     }
  #|     return String(error);
  #|   }
  #| }

///|
fn replace_journal(
  path : String,
  text : String,
) -> Unit raise @posoco.SessionError {
  let error = js_replace_journal(
    fs_open_sync, fs_close_sync, fs_write_sync, fs_rename_sync, fs_unlink_sync, path,
    text,
  )
  if error != "" {
    raise @posoco.SessionError::Save(
      "jsonl: replace failed for " + path + ": " + error,
    )
  }
}

///|
extern "js" fn js_append_journal(
  append : (String, String) -> Unit,
  path : String,
  text : String,
) -> String =
  #| (append, path, text) => {
  #|   try { append(path, text); return ""; }
  #|   catch (error) { return String(error); }
  #| }

///|
#module("node:fs")
extern "js" fn fs_append_sync(path : String, text : String) -> Unit = "appendFileSync"

///|
fn append_journal(
  path : String,
  data : String,
) -> JsWriteResult =
  #| (appendFile, path, data) => {
  #|   try { appendFile(path, data); return { ok: true, content: "" }; }
  #|   catch (error) { return { ok: false, content: String(error?.message ?? error) }; }
  #| }

///|
extern "js" fn js_unlink_file_ffi(
  unlink_file : (String) -> Unit,
  path : String,
) -> JsWriteResult =
  #| (unlinkFile, path) => {
  #|   try { unlinkFile(path); return { ok: true, content: "" }; }
  #|   catch (error) {
  #|     if (error && error.code === "ENOENT") {
  #|       return { ok: true, content: "" };
  #|     }
  #|     return { ok: false, content: String(error?.message ?? error) };
  #|   }
  #| }

///|
fn js_load_session_path(
  root_dir : String,
  id : String,
) -> String raise @posoco.SessionError {
  match validate_session_id(id) {
    Ok(_) => jsonl_session_path(root_dir, id)
    Err(reason) => raise @posoco.SessionError::Load("jsonl[js]: " + reason)
  }
}

///|
fn js_save_session_path(
  root_dir : String,
  id : String,
) -> String raise @posoco.SessionError {
  match validate_session_id(id) {
    Ok(_) => jsonl_session_path(root_dir, id)
    Err(reason) => raise @posoco.SessionError::Save("jsonl[js]: " + reason)
  }
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn load(
  self,
  id : String,
) -> @posoco.Session raise @posoco.SessionError {
  let path = js_load_session_path(self.root_dir, id)
  if !fs_exists_sync(path) {
    return @posoco.Session::{ messages: [], metadata: Map::from_array([]), }
  }
  let res = js_read_text_ffi(fs_read_text_sync, path)
  if !res.is_ok() {
    raise @posoco.SessionError::Load(
      "jsonl[js]: readFileSync failed for " + path + ": " + res.content(),
    )
  }
  match session_from_jsonl(res.content()) {
    Ok(s) => s
    Err(e) => raise e
  }
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn save(
  self,
  id : String,
  session : @posoco.Session,
) -> Unit raise @posoco.SessionError {
  let error = js_append_journal(fs_append_sync, path, text)
  if error != "" {
    raise @posoco.SessionError::Save(
      "jsonl: failed to append to " + path + ": " + error,
    )
  }
  self.publish_session_status(id)
  self.current_id = Some(id)
  self.mark_selection_written(self.observed_selection)
  self.written_session_id = Some(id)
}

///|
/// A missing file gets a full JSONL write (metadata + messages) so the first
/// append behaves like a save; an existing file only receives the new message
/// lines. A selection change since the last persist is recorded by rewriting
/// only the metadata line; unchanged selections keep the pure-append fast
/// path.
pub impl @posoco.SessionPort for JsonlSessionStore with fn append_messages(
  self,
  id : String,
  from_index : Int32,
  messages : ArrayView[@posoco.Message],
) -> Unit raise @posoco.SessionError {
  let _ = from_index
  self.capture_selection()
  let path = js_save_session_path(self.root_dir, id)
  if !fs_exists_sync(path) {
    let session : @posoco.Session = {
      messages: messages.to_owned(),
      metadata: metadata_with_observed_selection_v2(
        metadata_with_selection(
          metadata_with_cwd(Map::from_array([]), self.cwd),
          self.observed_selection,
        ),
        self.observed_selection_v2,
      ),
    }
    let res = js_write_file_ffi(
      fs_mkdir_sync,
      fs_write_file_sync,
      self.root_dir,
      path,
      session_to_jsonl(session),
    )
    if !res.is_ok() {
      raise @posoco.SessionError::Save(
        "jsonl[js]: write failed for " + path + ": " + res.content(),
      )
    }
    self.publish_session_status(id)
    self.current_id = Some(id)
    self.mark_selection_written(self.observed_selection)
    self.written_session_id = Some(id)
    return
  }
  let mut metadata_written = true
  if self.written_session_id != Some(id) ||
    self.observed_selection != self.written_selection ||
    self.observed_selection_v2 != self.written_selection_v2 {
    metadata_written = self.refresh_metadata_selection(path)
  }
  // Each line is prefixed with \n to terminate the previous line.
  let buf = StringBuilder()
  for msg in messages {
    buf.write_char('\n')
    buf.write_string(message_to_json(msg).stringify())
  }
  let res = js_append_file_ffi(fs_append_file_sync, path, buf.to_string())
  if !res.is_ok() {
    raise @posoco.SessionError::Save(
      "jsonl[js]: appendFile failed for " + path + ": " + res.content(),
    )
  }
  self.publish_session_status(id)
  self.current_id = Some(id)
  if metadata_written {
    self.mark_selection_written(self.observed_selection)
    self.written_session_id = Some(id)
  } else {
    self.written_session_id = None
  }
}

///|
/// Best-effort metadata-line rewrite for the append fast path: records a
/// freshly observed selection without disturbing appended history. I/O
/// failures are swallowed — the next full save heals the file, and the
/// caller marks the selection written only after the append itself succeeds.
fn JsonlSessionStore::refresh_metadata_selection(
  self : JsonlSessionStore,
  path : String,
) -> Bool noraise {
  let res = js_read_text_ffi(fs_read_text_sync, path)
  if !res.is_ok() {
    return false
  }
  let content = res.content()
  let updated_legacy = rewrite_metadata_line(content, self.observed_selection).unwrap_or(
    content,
  )
  let updated = rewrite_metadata_line_v2(
    updated_legacy,
    self.observed_selection_v2,
  ).unwrap_or(updated_legacy)
  if updated != content {
    let write_res = js_write_file_ffi(
      fs_mkdir_sync,
      fs_write_file_sync,
      self.root_dir,
      path,
      updated,
    )
    if !write_res.is_ok() {
      return false
    }
  }
  true
}

///|
/// SessionPort::delete — unlink the session JSONL file (idempotent on ENOENT).
pub impl @posoco.SessionPort for JsonlSessionStore with fn delete(
  self,
  id : String,
) -> Unit raise @posoco.SessionError {
  let path = js_save_session_path(self.root_dir, id)
  let res = js_unlink_file_ffi(fs_unlink_sync, path)
  if !res.is_ok() {
    raise @posoco.SessionError::Save(
      "jsonl[js]: unlink failed for " + path + ": " + res.content(),
    )
  }
  if self.current_id == Some(id) {
    self.current_id = None
  }
  if self.written_session_id == Some(id) {
    self.written_session_id = None
  }
}

///|
/// SessionPort::list — list persisted session headers (newest first by id).
pub impl @posoco.SessionPort for JsonlSessionStore with fn list(
  self,
  limit? : Int32,
) -> Array[@posoco.SessionItem] raise @posoco.SessionError {
  let ids = self.list_ids()
  let max_count = match limit {
    Some(n) if n < 0 => 0
    Some(n) => n
    None => ids.length()
  }
  let items : Array[@posoco.SessionItem] = []
  let mut idx = ids.length() - 1
  while idx >= 0 && items.length() < max_count {
    let id = ids[idx]
    let session = self.load(id)
    items.push({ id, metadata: session.metadata })
    idx = idx - 1
  }
  items
}

///|
pub extend JsonlSessionStore with @posoco.SessionPort::{
  checkpoint,
  save,
  append_messages,
  load,
  truncate,
  delete,
  list,
}
