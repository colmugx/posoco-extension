///|
/// OpenAI GPT / o-series / Codex model-family rules (pure wire policy only;
/// Codex OAuth, WebSocket transport, gzip, and V2 compaction stay in
/// `posoco-ext-openai`).

///|
/// Match OpenAI model identities, including model-named routing groups
/// (`openai/gpt-5`, `codex/gpt-responses`, `group/gpt-5`, `o3-mini`).
pub fn openai_matches(identity : @profile.ModelIdentity) -> Bool {
  let slug = identity.slug
  slug.has_prefix("gpt-") ||
  slug.has_prefix("o1") ||
  slug.has_prefix("o3") ||
  slug.has_prefix("o4") ||
  slug.has_prefix("codex")
}

///|
/// True for reasoning-only families or `gpt-5*` when reasoning is active,
/// where sending `temperature` produces HTTP 400 "Unsupported parameter".
pub fn openai_is_reasoning_model(slug : String) -> Bool {
  slug.has_prefix("o1") ||
  slug.has_prefix("o3") ||
  slug.has_prefix("o4") ||
  slug.has_prefix("gpt-5") ||
  slug.has_prefix("codex")
}

///|
/// Patch a Responses or Chat Completions request body for OpenAI models.
pub fn openai_patch_wire_body(
  body : Map[String, Json],
  req_ctx : @profile.RequestContext,
  send_prompt_cache_key~ : Bool = true,
) -> Unit {
  if req_ctx.thinking && openai_is_reasoning_model(req_ctx.identity.slug) {
    ignore(body.remove("temperature"))
  }
  if req_ctx.capabilities.wire == @profile.WireProtocol::Responses &&
    !req_ctx.is_compact &&
    send_prompt_cache_key &&
    req_ctx.capabilities.allows_prompt_cache_key &&
    !body.contains("prompt_cache_key") {
    match req_ctx.session_id {
      Some(sid) if !sid.is_empty() =>
        body["prompt_cache_key"] = Json::string(
          @chatkit.derive_prompt_cache_key(sid),
        )
      _ => ()
    }
  }
}

///|
/// Construct the OpenAI `ModelProfile`.
pub fn openai_profile(
  send_prompt_cache_key~ : Bool = true,
) -> @profile.ModelProfile {
  {
    id: "openai",
    matches: openai_matches,
    compact_threshold: None,
    prepare_request: fn(messages, tools, options, req_ctx) {
      let adjusted_options = if req_ctx.thinking &&
        openai_is_reasoning_model(req_ctx.identity.slug) {
        { ..options, temperature: None, }
      } else {
        options
      }
      {
        messages,
        tools,
        options: adjusted_options,
        strip_injected_tail: false,
      }
    },
    wire_hooks: fn(_req_ctx) {
      {
        patch_body: fn(body, rctx) {
          openai_patch_wire_body(body, rctx, send_prompt_cache_key~)
        },
        inspect_stream: None,
        on_http_error: None,
        explicit_terminal_required: fn(_rctx) { false },
      }
    },
    should_retry_low_effort: fn(_completion, _req_ctx) { false },
    compact: None,
  }
}
