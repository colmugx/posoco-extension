///|
fn tx(n : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<n {
    buf.write_string("x")
  }
  buf.to_string()
}

///|
fn tw_system(chars : Int32) -> @posoco.Message {
  @posoco.Message::SystemMessage(content=[@posoco.Content::Text(tx(chars))])
}

///|
fn tw_user(chars : Int32) -> @posoco.Message {
  @posoco.Message::UserMessage(content=[@posoco.Content::Text(tx(chars))])
}

///|
fn tw_assistant(chars : Int32) -> @posoco.Message {
  let no_reasoning : @posoco.Reasoning? = None
  @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text(tx(chars))],
    tool_calls=[],
    reasoning=no_reasoning,
    finish_reason=@posoco.FinishReason::Stop,
  )
}

///|
fn tw_tool(chars : Int32) -> @posoco.Message {
  @posoco.Message::ToolMessage(
    call_id=@posoco.CallId::unchecked("call-1"),
    tool_name=@posoco.ToolName::unchecked("bash"),
    outcome=@posoco.ToolOutcome::Success(content=tx(chars), structured=None),
  )
}

///|
fn tw_role(message : @posoco.Message) -> String {
  match message {
    SystemMessage(..) => "S"
    UserMessage(..) => "U"
    AssistantMessage(..) => "A"
    ToolMessage(..) => "T"
  }
}

///|
fn tw_tags(messages : Array[@posoco.Message]) -> String {
  messages.map(tw_role).join("")
}

///|
test "trim/empty input" {
  guard trim_fallback([], 100) is Err(TrimError::EmptyInput) else {
    fail("expected EmptyInput")
  }
}

///|
test "trim/already within budget" {
  let messages = [
    tw_system(8),
    tw_user(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
  ]
  guard trim_fallback(messages, 10) is Err(TrimError::AlreadyWithinBudget) else {
    fail("expected AlreadyWithinBudget at exact budget")
  }
  guard trim_fallback(messages, 99) is Err(TrimError::AlreadyWithinBudget) else {
    fail("expected AlreadyWithinBudget with slack")
  }
}

///|
test "trim/no progress when nothing droppable" {
  guard trim_fallback([tw_system(8), tw_assistant(8), tw_tool(8)], 3)
    is Err(TrimError::NoProgress) else {
    fail("expected NoProgress without user rounds")
  }
  guard trim_fallback([tw_system(8)], 1) is Err(TrimError::NoProgress) else {
    fail("expected NoProgress for system-only transcript")
  }
  guard trim_fallback([tw_system(1), tw_user(0), tw_assistant(0)], 0)
    is Err(TrimError::NoProgress) else {
    fail("expected NoProgress for zero-token rounds")
  }
}

///|
test "trim/strictly smaller within budget with minimal drop" {
  let messages = [
    tw_system(8),
    tw_user(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
  ]
  let result = trim_fallback(messages, 6)
  guard result is Ok(compact) else { fail("expected Ok") }
  guard compact.mode is Replace else { fail("expected Replace mode") }
  let kept = compact.compacted_messages
  inspect(tw_tags(kept), content="SUA")
  inspect(estimate_tokens(kept), content="6")
  guard estimate_tokens(kept) < estimate_tokens(messages) else {
    fail("trim must strictly shrink")
  }
  inspect(tw_tags(messages), content="SUAUA")
  inspect(estimate_tokens(messages), content="10")
}

///|
test "trim/cut lands exactly before a user message" {
  let messages = [
    tw_system(8),
    tw_user(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
  ]
  let result = trim_fallback(messages, 6)
  guard result is Ok(compact) else { fail("expected Ok") }
  let kept = compact.compacted_messages
  guard kept.length() == 3 else { fail("expected 3 kept messages") }
  guard kept[0] is SystemMessage(..) else {
    fail("system must stay at the head")
  }
  guard kept[1] is UserMessage(..) else {
    fail("cut must land before a UserMessage")
  }
}

///|
test "trim/assistant tool pair never split" {
  let messages = [
    tw_system(8),
    tw_user(8),
    tw_assistant(8),
    tw_tool(40),
    tw_user(8),
    tw_assistant(8),
  ]
  let result = trim_fallback(messages, 17)
  guard result is Ok(compact) else { fail("expected Ok") }
  let kept = compact.compacted_messages
  inspect(tw_tags(kept), content="SUA")
  inspect(estimate_tokens(kept), content="6")
}

///|
test "trim/assistant tool pair kept intact in result" {
  let messages = [
    tw_system(8),
    tw_user(8),
    tw_assistant(8),
    tw_tool(8),
    tw_user(8),
    tw_assistant(8),
    tw_tool(8),
    tw_user(8),
    tw_assistant(40),
  ]
  let result = trim_fallback(messages, 20)
  guard result is Ok(compact) else { fail("expected Ok") }
  let kept = compact.compacted_messages
  inspect(tw_tags(kept), content="SUATUA")
  inspect(estimate_tokens(kept), content="20")
  guard kept[2] is AssistantMessage(..) && kept[3] is ToolMessage(..) else {
    fail("assistant and its tool output must stay adjacent")
  }
}

///|
test "trim/system message preserved" {
  let sys = tw_system(8)
  let messages = [
    sys,
    tw_user(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
  ]
  let result = trim_fallback(messages, 6)
  guard result is Ok(compact) else { fail("expected Ok") }
  let kept = compact.compacted_messages
  inspect(tw_tags(kept), content="SUA")
  guard kept[0] is SystemMessage(..) else { fail("system must be preserved") }
  inspect(estimate_tokens([kept[0]]), content="2")
}

///|
test "trim/multi-round drops oldest rounds first" {
  let messages = [
    tw_system(8),
    tw_user(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
  ]
  let first = trim_fallback(messages, 12)
  guard first is Ok(c12) else { fail("expected Ok for target 12") }
  inspect(tw_tags(c12.compacted_messages), content="SUAUA")
  inspect(estimate_tokens(c12.compacted_messages), content="10")
  let second = trim_fallback(messages, 8)
  guard second is Ok(c8) else { fail("expected Ok for target 8") }
  inspect(tw_tags(c8.compacted_messages), content="SUA")
  inspect(estimate_tokens(c8.compacted_messages), content="6")
}

///|
test "trim/budget unreachable returns maximal strictly smaller trim" {
  let messages = [
    tw_system(20),
    tw_user(8),
    tw_assistant(8),
    tw_tool(8),
    tw_user(8),
    tw_assistant(8),
  ]
  let result = trim_fallback(messages, 5)
  guard result is Ok(compact) else { fail("expected Ok with maximal trim") }
  inspect(tw_tags(compact.compacted_messages), content="SUA")
  inspect(estimate_tokens(compact.compacted_messages), content="9")
}

///|
test "trim/retains orphan messages between system prefix and first user message (CE-2 regression)" {
  let messages = [
    tw_system(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
    tw_user(8),
    tw_assistant(8),
  ]
  let result = trim_fallback(messages, 8)
  guard result is Ok(compact) else { fail("expected Ok") }
  inspect(tw_tags(compact.compacted_messages), content="SAUA")
  inspect(estimate_tokens(compact.compacted_messages), content="8")
}
