///|
/// jsonl_session_test.mbt — Whitebox tests for JsonlSessionStore.

// Pure codec tests (no async, no IO)

///|
test "serde: empty session round-trips" {
  let session = @posoco.Session::{
    messages: [],
    metadata: Map::from_array([]),
  }
  let jsonl = @posoco-ext-fs-session.session_to_jsonl(session)
  // Empty session = just the metadata line + newline.
  assert_eq(jsonl, "{}\n")
  match @posoco-ext-fs-session.session_from_jsonl(jsonl) {
    Ok(s) => {
      assert_eq(s.messages.length(), 0)
      assert_eq(s.metadata.keys().to_array().length(), 0)
    }
    Err(e) => fail("empty round-trip failed: \{e}")
  }
}

///|
test "serde: empty input returns empty session" {
  match @posoco-ext-fs-session.session_from_jsonl("") {
    Ok(s) => {
      assert_eq(s.messages.length(), 0)
      assert_eq(s.metadata.keys().to_array().length(), 0)
    }
    Err(_) => fail("empty input should parse to empty session")
  }
  match @posoco-ext-fs-session.session_from_jsonl("   \n  \n") {
    Ok(s) => assert_eq(s.messages.length(), 0)
    Err(_) => fail("whitespace-only input should parse to empty session")
  }
}

///|
test "serde: single user message round-trips" {
  let msg = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text("hello"),
  ])
  let session = @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([]),
  }
  let jsonl = @posoco-ext-fs-session.session_to_jsonl(session)
  assert_true(jsonl.contains("hello"))
  assert_true(jsonl.contains("\"role\":\"user\""))
  match @posoco-ext-fs-session.session_from_jsonl(jsonl) {
    Ok(s) => {
      assert_eq(s.messages.length(), 1)
      match s.messages[0] {
        @posoco.Message::UserMessage(content~) => {
          assert_eq(content.length(), 1)
          match content[0] {
            @posoco.Content::Text(t) => assert_eq(t, "hello")
            _ => fail("expected Text content")
          }
        }
        _ => fail("expected UserMessage")
      }
    }
    Err(e) => fail("single message round-trip failed: \{e}")
  }
}

///|
test "serde: assistant message with tool_calls round-trips" {
  let tool_call = @posoco.ToolCall::{
    call_id: @posoco.CallId::unchecked("call_1"),
    name: @posoco.ToolName::unchecked("bash"),
    arguments: Json::object(Map::from_array([("cmd", Json::string("ls"))])),
  }
  let msg = @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text("Running ls")],
    tool_calls=[tool_call],
    reasoning=Some(@posoco.Reasoning::{
      content: "thinking about ls",
      raw: None,
    }),
    finish_reason=@posoco.FinishReason::ToolCalls,
  )
  let session = @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([]),
  }
  match
    @posoco-ext-fs-session.session_from_jsonl(
      @posoco-ext-fs-session.session_to_jsonl(session),
    ) {
    Ok(s) => {
      assert_eq(s.messages.length(), 1)
      match s.messages[0] {
        @posoco.Message::AssistantMessage(tool_calls~, reasoning~, ..) => {
          assert_eq(tool_calls.length(), 1)
          match tool_calls[0] {
            { call_id, name, .. } => {
              assert_eq(call_id.to_string(), "call_1")
              assert_eq(name.to_string(), "bash")
            }
          }
          match reasoning {
            Some(r) => assert_eq(r.content, "thinking about ls")
            None => fail("reasoning should round-trip")
          }
        }
        _ => fail("expected AssistantMessage")
      }
    }
    Err(e) => fail("tool_call round-trip failed: \{e}")
  }
}

///|
test "serde: reasoning raw payload round-trips" {
  let raw_items = Json::array([
    Json::object(
      Map::from_array([
        ("id", Json::string("rs_123")),
        ("type", Json::string("reasoning")),
        ("summary", Json::array([])),
      ]),
    ),
  ])
  let msg = @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text("answer")],
    tool_calls=[],
    reasoning=Some(@posoco.Reasoning::{
      content: "summary text",
      raw: Some(raw_items),
    }),
    finish_reason=@posoco.FinishReason::Stop,
  )
  let session = @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([]),
  }
  match
    @posoco-ext-fs-session.session_from_jsonl(
      @posoco-ext-fs-session.session_to_jsonl(session),
    ) {
    Ok(s) =>
      match s.messages[0] {
        @posoco.Message::AssistantMessage(reasoning~, ..) =>
          match reasoning {
            Some(r) => {
              assert_eq(r.content, "summary text")
              assert_true(r.raw == Some(raw_items))
            }
            None => fail("reasoning should round-trip")
          }
        _ => fail("expected AssistantMessage")
      }
    Err(e) => fail("reasoning raw round-trip failed: \{e}")
  }
}

