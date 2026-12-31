///|
async test "hawdb: independent native session lifecycle" {
  let store = match HawdbSessionStore::open_in_memory() {
    Ok(value) => value
    Err(error) => fail("open: " + error)
  }
  let empty = store.load("missing") catch {
    error => fail("load empty: \{error}")
  }
  assert_true(empty.messages.is_empty())
  assert_true(empty.metadata.is_empty())

  let first = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text("你好 🌍"),
    @posoco.Content::Image(media_type="image/png", data="aGVsbG8="),
  ])
  let second = @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text("answer")],
    tool_calls=[],
    reasoning=Some(@posoco.Reasoning::{
      content: "thinking",
      raw: Some(
        Json::object({ "reasoning": Json::array([Json::string("raw")]) }),
      ),
    }),
    finish_reason=@posoco.FinishReason::Other("stop"),
  )
  store.save("one", {
    messages: [first],
    metadata: { "name": Json::string("initial") },
  }) catch {
    error => fail("save: \{error}")
  }

  store.checkpoint("one", {
    from_index: 99,
    messages: [second],
    metadata: Some({ "name": Json::string("updated") }),
  }) catch {
    error => fail("checkpoint: \{error}")
  }
  let actual = store.load("one") catch { error => fail("load: \{error}") }
  assert_eq(actual.messages.length(), 2)
  assert_true(actual.messages[0] == first)
  assert_true(actual.messages[1] == second)
  assert_true(actual.metadata.get("name") == Some(Json::string("updated")))

  store.truncate("one", 1) catch {
    error => fail("truncate: \{error}")
  }
  let shortened = store.load("one") catch {
    error => fail("load truncated: \{error}")
  }
  assert_eq(shortened.messages.length(), 1)
  assert_true(shortened.metadata.get("name") == Some(Json::string("updated")))
  store.truncate("one", -2) catch {
    error => fail("truncate negative: \{error}")
  }
  let erased = store.load("one") catch {
    error => fail("load erased: \{error}")
  }
  assert_true(erased.messages.is_empty())
  store.close()
}

///|
async test "hawdb: checkpoint inserts only new message rows" {
  let store = match HawdbSessionStore::open_in_memory() {
    Ok(value) => value
    Err(error) => fail("open: " + error)
  }
  let first = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text("first"),
  ])
  let second = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text("second"),
  ])
  let third = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text("third"),
  ])
  store.save("incremental", { messages: [first], metadata: Map([]), }) catch {
    error => fail("save: \{error}")
  }
  store.checkpoint("incremental", {
    from_index: 100,
    messages: [second, third],
    metadata: None,
  }) catch {
    error => fail("append: \{error}")
  }
  let rows = match
    store.db.query_sql(
      "SELECT seq, document FROM posoco_hawdb_messages WHERE id = $1 ORDER BY seq",
      [@hawdb.Value::Text("incremental")],
    ) {
    Ok(value) => value
    Err(error) => fail("read rows: \{error.describe()}")
  }
  assert_eq(rows.rows.length(), 3)
  for i in 0..<rows.rows.length() {
    match rows.get(i, "seq") {
      Some(@hawdb.Value::Int(index)) => assert_true(index == i.to_int64())
      _ => fail("invalid sequence")
    }
  }
  let initial_record = match rows.get(0, "document") {
    Some(@hawdb.Value::Text(data)) => data
    _ => fail("missing first record")
  }
  assert_true(initial_record.contains("\"kind\":\"user\""))
  let state = store.load("incremental") catch {
    error => fail("load: \{error}")
  }
  assert_eq(state.messages.length(), 3)
  assert_true(state.messages[1] == second)
  assert_true(state.messages[2] == third)
  store.save("incremental", {
    messages: [third],
    metadata: { "replaced": Json::boolean(true) },
  }) catch {
    error => fail("replace: \{error}")
  }
  let replaced = store.load("incremental") catch {
    error => fail("load replaced: \{error}")
  }
  assert_eq(replaced.messages.length(), 1)
  assert_true(replaced.messages[0] == third)
  store.close()
}

