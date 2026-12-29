///|
test "ModelIdentity::parse normalizes vendor, group, and auto routing ids" {
  let direct = ModelIdentity::parse("deepseek/deepseek-v4-pro")
  assert_eq(direct.vendor_prefix, Some("deepseek"))
  assert_eq(direct.slug, "deepseek-v4-pro")
  assert_false(direct.is_routing_group)

  let group_ds = ModelIdentity::parse("group/deepseek-v4.1-flash")
  assert_eq(group_ds.vendor_prefix, Some("group"))
  assert_eq(group_ds.slug, "deepseek-v4.1-flash")
  assert_true(group_ds.is_routing_group)

  let auto_kimi = ModelIdentity::parse("auto/kimi-k2.5")
  assert_eq(auto_kimi.vendor_prefix, Some("auto"))
  assert_eq(auto_kimi.slug, "kimi-k2.5")
  assert_true(auto_kimi.is_routing_group)

  let vendor_kimi = ModelIdentity::parse("moonshotai/Kimi-K2.5")
  assert_eq(vendor_kimi.vendor_prefix, Some("moonshotai"))
  assert_eq(vendor_kimi.slug, "kimi-k2.5")
  assert_false(vendor_kimi.is_routing_group)

  let group_vendor = ModelIdentity::parse(
    "group/z-ai/glm-5",
    provider_hint=Some("Magpie"),
  )
  assert_eq(group_vendor.slug, "glm-5")
  assert_eq(group_vendor.provider_hint, Some("magpie"))
  assert_true(group_vendor.is_routing_group)

  let generic = ModelIdentity::parse("group/auto")
  assert_eq(generic.slug, "auto")
  assert_true(generic.is_routing_group)
}

///|
test "ModelProfileRegistry resolves by match, override, and standard fallback" {
  let ds : ModelProfile = {
    ..ModelProfile::standard(),
    id: "deepseek",
    matches: fn(id) { id.slug.has_prefix("deepseek") },
    compact_threshold: Some(0.80),
  }
  let registry = ModelProfileRegistry::new([ds])
  assert_eq(
    registry.resolve(ModelIdentity::parse("deepseek/deepseek-v4-pro")).id,
    "deepseek",
  )
  assert_eq(
    registry.resolve(ModelIdentity::parse("group/deepseek-v4.1-flash")).id,
    "deepseek",
  )
  assert_eq(registry.resolve(ModelIdentity::parse("group/auto")).id, "standard")
  assert_eq(
    registry.resolve_override(
      ModelIdentity::parse("group/deepseek-v4.1-flash"),
      Some("none"),
    ).id,
    "standard",
  )
  assert_eq(
    registry.resolve_override(
      ModelIdentity::parse("custom/my-model"),
      Some("deepseek"),
    ).id,
    "deepseek",
  )
  assert_eq(
    registry.resolve_override(
      ModelIdentity::parse("group/deepseek-v4.1-flash"),
      Some("auto"),
    ).id,
    "deepseek",
  )
}

///|
test "EndpointCapabilities presets preserve boundary flags" {
  let openrouter = EndpointCapabilities::openrouter(
    supports_images=true,
    allows_prompt_cache_key=true,
  )
  assert_eq(openrouter.wire, ChatCompletions)
  assert_true(openrouter.wire_owns_reasoning_schema)
  assert_false(openrouter.allows_vendor_body_fields)
  assert_true(openrouter.allows_prompt_cache_key)
  assert_true(openrouter.supports_images)

  let translated = EndpointCapabilities::gateway_translated(Messages)
  assert_false(translated.is_native_endpoint)
  assert_false(translated.allows_vendor_body_fields)
  assert_false(translated.allows_prompt_cache_key)
  assert_false(translated.supports_prefix_replay_compact)
}

///|
priv struct FakeInnerPort {
  context_window : Int32?
  calls : Ref[Int32]
  last_effort : String
}