///|
test "serde: tool message with tool_call_id round-trips" {
  let msg = @posoco.Message::ToolMessage(
    call_id=@posoco.CallId::unchecked("call_1"),
    tool_name=@posoco.ToolName::unchecked("read"),
    outcome=@posoco.ToolOutcome::Success(content="file.txt", structured=None),
  )
  let session = @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([]),
  }
  match
    @posoco-ext-fs-session.session_from_jsonl(
      @posoco-ext-fs-session.session_to_jsonl(session),
    ) {
    Ok(s) =>
      match s.messages[0] {
        @posoco.Message::ToolMessage(call_id~, ..) =>
          assert_eq(call_id.to_string(), "call_1")
        _ => fail("expected ToolMessage with call_id")
      }
    Err(e) => fail("tool msg round-trip failed: \{e}")
  }
}

///|
test "serde: tool error outcome persists is_error and round-trips as failure" {
  let msg = @posoco.Message::ToolMessage(
    call_id=@posoco.CallId::unchecked("call_err"),
    tool_name=@posoco.ToolName::unchecked("bash"),
    outcome=@posoco.ToolOutcome::ToolReportedError(
      content="exit code 1: file not found",
      structured=None,
    ),
  )
  let session = @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([]),
  }
  let jsonl = @posoco-ext-fs-session.session_to_jsonl(session)
  assert_true(jsonl.contains("\"is_error\":true"))
  match @posoco-ext-fs-session.session_from_jsonl(jsonl) {
    Ok(s) =>
      match s.messages[0] {
        @posoco.Message::ToolMessage(outcome~, ..) =>
          match outcome {
            @posoco.ToolOutcome::ToolReportedError(content~, ..) =>
              assert_eq(content, "exit code 1: file not found")
            _ => fail("expected ToolReportedError after round-trip")
          }
        _ => fail("expected ToolMessage")
      }
    Err(e) => fail("tool error round-trip failed: \{e}")
  }
}

///|
test "serde: tool success outcome writes no is_error field" {
  let msg = @posoco.Message::ToolMessage(
    call_id=@posoco.CallId::unchecked("call_ok"),
    tool_name=@posoco.ToolName::unchecked("read"),
    outcome=@posoco.ToolOutcome::Success(content="file body", structured=None),
  )
  let session = @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([]),
  }
  let jsonl = @posoco-ext-fs-session.session_to_jsonl(session)
  assert_true(!jsonl.contains("is_error"))
}

///|
test "serde: legacy tool line without is_error loads as success" {
  let legacy = "{}\n{\"role\":\"tool\",\"content\":[{\"type\":\"text\",\"text\":\"old result\"}],\"tool_call_id\":\"call_old\",\"name\":\"read\"}\n"
  match @posoco-ext-fs-session.session_from_jsonl(legacy) {
    Ok(s) =>
      match s.messages[0] {
        @posoco.Message::ToolMessage(outcome~, ..) =>
          match outcome {
            @posoco.ToolOutcome::Success(content~, ..) =>
              assert_eq(content, "old result")
            _ => fail("legacy line should load as Success")
          }
        _ => fail("expected ToolMessage")
      }
    Err(e) => fail("legacy tool line failed to load: \{e}")
  }
}

