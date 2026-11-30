///|
fn journal_path(
  root : String,
  id : String,
  write~ : Bool,
) -> String raise @posoco.SessionError {
  match validate_session_id(id) {
    Ok(_) => jsonl_session_path(root, id)
    Err(reason) => {
      let detail = "jsonl: " + reason
      if write {
        raise @posoco.SessionError::Save(detail)
      }
      raise @posoco.SessionError::Load(detail)
    }
  }
}

///|
fn empty_journal() -> @posoco.Session {
  { messages: [], metadata: Map([]), }
}

///|
fn decode_journal(text : String) -> @posoco.Session raise @posoco.SessionError {
  match session_from_jsonl(text) {
    Ok(session) => session
    Err(error) => raise error
  }
}

///|
#warnings("-unused_async")
async fn load_journal(
  path : String,
) -> @posoco.Session raise @posoco.SessionError {
  match journal_kind(path) {
    Missing => return empty_journal()
    Regular => ()
    _ => raise @posoco.SessionError::Load("jsonl: not a journal file " + path)
  }
  match read_journal(path) {
    Some(text) => decode_journal(text)
    None => empty_journal()
  }
}

///|
#warnings("-unused_async")
async fn load_journal_header(
  path : String,
) -> Map[String, Json] raise @posoco.SessionError {
  match journal_kind(path) {
    Missing => Map([])
    Regular => decode_journal(read_journal_header(path).unwrap_or("")).metadata
    _ => raise @posoco.SessionError::Load("jsonl: not a journal file " + path)
  }
}

///|
fn JsonlSessionStore::journal_metadata(
  self : JsonlSessionStore,
  requested : Map[String, Json],
  previous : Map[String, Json],
  selection : (String, String?)?,
  selection_v2 : SessionSelectionV2?,
) -> Map[String, Json] {
  let metadata = requested.copy()
  // A host rename and the last model selection may be newer than the Agent snapshot.
  match previous.get("name") {
    Some(name) => metadata["name"] = name
    None => ()
  }
  for
    key in [
      SESSION_CWD_METADATA_KEY,
      MODEL_SELECTION_METADATA_KEY,
      MODEL_SELECTION_V2_METADATA_KEY,
    ] {
    if !metadata.contains(key) {
      if previous.get(key) is Some(value) {
        metadata[key] = value
      }
    }
  }
  metadata_with_observed_selection_v2(
    metadata_with_selection(metadata_with_cwd(metadata, self.cwd), selection),
    selection_v2,
  )
}

///|
#warnings("-unused_async")
async fn JsonlSessionStore::record_journal_write(
  self : JsonlSessionStore,
  id : String,
  path : String,
  selection : (String, String?)?,
  selection_v2 : SessionSelectionV2?,
) -> Unit noraise {
  // Invalidate the previous stamp before the native stat can suspend.
  self.written_stamp = None
  let stamp = journal_stamp(path)
  self.current_id = Some(id)
  self.written_selection = selection
  self.written_selection_v2 = selection_v2
  self.written_session_id = Some(id)
  self.written_stamp = stamp
  self.publish_session_status(id)
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn load(self, id) {
  load_journal(journal_path(self.root_dir, id, write=false))
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn save(
  self,
  id,
  session,
) {
  let path = journal_path(self.root_dir, id, write=true)
  self.lock_write()
  defer self.unlock_write()
  let previous = load_journal_header(path)
  self.capture_selection()
  let selection = self.observed_selection
  let selection_v2 = self.observed_selection_v2
  let metadata = self.journal_metadata(
    session.metadata,
    previous,
    selection,
    selection_v2,
  )
  self.ensure_root_dir()
  replace_journal(path, session_to_jsonl({ ..session, metadata, }))
  self.record_journal_write(id, path, selection, selection_v2)
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn append_messages(
  self,
  id,
  from_index,
  messages,
) {
  self.checkpoint(id, {
    from_index,
    messages: messages.to_owned(),
    metadata: None,
  })
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn checkpoint(
  self,
  id,
  checkpoint,
) {
  let path = journal_path(self.root_dir, id, write=true)
  self.lock_write()
  defer self.unlock_write()
  self.capture_selection()
  let selection = self.observed_selection
  let selection_v2 = self.observed_selection_v2
  if checkpoint.metadata is None &&
    self.written_session_id == Some(id) &&
    selection == self.written_selection &&
    selection_v2 == self.written_selection_v2 &&
    self.written_stamp is Some(stamp) &&
    journal_stamp(path) == Some(stamp) {
    let buf = StringBuilder()
    for msg in checkpoint.messages {
      buf.write_string(message_to_json(msg).stringify())
      buf.write_char('\n')
    }
    if !checkpoint.messages.is_empty() {
      self.written_stamp = None
      append_journal(path, buf.to_string())
    }
  } else {
    let session = load_journal(path)
    let metadata = self.journal_metadata(
      checkpoint.metadata.unwrap_or(session.metadata),
      session.metadata,
      selection,
      selection_v2,
    )
    for msg in checkpoint.messages {
      session.messages.push(msg)
    }
    self.ensure_root_dir()
    replace_journal(path, session_to_jsonl({ ..session, metadata, }))
  }
  self.record_journal_write(id, path, selection, selection_v2)
}

///|
pub impl @posoco.SessionPort for JsonlSessionStore with fn truncate(
  self,
  id,
  from_index,
) {
  let path = journal_path(self.root_dir, id, write=false) catch {
    error =>
      raise @posoco.SessionError::Load(
        "session_id='\{id}', operation='truncate', cause='\{error}'",
      )
  }
  self.lock_write()
  defer self.unlock_write()
  let session = load_journal(path) catch {
    error =>
      raise @posoco.SessionError::Load(
        "session_id='\{id}', operation='truncate', cause='\{error}'",
      )
  }
  let keep = from_index.clamp(min=0, max=session.messages.length())
  if keep == session.messages.length() && journal_kind(path) is Regular {
    return
  }
  self.ensure_root_dir()
  replace_journal(
    path,
    session_to_jsonl({
      ..session,
      messages: session.messages[:keep].to_owned(),
    }),
  )
  self.written_stamp = None
  self.current_id = Some(id)
  self.publish_session_status(id)
}

///|
pub extend JsonlSessionStore with @posoco.SessionPort::{
  load,
  save,
  checkpoint,
  append_messages,
  truncate,
}
