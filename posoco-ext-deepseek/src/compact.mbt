///|
fn ds_compact_summary_text(completion : @posoco.Completion) -> String {
  @dk.ds_compact_summary_text(completion)
}

///|
/// One non-streaming summary call with explicit message sequence (used by the
/// shared `deepseek_compact` kit callback).
async fn DeepSeekModelPort::ds_compact_completion_messages(
  self : DeepSeekModelPort,
  request_messages : Array[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
) -> @posoco.Completion raise @posoco.ModelError {
  let (thinking_json, effort_str) = self.default_thinking_config()
  let body = build_chat_request(
    self.ctx,
    request_messages,
    tools,
    options,
    self.config.model,
    false,
    thinking_json,
    effort_str,
    self.config.supports_images,
  )
  let headers = build_headers(self.config)
  let url = chat_url(self.config)
  let (response, body_data) = @http.post_binary(
    url,
    @utf8.encode(body.stringify())[:],
    headers~,
  ) catch {
    err =>
      raise @posoco.ModelError::Transport(
        "DeepSeek transport failure (stage=compact_post): " + err.to_string(),
      )
  }
  if !is_deepseek_http_success(response.code) {
    match
      classify_deepseek_http_status(
        "compact.http_status",
        response.code,
        BodyBytesUtf8(body_data.binary().length()),
      ) {
      Some(err) => raise err
      None => ()
    }
  }
  let body_text = @utf8.decode(body_data.binary()) catch {
    _ =>
      raise @posoco.ModelError::ResponseParse(
        "DeepSeek compact parse failure (stage=decode_utf8, category=invalid_utf8)",
      )
  }
  let resp_json : Json = @json.parse(body_text) catch {
    _ =>
      raise @posoco.ModelError::ResponseParse(
        "DeepSeek compact parse failure (stage=json, category=malformed)",
      )
  }
  decode_chat_response(resp_json)
}

///|
/// Delegates two-tier compaction directly to `@dk.deepseek_compact`.
pub impl @posoco.ModelPort for DeepSeekModelPort with fn compact(
  self : DeepSeekModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  trigger : @posoco.CompactTrigger,
) -> @posoco.CompactResult raise @posoco.ModelError {
  let identity = @profile.ModelIdentity::parse(
    self.config.model,
    provider_hint=Some("deepseek"),
  )
  let capabilities = @profile.EndpointCapabilities::native(
    ChatCompletions,
    allows_vendor_body_fields=true,
    supports_prefix_replay_compact=true,
    supports_images=self.config.supports_images,
  )
  @dk.deepseek_compact({
    scope,
    messages: messages.to_owned(),
    tools,
    options,
    trigger,
    context_window: self.config.context_window,
    identity,
    capabilities,
    call_model: async fn(
      req_messages,
      req_tools,
      req_options,
      _stream,
      _disable,
    ) raise @posoco.ModelError {
      self.ds_compact_completion_messages(req_messages, req_tools, req_options)
    },
  })
}
