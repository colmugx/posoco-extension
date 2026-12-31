///|
/// HawDB session persistence uses a session row and ordered message rows.

///|
fn catalog_text_is(value : @hawdb.Value?, expected : String) -> Bool {
  match value {
    Some(@hawdb.Value::Text(actual)) => actual == expected
    _ => false
  }
}

///|
fn ensure_hawdb_table(
  db : @hawdb.Database,
  table : String,
  ddl : String,
  names : Array[String],
  types : Array[String],
) -> Result[Unit, String] {
  let present = match
    db.query_sql(
      "SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = 'public' AND table_name = $1",
      [@hawdb.Value::Text(table)],
    ) {
    Ok(rows) => rows
    Err(error) => return Err(error.describe())
  }
  if present.rows.length() == 0 {
    match db.query_sql(ddl, []) {
      Ok(_) => ()
      Err(error) => return Err(error.describe())
    }
  } else if present.rows.length() != 1 ||
    !catalog_text_is(present.get(0, "table_type"), "BASE TABLE") {
    return Err("invalid HawDB session journal table: " + table)
  }
  let cols = match
    db.query_sql(
      "SELECT column_name, data_type FROM information_schema.columns WHERE table_schema = 'public' AND table_name = $1 ORDER BY ordinal_position",
      [@hawdb.Value::Text(table)],
    ) {
    Ok(rows) => rows
    Err(error) => return Err(error.describe())
  }
  if cols.rows.length() != names.length() {
    return Err("HawDB session journal schema drift: " + table)
  }
  for i in 0..<names.length() {
    if !catalog_text_is(cols.get(i, "column_name"), names[i]) ||
      !catalog_text_is(cols.get(i, "data_type"), types[i]) {
      return Err("HawDB session journal schema drift: " + table)
    }
  }
  let indexes = match
    db.query_sql(
      "SELECT indexname FROM pg_indexes WHERE schemaname = 'public' AND tablename = $1",
      [@hawdb.Value::Text(table)],
    ) {
    Ok(rows) => rows
    Err(error) => return Err(error.describe())
  }
  if indexes.rows.length() != 1 ||
    !catalog_text_is(indexes.get(0, "indexname"), table + "_pkey") {
    return Err("HawDB session journal primary key drift: " + table)
  }
  Ok(())
}

///|
fn ensure_hawdb_schema(db : @hawdb.Database) -> Result[Unit, String] {
  match
    ensure_hawdb_table(
      db,
      "posoco_hawdb_sessions",
      "CREATE TABLE posoco_hawdb_sessions (id TEXT PRIMARY KEY, metadata TEXT, next_seq BIGINT, revision BIGINT)",
      ["id", "metadata", "next_seq", "revision"],
      ["text", "text", "bigint", "bigint"],
    ) {
    Ok(_) => ()
    Err(reason) => return Err(reason)
  }
  ensure_hawdb_table(
    db,
    "posoco_hawdb_messages",
    "CREATE TABLE posoco_hawdb_messages (entry_key TEXT PRIMARY KEY, id TEXT, seq BIGINT, document TEXT)",
    ["entry_key", "id", "seq", "document"],
    ["text", "text", "bigint", "text"],
  )
}

///|
fn ensure_hawdb_receipts(db : @hawdb.Database) -> Result[Unit, String] {
  ensure_hawdb_table(
    db,
    "posoco_hawdb_operations",
    "CREATE TABLE posoco_hawdb_operations (entry_key TEXT PRIMARY KEY, id TEXT, expected_revision BIGINT, payload TEXT, resulting_revision BIGINT)",
    ["entry_key", "id", "expected_revision", "payload", "resulting_revision"],
    ["text", "text", "bigint", "text", "bigint"],
  )
}

///|
pub(all) struct HawdbSessionStore {
  db : @hawdb.Database
  mut current_id : String?
  command_session_id : String?
  cwd : String?
  search_enabled : Bool
}

///|
fn finish_session_open(
  db : @hawdb.Database,
  cwd : String?,
) -> Result[HawdbSessionStore, String] {
  let schema = match ensure_hawdb_schema(db) {
    Ok(_) => ensure_hawdb_receipts(db)
    Err(reason) => Err(reason)
  }
  match schema {
    Ok(_) =>
      Ok({
        db,
        current_id: None,
        command_session_id: None,
        cwd,
        search_enabled: true,
      })
    Err(reason) => {
      db.close()
      Err(reason)
    }
  }
}

///|
pub fn HawdbSessionStore::from_database(
  db : @hawdb.Database,
  cwd~ : String? = None,
) -> Result[HawdbSessionStore, String] {
  let schema = match ensure_hawdb_schema(db) {
    Ok(_) => ensure_hawdb_receipts(db)
    Err(reason) => Err(reason)
  }
  match schema {
    Ok(_) =>
      Ok({
        db,
        current_id: None,
        command_session_id: None,
        cwd,
        search_enabled: true,
      })
    Err(reason) => Err(reason)
  }
}

///|
pub fn HawdbSessionStore::open(
  path : String,
  cwd~ : String? = None,
) -> Result[HawdbSessionStore, String] {
  match @hawdb.open(path) {
    Ok(db) => finish_session_open(db, cwd)
    Err(error) => Err(error.describe())
  }
}

///|
pub fn HawdbSessionStore::open_in_memory(
  cwd~ : String? = None,
) -> Result[HawdbSessionStore, String] {
  match @hawdb.open_in_memory() {
    Ok(db) => finish_session_open(db, cwd)
    Err(error) => Err(error.describe())
  }
}

///|
/// Bind a session's command context without reopening the database. Only the
/// owner returned by `open` should close the shared handle.
pub fn HawdbSessionStore::for_session(
  self : HawdbSessionStore,
  cwd : String,
  session_id : String,
) -> HawdbSessionStore {
  {
    db: self.db,
    current_id: None,
    command_session_id: Some(session_id),
    cwd: Some(cwd),
    search_enabled: self.search_enabled,
  }
}

///|
/// Return a shallow view over the same database with `supports_search` toggled
/// (e.g. `with_search(false)` for subagents that should not mount session_search).
pub fn HawdbSessionStore::with_search(
  self : HawdbSessionStore,
  enabled : Bool,
) -> HawdbSessionStore {
  { ..self, search_enabled: enabled, }
}

