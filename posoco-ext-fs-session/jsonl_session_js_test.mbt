///|
#module("node:fs")
extern "js" fn js_test_mkdtemp(path : String) -> String = "mkdtempSync"

///|
#module("node:os")
extern "js" fn js_test_tmpdir() -> String = "tmpdir"

///|
#module("node:fs")
extern "js" fn js_test_rm(path : String, recursive : Bool) -> Unit = "rmSync"

///|
extern "js" fn js_test_rm_tree(
  rm : (String, Bool) -> Unit,
  path : String,
) -> Unit =
  #| (rm, path) => rm(path, { recursive: true })

///|
priv struct StatusCapture {
  events : Array[@kit_events.StatusOp]
}

///|
fn StatusCapture::StatusCapture() -> StatusCapture {
  { events: [], }
}

///|
/// One test's status channel: a fresh event system that captures the closed
/// `StatusChanged` operations plus the owner-bound capability the store
/// publishes through (the pair assembly mints per extension).
struct StatusChannel {
  store : @posoco.Events
}

///|
fn capture_status_system(capture : StatusCapture) -> StatusChannel {
  let system = @posoco.EventSystem()
  match
    system.subscribe(fn(envelope) {
      match @kit_events.status_changed_of(envelope) {
        Some(op) => capture.events.push(op)
        None => ()
      }
    }) {
    Ok(_) => ()
    Err(_) => abort("subscribe on a fresh EventSystem failed")
  }
  let store = match system.publisher(owner="posoco_ext_fs_session") {
    Ok(store) => store
    Err(_) => abort("publisher on a fresh EventSystem failed")
  }
  { store, }
}

///|
/// One test's selection channel: a fresh system, the capability ext-llm's
/// router publishes `ModelSelection` through, and the store's own capability.
struct SelectionChannel {
  publisher : @posoco.Events
  store : @posoco.Events
}

///|
fn selection_system() -> SelectionChannel {
  let system = @posoco.EventSystem()
  let publisher = match system.publisher(owner="posoco_ext_llm") {
    Ok(publisher) => publisher
    Err(_) => abort("publisher on a fresh EventSystem failed")
  }
  let store = match system.publisher(owner="posoco_ext_fs_session") {
    Ok(store) => store
    Err(_) => abort("publisher on a fresh EventSystem failed")
  }
  { publisher, store, }
}

///|
async test "io[js]: save and append publish the session status register" {
  let root = js_test_mkdtemp(js_test_tmpdir() + "/posoco-fs-session-js-status-")
  defer js_test_rm_tree(js_test_rm, root)
  let capture = StatusCapture::StatusCapture()
  let channel = capture_status_system(capture)
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(
    root,
    events=channel.store,
  )
  let msgs : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("hello")]),
  ]
  store.save("sess_s", @posoco.Session::{
    messages: [],
    metadata: Map::from_array([]),
  }) catch {
    e => fail("save failed: \{e}")
  }
  store.append_messages("sess_a", 0, msgs[:]) catch {
    e => fail("append failed: \{e}")
  }
  assert_eq(capture.events.length(), 2)
  assert_eq(
    capture.events[0],
    @kit_events.StatusOp::Register(
      segment="session",
      label=None,
      priority=80,
      value=Some("sess_s"),
      color=None,
    ),
  )
  assert_eq(
    capture.events[1],
    @kit_events.StatusOp::Register(
      segment="session",
      label=None,
      priority=80,
      value=Some("sess_a"),
      color=None,
    ),
  )
}

///|
async test "io[js]: append_messages first write stores full jsonl" {
  let root = js_test_mkdtemp(js_test_tmpdir() + "/posoco-fs-session-js-first-")
  defer js_test_rm_tree(js_test_rm, root)
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let msgs : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("hello")]),
    @posoco.Message::AssistantMessage(
      content=[@posoco.Content::Text("hi there")],
      tool_calls=[],
      reasoning=None,
      finish_reason=@posoco.FinishReason::Stop,
    ),
  ]
  store.append_messages("sess_1", 0, msgs[:]) catch {
    e => fail("first append should write full jsonl: \{e}")
  }
  let loaded = store.load("sess_1") catch {
    e => fail("load after first append failed: \{e}")
  }
  assert_eq(loaded.messages.length(), 2)
  match loaded.messages[0] {
    @posoco.Message::UserMessage(content~) =>
      match content[0] {
        @posoco.Content::Text(t) => assert_eq(t, "hello")
        _ => fail("expected Text content")
      }
    _ => fail("expected UserMessage")
  }
}

