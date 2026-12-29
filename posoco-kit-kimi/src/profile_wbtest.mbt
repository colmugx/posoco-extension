///|
test "kimi_matches recognizes direct, moonshot, k3, and group ids" {
  assert_true(kimi_matches(@profile.ModelIdentity::parse("kimi-k3")))
  assert_true(kimi_matches(@profile.ModelIdentity::parse("k3-256k")))
  assert_true(
    kimi_matches(@profile.ModelIdentity::parse("moonshotai/kimi-k2.5")),
  )
  assert_true(kimi_matches(@profile.ModelIdentity::parse("group/kimi-k2.5")))
  assert_true(kimi_matches(@profile.ModelIdentity::parse("auto/kimi-k3")))
  assert_false(kimi_matches(@profile.ModelIdentity::parse("group/auto")))
  assert_false(
    kimi_matches(@profile.ModelIdentity::parse("deepseek/deepseek-v4")),
  )
}

///|
test "sanitize_tool_call_id replaces invalid chars and truncates to 64" {
  assert_eq(sanitize_tool_call_id("call:abc/123.def"), "call_abc_123_def")
  let long = "a".repeat(80)
  assert_eq(sanitize_tool_call_id(long).length(), 64)
}

///|
test "kimi_patch_wire_body cleans responses wire and learns cache key rejection" {
  let rejected = Ref(false)
  let profile = kimi_profile(
    send_prompt_cache_key=true,
    rejection_state=Some(rejected),
  )
  let req_ctx = @profile.RequestContext::RequestContext(
    identity=@profile.ModelIdentity::parse("kimi/kimi-k3"),
    capabilities=@profile.EndpointCapabilities::native(
      Responses,
      allows_prompt_cache_key=true,
    ),
    session_id=Some("sess-123"),
    thinking=true,
    effort=Some("high"),
  )
  let body : Map[String, Json] = {
    "temperature": Json::number(0.7),
    "top_p": Json::number(0.9),
    "tool_choice": Json::string("auto"),
    "input": Json::array([
      Json::object({
        "role": Json::string("system"),
        "content": Json::string("be terse"),
      }),
      Json::object({
        "role": Json::string("user"),
        "content": Json::string("hello"),
      }),
      Json::object({
        "type": Json::string("function_call"),
        "call_id": Json::string("bad:id/1"),
      }),
    ]),
  }
  let hooks = profile.hooks(req_ctx)
  hooks.apply_body(body, req_ctx)
  assert_false(body.contains("temperature"))
  assert_false(body.contains("top_p"))
  assert_false(body.contains("tool_choice"))
  assert_eq(body.get("instructions"), Some(Json::string("be terse")))
  assert_true(body.contains("prompt_cache_key"))
  guard body.get("input") is Some(Json::Array([_, Json::Object(call_obj)])) else {
    fail("expected lifted system and sanitized call item")
  }
  assert_eq(call_obj.get("call_id"), Some(Json::string("bad_id_1")))

  // Reject prompt_cache_key and verify subsequent calls omit it.
  hooks.notify_http_error(400, "Unsupported parameter: 'prompt_cache_key'")
  assert_true(rejected.val)
  let body2 : Map[String, Json] = Map([])
  hooks.apply_body(body2, req_ctx)
  assert_false(body2.contains("prompt_cache_key"))
}

///|
test "kimi_profile threshold is 0.85" {
  assert_eq(kimi_profile().compact_threshold, Some(0.85))
}
