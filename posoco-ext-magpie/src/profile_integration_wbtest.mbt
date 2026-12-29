///|
/// profile_integration_wbtest.mbt — end-to-end verification that
/// `posoco-ext-magpie` resolves composable model-family kits dynamically per
/// active selection (including model-named routing groups) and respects
/// endpoint capability boundaries.

///|
fn profile_catalog_body() -> String {
  models_body(
    model_entry(
      id="deepseek/deepseek-v4-pro",
      name="DeepSeek V4 Pro",
      owned_by="deepseek",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"low\"},{\"effort\":\"high\"}],\"context_window\":128000,\"native_endpoints\":[\"/v1/chat/completions\"],\"modalities\":{\"input\":[\"text\"]}",
    ) +
    "," +
    model_entry(
      id="group/deepseek-v4.1-flash",
      name="DeepSeek Group",
      owned_by="magpie",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"low\"},{\"effort\":\"high\"}],\"context_window\":128000,\"modalities\":{\"input\":[\"text\"]}",
    ) +
    "," +
    model_entry(
      id="workbuddy-ai/deepseek-v4.1-flash-sg",
      name="WorkBuddy DeepSeek V4.1 Flash",
      owned_by="workbuddy-ai",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"low\"},{\"effort\":\"high\"}],\"context_window\":128000,\"modalities\":{\"input\":[\"text\"]}",
    ) +
    "," +
    model_entry(
      id="kimi/kimi-k2.5",
      name="Kimi K2.5",
      owned_by="moonshot",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"low\"},{\"effort\":\"high\"}],\"context_window\":256000,\"native_endpoints\":[\"/v1/responses\"],\"modalities\":{\"input\":[\"text\"]}",
    ) +
    "," +
    model_entry(
      id="auto/kimi-k2.5",
      name="Kimi Auto Group",
      owned_by="magpie",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"high\"}],\"context_window\":256000,\"modalities\":{\"input\":[\"text\"]}",
    ) +
    "," +
    model_entry(
      id="z-ai/glm-5.3",
      name="GLM 5.3",
      owned_by="zai",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"low\"},{\"effort\":\"high\"}],\"context_window\":200000,\"native_endpoints\":[\"/v1/messages\"],\"modalities\":{\"input\":[\"text\"]}",
    ) +
    "," +
    model_entry(
      id="relay/glm-translated",
      name="GLM Translated",
      owned_by="relay",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"high\"}],\"context_window\":128000,\"modalities\":{\"input\":[\"text\"]}",
    ) +
    "," +
    model_entry(
      id="qwen/qwen3.8-max",
      name="Qwen 3.8 Max",
      owned_by="qwen",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"low\"},{\"effort\":\"high\"}],\"context_window\":128000,\"native_endpoints\":[\"/v1/chat/completions\"],\"modalities\":{\"input\":[\"text\"]}",
    ) +
    "," +
    model_entry(
      id="group/auto",
      name="Generic Auto Group",
      owned_by="magpie",
      fields="\"reasoning\":true,\"supported_reasoning_levels\":[{\"effort\":\"high\"}],\"context_window\":200000,\"modalities\":{\"input\":[\"text\"]}",
    ),
  )
}

///|
fn profile_transport(posts~ : Array[FakePostStep]) -> FakeTransport {
  FakeTransport(
    [
      Respond(code=200, body=hello_body()),
      Respond(code=200, body=profile_catalog_body()),
    ],
    posts~,
  )
}

///|
fn chat_stop_body(text : String) -> String {
  Json::object({
    "id": Json::string("chatcmpl-1"),
    "model": Json::string("deepseek-v4-pro"),
    "choices": Json::array([
      Json::object({
        "index": Json::number(0),
        "finish_reason": Json::string("stop"),
        "message": Json::object({
          "role": Json::string("assistant"),
          "content": Json::string(text),
        }),
      }),
    ]),
  }).stringify()
}

///|
fn chat_length_reasoning_only_body() -> String {
  Json::object({
    "id": Json::string("chatcmpl-len"),
    "model": Json::string("deepseek-v4-pro"),
    "choices": Json::array([
      Json::object({
        "index": Json::number(0),
        "finish_reason": Json::string("length"),
        "message": Json::object({
          "role": Json::string("assistant"),
          "content": Json::string(""),
          "reasoning_content": Json::string("still thinking"),
        }),
      }),
    ]),
  }).stringify()
}