///|
async test "io[js]: append_messages on existing file appends only new lines" {
  let root = js_test_mkdtemp(js_test_tmpdir() + "/posoco-fs-session-js-append-")
  defer js_test_rm_tree(js_test_rm, root)
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let first : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("one")]),
  ]
  store.append_messages("sess_2", 0, first[:]) catch {
    e => fail("first append failed: \{e}")
  }
  let second : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("two")]),
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("three")]),
  ]
  store.append_messages("sess_2", 1, second[:]) catch {
    e => fail("second append failed: \{e}")
  }
  let loaded = store.load("sess_2") catch {
    e => fail("load after appends failed: \{e}")
  }
  assert_eq(loaded.messages.length(), 3)
  match loaded.messages[2] {
    @posoco.Message::UserMessage(content~) =>
      match content[0] {
        @posoco.Content::Text(t) => assert_eq(t, "three")
        _ => fail("expected Text content")
      }
    _ => fail("expected UserMessage")
  }
}

///|
#module("node:fs")
extern "js" fn js_test_read_sync(path : String, encoding : String) -> String = "readFileSync"

///|
/// Publish one `ModelSelection` event the way ext-llm's router does.
fn js_publish_selection(
  publisher : @posoco.Events,
  slot~ : String,
  effort~ : String? = None,
) -> Unit {
  let payload : @kit_events.ModelSelectionPayload = { slot_id: slot, effort, }
  ignore(publisher.publish(@kit_events.ModelSelection(payload)))
}

///|
/// First physical line of a stored journal.
fn js_stored_metadata_line(path : String) -> String {
  js_test_read_sync(path, "utf8").split("\n").next().unwrap().to_owned()
}

///|
async test "io[js]: observed selection decorates save, append, and summary" {
  let root = js_test_mkdtemp(js_test_tmpdir() + "/posoco-fs-session-js-sel-")
  defer js_test_rm_tree(js_test_rm, root)
  let channel = selection_system()
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(
    root,
    events=channel.store,
  )
  js_publish_selection(
    channel.publisher,
    slot="qwen/glm-4.6",
    effort=Some("high"),
  )
  let one : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("one")]),
  ]
  store.append_messages("sess_sel", 0, one[:]) catch {
    e => fail("first append failed: \{e}")
  }
  let s = store.summary("sess_sel") catch { e => fail("summary failed: \{e}") }
  assert_eq(s.model, Some("qwen/glm-4.6"))
  assert_eq(s.effort, Some("high"))
  // A later selection change is picked up by the next append's line-1
  // rewrite.
  js_publish_selection(channel.publisher, slot="z/d")
  let two : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("two")]),
  ]
  store.append_messages("sess_sel", 1, two[:]) catch {
    e => fail("second append failed: \{e}")
  }
  let s2 = store.summary("sess_sel") catch {
    e => fail("summary after rewrite failed: \{e}")
  }
  assert_eq(s2.model, Some("z/d"))
  assert_eq(s2.effort, None)
  let reloaded = store.load("sess_sel") catch {
    e => fail("reload failed: \{e}")
  }
  assert_eq(reloaded.messages.length(), 2)
}

///|
async test "io[js]: append without a change keeps the metadata line" {
  let root = js_test_mkdtemp(
    js_test_tmpdir() + "/posoco-fs-session-js-selfast-",
  )
  defer js_test_rm_tree(js_test_rm, root)
  let channel = selection_system()
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(
    root,
    events=channel.store,
  )
  js_publish_selection(channel.publisher, slot="a/b")
  let one : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("one")]),
  ]
  store.append_messages("sess_fast", 0, one[:]) catch {
    e => fail("first append failed: \{e}")
  }
  let path = @posoco-ext-fs-session.jsonl_session_path(root, "sess_fast")
  let before = js_stored_metadata_line(path)
  let two : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("two")]),
  ]
  store.append_messages("sess_fast", 1, two[:]) catch {
    e => fail("second append failed: \{e}")
  }
  assert_eq(js_stored_metadata_line(path), before)
}

