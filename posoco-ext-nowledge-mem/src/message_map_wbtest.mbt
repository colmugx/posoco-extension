///|
fn repeat_text(unit : String, count : Int32) -> String {
  let builder = StringBuilder()
  for _i in 0..<count {
    builder.write_string(unit)
  }
  builder.to_string()
}

///|
fn no_env(_name : String) -> String? {
  None
}

///|
fn plain_config() -> NmemConfig {
  NmemConfig::resolve(no_env, None, source_app="posoco")
}

///|
fn user_message(parts : Array[@posoco.Content]) -> @posoco.Message {
  @posoco.Message::UserMessage(content=parts)
}

///|
fn assistant_message(
  parts : Array[@posoco.Content],
  tool_calls : Array[@posoco.ToolCall],
) -> @posoco.Message {
  @posoco.Message::AssistantMessage(
    content=parts,
    tool_calls~,
    reasoning=None,
    finish_reason=@posoco.FinishReason::Stop,
  )
}

///|
fn assistant_with_reasoning() -> @posoco.Message {
  @posoco.Message::AssistantMessage(
    content=[@posoco.Content::Text("answer")],
    tool_calls=[],
    reasoning=Some({ content: "secret thought", raw: None, }),
    finish_reason=@posoco.FinishReason::Stop,
  )
}

///|
fn tool_message(outcome : @posoco.ToolOutcome) -> @posoco.Message {
  @posoco.Message::ToolMessage(
    call_id=@posoco.CallId::unchecked("call_1"),
    tool_name=@posoco.ToolName::unchecked("grep"),
    outcome~,
  )
}

///|
fn named_tool_call(name : String) -> @posoco.ToolCall {
  {
    call_id: @posoco.CallId::unchecked("call_1"),
    name: @posoco.ToolName::unchecked(name),
    arguments: Json::null(),
  }
}

///|
test "map_messages: user message joins text parts with newline" {
  let messages = map_messages(
    [
      user_message([
        @posoco.Content::Text("hello"),
        @posoco.Content::Text("world"),
      ]),
    ],
    config=plain_config(),
    session_id="session_1",
  )
  guard messages is [first] else { fail("expected exactly one message") }
  debug_inspect(first.role, content="User")
  inspect(first.content, content="hello\nworld")
}

///|
test "map_messages: image parts become [Image] placeholders" {
  let messages = map_messages(
    [
      user_message([
        @posoco.Content::Text("look"),
        @posoco.Content::Image(media_type="image/png", data="zzz"),
      ]),
    ],
    config=plain_config(),
    session_id="session_1",
  )
  guard messages is [first] else { fail("expected exactly one message") }
  inspect(first.content, content="look\n[Image]")
}

///|
test "map_messages: assistant text plus one [Tool: name] line per call" {
  let messages = map_messages(
    [
      assistant_message([@posoco.Content::Text("running")], [
        named_tool_call("bash"),
        named_tool_call("grep"),
      ]),
    ],
    config=plain_config(),
    session_id="session_1",
  )
  guard messages is [first] else { fail("expected exactly one message") }
  debug_inspect(first.role, content="Assistant")
  inspect(first.content, content="running\n[Tool: bash]\n[Tool: grep]")
}

///|
test "map_messages: assistant with only tool calls keeps tool lines" {
  let messages = map_messages(
    [assistant_message([], [named_tool_call("bash")])],
    config=plain_config(),
    session_id="session_1",
  )
  guard messages is [first] else { fail("expected exactly one message") }
  inspect(first.content, content="[Tool: bash]")
}

///|
test "map_messages: reasoning is not synced" {
  let messages = map_messages(
    [assistant_with_reasoning()],
    config=plain_config(),
    session_id="session_1",
  )
  guard messages is [first] else { fail("expected exactly one message") }
  inspect(first.content, content="answer")
}