///|
async test "hawdb: typed tool outcomes round trip" {
  let variants : Array[@posoco.ToolOutcome] = [
    @posoco.ToolOutcome::Success(
      content="ok",
      structured=Some(Json::object({ "k": Json::number(1) })),
    ),
    @posoco.ToolOutcome::SuccessWithAttachments(
      content="attachment",
      structured=None,
      attachments=[@posoco.Content::Image(media_type="image/png", data="YQ==")],
    ),
    @posoco.ToolOutcome::ToolReportedError(
      content="denied",
      structured=Some(Json::string("payload")),
    ),
    @posoco.ToolOutcome::RuntimeFailure(
      error_category="runtime",
      message="exception",
    ),
    @posoco.ToolOutcome::NotExecuted(
      reason=@posoco.NotExecutedReason::SupersededByMessage,
      original_call_id=@posoco.CallId::unchecked("previous"),
    ),
    @posoco.ToolOutcome::NotExecuted(
      reason=@posoco.NotExecutedReason::SchemaMismatch(
        json_path="$.input",
        expected="string",
        actual="number",
        required=["input"],
      ),
      original_call_id=@posoco.CallId::unchecked("schema-err"),
    ),
    @posoco.ToolOutcome::NotExecuted(
      reason=@posoco.NotExecutedReason::MalformedArguments(
        detail="unexpected EOF at index 1",
        required=["pattern"],
      ),
      original_call_id=@posoco.CallId::unchecked("malformed-err"),
    ),
  ]
  let store = match HawdbSessionStore::open_in_memory() {
    Ok(value) => value
    Err(error) => fail("open: " + error)
  }
  for outcome in variants {
    let message = @posoco.Message::ToolMessage(
      call_id=@posoco.CallId::unchecked("call"),
      tool_name=@posoco.ToolName::unchecked("tool"),
      outcome~,
    )
    store.save("tool", { messages: [message], metadata: Map([]), }) catch {
      error => fail("save: \{error}")
    }
    let restored = store.load("tool") catch { error => fail("load: \{error}") }
    assert_eq(restored.messages.length(), 1)
    assert_true(restored.messages[0] == message)
  }
  store.close()
}

///|
async test "hawdb: native corruption fails closed" {
  let store = match HawdbSessionStore::open_in_memory() {
    Ok(value) => value
    Err(error) => fail("open: " + error)
  }
  let message = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text("keep"),
  ])
  store.save("bad", { messages: [message], metadata: Map([]), }) catch {
    error => fail("save: \{error}")
  }
  match
    store.db.query_sql(
      "UPDATE posoco_hawdb_messages SET document = $1 WHERE id = $2",
      [@hawdb.Value::Text("{broken"), @hawdb.Value::Text("bad")],
    ) {
    Ok(_) => ()
    Err(error) => fail("corrupt fixture: \{error.describe()}")
  }
  try store.load("bad") catch {
    @posoco.SessionError::Load(_) => ()
    error => fail("expected Load, got \{error}")
  } noraise {
    _ => fail("invalid JSON was accepted")
  }
  store.close()
}

///|
async test "hawdb: rollback does not publish partial session" {
  let store = match HawdbSessionStore::open_in_memory() {
    Ok(value) => value
    Err(error) => fail("open: " + error)
  }
  let before = @posoco.Session::{
    messages: [
      @posoco.Message::UserMessage(content=[@posoco.Content::Text("before")]),
    ],
    metadata: { "state": Json::string("committed") },
  }
  store.save("rollback", before) catch {
    error => fail("save: \{error}")
  }
  let failed : Result[Unit, @hawdb.HawdbError] = store.db.with_transaction(fn(
    tx,
  ) {
    let _ = tx.query_sql("DELETE FROM posoco_hawdb_messages WHERE id = $1", [
      @hawdb.Value::Text("rollback"),
    ])
    Err(@hawdb.HawdbError::Codec("rollback"))
  })
  match failed {
    Err(@hawdb.HawdbError::Codec(_)) => ()
    _ => fail("transaction unexpectedly committed")
  }
  let after = store.load("rollback") catch { error => fail("load: \{error}") }
  assert_true(after == before)
  store.close()
}

///|
async test "hawdb: persisted session survives reopen" {
  let path = "./posoco-hawdb-independent-reopen"
  let store = match HawdbSessionStore::open(path) {
    Ok(value) => value
    Err(error) => fail("open: " + error)
  }
  let original = @posoco.Session::{
    messages: [
      @posoco.Message::UserMessage(content=[@posoco.Content::Text("durable")]),
    ],
    metadata: { "name": Json::string("reopen") },
  }
  store.save("durable", original) catch {
    error => fail("save: \{error}")
  }
  store.close()
  let reopened = match HawdbSessionStore::open(path) {
    Ok(value) => value
    Err(error) => fail("reopen: " + error)
  }
  let actual = reopened.load("durable") catch {
    error => fail("load reopened: \{error}")
  }
  assert_true(actual == original)
  reopened.close()
}

