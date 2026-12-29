///|
/// Delegated to `posoco-kit-deepseek`.
const DEEPSEEK_COMPACTION_INSTRUCTION : String = @dk.DEEPSEEK_COMPACTION_INSTRUCTION

///|
const DEEPSEEK_CHECKPOINT_PREAMBLE : String = @dk.DEEPSEEK_CHECKPOINT_PREAMBLE

///|
fn ds_compact_message_chars(message : @posoco.Message) -> Int32 {
  @dk.ds_compact_message_chars(message)
}

///|
fn ds_compact_checkpoint_text(summary : String) -> String {
  @dk.ds_compact_checkpoint_text(summary)
}

///|
fn ds_compact_tail_start(messages : Array[@posoco.Message]) -> Int32? {
  @dk.ds_compact_tail_start(messages)
}

///|
fn ds_compact_split(
  messages : Array[@posoco.Message],
) -> (Array[@posoco.Message], Array[@posoco.Message])? {
  @dk.ds_compact_split(messages)
}

///|
fn ds_compact_summary_text(completion : @posoco.Completion) -> String {
  @dk.ds_compact_summary_text(completion)
}

///|
/// Construct the summary request using the same wire encoder and toolset
/// as a normal agent request. Having a pure request builder makes prefix
/// parity testable without sending a live API request.
fn DeepSeekModelPort::ds_compact_request_body(
  self : DeepSeekModelPort,
  head : Array[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
) -> Json {
  let (thinking_json, effort_str) = self.default_thinking_config()
  let request_messages = @dk.ds_compact_replay_messages(head)
  build_chat_request(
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
/// One non-streaming summary call. Keep the original tool prefix to avoid
/// changing V4.1 rendering; reject tool calls rather than executing them.
async fn DeepSeekModelPort::ds_compact_completion(
  self : DeepSeekModelPort,
  head : Array[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
) -> @posoco.Completion raise @posoco.ModelError {
  let completion = self.ds_compact_completion_messages(
    @dk.ds_compact_replay_messages(head),
    tools,
    options,
  )
  if completion.tool_calls().length() > 0 {
    raise @posoco.ModelError::ResponseParse(
      "DeepSeek compact returned tool calls instead of a checkpoint",
    )
  }
  completion
}

///|
const DS_AUTO_ESCALATION_PERCENT : Int32 = @dk.DS_AUTO_ESCALATION_PERCENT

///|
priv enum DS_AutoPlan {
  SummarizeOnly
  EvictOnly
  EvictAndSummarize
}

///|
fn ds_auto_plan(
  evicted : @evict.EvictResult,
  window : Int32?,
  exact : (Int32, Int32, Int32)?,
) -> DS_AutoPlan {
  match @dk.ds_auto_plan(evicted, window, exact) {
    SummarizeOnly => SummarizeOnly
    EvictOnly => EvictOnly
    EvictAndSummarize => EvictAndSummarize
  }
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
      self.ds_compact_completion_messages(
        req_messages, req_tools, req_options,
      )
    },
  })
}