///|
pub fn HawdbSessionStore::close(self : HawdbSessionStore) -> Unit {
  self.db.close()
}

///|
pub fn HawdbSessionStore::check_id(id : String) -> Result[Unit, String] {
  if id.is_empty() {
    return Err("session id must not be empty")
  }
  if id == "." || id == ".." {
    return Err("session id must not be a relative path segment")
  }
  if id.contains("/") || id.contains("\\") {
    return Err("session id must not contain path separators")
  }
  Ok(())
}

///|
fn empty_session() -> @posoco.Session {
  { messages: [], metadata: Map([]), }
}

///|
fn metadata_cwd(metadata : Map[String, Json]) -> String? {
  match nonempty_text(metadata.get("posoco.cwd")) {
    Some(value) => Some(value)
    None => nonempty_text(metadata.get("cetas.cwd"))
  }
}

///|
fn hawdb_metadata_with_cwd(
  metadata : Map[String, Json],
  cwd : String?,
) -> Map[String, Json] {
  let path = match cwd {
    Some(value) if !value.is_empty() => value
    _ => return metadata
  }
  let recorded = hawdb_normalize_cwd(path)
  if metadata.get("posoco.cwd") == Some(Json::string(recorded)) &&
    metadata.get("cetas.cwd") == Some(Json::string(recorded)) {
    return metadata
  }
  let updated = metadata.copy()
  updated["posoco.cwd"] = Json::string(recorded)
  updated["cetas.cwd"] = Json::string(recorded)
  updated
}

///|
fn hawdb_normalize_cwd(cwd : String) -> String {
  let normalized = cwd.replace_all(old="\\", new="/")
  let trimmed = normalized.trim_end(chars="/")
  if trimmed.is_empty() {
    "/"
  } else {
    trimmed.to_owned()
  }
}

///|
fn check_session_cwd(
  metadata : Map[String, Json],
  cwd : String?,
) -> Result[Unit, String] {
  match (metadata_cwd(metadata), cwd) {
    (Some(recorded), Some(requested)) if recorded !=
      hawdb_normalize_cwd(requested) =>
      Err("session belongs to another workspace: " + recorded)
    _ => Ok(())
  }
}

///|
fn message_key(id : String, seq : Int64) -> String {
  id.length().to_string() + ":" + id + ":" + seq.to_string()
}

///|
fn read_session_head(
  tx : @hawdb.Transaction,
  id : String,
) -> Result[(Int64, Map[String, Json], Int64)?, String] {
  let rows = match
    tx.query_sql(
      "SELECT next_seq, metadata, revision FROM posoco_hawdb_sessions WHERE id = $1",
      [@hawdb.Value::Text(id)],
    ) {
    Ok(value) => value
    Err(error) => return Err(error.describe())
  }
  if rows.rows.is_empty() {
    return Ok(None)
  }
  if rows.rows.length() != 1 {
    return Err("duplicate session head")
  }
  match
    (rows.get(0, "next_seq"), rows.get(0, "metadata"), rows.get(0, "revision")) {
    (
      Some(@hawdb.Value::Int(next_seq)),
      Some(@hawdb.Value::Text(data)),
      Some(@hawdb.Value::Int(revision)),
    ) if next_seq >= 0L && revision >= 0L =>
      match hawdb_decode_metadata(data) {
        Ok(metadata) => Ok(Some((next_seq, metadata, revision)))
        Err(reason) => Err(reason)
      }
    _ => Err("invalid session head")
  }
}

///|

///|
const HAWDB_SAFE_TX_BYTES : Int32 = 16 * 1024 * 1024

///|
const HAWDB_SAFE_TX_OPS : Int32 = 512

///|
fn read_message_document_by_pk(
  tx : @hawdb.Transaction,
  id : String,
  seq : Int64,
) -> Result[String?, String] {
  let rows = match
    tx.query_sql(
      "SELECT document FROM posoco_hawdb_messages WHERE entry_key = $1",
      [@hawdb.Value::Text(message_key(id, seq))],
    ) {
    Ok(value) => value
    Err(error) => return Err(error.describe())
  }
  if rows.rows.is_empty() {
    return Ok(None)
  }
  if rows.rows.length() != 1 {
    return Err("duplicate session message row")
  }
  match rows.get(0, "document") {
    Some(@hawdb.Value::Text(data)) => Ok(Some(data))
    _ => Err("invalid session message sequence or content")
  }
}

///|
fn has_any_message_row(
  tx : @hawdb.Transaction,
  id : String,
) -> Result[Bool, String] {
  match
    tx.query_sql(
      "SELECT seq FROM posoco_hawdb_messages WHERE id = $1 LIMIT 1",
      [@hawdb.Value::Text(id)],
    ) {
    Ok(rows) => Ok(!rows.rows.is_empty())
    Err(error) => Err(error.describe())
  }
}

///|
fn has_message_row_at_or_after(
  tx : @hawdb.Transaction,
  id : String,
  min_seq : Int64,
) -> Result[Bool, String] {
  match
    tx.query_sql(
      "SELECT seq FROM posoco_hawdb_messages WHERE id = $1 AND seq >= $2 LIMIT 1",
      [@hawdb.Value::Text(id), @hawdb.Value::Int(min_seq)],
    ) {
    Ok(rows) => Ok(!rows.rows.is_empty())
    Err(error) => Err(error.describe())
  }
}

///|
fn read_session_documents_by_pk(
  tx : @hawdb.Transaction,
  id : String,
  expected : Int64,
) -> Result[Array[String], String] {
  let docs : Array[String] = []
  let mut seq = 0L
  while seq < expected {
    match read_message_document_by_pk(tx, id, seq) {
      Ok(Some(data)) => docs.push(data)
      Ok(None) => return Err("session message count mismatch")
      Err(reason) => return Err(reason)
    }
    seq = seq + 1L
  }
  match has_message_row_at_or_after(tx, id, expected) {
    Ok(true) => return Err("session message count mismatch")
    Ok(false) => ()
    Err(reason) => return Err(reason)
  }
  Ok(docs)
}

