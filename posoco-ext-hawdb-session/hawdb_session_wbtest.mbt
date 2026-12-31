///|
async test "hawdb: chunked save_session_budget_safe heals large diffs across multiple transactions" {
  let store = match HawdbSessionStore::open_in_memory(cwd=Some("/proj/chunk")) {
    Ok(s) => s
    Err(e) => fail("open: " + e)
  }
  let big = String::make(800, 'a')
  let big2 = String::make(800, 'b')
  let initial : Array[@posoco.Message] = []
  for i in 0..<8 {
    initial.push(
      @posoco.Message::UserMessage(content=[
        @posoco.Content::Text("init-" + i.to_string() + "-" + big),
      ]),
    )
  }
  match
    save_session_budget_safe(
      store.db,
      "s-chunk",
      { messages: initial, metadata: { "name": Json::string("c1") }, },
      Some("/proj/chunk"),
      max_tx_bytes=2048,
      max_tx_ops=2,
    ) {
    Ok(_) => ()
    Err(e) => fail("chunked initial save: " + e)
  }
  assert_eq(store.revision("s-chunk") catch { e => fail("\{e}") }, 1L)

  // Update all 8 rows and append 2 rows across multiple transactions.
  let updated : Array[@posoco.Message] = []
  for i in 0..<10 {
    updated.push(
      @posoco.Message::UserMessage(content=[
        @posoco.Content::Text("upd-" + i.to_string() + "-" + big2),
      ]),
    )
  }
  match
    save_session_budget_safe(
      store.db,
      "s-chunk",
      { messages: updated, metadata: { "name": Json::string("c2") }, },
      Some("/proj/chunk"),
      max_tx_bytes=2048,
      max_tx_ops=2,
    ) {
    Ok(_) => ()
    Err(e) => fail("chunked update save: " + e)
  }
  assert_eq(store.revision("s-chunk") catch { e => fail("\{e}") }, 2L)
  let loaded2 = store.load("s-chunk") catch { e => fail("load c2: \{e}") }
  assert_eq(loaded2.messages.length(), 10)
  match loaded2.messages[9] {
    @posoco.Message::UserMessage(content=[@posoco.Content::Text(t)]) =>
      assert_true(t.has_prefix("upd-9-"))
    _ => fail("expected upd-9")
  }

  // Truncate from 10 down to 3 across multiple delete transactions.
  match
    save_session_budget_safe(
      store.db,
      "s-chunk",
      {
        messages: updated[:3].to_owned(),
        metadata: { "name": Json::string("c3") },
      },
      Some("/proj/chunk"),
      max_tx_bytes=1200,
      max_tx_ops=2,
    ) {
    Ok(_) => ()
    Err(e) => fail("chunked truncate save: " + e)
  }
  assert_eq(store.revision("s-chunk") catch { e => fail("\{e}") }, 3L)
  let loaded3 = store.load("s-chunk") catch { e => fail("load c3: \{e}") }
  assert_eq(loaded3.messages.length(), 3)
  assert_eq(loaded3.metadata.get("name"), Some(Json::string("c3")))
  store.close()
}