///|
test "serde: runtime failure outcome also persists is_error" {
  let msg = @posoco.Message::ToolMessage(
    call_id=@posoco.CallId::unchecked("call_rt"),
    tool_name=@posoco.ToolName::unchecked("bash"),
    outcome=@posoco.ToolOutcome::RuntimeFailure(
      error_category="spawn",
      message="binary not found",
    ),
  )
  let session = @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([]),
  }
  let jsonl = @posoco-ext-fs-session.session_to_jsonl(session)
  assert_true(jsonl.contains("\"is_error\":true"))
  match @posoco-ext-fs-session.session_from_jsonl(jsonl) {
    Ok(s) =>
      match s.messages[0] {
        @posoco.Message::ToolMessage(outcome~, ..) =>
          // V2 retains the exact failure discriminant and payload;
          // the legacy is_error marker remains for older JSONL readers.
          match outcome {
            @posoco.ToolOutcome::RuntimeFailure(error_category~, message~) => {
              assert_eq(error_category, "spawn")
              assert_eq(message, "binary not found")
            }
            _ =>
              fail("RuntimeFailure must round-trip without losing its variant")
          }
        _ => fail("expected ToolMessage")
      }
    Err(e) => fail("runtime failure round-trip failed: \{e}")
  }
}

///|
test "serde: image content round-trips" {
  let msg = @posoco.Message::UserMessage(content=[
    @posoco.Content::Image(media_type="image/png", data="data:..."),
  ])
  let session = @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([]),
  }
  match
    @posoco-ext-fs-session.session_from_jsonl(
      @posoco-ext-fs-session.session_to_jsonl(session),
    ) {
    Ok(s) =>
      match s.messages[0] {
        @posoco.Message::UserMessage(content~) =>
          match content[0] {
            @posoco.Content::Image(media_type~, data~) => {
              assert_eq(data, "data:...")
              assert_eq(media_type, "image/png")
            }
            _ => fail("expected Image content")
          }
        _ => fail("expected UserMessage")
      }
    Err(e) => fail("image round-trip failed: \{e}")
  }
}

///|
test "serde: metadata preserved" {
  let metadata = Map::from_array([
    ("parent_session_id", Json::string("sess_parent")),
    ("turn_count", Json::number(3.0)),
  ])
  let session = @posoco.Session::{ messages: [], metadata, }
  match
    @posoco-ext-fs-session.session_from_jsonl(
      @posoco-ext-fs-session.session_to_jsonl(session),
    ) {
    Ok(s) => {
      assert_true(s.metadata.contains("parent_session_id"))
      match s.metadata["parent_session_id"] {
        Json::String(v) => assert_eq(v, "sess_parent")
        _ => fail("parent_session_id should be string")
      }
      assert_true(s.metadata.contains("turn_count"))
      match s.metadata["turn_count"] {
        Json::Number(n, ..) => assert_eq(n, 3.0)
        _ => fail("turn_count should be number")
      }
    }
    Err(e) => fail("metadata round-trip failed: \{e}")
  }
}

///|
test "serde: malformed metadata line errors loudly" {
  match @posoco-ext-fs-session.session_from_jsonl("not json\n{}\n") {
    Err(@posoco.SessionError::Load(msg)) =>
      assert_true(msg.contains("metadata"))
    _ => fail("expected Load error for malformed metadata")
  }
}

///|
test "serde: malformed message line errors loudly" {
  match @posoco-ext-fs-session.session_from_jsonl("{}\n{ not valid json }\n") {
    Err(@posoco.SessionError::Load(_)) => ()
    _ => fail("expected Load error for malformed message line")
  }
}

///|
test "serde: malformed unterminated final line recovers previous messages" {
  let content = "{}\n{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"kept\"}]}\n{\"role\":\"assistant\""
  match @posoco-ext-fs-session.session_from_jsonl(content) {
    Ok(session) => {
      assert_eq(session.messages.length(), 1)
      match session.messages[0] {
        @posoco.Message::UserMessage(content~) =>
          match content[0] {
            @posoco.Content::Text(text) => assert_eq(text, "kept")
            _ => fail("expected text content")
          }
        _ => fail("expected user message")
      }
    }
    Err(error) => fail("torn tail should recover: \{error}")
  }
}

///|
test "serde: malformed terminated final line is still corruption" {
  let content = "{}\n{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"kept\"}]}\n{\"role\":\"assistant\"\n"
  match @posoco-ext-fs-session.session_from_jsonl(content) {
    Err(@posoco.SessionError::Load(_)) => ()
    _ => fail("terminated malformed tail must remain a load error")
  }
}

