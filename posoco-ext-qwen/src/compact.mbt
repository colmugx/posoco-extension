///|
pub impl @posoco.ModelPort for QwenModelPort with fn compact(
  self : QwenModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  trigger : @posoco.CompactTrigger,
) -> @posoco.CompactResult raise @posoco.ModelError {
  let identity = @profile.ModelIdentity::parse(
    self.config.model,
    provider_hint=Some("qwen"),
  )
  let capabilities = @profile.EndpointCapabilities::native(
    ChatCompletions,
    allows_vendor_body_fields=true,
    supports_images=self.config.supports_images,
  )
  @qwen_kit.qwen_compact({
    scope,
    messages: messages.to_owned(),
    tools,
    options,
    trigger,
    context_window: self.config.context_window,
    identity,
    capabilities,
    call_model: async fn(
      prompt,
      _tools,
      opts,
      _stream,
      _disable,
    ) raise @posoco.ModelError {
      // Compaction intentionally disables preserved reasoning and vendor thinking:
      // the output must be a concise handoff summary, not another reasoning turn.
      let compact_config = {
        ..self.config,
        reasoning_effort: Some("none"),
        enable_thinking: None,
        preserve_thinking: false,
        emit_preserve_thinking: true,
        tool_stream: false,
      }
      let body = build_chat_request(compact_config, prompt, [], opts, false)
      decode_chat_response(self.post_chat_json(body, "compact"))
    },
  })
}
