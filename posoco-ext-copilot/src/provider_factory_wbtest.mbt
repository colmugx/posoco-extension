///|
test "CopilotProvider build wires reasoning efforts, protocol_overrides, and quota registry" {
  let body =
    #|{"data":[{"id":"claude-sonnet-4","model_picker_enabled":true,"policy":{"state":"enabled"},"capabilities":{"type":"chat","supports":{"tool_calls":true,"vision":true,"adaptive_thinking":true},"limits":{"max_context_window_tokens":200000,"max_output_tokens":16384}},"supported_endpoints":["/v1/messages"]},{"id":"gpt-5","model_picker_enabled":true,"capabilities":{"type":"chat","supports":{"tool_calls":true,"reasoning_effort":["low","medium","high"]},"limits":{"max_context_window_tokens":128000}},"supported_endpoints":["/responses"]}]}
  let models = parse_copilot_models(copilot_json_object(body))
  let credential = @oauth.Credential::Credential(
    access_token="fake-oauth-grant",
    refresh_token="",
    expires_at=0,
    metadata=Map([
      ("copilot_auth_kind", "direct_oauth_v1"),
      ("copilot_api_origin", "https://api.individual.githubcopilot.com"),
      ("copilot_models_v1", copilot_catalog_snapshot(models)),
    ]),
  )
  let provider = CopilotProvider("posoco-test-client")
  let settings = Some(
    Json::object(
      Map([
        ("model", Json::string("gpt-5")),
        (
          "protocol_overrides",
          Json::object(Map([("gpt-5", Json::string("chat_completions"))])),
        ),
      ]),
    ),
  )
  let source = @llm.ProviderConfigSource::ProviderConfigSource(
    settings~,
    provider_credential=Some(@oauth.ProviderCredential::OAuth(credential)),
  )
  @devkit.quota_registry_unregister("github-copilot")
  guard provider.build(source) is @llm.ProviderBuildResult::Ready(catalog) else {
    fail("expected Ready catalog")
  }
  assert_eq(catalog.slots.length(), 2)
  assert_eq(catalog.slots[0].model_id, "gpt-5")
  assert_eq(catalog.slots[0].thinking_efforts, ["low", "medium", "high"])
  assert_eq(catalog.slots[0].default_effort, Some("medium"))
  assert_true(catalog.slots[0].rebuild_on_effort is Some(_))
  assert_eq(catalog.slots[1].model_id, "claude-sonnet-4")
  assert_eq(catalog.slots[1].thinking_efforts, ["low", "medium", "high"])
  assert_true(@devkit.quota_registry_lookup("github-copilot") is Some(_))
  @devkit.quota_registry_unregister("github-copilot")
}

///|
test "CopilotProvider rejects unknown protocol_overrides wire" {
  let raw =
    #|{"data":[{"id":"gpt-5","model_picker_enabled":true,"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/responses"]}]}
  let models = parse_copilot_models(copilot_json_object(raw))
  let credential = @oauth.Credential::Credential(
    access_token="fake-oauth-grant",
    refresh_token="",
    expires_at=0,
    metadata=Map([
      ("copilot_auth_kind", "direct_oauth_v1"),
      ("copilot_api_origin", "https://api.githubcopilot.com"),
      ("copilot_models_v1", copilot_catalog_snapshot(models)),
    ]),
  )
  let provider = CopilotProvider("posoco-test-client")
  let source = @llm.ProviderConfigSource::ProviderConfigSource(
    settings=Some(
      Json::object(
        Map([
          (
            "protocol_overrides",
            Json::object(Map([("gpt-5", Json::string("bogus_wire"))])),
          ),
        ]),
      ),
    ),
    provider_credential=Some(@oauth.ProviderCredential::OAuth(credential)),
  )
  let failed = try {
    ignore(provider.build(source))
    false
  } catch {
    @posoco.CompositionError::ManifestSchemaError(..) => true
    _ => false
  }
  assert_true(failed)
}