///|
test "serde: a blank tail does not make the preceding malformed line recoverable" {
  match @posoco-ext-fs-session.session_from_jsonl("{}\n{broken\n \t") {
    Err(@posoco.SessionError::Load(_)) => ()
    _ => fail("expected Load error for newline-terminated corruption")
  }
}

// Native IO tests (async, use @fs.tmpdir for unique scratch dirs)

///|
async fn fresh_root(prefix : String) -> String {
  @fs.tmpdir(prefix="posoco-fs-session-" + prefix + "-")
}

///|
async test "io[native]: load non-existent session returns empty" {
  let root = fresh_root("load-missing")
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let s = store.load("does_not_exist") catch {
    e => fail("missing session should Ok empty: \{e}")
  }
  assert_eq(s.messages.length(), 0)
  assert_eq(s.metadata.keys().to_array().length(), 0)
  @fs.remove(root, recursive=true) catch {
    _ => ()
  }
}

///|
async test "io[native]: save then load round-trips a full session" {
  let root = fresh_root("roundtrip")
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let session = @posoco.Session::{
    messages: [
      @posoco.Message::SystemMessage(content=[
        @posoco.Content::Text("be helpful"),
      ]),
      @posoco.Message::UserMessage(content=[@posoco.Content::Text("hello")]),
      @posoco.Message::AssistantMessage(
        content=[@posoco.Content::Text("hi there")],
        tool_calls=[],
        reasoning=None,
        finish_reason=@posoco.FinishReason::Stop,
      ),
    ],
    metadata: Map::from_array([("k", Json::string("v"))]),
  }
  store.save("sess_1", session) catch {
    e => fail("save failed: \{e}")
  }
  let loaded = store.load("sess_1") catch {
    e => fail("load after save failed: \{e}")
  }
  assert_eq(loaded.messages.length(), 3)
  assert_true(loaded.metadata.contains("k"))
  @fs.remove(root, recursive=true) catch {
    _ => ()
  }
}

///|
async test "io[native]: save creates parent directory lazily" {
  // tmpdir() always creates the dir, so for lazy-mkdir we delete first then
  // save into the (now-missing) path; the impl should re-create it.
  let root = fresh_root("lazy-mkdir")
  @fs.remove(root, recursive=true) catch {
    _ => ()
  }
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let session = @posoco.Session::{
    messages: [],
    metadata: Map::from_array([]),
  }
  store.save("s", session) catch {
    e => fail("save should lazily create root: \{e}")
  }
  assert_true(@fs.exists(root))
  @fs.remove(root, recursive=true) catch {
    _ => ()
  }
}

///|
async test "io[native]: save into nested non-existent root creates all levels" {
  // Per-project roots look like <home>/.cetas/sessions/--proj--; the whole
  // chain below the tmpdir base must be created on first save.
  let base = fresh_root("nested-root")
  let root = base + "/.cetas/sessions/--Users-foo-bar--"
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let session = @posoco.Session::{
    messages: [],
    metadata: Map::from_array([]),
  }
  store.save("s", session) catch {
    e => fail("save should create nested root levels: \{e}")
  }
  assert_true(@fs.exists(root))
  let loaded = store.load("s") catch {
    e => fail("load after nested save failed: \{e}")
  }
  assert_eq(loaded.messages.length(), 0)
  @fs.remove(base, recursive=true) catch {
    _ => ()
  }
}