///|
test "map_messages: ToolMessage outcomes map to assistant model-visible text" {
  let messages = map_messages(
    [
      tool_message(
        @posoco.ToolOutcome::Success(content="42 matches", structured=None),
      ),
      tool_message(
        @posoco.ToolOutcome::ToolReportedError(
          content="boom: not found",
          structured=None,
        ),
      ),
      tool_message(
        @posoco.ToolOutcome::RuntimeFailure(
          error_category="timeout",
          message="timed out after 1s",
        ),
      ),
      tool_message(
        @posoco.ToolOutcome::NotExecuted(
          reason=@posoco.NotExecutedReason::RejectedByHook(
            reason="use grep instead",
          ),
          original_call_id=@posoco.CallId::unchecked("call_1"),
        ),
      ),
    ],
    config=plain_config(),
    session_id="session_1",
  )
  inspect(messages.length(), content="4")
  debug_inspect(messages[0].role, content="Assistant")
  inspect(messages[0].content, content="42 matches")
  inspect(messages[1].content, content="boom: not found")
  inspect(messages[2].content, content="timed out after 1s")
  inspect(
    messages[3].content,
    content="Tool call was not executed: rejected by policy hook (use grep instead).",
  )
}

///|
test "map_messages: SystemMessage is skipped" {
  let messages = map_messages(
    [
      @posoco.Message::SystemMessage(content=[
        @posoco.Content::Text("You are an agent."),
      ]),
      user_message([@posoco.Content::Text("hi")]),
    ],
    config=plain_config(),
    session_id="session_1",
  )
  inspect(messages.length(), content="1")
  inspect(messages[0].content, content="hi")
}

///|
test "map_messages: whitespace-only messages are dropped" {
  let messages = map_messages(
    [
      user_message([@posoco.Content::Text("   ")]),
      user_message([@posoco.Content::Text("")]),
      user_message([]),
    ],
    config=plain_config(),
    session_id="session_1",
  )
  inspect(messages.length(), content="0")
}

///|
test "map_messages: external_id keeps the original input index across skipped entries" {
  let messages = map_messages(
    [
      // index 0: system, skipped
      @posoco.Message::SystemMessage(content=[@posoco.Content::Text("system")]),
      // index 1: mapped
      user_message([@posoco.Content::Text("hi")]),
      // index 2: mapped
      tool_message(@posoco.ToolOutcome::Success(content="ok", structured=None)),
      // index 3: whitespace, dropped
      user_message([@posoco.Content::Text("   ")]),
      // index 4: mapped
      user_message([@posoco.Content::Text("again")]),
    ],
    config=plain_config(),
    session_id="session_9",
  )
  inspect(messages.length(), content="3")
  inspect(
    messages[0].metadata["external_id"].stringify(),
    content="\"posoco-session_9-1\"",
  )
  inspect(
    messages[1].metadata["external_id"].stringify(),
    content="\"posoco-session_9-2\"",
  )
  inspect(
    messages[2].metadata["external_id"].stringify(),
    content="\"posoco-session_9-4\"",
  )
  inspect(messages[0].metadata["source_app"].stringify(), content="\"posoco\"")
}

///|
test "map_messages: external_id carries the configured source_app" {
  let config = NmemConfig::resolve(
    env_of([("NMEM_PLUGIN_SOURCE_APP", "demo")]),
    None,
    source_app="cetas",
  )
  let messages = map_messages(
    [user_message([@posoco.Content::Text("hi")])],
    config~,
    session_id="session_1",
  )
  inspect(
    messages[0].metadata["external_id"].stringify(),
    content="\"demo-session_1-0\"",
  )
  inspect(messages[0].metadata["source_app"].stringify(), content="\"demo\"")
}

///|
test "map_messages: over-long content is truncated with the marker" {
  let long = repeat_text("x", 25000)
  let messages = map_messages(
    [user_message([@posoco.Content::Text(long)])],
    config=plain_config(),
    session_id="session_1",
  )
  guard messages is [first] else { fail("expected exactly one message") }
  // 20000 kept + "\n\n" + 49-char marker
  inspect(first.content.length(), content="20051")
  let marker_len = 49
  let tail = first.content[first.content.length() - marker_len:].to_owned()
  inspect(tail, content="[Posoco message truncated by Nowledge Mem plugin]")
}

///|
test "map_messages: content at exactly the limit is not truncated" {
  let exact = repeat_text("y", 20000)
  let messages = map_messages(
    [user_message([@posoco.Content::Text(exact)])],
    config=plain_config(),
    session_id="session_1",
  )
  guard messages is [first] else { fail("expected exactly one message") }
  inspect(first.content.length(), content="20000")
}