///|
fn read_session(
  tx : @hawdb.Transaction,
  id : String,
  cwd : String?,
) -> Result[@posoco.Session, String] {
  let head = match read_session_head(tx, id) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  let (expected, metadata) = match head {
    Some((count, metadata, _)) => {
      match check_session_cwd(metadata, cwd) {
        Ok(_) => ()
        Err(reason) => return Err(reason)
      }
      (count, metadata)
    }
    None =>
      match has_any_message_row(tx, id) {
        Ok(true) => return Err("orphan session messages")
        Ok(false) => return Ok(empty_session())
        Err(reason) => return Err(reason)
      }
  }
  let docs = match read_session_documents_by_pk(tx, id, expected) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  let messages : Array[@posoco.Message] = []
  for data in docs {
    match hawdb_decode_message(data) {
      Ok(message) => messages.push(message)
      Err(reason) => return Err(reason)
    }
  }
  Ok({ messages, metadata, })
}

///|
fn clear_session(tx : @hawdb.Transaction, id : String) -> Result[Unit, String] {
  match
    tx.query_sql("DELETE FROM posoco_hawdb_messages WHERE id = $1", [
      @hawdb.Value::Text(id),
    ]) {
    Ok(_) => ()
    Err(error) => return Err(error.describe())
  }
  match
    tx.query_sql("DELETE FROM posoco_hawdb_sessions WHERE id = $1", [
      @hawdb.Value::Text(id),
    ]) {
    Ok(_) => Ok(())
    Err(error) => Err(error.describe())
  }
}

///|
fn write_head(
  tx : @hawdb.Transaction,
  id : String,
  next_seq : Int64,
  metadata : Map[String, Json],
  revision : Int64,
  exists : Bool,
) -> Result[Unit, String] {
  let document = hawdb_encode_metadata(metadata)
  let result = if exists {
    tx.query_sql(
      "UPDATE posoco_hawdb_sessions SET next_seq = $1, metadata = $2, revision = $3 WHERE id = $4",
      [
        @hawdb.Value::Int(next_seq),
        @hawdb.Value::Text(document),
        @hawdb.Value::Int(revision),
        @hawdb.Value::Text(id),
      ],
    )
  } else {
    tx.query_sql(
      "INSERT INTO posoco_hawdb_sessions (id, metadata, next_seq, revision) VALUES ($1, $2, $3, $4)",
      [
        @hawdb.Value::Text(id),
        @hawdb.Value::Text(document),
        @hawdb.Value::Int(next_seq),
        @hawdb.Value::Int(revision),
      ],
    )
  }
  match result {
    Ok(_) => Ok(())
    Err(error) => Err(error.describe())
  }
}

///|
fn insert_messages(
  tx : @hawdb.Transaction,
  id : String,
  from : Int64,
  messages : Array[@posoco.Message],
) -> Result[Unit, String] {
  let mut seq = from
  for message in messages {
    match
      tx.query_sql(
        "INSERT INTO posoco_hawdb_messages (entry_key, id, seq, document) VALUES ($1, $2, $3, $4)",
        [
          @hawdb.Value::Text(message_key(id, seq)),
          @hawdb.Value::Text(id),
          @hawdb.Value::Int(seq),
          @hawdb.Value::Text(hawdb_encode_message(message)),
        ],
      ) {
      Ok(_) => ()
      Err(error) => return Err(error.describe())
    }
    seq = seq + 1L
  }
  Ok(())
}

///|
fn write_session(
  tx : @hawdb.Transaction,
  id : String,
  session : @posoco.Session,
  cwd : String?,
) -> Result[Unit, String] {
  let head = match read_session_head(tx, id) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  let (old_count, revision, has_head) = match head {
    Some((count, metadata, previous)) => {
      match check_session_cwd(metadata, cwd) {
        Ok(_) => ()
        Err(reason) => return Err(reason)
      }
      if previous == 9223372036854775807L {
        return Err("session revision overflow")
      }
      (count, previous + 1L, true)
    }
    None => (0L, 1L, false)
  }
  if !has_head {
    match
      write_head(
        tx,
        id,
        session.messages.length().to_int64(),
        session.metadata,
        revision,
        false,
      ) {
      Ok(_) => ()
      Err(reason) => return Err(reason)
    }
    return insert_messages(tx, id, 0L, session.messages)
  }
  let old_docs = match read_session_documents_by_pk(tx, id, old_count) {
    Ok(docs) => Some(docs)
    Err(_) => None
  }
  match old_docs {
    None => {
      match clear_session(tx, id) {
        Ok(_) => ()
        Err(reason) => return Err(reason)
      }
      match
        write_head(
          tx,
          id,
          session.messages.length().to_int64(),
          session.metadata,
          revision,
          false,
        ) {
        Ok(_) => ()
        Err(reason) => return Err(reason)
      }
      insert_messages(tx, id, 0L, session.messages)
    }
    Some(existing) => {
      let old_len = existing.length()
      let new_len = session.messages.length()
      for i in 0..<new_len {
        let doc = hawdb_encode_message(session.messages[i])
        if i < old_len {
          if existing[i] == doc {
            continue
          }
          match
            tx.query_sql(
              "UPDATE posoco_hawdb_messages SET document = $1 WHERE entry_key = $2",
              [
                @hawdb.Value::Text(doc),
                @hawdb.Value::Text(message_key(id, i.to_int64())),
              ],
            ) {
            Ok(_) => ()
            Err(error) => return Err(error.describe())
          }
        } else {
          match
            tx.query_sql(
              "INSERT INTO posoco_hawdb_messages (entry_key, id, seq, document) VALUES ($1, $2, $3, $4)",
              [
                @hawdb.Value::Text(message_key(id, i.to_int64())),
                @hawdb.Value::Text(id),
                @hawdb.Value::Int(i.to_int64()),
                @hawdb.Value::Text(doc),
              ],
            ) {
            Ok(_) => ()
            Err(error) => return Err(error.describe())
          }
        }
      }
      if old_len > new_len {
        match
          tx.query_sql(
            "DELETE FROM posoco_hawdb_messages WHERE id = $1 AND seq >= $2",
            [@hawdb.Value::Text(id), @hawdb.Value::Int(new_len.to_int64())],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error.describe())
        }
      }
      write_head(tx, id, new_len.to_int64(), session.metadata, revision, true)
    }
  }
}