///|
async test "io[native]: overwrite existing session truncates correctly" {
  let root = fresh_root("overwrite")
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let big = @posoco.Session::{
    messages: [
      @posoco.Message::UserMessage(content=[
        @posoco.Content::Text("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
      ]),
    ],
    metadata: Map::from_array([]),
  }
  let small = @posoco.Session::{ messages: [], metadata: Map::from_array([]), }
  store.save("s", big) catch {
    _ => ()
  }
  store.save("s", small) catch {
    _ => ()
  }
  let s = store.load("s") catch {
    e => fail("load after overwrite failed: \{e}")
  }
  assert_eq(s.messages.length(), 0)
  @fs.remove(root, recursive=true) catch {
    _ => ()
  }
}

// Native status-publish tests (@kit_events status protocol, segment "session")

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
async test "io[native]: save and append publish the session status register" {
  let root = fresh_root("status-publish")
  let capture = StatusCapture::StatusCapture()
  let channel = capture_status_system(capture)
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(
    root,
    events=channel.store,
  )
  let session = @posoco.Session::{
    messages: [],
    metadata: Map::from_array([]),
  }
  store.save("sess_save", session) catch {
    e => fail("save failed: \{e}")
  }
  let msgs : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("hello")]),
  ]
  // First append writes a full jsonl file; the second takes the
  // existing-file append path. Each successful persist publishes once.
  store.append_messages("sess_append", 0, msgs[:]) catch {
    e => fail("first append failed: \{e}")
  }
  store.append_messages("sess_append", 1, msgs[:]) catch {
    e => fail("second append failed: \{e}")
  }
  assert_eq(capture.events.length(), 3)
  debug_inspect(
    capture.events[0],
    content=(
      #|Register(
      #|  segment="session",
      #|  label=None,
      #|  priority=80,
      #|  value=Some("sess_save"),
      #|  color=None,
      #|)
    ),
  )
  debug_inspect(
    capture.events[1],
    content=(
      #|Register(
      #|  segment="session",
      #|  label=None,
      #|  priority=80,
      #|  value=Some("sess_append"),
      #|  color=None,
      #|)
    ),
  )
  debug_inspect(
    capture.events[2],
    content=(
      #|Register(
      #|  segment="session",
      #|  label=None,
      #|  priority=80,
      #|  value=Some("sess_append"),
      #|  color=None,
      #|)
    ),
  )
  @fs.remove(root, recursive=true) catch {
    _ => ()
  }
}

///|
async test "io[native]: a store without a channel behaves exactly as before" {
  let root = fresh_root("status-silent")
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let session = @posoco.Session::{
    messages: [],
    metadata: Map::from_array([]),
  }
  store.save("sess_c", session) catch {
    e => fail("save without a channel failed: \{e}")
  }
  let msgs : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("hello")]),
  ]
  store.append_messages("sess_c", 0, msgs[:]) catch {
    e => fail("append without a channel failed: \{e}")
  }
  let loaded = store.load("sess_c") catch {
    e => fail("load without a channel failed: \{e}")
  }
  assert_eq(loaded.messages.length(), 1)
  @fs.remove(root, recursive=true) catch {
    _ => ()
  }
}

///|
async test "io[native]: failed persist publishes nothing" {
  let root = fresh_root("status-error")
  let capture = StatusCapture::StatusCapture()
  let channel = capture_status_system(capture)
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(
    root,
    events=channel.store,
  )
  let session = @posoco.Session::{
    messages: [],
    metadata: Map::from_array([]),
  }
  try store.save("bad/id", session) catch {
    @posoco.SessionError::Save(_) => ()
    e => fail("expected Save error, got \{e}")
  } noraise {
    _ => fail("invalid session id should fail save")
  }
  assert_eq(capture.events.length(), 0)
  @fs.remove(root, recursive=true) catch {
    _ => ()
  }
}

///|
/// The v2 codec preserves every ToolOutcome discriminant and structured JSON;
/// the legacy "content" field alone cannot recover these variants.
test "serde: lossless canonical tool outcomes" {
  let structured = Json::object({
    "answer": Json::number(42),
    "null": Json::null(),
  })
  let outcomes : Array[@posoco.ToolOutcome] = [
    @posoco.ToolOutcome::Success(content="✅", structured=Some(structured)),
    @posoco.ToolOutcome::SuccessWithAttachments(
      content="file",
      structured=Some(Json::null()),
      attachments=[
        @posoco.Content::Image(media_type="image/png", data="abcdef"),
      ],
    ),
    @posoco.ToolOutcome::ToolReportedError(
      content="rejected",
      structured=Some(structured),
    ),
    @posoco.ToolOutcome::RuntimeFailure(
      error_category="network",
      message="retry later",
    ),
    @posoco.ToolOutcome::NotExecuted(
      reason=@posoco.NotExecutedReason::SchemaMismatch(
        json_path="$.input",
        expected="string",
        actual="number",
        required=["input"],
      ),
      original_call_id=@posoco.CallId::unchecked("call-5"),
    ),
    @posoco.ToolOutcome::NotExecuted(
      reason=@posoco.NotExecutedReason::MalformedArguments(
        detail="unexpected EOF at index 1",
        required=["pattern"],
      ),
      original_call_id=@posoco.CallId::unchecked("call-malformed"),
    ),
    @posoco.ToolOutcome::NotExecuted(
      reason=@posoco.NotExecutedReason::SupersededByMessage,
      original_call_id=@posoco.CallId::unchecked("call-superseded"),
    ),
    @posoco.ToolOutcome::NotExecuted(
      reason=@posoco.NotExecutedReason::RejectedByHook(reason="policy"),
      original_call_id=@posoco.CallId::unchecked("call-6"),
    ),
  ]
  let messages : Array[@posoco.Message] = []
  for outcome in outcomes {
    messages.push(
      @posoco.Message::ToolMessage(
        call_id=@posoco.CallId::unchecked("tool-1"),
        tool_name=@posoco.ToolName::unchecked("tool"),
        outcome~,
      ),
    )
  }
  let session = @posoco.Session::{
    messages,
    metadata: { "note": Json::string("非BMP 🚀") },
  }
  let encoded = @posoco-ext-fs-session.session_to_jsonl(session)
  match @posoco-ext-fs-session.session_from_jsonl(encoded) {
    Ok(decoded) => assert_true(decoded == session)
    Err(e) => fail("lossless roundtrip failed: \{e}")
  }
}

