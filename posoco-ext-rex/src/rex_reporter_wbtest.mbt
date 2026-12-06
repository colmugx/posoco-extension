///|
fn osc_recorder() -> (Array[String], (String) -> Unit) {
  let frames : Array[String] = []
  fn record(seq : String) -> Unit {
    frames.push(seq)
  }
  (frames, record)
}

///|
test "base64_encode_utf8 encodes ASCII and multi-byte UTF-8 per RFC 4648" {
  inspect(base64_encode_utf8(""), content="")
  inspect(base64_encode_utf8("f"), content="Zg==")
  inspect(base64_encode_utf8("fo"), content="Zm8=")
  inspect(base64_encode_utf8("foo"), content="Zm9v")
  inspect(
    base64_encode_utf8("Allow tool 'write'?"),
    content="QWxsb3cgdG9vbCAnd3JpdGUnPw==",
  )
  inspect(base64_encode_utf8("等待确认"), content="562J5b6F56Gu6K6k")
}

///|
test "observer maps turn lifecycle onto OSC 7501 states" {
  let (frames, record) = osc_recorder()
  let reporter : RexReporter = {
    block: "428c0236",
    server: "default",
    bin: "rex",
    app: "cetas",
    emit_osc7501: true,
    write: record,
  }
  reporter.on_event(None, @posoco.TurnEvent::TurnStarted)
  reporter.on_event(None, @posoco.TurnEvent::TurnCompleted)
  reporter.on_event(None, @posoco.TurnEvent::TurnFailed("rate limit"))
  reporter.on_event(None, @posoco.TurnEvent::TurnCancelled)
  assert_eq(frames.length(), 4)
  assert_eq(frames[0], "\u{1b}]7501;state=working:app=cetas\u{1b}\\")
  assert_eq(frames[1], "\u{1b}]7501;state=done:app=cetas\u{1b}\\")
  assert_eq(
    frames[2],
    "\u{1b}]7501;state=error:app=cetas:msg=" +
    base64_encode_utf8("rate limit") +
    "\u{1b}\\",
  )
  assert_eq(frames[3], "\u{1b}]7501;state=idle:app=cetas\u{1b}\\")
}

///|
test "observer maps user requests onto blocked with kind and base64 msg, then back to working" {
  let (frames, record) = osc_recorder()
  let reporter : RexReporter = {
    block: "428c0236",
    server: "",
    bin: "rex",
    app: "cetas",
    emit_osc7501: true,
    write: record,
  }
  reporter.on_event(
    None,
    @posoco.TurnEvent::UserRequestStarted(
      kind="confirm",
      prompt="Allow tool 'write'?",
    ),
  )
  reporter.on_event(
    None,
    @posoco.TurnEvent::UserRequestFinished(kind="confirm", outcome="answered"),
  )
  reporter.on_event(
    None,
    @posoco.TurnEvent::UserRequestStarted(
      kind="secret",
      prompt="Enter API key",
    ),
  )
  reporter.on_event(
    None,
    @posoco.TurnEvent::UserRequestStarted(
      kind="select",
      prompt="Which branch?",
    ),
  )
  assert_eq(frames.length(), 4)
  assert_eq(
    frames[0],
    "\u{1b}]7501;state=blocked:app=cetas:kind=permission:msg=QWxsb3cgdG9vbCAnd3JpdGUnPw==\u{1b}\\",
  )
  assert_eq(frames[1], "\u{1b}]7501;state=working:app=cetas\u{1b}\\")
  assert_eq(
    frames[2],
    "\u{1b}]7501;state=blocked:app=cetas:kind=auth:msg=" +
    base64_encode_utf8("Enter API key") +
    "\u{1b}\\",
  )
  assert_eq(
    frames[3],
    "\u{1b}]7501;state=blocked:app=cetas:kind=question:msg=" +
    base64_encode_utf8("Which branch?") +
    "\u{1b}\\",
  )
}

///|
test "emit_osc7501=false suppresses raw OSC 7501 writes for TUI hosts while keeping prompt contribution" {
  let (frames, record) = osc_recorder()
  let reporter : RexReporter = {
    block: "428c0236-7b7d",
    server: "default",
    bin: "rex",
    app: "cetas",
    emit_osc7501: false,
    write: record,
  }
  reporter.on_event(None, @posoco.TurnEvent::TurnStarted)
  reporter.on_event(None, @posoco.TurnEvent::TurnCompleted)
  reporter.release()
  assert_eq(frames.length(), 0)
  let prompt = reporter.system_prompt()
  assert_true(prompt.contains("REX_BLOCK=428c0236-7b7d"))
  assert_true(prompt.contains("rex split"))
  assert_true(prompt.contains("rex run"))
  assert_true(prompt.contains("cetas \"<task>\""))
}

///|
test "sanitize_status_message strips control chars, collapses whitespace, and bounds length" {
  inspect(
    sanitize_status_message("  line one\n\tline\u{07} two  "),
    content="line one line two",
  )
  let long = "a".repeat(250)
  let cleaned = sanitize_status_message(long)
  assert_true(cleaned.has_suffix("…"))
}

///|
async test "lifecycle shutdown emits OSC 7501 state=clear" {
  let (frames, record) = osc_recorder()
  let reporter : RexReporter = {
    block: "428c0236",
    server: "",
    bin: "rex",
    app: "cetas",
    emit_osc7501: true,
    write: record,
  }
  reporter.on_shutdown()
  assert_eq(frames, ["\u{1b}]7501;state=clear\u{1b}\\"])
}

///|
test "extension manifest contributes observer, lifecycle, and system prompt contributor" {
  let (_, record) = osc_recorder()
  let reporter : RexReporter = {
    block: "428c0236",
    server: "",
    bin: "rex",
    app: "cetas",
    emit_osc7501: true,
    write: record,
  }
  inspect(reporter.extension_id(), content="posoco_ext_rex")
  let m = reporter.manifest()
  inspect(m.id, content="posoco_ext_rex")
  inspect(m.observers.length(), content="1")
  inspect(m.lifecycle.length(), content="1")
  inspect(m.prompt_contributors.length(), content="1")
  inspect(m.tools.length(), content="0")
}