///|
fn responses_ok_body() -> String {
  Json::object({
    "id": Json::string("resp-1"),
    "model": Json::string("kimi-k2.5"),
    "status": Json::string("completed"),
    "output": Json::array([
      Json::object({
        "type": Json::string("message"),
        "role": Json::string("assistant"),
        "content": Json::array([
          Json::object({
            "type": Json::string("output_text"),
            "text": Json::string("ok"),
          }),
        ]),
      }),
    ]),
  }).stringify()
}

///|
fn messages_ok_body() -> String {
  Json::object({
    "id": Json::string("msg-1"),
    "type": Json::string("message"),
    "role": Json::string("assistant"),
    "model": Json::string("glm-5.3"),
    "content": Json::array([
      Json::object({ "type": Json::string("text"), "text": Json::string("ok") }),
    ]),
    "stop_reason": Json::string("end_turn"),
    "stop_sequence": Json::null(),
    "usage": Json::object({
      "input_tokens": Json::number(5),
      "output_tokens": Json::number(2),
    }),
  }).stringify()
}

///|
fn make_tool(name : String) -> @posoco.ToolDef {
  @posoco.ToolDef::ToolDef(
    name=@posoco.ToolName::unchecked(name),
    description=name,
    input_schema=Json::object({ "type": Json::string("object") }),
    owner=@posoco.OwnerId::unchecked("test"),
    policy=@posoco.ExecutionPolicy::Sequential,
    provenance=None,
  )
}

///|
fn captured_post_body(transport : FakeTransport, index : Int32) -> String {
  let entry = transport.post_calls[index]
  match entry.find(" ") {
    Some(at) => entry[at + 1:].to_owned()
    None => entry
  }
}

///|
async test "magpie dynamically updates compact_threshold across models and groups" {
  let transport = profile_transport(posts=[])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let control = manager as &@modelmgmt.ModelManagerControl
  let port = MagpieModelPort::MagpieModelPort(
    manager~,
    transport=transport_of(manager),
  )

  control.select_model("deepseek/deepseek-v4-pro")
  assert_eq(port.provider_config().compact_threshold, Some(0.80))

  control.select_model("group/deepseek-v4.1-flash")
  assert_eq(port.provider_config().compact_threshold, Some(0.80))

  control.select_model("kimi/kimi-k2.5")
  assert_eq(port.provider_config().compact_threshold, Some(0.85))

  control.select_model("auto/kimi-k2.5")
  assert_eq(port.provider_config().compact_threshold, Some(0.85))

  control.select_model("group/auto")
  assert_eq(port.provider_config().compact_threshold, None)
}

///|
async test "magpie deepseek native orders tools, injects thinking, and retries exhaustion at low effort" {
  let transport = profile_transport(posts=[
    buffered_post(status=200, body=chat_length_reasoning_only_body()),
    buffered_post(status=200, body=chat_stop_body("recovered")),
  ])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let port = select_and_port(manager, "deepseek/deepseek-v4-pro")
  let res = port.chat(
    exec_scope(session="sess-ds"),
    user_text("solve"),
    [make_tool("bravo"), make_tool("alpha")],
    chat_options(),
    NoStream,
  )
  assert_eq(res.completion.message.content, [@posoco.Content::Text("recovered")])
  assert_eq(transport.post_calls.length(), 2)
  guard @json.parse(captured_post_body(transport, 0))
    is Json::Object(first_body) else {
    fail("expected JSON body")
  }
  assert_eq(
    first_body.get("thinking"),
    Some(Json::object({ "type": Json::string("enabled") })),
  )
  guard first_body.get("tools")
    is Some(Json::Array([Json::Object(t0), Json::Object(t1)])) else {
    fail("expected two tools")
  }
  guard t0.get("function") is Some(Json::Object(f0)) else {
    fail("expected function 0")
  }
  guard t1.get("function") is Some(Json::Object(f1)) else {
    fail("expected function 1")
  }
  assert_eq(f0.get("name"), Some(Json::string("alpha")))
  assert_eq(f1.get("name"), Some(Json::string("bravo")))
  guard @json.parse(captured_post_body(transport, 1))
    is Json::Object(second_body) else {
    fail("expected retry JSON body")
  }
  assert_eq(second_body.get("reasoning_effort"), Some(Json::string("low")))
}

