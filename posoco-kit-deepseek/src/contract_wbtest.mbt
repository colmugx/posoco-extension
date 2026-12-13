///|
/// Prefix-stability rules and the bounded-recovery predicate.

///|
fn user_turn(text : String) -> @posoco.Message {
  @posoco.Message::UserMessage(content=[@posoco.Content::Text(text)])
}

///|
fn tool_call_message(path : String) -> @posoco.Message {
  @posoco.Message::AssistantMessage(
    content=[],
    tool_calls=[
      {
        call_id: @posoco.CallId::unchecked("unique-id"),
        name: @posoco.ToolName::unchecked("read_file"),
        arguments: Json::object({ "path": Json::string(path) }),
      },
    ],
    reasoning=None,
    finish_reason=@posoco.FinishReason::ToolCalls,
  )
}

///|
fn work_tool(name : String, description : String) -> @posoco.ToolDef {
  @posoco.ToolDef::ToolDef(
    name=@posoco.ToolName::unchecked(name),
    description~,
    input_schema=Json::object(Map::from_array([])),
    owner=@posoco.OwnerId::unchecked("test"),
    policy=@posoco.ExecutionPolicy::Sequential,
    provenance=None,
  )
}

///|
test "the cycle detector needs three identical calls in one user turn" {
  let a = tool_call_message("/tmp/a")
  let b = tool_call_message("/tmp/b")
  assert_false(repeated_tool_calls([user_turn("read"), a, a]))
  assert_true(repeated_tool_calls([user_turn("read"), a, a, a]))
  assert_false(repeated_tool_calls([user_turn("read"), a, b, a]))
  // A new user turn resets the streak.
  assert_false(repeated_tool_calls([a, a, user_turn("new"), a]))
}

///|
fn tool_result_message(content : String) -> @posoco.Message {
  @posoco.Message::ToolMessage(
    call_id=@posoco.CallId::unchecked("unique-id"),
    tool_name=@posoco.ToolName::unchecked("read_file"),
    outcome=@posoco.ToolOutcome::Success(content~, structured=None),
  )
}

///|
test "new tool evidence interrupts repeated-call convergence guidance" {
  let a = tool_call_message("/tmp/build.log")
  let same = tool_result_message("unchanged")
  let fresh = tool_result_message("build completed")
  assert_true(
    repeated_tool_calls([user_turn("monitor build"), a, same, a, same, a, same]),
  )
  assert_false(
    repeated_tool_calls([
      user_turn("monitor build"),
      a,
      same,
      a,
      fresh,
      a,
      fresh,
    ]),
  )
}

///|
test "parallel incremental sed-slice loop triggers convergence guidance" {
  let msgs : Array[@posoco.Message] = [user_turn("inspect release script")]
  for round in 0..<4 {
    let lo1 = round * 40 + 1
    let hi1 = lo1 + 19
    let lo2 = hi1 + 1
    let hi2 = lo2 + 19
    msgs.push(
      @posoco.Message::AssistantMessage(
        content=[],
        tool_calls=[
          {
            call_id: @posoco.CallId::unchecked("c1-\{round}"),
            name: @posoco.ToolName::unchecked("bash"),
            arguments: Json::object({
              "cmd": Json::string(
                "sed -n '\{lo1},\{hi1}p' tools/release_package.py",
              ),
            }),
          },
          {
            call_id: @posoco.CallId::unchecked("c2-\{round}"),
            name: @posoco.ToolName::unchecked("bash"),
            arguments: Json::object({
              "command": Json::string(
                "sed -n '\{lo2},\{hi2}p' tools/release_package.py",
              ),
            }),
          },
        ],
        reasoning=None,
        finish_reason=@posoco.FinishReason::ToolCalls,
      ),
    )
    msgs.push(tool_result_message("chunk-\{lo1}"))
    msgs.push(tool_result_message("chunk-\{lo2}"))
    if round < 3 {
      // 2, 4, 6 calls are below the 8-call spin threshold.
      assert_false(repeated_tool_calls(msgs))
    }
  }
  // 4 parallel rounds = 8 normalized sed-slice calls on the same file -> triggers!
  assert_true(repeated_tool_calls(msgs))
}

///|
test "canonical tool order makes equal tool sets share one prefix" {
  let read = work_tool("read_file", "read a file")
  let write = work_tool("write_file", "write a file")
  let forward = canonical_tool_order([read, write])
  let reversed = canonical_tool_order([write, read])
  assert_eq(
    Json::array(forward.map(fn(t) { t.input_schema })).stringify(),
    Json::array(reversed.map(fn(t) { t.input_schema })).stringify(),
  )
  assert_eq(forward[0].name.to_string(), "read_file")
  assert_eq(forward[1].name.to_string(), "write_file")
  assert_eq(reversed[0].name.to_string(), "read_file")
}

///|
test "canonical tool order never mutates the caller's array" {
  let read = work_tool("read_file", "read a file")
  let write = work_tool("write_file", "write a file")
  let input = [write, read]
  ignore(canonical_tool_order(input))
  assert_eq(input[0].name.to_string(), "write_file")
  assert_eq(input[1].name.to_string(), "read_file")
}

///|
fn completion_with(
  finish_reason : @posoco.FinishReason,
  content : Array[@posoco.Content],
  tool_calls : Array[@posoco.ToolCall],
) -> @posoco.Completion {
  @posoco.Completion::Completion(
    content~,
    tool_calls~,
    reasoning=None,
    finish_reason~,
    usage=None,
  )
}

///|
test "only an unusable length cutoff is safe to retry" {
  let exhausted = completion_with(@posoco.FinishReason::Length, [], [])
  assert_true(can_retry_reasoning_exhaustion(exhausted))
  let partial = completion_with(
    @posoco.FinishReason::Length,
    [@posoco.Content::Text("partial answer")],
    [],
  )
  assert_false(can_retry_reasoning_exhaustion(partial))
  let stopped = completion_with(
    @posoco.FinishReason::Stop,
    [@posoco.Content::Text("answer")],
    [],
  )
  assert_false(can_retry_reasoning_exhaustion(stopped))
  let actionable = completion_with(@posoco.FinishReason::Length, [], [
    {
      call_id: @posoco.CallId::unchecked("id"),
      name: @posoco.ToolName::unchecked("read_file"),
      arguments: Json::object(Map::from_array([])),
    },
  ])
  assert_false(can_retry_reasoning_exhaustion(actionable))
}
