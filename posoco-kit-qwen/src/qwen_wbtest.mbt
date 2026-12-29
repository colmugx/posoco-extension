///|
test "qwen_matches recognizes direct, vendor, and group ids" {
  assert_true(qwen_matches(@profile.ModelIdentity::parse("qwen3-coder")))
  assert_true(qwen_matches(@profile.ModelIdentity::parse("qwen/qwen3.8-max")))
  assert_true(qwen_matches(@profile.ModelIdentity::parse("group/qwen3-coder")))
  assert_true(qwen_matches(@profile.ModelIdentity::parse("qwq-32b")))
  assert_false(qwen_matches(@profile.ModelIdentity::parse("group/auto")))
}

///|
test "qwen_patch_chat_body applies vendor fields and disables them during compact" {
  let profile = qwen_profile(config={
    enable_thinking: Some(true),
    preserve_thinking: true,
    emit_preserve_thinking: true,
    tool_stream: true,
  })
  let req_ctx = @profile.RequestContext::RequestContext(
    identity=@profile.ModelIdentity::parse("qwen/qwen3.8-max"),
    capabilities=@profile.EndpointCapabilities::native(ChatCompletions),
    streaming=true,
    thinking=true,
  )
  let body : Map[String, Json] = {
    "reasoning_effort": Json::string("high"),
    "messages": Json::array([
      Json::object({
        "role": Json::string("assistant"),
        "content": Json::string("ok"),
        "reasoning_content": Json::string("step"),
      }),
    ]),
  }
  profile.hooks(req_ctx).apply_body(body, req_ctx)
  assert_eq(body.get("enable_thinking"), Some(Json::boolean(true)))
  assert_eq(body.get("preserve_thinking"), Some(Json::boolean(true)))
  assert_eq(body.get("tool_stream"), Some(Json::boolean(true)))
  assert_eq(body.get("reasoning_effort"), None)

  let compact_ctx = @profile.RequestContext::RequestContext(
    identity=@profile.ModelIdentity::parse("qwen/qwen3.8-max"),
    capabilities=@profile.EndpointCapabilities::native(ChatCompletions),
    is_compact=true,
  )
  profile.hooks(compact_ctx).apply_body(body, compact_ctx)
  assert_eq(body.get("reasoning_effort"), Some(Json::string("none")))
  assert_eq(body.get("preserve_thinking"), Some(Json::boolean(false)))
  assert_eq(body.get("enable_thinking"), None)
  assert_eq(body.get("tool_stream"), None)
  guard body.get("messages") is Some(Json::Array([Json::Object(msg)])) else {
    fail("expected assistant message")
  }
  assert_false(msg.contains("reasoning_content"))
}