///|
async test "hawdb: SessionPort list, delete, search, read_range and with_search" {
  let store = match HawdbSessionStore::open_in_memory(cwd=Some("/proj/a")) {
    Ok(value) => value
    Err(error) => fail("open: " + error)
  }
  assert_true(@posoco.SessionPort::supports_search(store))
  assert_false(@posoco.SessionPort::supports_search(store.with_search(false)))

  store.save("s-1", {
    messages: [
      @posoco.Message::UserMessage(content=[
        @posoco.Content::Text("Fix liquid glass blur radius"),
      ]),
      @posoco.Message::AssistantMessage(
        content=[
          @posoco.Content::Text("Calibrated liquid glass shader specular rim."),
        ],
        tool_calls=[],
        reasoning=None,
        finish_reason=@posoco.FinishReason::Stop,
      ),
      @posoco.Message::UserMessage(content=[
        @posoco.Content::Text("Check sidebar tree sort order"),
      ]),
    ],
    metadata: { "name": Json::string("Glass audit") },
  }) catch {
    error => fail("save s-1: \{error}")
  }
  store.save("s-2", {
    messages: [
      @posoco.Message::UserMessage(content=[
        @posoco.Content::Text("Unrelated billing invoice note"),
      ]),
    ],
    metadata: { "name": Json::string("Billing") },
  }) catch {
    error => fail("save s-2: \{error}")
  }

  let listed = @posoco.SessionPort::list(store) catch {
    error => fail("list: \{error}")
  }
  assert_eq(listed.length(), 2)
  let limited = @posoco.SessionPort::list(store, limit=1) catch {
    error => fail("list limit: \{error}")
  }
  assert_eq(limited.length(), 1)

  let hits = @posoco.SessionPort::search(
    store,
    query="liquid glass specular",
    exclude_session_id="s-2",
    top_k=3,
  ) catch {
    error => fail("search: \{error}")
  }
  assert_eq(hits.length(), 1)
  assert_eq(hits[0].session_id, "s-1")
  assert_eq(hits[0].message_index, 1)
  assert_true(hits[0].snippet.contains("specular"))

  let slice = @posoco.SessionPort::read_range(store, "s-1", 1, 2) catch {
    error => fail("read_range: \{error}")
  }
  assert_eq(slice.total_messages, 3)
  assert_eq(slice.from_index, 1)
  assert_eq(slice.messages.length(), 2)

  @posoco.SessionPort::delete(store, "s-1") catch {
    error => fail("delete: \{error}")
  }
  let after = @posoco.SessionPort::list(store) catch {
    error => fail("list after delete: \{error}")
  }
  assert_eq(after.length(), 1)
  assert_eq(after[0].id, "s-2")
  store.close()
}

///|
async test "hawdb: diff-based save updates middle, appends, truncates, and bumps revision" {
  let store = match HawdbSessionStore::open_in_memory(cwd=Some("/proj/diff")) {
    Ok(value) => value
    Err(error) => fail("open: " + error)
  }
  let m0 = @posoco.Message::UserMessage(content=[@posoco.Content::Text("m0")])
  let m1 = @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text("m1")],
    tool_calls=[],
    reasoning=None,
    finish_reason=@posoco.FinishReason::Stop,
  )
  let m1_updated = @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text("m1-edited")],
    tool_calls=[],
    reasoning=None,
    finish_reason=@posoco.FinishReason::Stop,
  )
  let m2 = @posoco.Message::UserMessage(content=[@posoco.Content::Text("m2")])
  let m3 = @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text("m3")],
    tool_calls=[],
    reasoning=None,
    finish_reason=@posoco.FinishReason::Stop,
  )

  store.save("s-diff", {
    messages: [m0, m1, m2],
    metadata: { "name": Json::string("v1") },
  }) catch {
    error => fail("save v1: \{error}")
  }
  assert_eq(store.revision("s-diff") catch { e => fail("\{e}") }, 1L)

  // Unchanged prefix (m0), updated middle (m1 -> m1_updated), unchanged m2, appended m3.
  store.save("s-diff", {
    messages: [m0, m1_updated, m2, m3],
    metadata: { "name": Json::string("v2") },
  }) catch {
    error => fail("save v2: \{error}")
  }
  assert_eq(store.revision("s-diff") catch { e => fail("\{e}") }, 2L)
  let loaded_v2 = store.load("s-diff") catch { e => fail("load v2: \{e}") }
  assert_eq(loaded_v2.messages.length(), 4)
  assert_eq(loaded_v2.metadata.get("name"), Some(Json::string("v2")))
  match loaded_v2.messages[1] {
    @posoco.Message::AssistantMessage(content=[@posoco.Content::Text(t)], ..) =>
      assert_eq(t, "m1-edited")
    _ => fail("expected updated m1")
  }
  match loaded_v2.messages[3] {
    @posoco.Message::AssistantMessage(content=[@posoco.Content::Text(t)], ..) =>
      assert_eq(t, "m3")
    _ => fail("expected appended m3")
  }

  // Truncate tail via save (4 -> 2).
  store.save("s-diff", {
    messages: [m0, m1_updated],
    metadata: { "name": Json::string("v3") },
  }) catch {
    error => fail("save v3: \{error}")
  }
  assert_eq(store.revision("s-diff") catch { e => fail("\{e}") }, 3L)
  let loaded_v3 = store.load("s-diff") catch { e => fail("load v3: \{e}") }
  assert_eq(loaded_v3.messages.length(), 2)
  assert_eq(loaded_v3.metadata.get("name"), Some(Json::string("v3")))
  match loaded_v3.messages[0] {
    @posoco.Message::UserMessage(content=[@posoco.Content::Text(t)]) =>
      assert_eq(t, "m0")
    _ => fail("expected preserved m0")
  }
  match loaded_v3.messages[1] {
    @posoco.Message::AssistantMessage(content=[@posoco.Content::Text(t)], ..) =>
      assert_eq(t, "m1-edited")
    _ => fail("expected preserved m1-edited")
  }
  store.close()
}

