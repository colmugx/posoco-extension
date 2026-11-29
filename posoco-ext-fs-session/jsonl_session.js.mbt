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
extern "js" fn fs_read_bytes_sync(path : String) -> Bytes = "readFileSync"

///|
#module("node:fs")
extern "js" fn fs_mkdir_sync(path : String, options : Bool) -> Unit = "mkdirSync"

///|
#module("node:fs")
extern "js" fn fs_unlink_sync(path : String) -> Unit = "unlinkSync"

///|
#module("node:fs")
extern "js" fn fs_open_sync(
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
extern "js" fn JsJournalResult::bytes(self : Self) -> Bytes =
  #| (res) => res.bytes

///|
extern "js" fn js_read_journal(
  read : (String) -> Bytes,
  path : String,
) -> JsJournalResult =
  #| (read, path) => {
  #|   try { return { code: 0, bytes: read(path) }; }
  #|   catch (error) { return { code: error?.code === "ENOENT" ? 1 : 2, text: String(error) }; }
  #| }

///|
fn read_journal(path : String) -> String? raise @posoco.SessionError {
  let res = js_read_journal(fs_read_bytes_sync, path)
  match res.code() {
    0 => Some(decode_journal_bytes(path, res.bytes()))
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
) -> Unit raise @posoco.SessionError {
  let error = js_append_journal(fs_append_sync, path, data)
  if error != "" {
    raise @posoco.SessionError::Save(
      "jsonl: failed to append to " + path + ": " + error,
    )
  }
}