///|
async test "magpie group/deepseek-v4.1-flash orders tools without sending vendor thinking fields" {
  let transport = profile_transport(posts=[
    buffered_post(status=200, body=chat_stop_body("ok")),
  ])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let port = select_and_port(
    manager,
    "group/deepseek-v4.1-flash",
    policy=AllowGatewayGroups,
    preference=Prefer(ChatCompletions),
  )
  let _ = port.chat(
    exec_scope(session="sess-dsg"),
    user_text("solve"),
    [make_tool("bravo"), make_tool("alpha")],
    chat_options(),
    NoStream,
  )
  guard @json.parse(captured_post_body(transport, 0)) is Json::Object(body) else {
    fail("expected JSON body")
  }
  assert_false(body.contains("thinking"))
  guard body.get("tools") is Some(Json::Array([Json::Object(t0), _])) else {
    fail("expected ordered tools")
  }
  guard t0.get("function") is Some(Json::Object(f0)) else {
    fail("expected function")
  }
  assert_eq(f0.get("name"), Some(Json::string("alpha")))
}

///|
async test "magpie kimi native strips temperature and sanitizes call_id on responses wire" {
  let transport = profile_transport(posts=[
    buffered_post(status=200, body=responses_ok_body()),
  ])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let port = select_and_port(manager, "kimi/kimi-k2.5")
  let messages : Array[@posoco.Message] = [
    @posoco.Message::AssistantMessage(
      content=[],
      tool_calls=[
        {
          call_id: @posoco.CallId::unchecked("bad:call/id.1"),
          name: @posoco.ToolName::unchecked("ping"),
          arguments: Json::object(Map([])),
        },
      ],
      reasoning=None,
      finish_reason=@posoco.FinishReason::ToolCalls,
    ),
    @posoco.Message::ToolMessage(
      call_id=@posoco.CallId::unchecked("bad:call/id.1"),
      tool_name=@posoco.ToolName::unchecked("ping"),
      outcome=@posoco.ToolOutcome::Success(content="pong", structured=None),
    ),
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("done?")]),
  ]
  let _ = port.chat(
    exec_scope(session="sess-kimi"),
    messages[:],
    [],
    { temperature: Some(0.9), max_output_tokens: None, },
    NoStream,
  )
  let raw_body = captured_post_body(transport, 0)
  guard @json.parse(raw_body) is Json::Object(body) else {
    fail("expected JSON body")
  }
  assert_false(body.contains("temperature"))
  assert_true(raw_body.contains("bad_call_id_1"))
  assert_false(raw_body.contains("bad:call/id.1"))
}

///|
async test "magpie native messages applies cache_control while translated skips it, and glm validates temperature" {
  let transport = profile_transport(posts=[
    buffered_post(status=200, body=messages_ok_body()),
    buffered_post(status=200, body=messages_ok_body()),
  ])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let glm_port = select_and_port(manager, "z-ai/glm-5.3")
  let _ = glm_port.chat(
    exec_scope(session="sess-glm"),
    user_text("hi"),
    [],
    { temperature: Some(0.5), max_output_tokens: None, },
    NoStream,
  )
  guard @json.parse(captured_post_body(transport, 0))
    is Json::Object(native_body) else {
    fail("expected native messages JSON")
  }
  assert_eq(
    native_body.get("thinking"),
    Some(Json::object({ "type": Json::string("enabled") })),
  )
  assert_true(native_body.contains("cache_control"))

  let bad_temp = try {
    let _ = glm_port.chat(
      exec_scope(session="sess-glm-bad"),
      user_text("hi"),
      [],
      { temperature: Some(1.5), max_output_tokens: None, },
      NoStream,
    )
    false
  } catch {
    @posoco.ModelError::RequestBuild(_) => true
    _ => false
  }
  assert_true(bad_temp)

  // Gateway-translated endpoint skips native cache_control and vendor thinking.
  let tr_port = select_and_port(
    manager,
    "relay/glm-translated",
    policy=AllowTranslated,
    preference=Prefer(Messages),
  )
  let _ = tr_port.chat(
    exec_scope(session="sess-glm-tr"),
    user_text("hi"),
    [],
    chat_options(),
    NoStream,
  )
  guard @json.parse(captured_post_body(transport, 1)) is Json::Object(tr_body) else {
    fail("expected translated messages JSON")
  }
  assert_false(tr_body.contains("cache_control"))
  assert_false(tr_body.contains("thinking"))
}

///|
async test "magpie qwen native attaches preserve_thinking" {
  let transport = profile_transport(posts=[
    buffered_post(status=200, body=chat_stop_body("ok")),
  ])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let port = select_and_port(manager, "qwen/qwen3.8-max")
  let _ = port.chat(
    exec_scope(session="sess-qwen"),
    user_text("hi"),
    [],
    chat_options(),
    NoStream,
  )
  guard @json.parse(captured_post_body(transport, 0)) is Json::Object(body) else {
    fail("expected JSON body")
  }
  assert_eq(body.get("preserve_thinking"), Some(Json::boolean(true)))
}