///|
async test "hawdb: load, save, slice, search, and delete work when total session exceeds max_read_result_payload_bytes" {
  let opts : @hawdb.OpenOptions = {
    ..@hawdb.OpenOptions::default(),
    max_read_result_payload_bytes: Some(4096),
  }
  let db = match @hawdb.open_in_memory_with_options(opts) {
    Ok(d) => d
    Err(e) => fail("open_in_memory_with_options: " + e.describe())
  }
  let store = match
    HawdbSessionStore::from_database(db, cwd=Some("/proj/big")) {
    Ok(s) => s
    Err(e) => fail("from_database: " + e)
  }
  let chunk = String::make(1000, 'x')
  let msgs : Array[@posoco.Message] = []
  for i in 0..<10 {
    let text = "msg-" + i.to_string() + "-needle-" + chunk
    msgs.push(
      @posoco.Message::UserMessage(content=[@posoco.Content::Text(text)]),
    )
  }
  store.save("s-big", {
    messages: msgs,
    metadata: { "name": Json::string("Big Session") },
  }) catch {
    e => fail("initial save: \{e}")
  }

  let loaded = store.load("s-big") catch { e => fail("load: \{e}") }
  assert_eq(loaded.messages.length(), 10)

  // Update one row, append one, and re-save under tight 4 KiB read budget.
  let next = msgs.copy()
  next[2] = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text("updated-2-" + chunk),
  ])
  next.push(
    @posoco.Message::UserMessage(content=[
      @posoco.Content::Text("appended-10-" + chunk),
    ]),
  )
  store.save("s-big", {
    messages: next,
    metadata: { "name": Json::string("Big Session v2") },
  }) catch {
    e => fail("update save: \{e}")
  }
  let reloaded = store.load("s-big") catch { e => fail("reload: \{e}") }
  assert_eq(reloaded.messages.length(), 11)

  let slice = @posoco.SessionPort::read_range(store, "s-big", 1, 6) catch {
    e => fail("read_range: \{e}")
  }
  assert_eq(slice.total_messages, 11)
  assert_eq(slice.messages.length(), 6)

  let hits = @posoco.SessionPort::search(store, query="appended-10", top_k=3) catch {
    e => fail("search: \{e}")
  }
  assert_eq(hits.length(), 1)
  assert_eq(hits[0].session_id, "s-big")
  assert_eq(hits[0].message_index, 10)

  // Truncate tail via save.
  store.save("s-big", {
    messages: next[:4].to_owned(),
    metadata: { "name": Json::string("Big Session v3") },
  }) catch {
    e => fail("truncate save: \{e}")
  }
  let truncated = store.load("s-big") catch {
    e => fail("load truncated: \{e}")
  }
  assert_eq(truncated.messages.length(), 4)

  @posoco.SessionPort::delete(store, "s-big") catch {
    e => fail("delete: \{e}")
  }
  let remaining = @posoco.SessionPort::list(store) catch {
    e => fail("list: \{e}")
  }
  assert_eq(remaining.length(), 0)
  store.close()
}
