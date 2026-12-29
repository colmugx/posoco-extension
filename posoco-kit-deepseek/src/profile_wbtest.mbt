///|
test "deepseek_matches recognizes direct, vendor, and group routing ids" {
  assert_true(
    deepseek_matches(@profile.ModelIdentity::parse("deepseek/deepseek-v4-pro")),
  )
  assert_true(
    deepseek_matches(@profile.ModelIdentity::parse("deepseek-v4.1-flash")),
  )
  assert_true(
    deepseek_matches(@profile.ModelIdentity::parse("group/deepseek-v4.1-flash")),
  )
  assert_true(
    deepseek_matches(@profile.ModelIdentity::parse("auto/deepseek-r1")),
  )
  assert_false(deepseek_matches(@profile.ModelIdentity::parse("group/auto")))
  assert_false(deepseek_matches(@profile.ModelIdentity::parse("kimi/kimi-k3")))
}

///|
test "deepseek_patch_chat_body respects endpoint capability boundaries" {
  let profile = deepseek_profile(prompt_profile="v4.1")
  let identity = @profile.ModelIdentity::parse("deepseek/deepseek-v4.1-flash")

  // Native endpoint: emits thinking + V4.1 canonicalized effort, strips unused reasoning_content.
  let native_ctx = @profile.RequestContext::RequestContext(
    identity~,
    capabilities=@profile.EndpointCapabilities::native(ChatCompletions),
    tools_present=false,
    thinking=true,
    effort=Some("medium"),
  )
  let native_body : Map[String, Json] = {
    "messages": Json::array([
      Json::object({
        "role": Json::string("assistant"),
        "content": Json::string("done"),
        "reasoning_content": Json::string("scratch"),
      }),
    ]),
  }
  profile.hooks(native_ctx).apply_body(native_body, native_ctx)
  assert_eq(
    native_body.get("thinking"),
    Some(Json::object({ "type": Json::string("enabled") })),
  )
  assert_eq(native_body.get("reasoning_effort"), Some(Json::string("high")))
  guard native_body.get("messages") is Some(Json::Array([Json::Object(msg)])) else {
    fail("expected patched assistant message")
  }
  assert_false(msg.contains("reasoning_content"))

  // OpenRouter endpoint: leaves reasoning schema untouched.
  let or_ctx = @profile.RequestContext::RequestContext(
    identity~,
    capabilities=@profile.EndpointCapabilities::openrouter(),
    tools_present=false,
    thinking=true,
    effort=Some("high"),
  )
  let or_body : Map[String, Json] = {
    "messages": Json::array([
      Json::object({
        "role": Json::string("assistant"),
        "content": Json::string("done"),
        "reasoning_content": Json::string("keep"),
      }),
    ]),
  }
  profile.hooks(or_ctx).apply_body(or_body, or_ctx)
  assert_eq(or_body.get("thinking"), None)
  assert_eq(or_body.get("reasoning_effort"), None)

  // Gateway-translated / group endpoint: strips unused reasoning_content but skips vendor thinking field.
  let tr_ctx = @profile.RequestContext::RequestContext(
    identity=@profile.ModelIdentity::parse("group/deepseek-v4.1-flash"),
    capabilities=@profile.EndpointCapabilities::gateway_translated(
      ChatCompletions,
    ),
    tools_present=false,
    thinking=true,
    effort=Some("high"),
  )
  let tr_body : Map[String, Json] = {
    "messages": Json::array([
      Json::object({
        "role": Json::string("assistant"),
        "content": Json::string("done"),
        "reasoning_content": Json::string("drop"),
      }),
    ]),
  }
  profile.hooks(tr_ctx).apply_body(tr_body, tr_ctx)
  assert_eq(tr_body.get("thinking"), None)
  guard tr_body.get("messages") is Some(Json::Array([Json::Object(tr_msg)])) else {
    fail("expected translated assistant message")
  }
  assert_false(tr_msg.contains("reasoning_content"))
}

///|
test "deepseek_profile sets compact_threshold and v4.1 effort mapping" {
  assert_eq(deepseek_profile().compact_threshold, Some(0.80))
  assert_eq(deepseek_v41_canonical_effort("minimal"), "low")
  assert_eq(deepseek_v41_canonical_effort("medium"), "high")
  assert_eq(deepseek_v41_canonical_effort("ultra"), "max")
}
