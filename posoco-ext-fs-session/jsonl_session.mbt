///|
/// jsonl_session.mbt — Native target (Linux/macOS) implementation.

///|
/// Persistent JSONL-backed session store.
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
  priv write_lock : @async.Mutex
  /// The active manager is read through its neutral control contract.
  selection_control : &@modelmgmt.ModelManagerControl?
  mut selection_revision : Int64
  /// Directory this bucket belongs to, when the store was bound through
  /// `of_project`. Persisted into each session's metadata line so a host can
  /// recover the owning project from the transcript alone (the bucket name
  /// only carries a one-way hash).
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
    write_lock: @async.Mutex(),
    selection_control,
    selection_revision: 0L,
    cwd,
  }
  store.subscribe_model_selection()
  store
}

///|
fn xfs_error_detail(error : @xfs.IOError) -> String {
  match error {
    @xfs.IOError::IOError(detail) => detail
  }
}

///|
/// root_dir may be a nested path (e.g. `<home>/.cetas/sessions/--proj--`);
/// @xfs.create_dir is single-level on native, so missing parents are created
/// with the recursive mkdir from moonbitlang/core/async/fs.
async fn JsonlSessionStore::ensure_root_dir(
  self : JsonlSessionStore,
) -> Unit raise @posoco.SessionError {
  if @xfs.path_exists(self.root_dir) {
    let root_is_dir : Bool = @xfs.is_dir(self.root_dir) catch {
      e =>
        raise @posoco.SessionError::Save(
          "jsonl: failed to inspect session root " +
          self.root_dir +
          ": " +
          xfs_error_detail(e),
        )
    }
    if !root_is_dir {
      raise @posoco.SessionError::Save(
        "jsonl: session root is not a directory " + self.root_dir,
      )
    }
  } else {
    @fs.mkdir(self.root_dir, recursive=true) catch {
      e =>
        raise @posoco.SessionError::Save(
          "jsonl: failed to create root " + self.root_dir + ": " + e.to_string(),
        )
    }
  }
}

///|
/// Directory entries of root_dir (native): an empty list when the root does
/// not exist; a non-directory root is a load-side defect.
async fn JsonlSessionStore::raw_dir_entries(
  self : JsonlSessionStore,
) -> Array[String] raise @posoco.SessionError {
  if !@xfs.path_exists(self.root_dir) {
    return []
  }
  let root_is_dir : Bool = @xfs.is_dir(self.root_dir) catch {
    e =>
      raise @posoco.SessionError::Load(
        "jsonl: failed to inspect session root " +
        self.root_dir +
        ": " +
        xfs_error_detail(e),
      )
  }
  if !root_is_dir {
    raise @posoco.SessionError::Load(
      "jsonl: session root is not a directory " + self.root_dir,
    )
  }
  @fs.readdir(self.root_dir, include_hidden=false) catch {
    e =>
      raise @posoco.SessionError::Load(
        "jsonl: failed to list " + self.root_dir + ": " + e.to_string(),
      )
  }
}

///|
async fn JsonlSessionStore::lock_write(
  self : JsonlSessionStore,
) -> Unit noraise {
  self.write_lock.acquire()
}

///|
fn JsonlSessionStore::unlock_write(self : JsonlSessionStore) -> Unit {
  self.write_lock.release()
}

///|
async fn read_journal(path : String) -> String? raise @posoco.SessionError {
  let file = @fs.open(path, mode=ReadOnly) catch {
    @os_error.OsError(NotFound, ..) => return None
    e =>
      raise @posoco.SessionError::Load(
        "jsonl: failed to open " + path + ": " + e.to_string(),
      )
  }
  defer file.close()
  let text = @utf8.decode(file.read_all()[:]) catch {
    e =>
      raise @posoco.SessionError::Load(
        "jsonl: failed to read " + path + ": " + e.to_string(),
      )
  }
  Some(text)
}

///|
pub extend JsonlSessionStore with @posoco.SessionPort::{
  save,
  append_messages,
  load,
  truncate,
  checkpoint,
  delete,
  list,
}

///|
/// SessionPort::delete — remove the session JSONL file from disk.
/// Missing files succeed idempotently; invalid session ids raise SessionError::Save.
pub impl @posoco.SessionPort for JsonlSessionStore with fn delete(
  self,
  id : String,
) -> Unit raise @posoco.SessionError {
  let path = save_session_path(self.root_dir, id)
  if @xfs.path_exists(path) {
    @xfs.remove_file(path) catch {
      e =>
        raise @posoco.SessionError::Save(
          "jsonl: failed to delete " + path + ": " + xfs_error_detail(e),
        )
    }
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
let journal_temp_sequence : Ref[Int32] = Ref(0)

///|
async fn replace_journal(
  path : String,
  text : String,
) -> Unit raise @posoco.SessionError {
  let mut staged : (@fs.File, String)? = None
  defer (match staged {
    Some((file, tmp)) => {
      file.close()
      @fs.remove(tmp, allow_missing=true) catch {
        e =>
          raise @posoco.SessionError::Save(
            "jsonl: staging cleanup failed for " + path + ": " + e.to_string(),
          )
      }
    }
    None => ()
  })
  @async.protect_from_cancel(() => {
    for _ in 0..<128 {
      journal_temp_sequence.val += 1
      let tmp = "\{path}.tmp-\{journal_temp_sequence.val}"
      let file = @fs.open(
        tmp,
        mode=WriteOnly,
        create_mode=CreateNew,
        permission=0o600,
      ) catch {
        @os_error.OsError(AlreadyExists, ..) => continue
        e =>
          raise @posoco.SessionError::Save(
            "jsonl: staging create failed for " + path + ": " + e.to_string(),
          )
      }
      staged = Some((file, tmp))
      break
    }
  }) catch {
    @posoco.SessionError::Save(_) as error => raise error
    error =>
      raise @posoco.SessionError::Save(
        "jsonl: staging create failed for " + path + ": " + error.to_string(),
      )
  }
  guard staged is Some((file, tmp)) else {
    raise @posoco.SessionError::Save(
      "jsonl: staging name collisions for " + path,
    )
  }
  file.write(@utf8.encode(text)[:]) catch {
    e =>
      raise @posoco.SessionError::Save(
        "jsonl: staging write failed for " +
        path +
        ": " +
        @debug.Repr(e).to_string(),
      )
  }
  file.close()
  @async.pause()
  @async.protect_from_cancel(() => {
    @fs.rename(tmp, path, replace=true) catch {
      e =>
        raise @posoco.SessionError::Save(
          "jsonl: replace failed for " + path + ": " + e.to_string(),
        )
    }
    staged = None
  }) catch {
    @posoco.SessionError::Save(_) as error => raise error
    error =>
      raise @posoco.SessionError::Save(
        "jsonl: replace failed for " + path + ": " + error.to_string(),
      )
  }
}

///|
async fn append_journal(
  path : String,
  text : String,
) -> Unit raise @posoco.SessionError {
  let file = @fs.open(
    path,
    mode=WriteOnly,
    append=true,
    create_mode=OpenExisting,
  ) catch {
    e =>
      raise @posoco.SessionError::Save(
        "jsonl: failed to open for append " + path + ": " + e.to_string(),
      )
  }
  defer file.close()
  file.write(@utf8.encode(text)[:]) catch {
    e =>
      raise @posoco.SessionError::Save(
        "jsonl: failed to append to " + path + ": " + @debug.Repr(e).to_string(),
      )
  }
}
