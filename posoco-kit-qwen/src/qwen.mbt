///|
/// Qwen / QwQ model-family rules on Chat Completions endpoints.

///|
/// Optional vendor wire controls for Qwen endpoints.
pub(all) struct QwenWireConfig {
  enable_thinking : Bool?
  preserve_thinking : Bool
  emit_preserve_thinking : Bool
  tool_stream : Bool
}

///|
pub fn QwenWireConfig::default() -> QwenWireConfig {
  {
    enable_thinking: None,
    preserve_thinking: true,
    emit_preserve_thinking: true,
    tool_stream: false,
  }
}

///|
/// Match Qwen/QwQ model identities, including model-named routing groups.
pub fn qwen_matches(identity : @profile.ModelIdentity) -> Bool {
  let slug = identity.slug
  slug.has_prefix("qwen") || slug.has_prefix("qwq")
}

///|
fn strip_reasoning_content(body : Map[String, Json]) -> Unit {
  match body.get("messages") {
    Some(Json::Array(messages)) => {
      for msg in messages {
        guard msg is Json::Object(fields) else { continue }
        if fields.get("role") == Some(Json::string("assistant")) {
          ignore(fields.remove("reasoning_content"))
        }
      }
      body["messages"] = Json::array(messages)
    }
    _ => ()
  }
}

///|
/// Patch a Chat Completions request body for Qwen models.
/// During compaction, disables thinking, preserve_thinking, and tool_stream.
pub fn qwen_patch_chat_body(
  body : Map[String, Json],
  req_ctx : @profile.RequestContext,
  config~ : QwenWireConfig = QwenWireConfig::default(),
) -> Unit {
  if req_ctx.capabilities.wire != @profile.WireProtocol::ChatCompletions {
    return
  }
  if req_ctx.capabilities.wire_owns_reasoning_schema {
    return
  }
  if req_ctx.is_compact || !config.preserve_thinking {
    strip_reasoning_content(body)
  }
  if !req_ctx.capabilities.allows_vendor_body_fields {
    return
  }
  if req_ctx.is_compact {
    body["reasoning_effort"] = Json::string("none")
    ignore(body.remove("enable_thinking"))
    body["preserve_thinking"] = Json::boolean(false)
    ignore(body.remove("tool_stream"))
    return
  }
  match config.enable_thinking {
    Some(value) => {
      body["enable_thinking"] = Json::boolean(value)
      ignore(body.remove("reasoning_effort"))
    }
    None => ()
  }
  if config.emit_preserve_thinking {
    body["preserve_thinking"] = Json::boolean(config.preserve_thinking)
  }
  if req_ctx.streaming && config.tool_stream {
    body["tool_stream"] = Json::boolean(true)
  }
}

///|
fn qwen_summary_text(completion : @posoco.Completion) -> String {
  completion.message.content
  .filter_map(fn(block) {
    match block {
      Text(text) => Some(text)
      Image(..) => None
    }
  })
  .join(" ")
  .trim()
  .to_owned()
}

///|
/// Qwen compaction: 20k-token recent tail + `StructuredMd` summary with
/// thinking disabled.
pub async fn qwen_compact(
  ctx : @profile.CompactContext,
) -> @posoco.CompactResult raise @posoco.ModelError {
  let cut = @compact_summary.select_cut(ctx.messages, 20000)
  if cut.head_end == 0 {
    raise @posoco.ModelError::ResponseParse(
      "qwen compact has nothing to summarize",
    )
  }
  let head : Array[@posoco.Message] = []
  let tail : Array[@posoco.Message] = []
  for i in 0..<cut.head_end {
    head.push(ctx.messages[i])
  }
  for i in cut.kept_from..<ctx.messages.length() {
    tail.push(ctx.messages[i])
  }
  let prompt = @compact_summary.build_summary_prompt(
    @compact_summary.SummaryTemplate::StructuredMd,
    @compact_summary.serialize_for_summary(head),
  )
  let completion = (ctx.call_model)(prompt, [], ctx.options, false, true)
  let summary = qwen_summary_text(completion)
  if summary.length() == 0 {
    raise @posoco.ModelError::ResponseParse(
      "qwen compact produced an empty summary",
    )
  }
  @compact_summary.build_replace_result(summary, tail)
}

///|
/// Construct the Qwen `ModelProfile`.
pub fn qwen_profile(
  config~ : QwenWireConfig = QwenWireConfig::default(),
) -> @profile.ModelProfile {
  {
    id: "qwen",
    matches: qwen_matches,
    compact_threshold: None,
    prepare_request: fn(messages, tools, options, _req_ctx) {
      { messages, tools, options, strip_injected_tail: false, }
    },
    wire_hooks: fn(_req_ctx) {
      {
        patch_body: fn(body, rctx) { qwen_patch_chat_body(body, rctx, config~) },
        inspect_stream: None,
        on_http_error: None,
        explicit_terminal_required: fn(_rctx) { false },
      }
    },
    should_retry_low_effort: fn(_completion, _req_ctx) { false },
    compact: Some(qwen_compact),
  }
}
