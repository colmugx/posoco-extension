///|
fn kimi_tail_start(messages : Array[@posoco.Message]) -> Int32? {
  @kimi_kit.kimi_tail_start(messages)
}

///|
fn kimi_compact_split(
  messages : Array[@posoco.Message],
) -> (Array[@posoco.Message], Array[@posoco.Message])? {
  @kimi_kit.kimi_compact_split(messages)
}

///|
fn kimi_summary_text(completion : @posoco.Completion) -> String {
  @kimi_kit.kimi_summary_text(completion)
}

///|
async fn KimiModelPort::kimi_compact_completion(
  self : KimiModelPort,
  prompt_messages : Array[@posoco.Message],
) -> @posoco.Completion raise @posoco.ModelError {
  let body = build_responses_request(
    prompt_messages,
    [],
    { temperature: None, max_output_tokens: None, },
    self.config.model,
    false,
    None,
    reasoning_effort=None,
  )
  let headers = build_headers(self.config)
  let (response, body_data) = @http.post_binary(
    responses_url(self.config),
    @utf8.encode(body.stringify())[:],
    headers~,
  ) catch {
    err =>
      raise @posoco.ModelError::Transport(
        "kimi transport failure (stage=compact_post): " + err.to_string(),
      )
  }
  if !is_kimi_http_success(response.code) {
    let body_text = @utf8.decode(body_data.binary()) catch { _ => "" }
    match
      classify_kimi_http_status(
        "compact.http_status",
        response.code,
        BodyBytesUtf8(body_data.binary().length()),
        body_text~,
        retry_after=retry_after_header(response),
        now_ms=@async.now(),
      ) {
      Some(err) => raise err
      None => ()
    }
  }
  let body_text = @utf8.decode(body_data.binary()) catch {
    _ =>
      raise @posoco.ModelError::ResponseParse(
        "kimi compact parse failure (stage=decode_utf8, category=invalid_utf8)",
      )
  }
  let resp_json : Json = @json.parse(body_text) catch {
    _ =>
      raise @posoco.ModelError::ResponseParse(
        "kimi compact parse failure (stage=json, category=malformed)",
      )
  }
  decode_responses_response(resp_json)
}

///|
pub impl @posoco.ModelPort for KimiModelPort with fn compact(
  self : KimiModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  trigger : @posoco.CompactTrigger,
) -> @posoco.CompactResult raise @posoco.ModelError {
  let identity = @profile.ModelIdentity::parse(
    self.config.model,
    provider_hint=Some("kimi"),
  )
  let capabilities = @profile.EndpointCapabilities::native(
    Responses,
    allows_prompt_cache_key=self.config.send_prompt_cache_key,
  )
  @kimi_kit.kimi_compact({
    scope,
    messages: messages.to_owned(),
    tools,
    options,
    trigger,
    context_window: self.config.context_window,
    identity,
    capabilities,
    call_model: async fn(
      prompt_messages,
      _tools,
      _opts,
      _stream,
      _disable,
    ) raise @posoco.ModelError {
      self.kimi_compact_completion(prompt_messages)
    },
  })
}
