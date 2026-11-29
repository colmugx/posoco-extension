///|
fn checkpoint_user(text : String) -> @posoco.Message {
  UserMessage(content=[Text(text)])
}

///|
async test "checkpoint atomically replaces metadata and preserves the canonical tail" {
  let root = @fs.tmpdir(prefix="fs-session-checkpoint-")
  defer @fs.remove(root, recursive=true)
  let store = JsonlSessionStore(root, cwd=Some("/project"))
  store.save("s", {
    messages: [checkpoint_user("old")],
    metadata: Map([("stale", Json::boolean(true))]),
  })
  store.set_session_name("s", "Renamed")
  store.checkpoint("s", {
    from_index: 1,
    messages: [checkpoint_user("续写")],
    metadata: Some(Map([("posoco.title", Json::string("first prompt"))])),
  })
  let reader = JsonlSessionStore(root)
  let session = reader.load("s")
  assert_true(
    session.messages == [checkpoint_user("old"), checkpoint_user("续写")],
  )
  assert_eq(session.metadata.get("name"), Some(Json::string("Renamed")))
  assert_eq(
    session.metadata.get(SESSION_CWD_METADATA_KEY),
    Some(Json::string("/project")),
  )
  assert_false(session.metadata.contains("stale"))
  reader.checkpoint("s", {
    from_index: 2,
    messages: [],
    metadata: Some(Map([])),
  })
  let cleared = store.load("s")
  assert_true(cleared.messages == session.messages)
  assert_false(cleared.metadata.contains("posoco.title"))
  assert_eq(cleared.metadata.get("name"), Some(Json::string("Renamed")))
}

///|
async test "checkpoint recovers torn and unterminated journals without appending behind corruption" {
  let root = @fs.tmpdir(prefix="fs-session-checkpoint-tail-")
  defer @fs.remove(root, recursive=true)
  let store = JsonlSessionStore(root)
  let session : @posoco.Session = {
    messages: [checkpoint_user("old")],
    metadata: Map([]),
  }
  let path = jsonl_session_path(root, "s")
  let clean = session_to_jsonl(session)
  for data in [clean[:clean.length() - 1].to_owned(), clean + "{torn"] {
    @xfs.write_string_to_file(path, data)
    store.checkpoint("s", {
      from_index: 1,
      messages: [checkpoint_user("new")],
      metadata: None,
    })
    assert_true(
      JsonlSessionStore(root).load("s").messages ==
      [checkpoint_user("old"), checkpoint_user("new")],
    )
  }
  @xfs.write_bytes_to_file(
    path,
    @utf8.encode(clean + "{\"text\":\"") + b"\xe4\xb8",
  )
  store.checkpoint("s", {
    from_index: 1,
    messages: [checkpoint_user("recovered")],
    metadata: None,
  })
  assert_eq(store.load("s").messages, [
    checkpoint_user("old"),
    checkpoint_user("recovered"),
  ])
  let corrupt = clean + "{broken\n"
  @xfs.write_string_to_file(path, corrupt)
  let result : Result[Unit, @posoco.SessionError] = Ok(
    store.checkpoint("s", {
      from_index: 1,
      messages: [checkpoint_user("refused")],
      metadata: None,
    }),
  ) catch {
    e => Err(e)
  }
  guard result is Err(@posoco.SessionError::Load(_)) else {
    fail("expected corrupt journal error")
  }
  assert_eq(@xfs.read_file_to_string(path), corrupt)
}

///|
async test "failed atomic replacement cleans staging files" {
  let root = @fs.tmpdir(prefix="fs-session-checkpoint-replace-")
  defer @fs.remove(root, recursive=true)
  let path = jsonl_session_path(root, "blocked")
  @fs.mkdir(path)
  let result : Result[Unit, @posoco.SessionError] = Ok(
    replace_journal(path, "{}\n"),
  ) catch {
    e => Err(e)
  }
  guard result is Err(@posoco.SessionError::Save(error)) else {
    fail("expected a replacement error")
  }
  assert_true(error.contains("replace failed"))
  assert_eq(@fs.readdir(root), ["blocked.jsonl"])
  @fs.remove(path)
  let store = JsonlSessionStore(root)
  store.checkpoint("blocked", {
    from_index: 0,
    messages: [checkpoint_user("retry")],
    metadata: Some(Map([])),
  })
  assert_true(
    JsonlSessionStore(root).load("blocked").messages ==
    [checkpoint_user("retry")],
  )
}