///|
impl @posoco.ModelPort for FakeInnerPort with fn chat(
  self : FakeInnerPort,
  _scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  _tools : Array[@posoco.ToolDef],
  _options : @posoco.ChatOptions,
  _stream : @posoco.StreamMode,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  self.calls.val += 1
  let text = if self.last_effort == "low" { "recovered" } else { "" }
  let reason = if self.last_effort == "low" {
    @posoco.FinishReason::Stop
  } else {
    @posoco.FinishReason::Length
  }
  let completion = @posoco.Completion::Completion(
    content=if text.is_empty() { [] } else { [@posoco.Content::Text(text)] },
    tool_calls=[],
    reasoning=Some({ content: "thinking...", raw: None, }),
    finish_reason=reason,
    usage=None,
  )
  { completion, processed_messages: messages.to_owned(), }
}

///|
impl @posoco.ModelPort for FakeInnerPort with fn compact(
  _self : FakeInnerPort,
  _scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  _tools : Array[@posoco.ToolDef],
  _options : @posoco.ChatOptions,
  _trigger : @posoco.CompactTrigger,
) -> @posoco.CompactResult raise @posoco.ModelError {
  {
    compacted_messages: messages.to_owned(),
    mode: @posoco.CompactMode::Replace,
  }
}

///|
impl @posoco.ModelPort for FakeInnerPort with fn provider_config(
  self : FakeInnerPort,
) -> @posoco.ProviderConfig {
  @posoco.ProviderConfig::ProviderConfig(
    reasoning_effort_values=[],
    context_window=self.context_window,
    compact_threshold=None,
  )
}

///|
async test "profiled_model_port strips injected tail, retries low effort, and fills compact_threshold" {
  let primary_calls = Ref(0)
  let retry_calls = Ref(0)
  let inner = FakeInnerPort::{
    context_window: Some(128000),
    calls: primary_calls,
    last_effort: "high",
  }
  let retry = FakeInnerPort::{
    context_window: Some(128000),
    calls: retry_calls,
    last_effort: "low",
  }
  let profile : ModelProfile = {
    ..ModelProfile::standard(),
    id: "test-ds",
    compact_threshold: Some(0.80),
    prepare_request: fn(messages, tools, options, _ctx) {
      let copy = messages.copy()
      copy.push(
        @posoco.Message::UserMessage(content=[@posoco.Content::Text("hint")]),
      )
      { messages: copy, tools, options, strip_injected_tail: true, }
    },
    should_retry_low_effort: fn(completion, _ctx) {
      completion.message.finish_reason == @posoco.FinishReason::Length
    },
  }
  let port = profiled_model_port(
    inner~,
    profile~,
    identity=ModelIdentity::parse("deepseek/deepseek-v4"),
    capabilities=EndpointCapabilities::native(ChatCompletions),
    retry_at_low=Some(fn() { retry as &@posoco.ModelPort }),
  )
  assert_eq(port.provider_config().compact_threshold, Some(0.80))
  let scope : @posoco.InvocationScope = {
    session_id: @posoco.SessionId::unchecked("s1"),
    run_id: @posoco.RunId::unchecked("r1"),
    effect_id: None,
    pressure: None,
  }
  let original = [
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("hi")]),
  ]
  let res = port.chat(
    scope,
    original[:],
    [],
    { temperature: None, max_output_tokens: None, },
    @posoco.StreamMode::NoStream,
  )
  assert_eq(primary_calls.val, 1)
  assert_eq(retry_calls.val, 1)
  assert_eq(res.processed_messages.length(), 1)
  assert_eq(res.completion.message.finish_reason, @posoco.FinishReason::Stop)

  // When context_window is unknown, compact_threshold stays None.
  let no_win = profiled_model_port(
    inner=FakeInnerPort::{
      context_window: None,
      calls: Ref(0),
      last_effort: "low",
    },
    profile~,
    identity=ModelIdentity::parse("deepseek/deepseek-v4"),
    capabilities=EndpointCapabilities::native(ChatCompletions),
  )
  assert_eq(no_win.provider_config().compact_threshold, None)
}
