///|
test "Copilot catalog exposes only selectable chat tool models on known wires" {
  let body =
    #|{"data":[{"id":"chat","model_picker_enabled":true,"policy":{"state":"enabled"},"capabilities":{"type":"chat","supports":{"tool_calls":true,"vision":true},"limits":{"max_context_window_tokens":128000}},"supported_endpoints":["/chat/completions"]},{"id":"messages","model_picker_enabled":true,"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/v1/messages"]},{"id":"responses","model_picker_enabled":true,"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/responses"]},{"id":"disabled","model_picker_enabled":true,"policy":{"state":"disabled"},"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/responses"]},{"id":"unconfigured","model_picker_enabled":true,"policy":{"state":"unconfigured"},"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/responses"]},{"id":"hidden","model_picker_enabled":false,"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/responses"]},{"id":"classifier","model_picker_enabled":true,"capabilities":{"type":"decisions","supports":{"tool_calls":true}},"supported_endpoints":["/responses"]},{"id":"unknown","model_picker_enabled":true,"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/unknown"]},{"id":"no-tools","model_picker_enabled":true,"capabilities":{"type":"chat","supports":{"tool_calls":false}},"supported_endpoints":["/responses"]}]}
  let models = parse_copilot_models(copilot_json_object(body))
  assert_eq(models.map(fn(model) { model.id }), [
    "chat", "messages", "responses",
  ])
  assert_eq(models[0].context_window, Some(128000))
  assert_true(models[0].supports_images)
  assert_eq(models[1].prefix, "/v1")
  assert_eq(models[2].protocol.to_id(), "responses")
  let credential = @oauth.Credential::Credential(
    access_token="session",
    refresh_token="grant",
    expires_at=0,
    metadata=Map([("copilot_models_v1", copilot_catalog_snapshot(models))]),
  )
  let restored = copilot_cached_models(credential)
  assert_eq(restored.map(fn(model) { model.id }), [
    "chat", "messages", "responses",
  ])
  assert_eq(restored[0].context_window, Some(128000))
  assert_eq(restored[1].prefix, "/v1")
}

///|
test "Copilot partner catalog need not include capabilities.type" {
  let body =
    #|{"data":[{"id":"partner-model","name":"Partner Model","version":"2026-08-01","model_picker_enabled":true,"capabilities":{"family":"example","limits":{"max_prompt_tokens":64000,"max_output_tokens":8192},"supports":{"tool_calls":true}},"supported_endpoints":["/v1/messages","/responses"]}]}
  let models = parse_copilot_models(copilot_json_object(body))
  assert_eq(models.length(), 1)
  assert_eq(models[0].context_window, Some(64000))
  assert_eq(models[0].protocol.to_id(), "messages")
  assert_eq(models[0].prefix, "/v1")
}