///|
async test "io[js]: v2 selection survives append metadata rewrite" {
  let root = js_test_mkdtemp(js_test_tmpdir() + "/posoco-fs-session-js-v2-")
  defer js_test_rm_tree(js_test_rm, root)
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let first : @posoco-ext-fs-session.SessionSelectionV2 = {
    owner: "owned-manager",
    model_id: "opaque-one",
    effort: None,
    pending: false,
    revision: 1L,
  }
  store.observe_selection_v2(first)
  let one : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("one")]),
  ]
  store.append_messages("sess_v2", 0, one[:]) catch {
    e => fail("v2 first append failed: \{e}")
  }
  let second = { ..first, model_id: "opaque-two", revision: 2L, }
  store.observe_selection_v2(second)
  store.append_messages("sess_v2", 1, one[:]) catch {
    e => fail("v2 second append failed: \{e}")
  }
  let saved = store.load("sess_v2") catch { e => fail("v2 read failed: \{e}") }
  assert_eq(saved.messages.length(), 2)
  assert_eq(
    @posoco-ext-fs-session.session_selection_v2_from_metadata(saved.metadata),
    Some(second),
  )
}

///|
async test "io[js]: SessionPort::delete removes file idempotently and updates list" {
  let root = js_test_mkdtemp(js_test_tmpdir() + "/posoco-fs-session-js-delete-")
  defer js_test_rm_tree(js_test_rm, root)
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let msg = @posoco.Message::UserMessage(content=[@posoco.Content::Text("bye")])
  store.save("sess_del_1", @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([("name", Json::string("First"))]),
  }) catch {
    e => fail("save failed: \{e}")
  }
  @posoco.SessionPort::delete(store, "sess_del_1") catch {
    e => fail("delete failed: \{e}")
  }
  @posoco.SessionPort::delete(store, "sess_del_1") catch {
    e => fail("second delete should be idempotent: \{e}")
  }
  let remaining = @posoco.SessionPort::list(store) catch {
    e => fail("list failed: \{e}")
  }
  assert_eq(remaining.length(), 0)
  let loaded = store.load("sess_del_1") catch {
    e => fail("load after delete failed: \{e}")
  }
  assert_eq(loaded.messages.length(), 0)
}

///|
#module("node:fs")
extern "js" fn js_test_write_bytes(path : String, bytes : Bytes) -> Unit = "writeFileSync"

///|
async test "io[js]: checkpoint recovers a partial UTF-8 tail but rejects complete corruption" {
  let root = js_test_mkdtemp(js_test_tmpdir() + "/posoco-fs-session-js-torn-")
  defer js_test_rm_tree(js_test_rm, root)
  let store = @posoco-ext-fs-session.JsonlSessionStore(root)
  let path = @posoco-ext-fs-session.jsonl_session_path(root, "s")
  let first : @posoco.Message = UserMessage(content=[Text("first")])
  let second : @posoco.Message = UserMessage(content=[Text("第二条")])
  let clean = @posoco-ext-fs-session.session_to_jsonl({
    messages: [first],
    metadata: Map([("old", Json::boolean(true))]),
  })
  let torn = @utf8.encode(clean + "{\"text\":\"") + b"\xe4\xb8"
  js_test_write_bytes(path, torn)
  store.checkpoint("s", {
    from_index: 1,
    messages: [second],
    metadata: Some(Map([])),
  })
  let reopened = @posoco-ext-fs-session.JsonlSessionStore(root)
  let loaded = reopened.load("s")
  assert_eq(loaded.messages, [first, second])
  assert_true(loaded.metadata.is_empty())
  let corrupt = torn + b"\n"
  js_test_write_bytes(path, corrupt)
  let result : Result[Unit, @posoco.SessionError] = Ok(
    reopened.checkpoint("s", {
      from_index: 1,
      messages: [second],
      metadata: None,
    }),
  ) catch {
    error => Err(error)
  }
  guard result is Err(@posoco.SessionError::Load(_)) else {
    fail("expected a complete corrupt record to fail")
  }
}