///|
/// Core's injected session-opening memory message must never reach the
/// synced thread: injected context is not user speech — and dropping it
/// keeps the thread title the first real user message, with external ids
/// unshifted.
test "map_messages: skips the injected memory message and titles from the real user message" {
  let envelope = "<nmem-context type=\"memory\" trust=\"false\">\n- fact\n</nmem-context>"
  let injected = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text(@posoco.MEMORY_INBOUND_LEAD + "\n\n" + envelope),
  ])
  let messages = map_messages(
    [
      @posoco.Message::SystemMessage(content=[@posoco.Content::Text("sys")]),
      injected,
      user_message([@posoco.Content::Text("first real question")]),
      assistant_message([@posoco.Content::Text("answer")], []),
    ],
    config=plain_config(),
    session_id="s1",
  )
  guard messages is [user_msg, assistant_msg] else {
    fail("expected only the real user/assistant pair to sync")
  }
  inspect(user_msg.content, content="first real question")
  inspect(assistant_msg.content, content="answer")
  inspect(
    user_msg.metadata.get("external_id") is Some(Json::String("posoco-s1-2")),
    content="true",
  )
  inspect(thread_title(messages, "posoco"), content="first real question")
}

///|
/// Terminal tool-call Observer events project onto the same ToolMessage a
/// model adaptor writes for the outcome; non-terminal nodes and Abandoned
/// (no model-visible outcome) project to None.
test "tool_event_message: terminal nodes map onto model-visible tool messages" {
  let call = named_tool_call("grep")
  guard tool_event_message(
      @posoco.TurnEvent::ToolCallSucceeded(
        call~,
        content="hit",
        structured=None,
        attachments=[],
      ),
    )
    is Some(
      @posoco.Message::ToolMessage(
        outcome=Success(content="hit", structured=None),
        ..
      ),
    ) else {
    fail("expected a Success ToolMessage")
  }
  guard tool_event_message(
      @posoco.TurnEvent::ToolCallSucceeded(
        call~,
        content="chart",
        structured=None,
        attachments=[
          @posoco.Content::Image(media_type="image/png", data="aGk="),
        ],
      ),
    )
    is Some(
      @posoco.Message::ToolMessage(outcome=SuccessWithAttachments(..), ..),
    ) else {
    fail("expected a SuccessWithAttachments ToolMessage")
  }
  guard tool_event_message(
      @posoco.TurnEvent::ToolCallFailed(
        call~,
        failure=Runtime(category="adapter", message="io broke"),
      ),
    )
    is Some(
      @posoco.Message::ToolMessage(
        outcome=RuntimeFailure(message="io broke", ..),
        ..
      ),
    ) else {
    fail("expected a RuntimeFailure ToolMessage")
  }
  guard tool_event_message(
      @posoco.TurnEvent::ToolCallFailed(
        call~,
        failure=ReportedError(content="exit 1", structured=None),
      ),
    )
    is Some(
      @posoco.Message::ToolMessage(
        outcome=ToolReportedError(content="exit 1", ..),
        ..
      ),
    ) else {
    fail("expected a ToolReportedError ToolMessage")
  }
  guard tool_event_message(
      @posoco.TurnEvent::ToolCallRejected(call~, reason=UnknownTool),
    )
    is Some(
      @posoco.Message::ToolMessage(
        outcome=NotExecuted(reason=UnknownTool, ..),
        ..
      ),
    ) else {
    fail("expected a NotExecuted ToolMessage")
  }
}

///|
test "tool_event_message: non-terminal nodes and Abandoned project to None" {
  let call = named_tool_call("grep")
  let events : Array[@posoco.TurnEvent] = [
    TurnStarted,
    ToolCallPending(call),
    ToolCallApproved(call~, consent_scope=Some("workspace")),
    ToolCallStarted(call~),
    ToolCallAbandoned(call~, reason="run ended"),
    TurnCompleted,
  ]
  for event in events {
    guard tool_event_message(event) is None else {
      fail("expected no transcript message")
    }
  }
}