///|
async test "magpie deepseek stream aborts on repeated reasoning suffix" {
  // Default `repeated_reasoning_span_chars` is 256: three consecutive
  // identical 256-char spans trigger the fail-closed abort.
  let block = "0123456789abcdef".repeat(16) // 256 chars exact
  let delta_chunk = fn(text : String) {
    "data: " +
    Json::object({
      "id": Json::string("chatcmpl-rep"),
      "choices": Json::array([
        Json::object({
          "index": Json::number(0),
          "delta": Json::object({ "reasoning_content": Json::string(text) }),
        }),
      ]),
    }).stringify()
  }
  let transport = profile_transport(posts=[
    streaming_post(status=200, lines=[
      delta_chunk(block),
      delta_chunk(block),
      delta_chunk(block),
      "data: [DONE]",
    ]),
  ])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let port = select_and_port(manager, "deepseek/deepseek-v4-pro")
  let aborted = try {
    let _ = port.chat(
      exec_scope(session="sess-rep"),
      user_text("think"),
      [],
      chat_options(),
      Stream(fn(_chunk) { () }),
    )
    false
  } catch {
    @posoco.ModelError::Transport(msg) => msg.contains("reasoning_repetition")
    _ => false
  }
  assert_true(aborted)
}

///|
async test "magpie kimi compact runs KimiXml strategy over streamed responses path" {
  let delta_json = Json::object({
    "type": Json::string("response.output_text.delta"),
    "delta": Json::string("kimi xml summary"),
  }).stringify()
  let completed_json = Json::object({
    "type": Json::string("response.completed"),
    "response": Json::object({
      "id": Json::string("resp-cmp"),
      "status": Json::string("completed"),
      "output": Json::array([]),
    }),
  }).stringify()
  let transport = profile_transport(posts=[
    streaming_post(status=200, lines=[
      "data: " + delta_json,
      "data: " + completed_json,
      "data: [DONE]",
    ]),
  ])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let port = select_and_port(manager, "kimi/kimi-k2.5")
  let history : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("first")]),
    @posoco.Message::AssistantMessage(
      content=[@posoco.Content::Text("reply1")],
      tool_calls=[],
      reasoning=None,
      finish_reason=@posoco.FinishReason::Stop,
    ),
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("second")]),
    @posoco.Message::AssistantMessage(
      content=[@posoco.Content::Text("reply2")],
      tool_calls=[],
      reasoning=None,
      finish_reason=@posoco.FinishReason::Stop,
    ),
  ]
  let res = port.compact(
    exec_scope(session="sess-kimi-cmp"),
    history[:],
    [],
    chat_options(),
    Manual,
  )
  assert_true(res.mode is @posoco.CompactMode::Replace)
  // Tail keeps the last 2 user/assistant messages plus the summary checkpoint.
  assert_eq(res.compacted_messages.length(), 3)
  let raw_body = captured_post_body(transport, 0)
  assert_true(raw_body.contains("Kimi") || raw_body.contains("first"))
  assert_false(raw_body.contains("\"temperature\""))
}

///|
async test "magpie plugin-backed deepseek model without native_endpoints executes via ChatCompletions with profile protections" {
  let transport = profile_transport(posts=[
    buffered_post(status=200, body=chat_stop_body("ok")),
  ])
  let manager = manager_with(transport~, config=local_config())
  refresh_ok(manager)
  let reports : Ref[Array[MagpieExecutionReport]] = Ref([])
  let port = select_and_port(
    manager,
    "workbuddy-ai/deepseek-v4.1-flash-sg",
    policy=AllowGatewayGroups,
    preference=Any,
    report_log=reports,
  )
  assert_eq(port.provider_config().compact_threshold, Some(0.80))
  let res = port.chat(
    exec_scope(session="sess-wb"),
    user_text("solve"),
    [make_tool("bravo"), make_tool("alpha")],
    chat_options(),
    NoStream,
  )
  assert_eq(res.completion.message.content, [@posoco.Content::Text("ok")])
  assert_eq(reports.val[0].protocol, ChatCompletions)
  assert_eq(reports.val[0].kind, GatewayTranslated)
  guard @json.parse(captured_post_body(transport, 0)) is Json::Object(body) else {
    fail("expected JSON body")
  }
  assert_false(body.contains("thinking"))
  guard body.get("tools") is Some(Json::Array([Json::Object(t0), _])) else {
    fail("expected ordered tools")
  }
  guard t0.get("function") is Some(Json::Object(f0)) else {
    fail("expected function")
  }
  assert_eq(f0.get("name"), Some(Json::string("alpha")))
}