///|
fn delete_session_rows_chunked(
  db : @hawdb.Database,
  id : String,
) -> Result[Unit, String] {
  while true {
    let keys : Array[String] = []
    let read_res = db.with_read_transaction(fn(tx) {
      match
        tx.query_sql(
          "SELECT entry_key FROM posoco_hawdb_messages WHERE id = $1 LIMIT 32",
          [@hawdb.Value::Text(id)],
        ) {
        Ok(rows) => {
          for i in 0..<rows.rows.length() {
            match rows.get(i, "entry_key") {
              Some(@hawdb.Value::Text(k)) => keys.push(k)
              _ => ()
            }
          }
          Ok(())
        }
        Err(error) => Err(error)
      }
    })
    match read_res {
      Ok(_) => ()
      Err(error) => return Err(error.describe())
    }
    if keys.is_empty() {
      break
    }
    let del_res = db.with_transaction(fn(tx) {
      for k in keys {
        match
          tx.query_sql(
            "DELETE FROM posoco_hawdb_messages WHERE entry_key = $1",
            [@hawdb.Value::Text(k)],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      Ok(())
    })
    match del_res {
      Ok(_) => ()
      Err(error) => return Err(error.describe())
    }
  }
  Ok(())
}

///|
fn save_session_budget_safe(
  db : @hawdb.Database,
  id : String,
  session : @posoco.Session,
  cwd : String?,
  max_tx_bytes~ : Int32 = HAWDB_SAFE_TX_BYTES,
  max_tx_ops~ : Int32 = HAWDB_SAFE_TX_OPS,
) -> Result[Unit, String] {
  let eff_bytes = if max_tx_bytes <= 0 { 1 } else { max_tx_bytes }
  let eff_ops = if max_tx_ops <= 0 { 1 } else { max_tx_ops }
  let new_docs = session.messages.map(hawdb_encode_message)
  let new_len = new_docs.length()
  let meta_bytes = hawdb_encode_metadata(session.metadata).length()

  let mut has_head = false
  let mut old_count = 0L
  let mut prev_rev = 0L
  let mut old_meta : Map[String, Json] = Map([])
  let mut corrupt = false
  let mut old_docs : Array[String] = []

  let snap_res = db.with_read_transaction(fn(tx) {
    match read_session_head(tx, id) {
      Ok(Some((count, metadata, previous))) => {
        match check_session_cwd(metadata, cwd) {
          Ok(_) => ()
          Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
        }
        if previous == 9223372036854775807L {
          return Err(@hawdb.HawdbError::Codec("session revision overflow"))
        }
        has_head = true
        old_count = count
        prev_rev = previous
        old_meta = metadata
        match read_session_documents_by_pk(tx, id, count) {
          Ok(docs) => old_docs = docs
          Err(_) => corrupt = true
        }
        Ok(())
      }
      Ok(None) => Ok(())
      Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
    }
  })
  match snap_res {
    Ok(_) => ()
    Err(error) => return Err(error.describe())
  }
  let revision = if has_head { prev_rev + 1L } else { 1L }
  let old_len = old_docs.length()

  let updates : Array[(Int64, String, Int32)] = []
  let inserts : Array[(Int64, String, Int32)] = []
  let deletes : Array[(Int64, Int32)] = []
  let mut total_bytes = meta_bytes
  if !corrupt {
    for i in 0..<new_len {
      let doc = new_docs[i]
      if i < old_len {
        if old_docs[i] == doc {
          continue
        }
        let w = old_docs[i].length() + doc.length()
        updates.push((i.to_int64(), doc, w))
        total_bytes = total_bytes + w
      } else {
        let w = doc.length()
        inserts.push((i.to_int64(), doc, w))
        total_bytes = total_bytes + w
      }
    }
    let mut del_seq = old_len - 1
    while del_seq >= new_len {
      let w = old_docs[del_seq].length()
      deletes.push((del_seq.to_int64(), w))
      total_bytes = total_bytes + w
      del_seq = del_seq - 1
    }
  }
  let total_ops = updates.length() + inserts.length() + deletes.length()

  // Fast single-transaction path when diff fits comfortably in one HawDB tx.
  if !corrupt && total_bytes <= eff_bytes && total_ops <= eff_ops {
    let tx_res = db.with_transaction(fn(tx) {
      let same_head = match read_session_head(tx, id) {
        Ok(Some((c, _, r))) => has_head && c == old_count && r == prev_rev
        Ok(None) => !has_head
        Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
      }
      if !same_head {
        return match write_session(tx, id, session, cwd) {
          Ok(_) => Ok(())
          Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
        }
      }
      for u in updates {
        let (seq, doc, _) = u
        match
          tx.query_sql(
            "UPDATE posoco_hawdb_messages SET document = $1 WHERE entry_key = $2",
            [@hawdb.Value::Text(doc), @hawdb.Value::Text(message_key(id, seq))],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      for ins in inserts {
        let (seq, doc, _) = ins
        match
          tx.query_sql(
            "INSERT INTO posoco_hawdb_messages (entry_key, id, seq, document) VALUES ($1, $2, $3, $4)",
            [
              @hawdb.Value::Text(message_key(id, seq)),
              @hawdb.Value::Text(id),
              @hawdb.Value::Int(seq),
              @hawdb.Value::Text(doc),
            ],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      if old_len > new_len {
        match
          tx.query_sql(
            "DELETE FROM posoco_hawdb_messages WHERE id = $1 AND seq >= $2",
            [@hawdb.Value::Text(id), @hawdb.Value::Int(new_len.to_int64())],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      match
        write_head(
          tx,
          id,
          new_len.to_int64(),
          session.metadata,
          revision,
          has_head,
        ) {
        Ok(_) => Ok(())
        Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
      }
    })
    return match tx_res {
      Ok(_) => Ok(())
      Err(error) => Err(error.describe())
    }
  }

  // Chunked healing path for corrupt sessions or diffs exceeding safe tx budget.
  if corrupt {
    match delete_session_rows_chunked(db, id) {
      Ok(_) => ()
      Err(reason) => return Err(reason)
    }
    let mut idx = 0
    while idx < new_len {
      let mut batch_bytes = 0
      let mut batch_ops = 0
      let start = idx
      while idx < new_len &&
            (
              batch_ops == 0 ||
              (
                batch_bytes + new_docs[idx].length() <= eff_bytes &&
                batch_ops < eff_ops
              )
            ) {
        batch_bytes = batch_bytes + new_docs[idx].length()
        batch_ops = batch_ops + 1
        idx = idx + 1
      }
      let end = idx
      let batch_res = db.with_transaction(fn(tx) {
        for j in start..<end {
          match
            tx.query_sql(
              "INSERT INTO posoco_hawdb_messages (entry_key, id, seq, document) VALUES ($1, $2, $3, $4)",
              [
                @hawdb.Value::Text(message_key(id, j.to_int64())),
                @hawdb.Value::Text(id),
                @hawdb.Value::Int(j.to_int64()),
                @hawdb.Value::Text(new_docs[j]),
              ],
            ) {
            Ok(_) => ()
            Err(error) => return Err(error)
          }
        }
        Ok(())
      })
      match batch_res {
        Ok(_) => ()
        Err(error) => return Err(error.describe())
      }
    }
    let head_res = db.with_transaction(fn(tx) {
      match
        write_head(
          tx,
          id,
          new_len.to_int64(),
          session.metadata,
          revision,
          has_head,
        ) {
        Ok(_) => Ok(())
        Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
      }
    })
    return match head_res {
      Ok(_) => Ok(())
      Err(error) => Err(error.describe())
    }
  }

  // 1. Apply updates in bounded-byte chunks.
  let mut u_idx = 0
  while u_idx < updates.length() {
    let mut batch_bytes = 0
    let mut batch_ops = 0
    let start = u_idx
    while u_idx < updates.length() &&
          (
            batch_ops == 0 ||
            (batch_bytes + updates[u_idx].2 <= eff_bytes && batch_ops < eff_ops)
          ) {
      batch_bytes = batch_bytes + updates[u_idx].2
      batch_ops = batch_ops + 1
      u_idx = u_idx + 1
    }
    let end = u_idx
    let batch_res = db.with_transaction(fn(tx) {
      for j in start..<end {
        let (seq, doc, _) = updates[j]
        match
          tx.query_sql(
            "UPDATE posoco_hawdb_messages SET document = $1 WHERE entry_key = $2",
            [@hawdb.Value::Text(doc), @hawdb.Value::Text(message_key(id, seq))],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      Ok(())
    })
    match batch_res {
      Ok(_) => ()
      Err(error) => return Err(error.describe())
    }
  }

  // 2. Apply inserts in bounded-byte chunks.
  let mut i_idx = 0
  while i_idx < inserts.length() {
    let mut batch_bytes = 0
    let mut batch_ops = 0
    let start = i_idx
    while i_idx < inserts.length() &&
          (
            batch_ops == 0 ||
            (batch_bytes + inserts[i_idx].2 <= eff_bytes && batch_ops < eff_ops)
          ) {
      batch_bytes = batch_bytes + inserts[i_idx].2
      batch_ops = batch_ops + 1
      i_idx = i_idx + 1
    }
    let end = i_idx
    let batch_res = db.with_transaction(fn(tx) {
      for j in start..<end {
        let (seq, doc, _) = inserts[j]
        match
          tx.query_sql(
            "INSERT INTO posoco_hawdb_messages (entry_key, id, seq, document) VALUES ($1, $2, $3, $4)",
            [
              @hawdb.Value::Text(message_key(id, seq)),
              @hawdb.Value::Text(id),
              @hawdb.Value::Int(seq),
              @hawdb.Value::Text(doc),
            ],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      Ok(())
    })
    match batch_res {
      Ok(_) => ()
      Err(error) => return Err(error.describe())
    }
  }

  // 3. Apply tail deletes from highest seq downward, keeping next_seq valid at each step.
  let mut d_idx = 0
  while d_idx < deletes.length() {
    let mut batch_bytes = 0
    let mut batch_ops = 0
    let start = d_idx
    while d_idx < deletes.length() &&
          (
            batch_ops == 0 ||
            (batch_bytes + deletes[d_idx].1 <= eff_bytes && batch_ops < eff_ops)
          ) {
      batch_bytes = batch_bytes + deletes[d_idx].1
      batch_ops = batch_ops + 1
      d_idx = d_idx + 1
    }
    let end = d_idx
    let next_count = deletes[end - 1].0
    let batch_res = db.with_transaction(fn(tx) {
      for j in start..<end {
        let (seq, _) = deletes[j]
        match
          tx.query_sql(
            "DELETE FROM posoco_hawdb_messages WHERE entry_key = $1",
            [@hawdb.Value::Text(message_key(id, seq))],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      if has_head {
        match write_head(tx, id, next_count, old_meta, prev_rev, true) {
          Ok(_) => Ok(())
          Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
        }
      } else {
        Ok(())
      }
    })
    match batch_res {
      Ok(_) => ()
      Err(error) => return Err(error.describe())
    }
  }

  // 4. Final transaction commits metadata, final count, and incremented revision.
  let final_res = db.with_transaction(fn(tx) {
    match
      write_head(
        tx,
        id,
        new_len.to_int64(),
        session.metadata,
        revision,
        has_head,
      ) {
      Ok(_) => Ok(())
      Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
    }
  })
  match final_res {
    Ok(_) => Ok(())
    Err(error) => Err(error.describe())
  }
}

///|
/// The checkpoint cursor is logical; the storage sequence is independent.
fn append_checkpoint(
  tx : @hawdb.Transaction,
  id : String,
  checkpoint : @posoco.SessionCheckpoint,
  cwd : String?,
) -> Result[Unit, String] {
  let head = match read_session_head(tx, id) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  if head is Some((_, metadata, _)) {
    match check_session_cwd(metadata, cwd) {
      Ok(_) => ()
      Err(reason) => return Err(reason)
    }
  }
  if checkpoint.messages.is_empty() && checkpoint.metadata is None {
    return match head {
      Some(_) => Ok(())
      None =>
        write_head(tx, id, 0L, hawdb_metadata_with_cwd(Map([]), cwd), 1L, false)
    }
  }
  let (start, previous_metadata, revision) = match head {
    Some((count, metadata, revision)) => (count, metadata, revision)
    None => (0L, Map([]), 0L)
  }
  if revision == 9223372036854775807L {
    return Err("session revision overflow")
  }
  let count = checkpoint.messages.length().to_int64()
  let next = start + count
  if next < start {
    return Err("session sequence overflow")
  }
  let metadata = match checkpoint.metadata {
    Some(value) => hawdb_metadata_with_cwd(value, cwd)
    None => hawdb_metadata_with_cwd(previous_metadata, cwd)
  }
  match write_head(tx, id, next, metadata, revision + 1L, head is Some(_)) {
    Ok(_) => ()
    Err(reason) => return Err(reason)
  }
  insert_messages(tx, id, start, checkpoint.messages)
}

///|
fn truncate_session(
  tx : @hawdb.Transaction,
  id : String,
  from_index : Int32,
  cwd : String?,
) -> Result[Unit, String] {
  let head = match read_session_head(tx, id) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  let (count, metadata, revision) = match head {
    Some(value) => value
    None =>
      return write_head(
        tx,
        id,
        0L,
        hawdb_metadata_with_cwd(Map([]), cwd),
        1L,
        false,
      )
  }
  match check_session_cwd(metadata, cwd) {
    Ok(_) => ()
    Err(reason) => return Err(reason)
  }
  let keep = if from_index < 0 {
    0L
  } else if from_index.to_int64() > count {
    count
  } else {
    from_index.to_int64()
  }
  if keep == count {
    return Ok(())
  }
  match
    tx.query_sql(
      "DELETE FROM posoco_hawdb_messages WHERE id = $1 AND seq >= $2",
      [@hawdb.Value::Text(id), @hawdb.Value::Int(keep)],
    ) {
    Ok(_) => ()
    Err(error) => return Err(error.describe())
  }
  if revision == 9223372036854775807L {
    return Err("session revision overflow")
  }
  write_head(tx, id, keep, metadata, revision + 1L, true)
}

///|
pub extend HawdbSessionStore with @posoco.SessionPort::{
  load,
  save,
  append_messages,
  checkpoint,
  truncate,
  fork,
  delete,
  list,
  supports_search,
  search,
  read_range,
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn load(
  self,
  id : String,
) -> @posoco.Session raise @posoco.SessionError {
  match HawdbSessionStore::check_id(id) {
    Ok(_) => ()
    Err(reason) => raise @posoco.SessionError::Load(reason)
  }
  let result = self.db.with_read_transaction(fn(tx) {
    match read_session(tx, id, self.cwd) {
      Ok(session) => Ok(session)
      Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
    }
  })
  match result {
    Ok(session) => session
    Err(error) => raise @posoco.SessionError::Load(error.describe())
  }
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn save(
  self,
  id : String,
  session : @posoco.Session,
) -> Unit raise @posoco.SessionError {
  match HawdbSessionStore::check_id(id) {
    Ok(_) => ()
    Err(reason) => raise @posoco.SessionError::Save(reason)
  }
  let persisted : @posoco.Session = {
    messages: session.messages,
    metadata: hawdb_metadata_with_cwd(session.metadata, self.cwd),
  }
  match save_session_budget_safe(self.db, id, persisted, self.cwd) {
    Ok(_) => self.current_id = Some(id)
    Err(reason) => raise @posoco.SessionError::Save(reason)
  }
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn checkpoint(
  self,
  id : String,
  checkpoint : @posoco.SessionCheckpoint,
) -> Unit raise @posoco.SessionError {
  match HawdbSessionStore::check_id(id) {
    Ok(_) => ()
    Err(reason) => raise @posoco.SessionError::Save(reason)
  }
  let result = self.db.with_transaction(fn(tx) {
    match append_checkpoint(tx, id, checkpoint, self.cwd) {
      Ok(_) => Ok(())
      Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
    }
  })
  match result {
    Ok(_) => self.current_id = Some(id)
    Err(error) => raise @posoco.SessionError::Save(error.describe())
  }
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn append_messages(
  self,
  id : String,
  from_index : Int32,
  messages : ArrayView[@posoco.Message],
) -> Unit raise @posoco.SessionError {
  self.checkpoint(id, {
    from_index,
    messages: messages.to_owned(),
    metadata: None,
  })
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn truncate(
  self,
  id : String,
  from_index : Int32,
) -> Unit raise @posoco.SessionError {
  match HawdbSessionStore::check_id(id) {
    Ok(_) => ()
    Err(reason) => raise @posoco.SessionError::Save(reason)
  }
  let mut has_head = false
  let mut count = 0L
  let mut revision = 0L
  let mut metadata : Map[String, Json] = Map([])
  let tail : Array[(Int64, Int32)] = []
  let mut total_bytes = 0
  let read_res = self.db.with_read_transaction(fn(tx) {
    match read_session_head(tx, id) {
      Ok(Some((c, m, r))) => {
        match check_session_cwd(m, self.cwd) {
          Ok(_) => ()
          Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
        }
        has_head = true
        count = c
        metadata = m
        revision = r
        let keep = if from_index < 0 {
          0L
        } else if from_index.to_int64() > count {
          count
        } else {
          from_index.to_int64()
        }
        if keep < count {
          let mut seq = count - 1L
          while seq >= keep {
            let w = match read_message_document_by_pk(tx, id, seq) {
              Ok(Some(doc)) => doc.length()
              Ok(None) => 0
              Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
            }
            tail.push((seq, w))
            total_bytes = total_bytes + w
            seq = seq - 1L
          }
        }
        Ok(())
      }
      Ok(None) => Ok(())
      Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
    }
  })
  match read_res {
    Ok(_) => ()
    Err(error) => raise @posoco.SessionError::Save(error.describe())
  }
  if !has_head {
    let init_res = self.db.with_transaction(fn(tx) {
      match truncate_session(tx, id, from_index, self.cwd) {
        Ok(_) => Ok(())
        Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
      }
    })
    return match init_res {
      Ok(_) => self.current_id = Some(id)
      Err(error) => raise @posoco.SessionError::Save(error.describe())
    }
  }
  let keep = if from_index < 0 {
    0L
  } else if from_index.to_int64() > count {
    count
  } else {
    from_index.to_int64()
  }
  if keep == count {
    self.current_id = Some(id)
    return
  }
  if revision == 9223372036854775807L {
    raise @posoco.SessionError::Save("session revision overflow")
  }
  if total_bytes <= HAWDB_SAFE_TX_BYTES && tail.length() <= HAWDB_SAFE_TX_OPS {
    let result = self.db.with_transaction(fn(tx) {
      match truncate_session(tx, id, from_index, self.cwd) {
        Ok(_) => Ok(())
        Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
      }
    })
    return match result {
      Ok(_) => self.current_id = Some(id)
      Err(error) => raise @posoco.SessionError::Save(error.describe())
    }
  }
  let mut idx = 0
  while idx < tail.length() {
    let mut batch_bytes = 0
    let mut batch_ops = 0
    let start = idx
    while idx < tail.length() &&
          (
            batch_ops == 0 ||
            (
              batch_bytes + tail[idx].1 <= HAWDB_SAFE_TX_BYTES &&
              batch_ops < HAWDB_SAFE_TX_OPS
            )
          ) {
      batch_bytes = batch_bytes + tail[idx].1
      batch_ops = batch_ops + 1
      idx = idx + 1
    }
    let end = idx
    let next_count = tail[end - 1].0
    let next_rev = if end == tail.length() { revision + 1L } else { revision }
    let batch_res = self.db.with_transaction(fn(tx) {
      for j in start..<end {
        let (seq, _) = tail[j]
        match
          tx.query_sql(
            "DELETE FROM posoco_hawdb_messages WHERE entry_key = $1",
            [@hawdb.Value::Text(message_key(id, seq))],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      match write_head(tx, id, next_count, metadata, next_rev, true) {
        Ok(_) => Ok(())
        Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
      }
    })
    match batch_res {
      Ok(_) => ()
      Err(error) => raise @posoco.SessionError::Save(error.describe())
    }
  }
  self.current_id = Some(id)
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn fork(
  self,
  id : String,
  fork : @posoco.SessionFork,
) -> Unit raise @posoco.SessionError {
  match HawdbSessionStore::check_id(id) {
    Ok(_) => ()
    Err(reason) => raise @posoco.SessionError::Save(reason)
  }
  match HawdbSessionStore::check_id(fork.from_id) {
    Ok(_) => ()
    Err(reason) => raise @posoco.SessionError::Save(reason)
  }
  let merged_meta = hawdb_metadata_with_cwd(fork.metadata, self.cwd).copy()
  if !merged_meta.contains(@posoco.PARENT_THREAD_ID_KEY) {
    merged_meta[@posoco.PARENT_THREAD_ID_KEY] = Json::string(fork.from_id)
  }
  if !merged_meta.contains(@posoco.PARENT_FORK_INDEX_KEY) {
    merged_meta[@posoco.PARENT_FORK_INDEX_KEY] = Json::number(
      fork.at_index.to_double(),
    )
  }
  let persisted : @posoco.Session = {
    messages: fork.messages,
    metadata: merged_meta,
  }
  match save_session_budget_safe(self.db, id, persisted, self.cwd) {
    Ok(_) => self.current_id = Some(id)
    Err(reason) => raise @posoco.SessionError::Save(reason)
  }
}

///|
pub fn HawdbSessionStore::delete_session(
  self : HawdbSessionStore,
  id : String,
) -> Result[Unit, String] {
  match HawdbSessionStore::check_id(id) {
    Ok(_) => ()
    Err(reason) => return Err(reason)
  }
  let mut has_head = false
  let mut count = 0L
  let mut revision = 0L
  let mut metadata : Map[String, Json] = Map([])
  let rows : Array[(Int64, Int32)] = []
  let mut total_bytes = 0
  let read_res = self.db.with_read_transaction(fn(tx) {
    match read_session_head(tx, id) {
      Ok(Some((c, m, r))) => {
        match check_session_cwd(m, self.cwd) {
          Ok(_) => ()
          Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
        }
        has_head = true
        count = c
        metadata = m
        revision = r
        let mut seq = c - 1L
        while seq >= 0L {
          let w = match read_message_document_by_pk(tx, id, seq) {
            Ok(Some(doc)) => doc.length()
            Ok(None) => 0
            Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
          }
          rows.push((seq, w))
          total_bytes = total_bytes + w
          seq = seq - 1L
        }
        Ok(())
      }
      Ok(None) => Ok(())
      Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
    }
  })
  match read_res {
    Ok(_) => ()
    Err(error) => return Err(error.describe())
  }
  if !has_head {
    return Ok(())
  }
  if total_bytes <= HAWDB_SAFE_TX_BYTES && rows.length() <= HAWDB_SAFE_TX_OPS {
    let result = self.db.with_transaction(fn(tx) {
      match clear_session(tx, id) {
        Ok(_) => ()
        Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
      }
      match
        tx.query_sql("DELETE FROM posoco_hawdb_operations WHERE id = $1", [
          @hawdb.Value::Text(id),
        ]) {
        Ok(_) => Ok(())
        Err(error) => Err(error)
      }
    })
    return match result {
      Ok(_) => Ok(())
      Err(error) => Err(error.describe())
    }
  }
  let mut idx = 0
  while idx < rows.length() {
    let mut batch_bytes = 0
    let mut batch_ops = 0
    let start = idx
    while idx < rows.length() &&
          (
            batch_ops == 0 ||
            (
              batch_bytes + rows[idx].1 <= HAWDB_SAFE_TX_BYTES &&
              batch_ops < HAWDB_SAFE_TX_OPS
            )
          ) {
      batch_bytes = batch_bytes + rows[idx].1
      batch_ops = batch_ops + 1
      idx = idx + 1
    }
    let end = idx
    let next_count = rows[end - 1].0
    let batch_res = self.db.with_transaction(fn(tx) {
      for j in start..<end {
        let (seq, _) = rows[j]
        match
          tx.query_sql(
            "DELETE FROM posoco_hawdb_messages WHERE entry_key = $1",
            [@hawdb.Value::Text(message_key(id, seq))],
          ) {
          Ok(_) => ()
          Err(error) => return Err(error)
        }
      }
      if end < rows.length() {
        match write_head(tx, id, next_count, metadata, revision, true) {
          Ok(_) => Ok(())
          Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
        }
      } else {
        Ok(())
      }
    })
    match batch_res {
      Ok(_) => ()
      Err(error) => return Err(error.describe())
    }
  }
  let _ = count
  match delete_session_rows_chunked(self.db, id) {
    Ok(_) => ()
    Err(reason) => return Err(reason)
  }
  let final_res = self.db.with_transaction(fn(tx) {
    match
      tx.query_sql("DELETE FROM posoco_hawdb_sessions WHERE id = $1", [
        @hawdb.Value::Text(id),
      ]) {
      Ok(_) => ()
      Err(error) => return Err(error)
    }
    match
      tx.query_sql("DELETE FROM posoco_hawdb_operations WHERE id = $1", [
        @hawdb.Value::Text(id),
      ]) {
      Ok(_) => Ok(())
      Err(error) => Err(error)
    }
  })
  match final_res {
    Ok(_) => Ok(())
    Err(error) => Err(error.describe())
  }
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn delete(
  self,
  id : String,
) -> Unit raise @posoco.SessionError {
  match self.delete_session(id) {
    Ok(_) => if self.current_id == Some(id) { self.current_id = None }
    Err(reason) => raise @posoco.SessionError::Save(reason)
  }
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn list(
  self,
  limit? : Int32,
) -> Array[@posoco.SessionItem] raise @posoco.SessionError {
  let max_count = match limit {
    Some(n) if n < 0 => 0
    Some(n) => n
    None => 2147483647
  }
  match
    self.db.query_sql(
      "SELECT id, metadata FROM posoco_hawdb_sessions ORDER BY id DESC",
      [],
    ) {
    Ok(rows) => {
      let items : Array[@posoco.SessionItem] = []
      for i in 0..<rows.rows.length() {
        if items.length() >= max_count {
          break
        }
        match (rows.get(i, "id"), rows.get(i, "metadata")) {
          (Some(@hawdb.Value::Text(id)), Some(@hawdb.Value::Text(document))) =>
            match
              (HawdbSessionStore::check_id(id), hawdb_decode_metadata(document)) {
              (Ok(_), Ok(metadata)) =>
                if check_session_cwd(metadata, self.cwd) is Ok(_) {
                  items.push({ id, metadata, })
                }
              (Err(reason), _) | (_, Err(reason)) =>
                raise @posoco.SessionError::Load(reason)
            }
          _ => raise @posoco.SessionError::Load("invalid session catalog row")
        }
      }
      items
    }
    Err(error) => raise @posoco.SessionError::Load(error.describe())
  }
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn supports_search(self) -> Bool {
  self.search_enabled
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn search(
  self,
  query~ : String,
  exclude_session_id? : String,
  top_k? : Int32,
) -> Array[@posoco.SessionSearchHit] raise @posoco.SessionError {
  if !self.search_enabled {
    raise @posoco.SessionError::Unsupported(
      "SessionPort::search is disabled on this HawdbSessionStore",
    )
  }
  let phrase = query.trim().to_lower().to_owned()
  let terms = hawdb_query_terms(phrase)
  if terms.is_empty() {
    return []
  }
  let limit = match top_k {
    Some(n) if n <= 0 => return []
    Some(n) => n
    None => 5
  }
  let sessions = self.list()
  let scored : Array[(Int32, @posoco.SessionSearchHit)] = []
  for item in sessions {
    match exclude_session_id {
      Some(excl) if excl == item.id => continue
      _ => ()
    }
    let mut best_score = 0
    let mut best_seq = 0
    let mut best_snippet = ""
    let scan_res = self.db.with_read_transaction(fn(tx) {
      let count = match read_session_head(tx, item.id) {
        Ok(Some((c, _, _))) => c
        Ok(None) => 0L
        Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
      }
      let mut seq = 0L
      while seq < count {
        match read_message_document_by_pk(tx, item.id, seq) {
          Ok(Some(doc)) =>
            match hawdb_decode_message(doc) {
              Ok(msg) => {
                let plain = hawdb_extract_message_text(msg)
                let score = hawdb_score_text(plain.to_lower(), phrase, terms)
                if score > best_score {
                  best_score = score
                  best_seq = seq.to_int()
                  best_snippet = hawdb_excerpt(plain, 280)
                }
              }
              Err(_) => ()
            }
          Ok(None) => ()
          Err(reason) => return Err(@hawdb.HawdbError::Codec(reason))
        }
        seq = seq + 1L
      }
      Ok(())
    })
    match scan_res {
      Ok(_) => ()
      Err(error) => raise @posoco.SessionError::Load(error.describe())
    }
    if best_score > 0 {
      scored.push(
        (
          best_score,
          {
            session_id: item.id,
            message_index: best_seq,
            snippet: best_snippet,
          },
        ),
      )
    }
  }
  scored.sort_by(fn(a, b) {
    if a.0 != b.0 {
      b.0.compare(a.0)
    } else {
      b.1.session_id.compare(a.1.session_id)
    }
  })
  let out : Array[@posoco.SessionSearchHit] = []
  let max_out = if scored.length() < limit { scored.length() } else { limit }
  for i in 0..<max_out {
    out.push(scored[i].1)
  }
  out
}

///|
pub impl @posoco.SessionPort for HawdbSessionStore with fn read_range(
  self,
  id : String,
  from_index : Int32,
  limit : Int32,
) -> @posoco.SessionSlice raise @posoco.SessionError {
  match HawdbSessionStore::check_id(id) {
    Ok(_) => ()
    Err(reason) => raise @posoco.SessionError::Load(reason)
  }
  let result = self.db.with_read_transaction(fn(tx) {
    match hawdb_read_slice(tx, id, from_index, limit, self.cwd) {
      Ok(slice) => Ok(slice)
      Err(reason) => Err(@hawdb.HawdbError::Codec(reason))
    }
  })
  match result {
    Ok(slice) => slice
    Err(error) => raise @posoco.SessionError::Load(error.describe())
  }
}
