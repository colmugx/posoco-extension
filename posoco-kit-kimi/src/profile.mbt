///|
/// Construct the Kimi/Moonshot `ModelProfile`.
pub fn kimi_profile(
  send_prompt_cache_key~ : Bool = true,
  rejection_state~ : Ref[Bool]? = None,
) -> @profile.ModelProfile {
  let shared_state = match rejection_state {
    Some(state) => state
    None => Ref(false)
  }
  {
    id: "kimi",
    matches: kimi_matches,
    compact_threshold: Some(KIMI_COMPACT_THRESHOLD),
    prepare_request: fn(messages, tools, options, req_ctx) {
      let sanitized = kimi_sanitize_messages(messages)
      let adjusted_options = if req_ctx.capabilities.wire ==
        @profile.WireProtocol::Responses {
        { ..options, temperature: None, }
      } else {
        options
      }
      {
        messages: sanitized,
        tools,
        options: adjusted_options,
        strip_injected_tail: false,
      }
    },
    wire_hooks: fn(_req_ctx) {
      {
        patch_body: fn(body, rctx) {
          kimi_patch_wire_body(
            body,
            rctx,
            send_prompt_cache_key~,
            rejection_state=Some(shared_state),
          )
        },
        inspect_stream: None,
        on_http_error: Some(fn(_status, body_text) {
          kimi_learn_prompt_cache_key_rejection(shared_state, body_text)
        }),
        explicit_terminal_required: fn(_rctx) { false },
      }
    },
    should_retry_low_effort: fn(_completion, _req_ctx) { false },
    compact: Some(kimi_compact),
  }
}