///|
test "serde: finish reason Other(stop) remains distinct from Stop" {
  let message = @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text("test")],
    tool_calls=[],
    reasoning=None,
    finish_reason=@posoco.FinishReason::Other("stop"),
  )
  let session = @posoco.Session::{ messages: [message], metadata: Map([]), }
  match
    @posoco-ext-fs-session.session_from_jsonl(
      @posoco-ext-fs-session.session_to_jsonl(session),
    ) {
    Ok(decoded) => assert_true(decoded == session)
    Err(e) => fail("finish reason roundtrip failed: \{e}")
  }
}

///|
test "serde: malformed v2 payload never falls back to lossy legacy" {
  let corrupted = "{\"name\":\"test\"}\n{\"role\":\"tool\",\"content\":[],\"name\":\"tool\",\"tool_call_id\":\"c1\",\"outcome_v2\":{\"kind\":\"not_executed\"}}\n"
  match @posoco-ext-fs-session.session_from_jsonl(corrupted) {
    Err(@posoco.SessionError::Load(_)) => ()
    _ => fail("malformed v2 outcome must fail load")
  }
}

///|
async test "io[native]: SessionPort::delete removes file idempotently and updates list" {
  let root = fresh_root("delete")
  let store = @posoco-ext-fs-session.JsonlSessionStore::JsonlSessionStore(root)
  let msg = @posoco.Message::UserMessage(content=[@posoco.Content::Text("bye")])
  store.save("sess_del_1", @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([("name", Json::string("First"))]),
  }) catch {
    e => fail("save 1 failed: \{e}")
  }
  store.save("sess_del_2", @posoco.Session::{
    messages: [msg],
    metadata: Map::from_array([("name", Json::string("Second"))]),
  }) catch {
    e => fail("save 2 failed: \{e}")
  }
  let before = @posoco.SessionPort::list(store) catch {
    e => fail("list before delete failed: \{e}")
  }
  assert_eq(before.length(), 2)
  assert_eq(before[0].id, "sess_del_2")
  @posoco.SessionPort::delete(store, "sess_del_1") catch {
    e => fail("delete failed: \{e}")
  }
  // Idempotent on missing file
  @posoco.SessionPort::delete(store, "sess_del_1") catch {
    e => fail("second delete should be idempotent: \{e}")
  }
  let after = @posoco.SessionPort::list(store) catch {
    e => fail("list after delete failed: \{e}")
  }
  assert_eq(after.length(), 1)
  assert_eq(after[0].id, "sess_del_2")
  let loaded = store.load("sess_del_1") catch {
    e => fail("load after delete should return empty: \{e}")
  }
  assert_eq(loaded.messages.length(), 0)
  // Invalid id raises SessionError::Save
  let bad : Result[Unit, @posoco.SessionError] = Ok(
    @posoco.SessionPort::delete(store, "../escape"),
  ) catch {
    e => Err(e)
  }
  assert_true(bad is Err(@posoco.SessionError::Save(_)))
}
