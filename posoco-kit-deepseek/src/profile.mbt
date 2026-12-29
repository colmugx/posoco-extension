///|
/// DeepSeek `ModelProfile` implementation composing every DeepSeek serving
/// contract rule into a single pluggable unit.

///|
/// Default DeepSeek auto-compact trigger threshold (80% of context window).
pub const DEEPSEEK_COMPACT_THRESHOLD : Double = 0.80

///|
/// Construct a `ModelProfile` for DeepSeek models.
pub fn deepseek_profile(
  policy~ : DeepSeekPolicy = DeepSeekPolicy::default_protections(),
  prompt_profile~ : String = "unknown",
  inject_convergence~ : Bool = true,
  ctx~ : @devkit.ExtContext = @devkit.ExtContext::default(),
  source~ : String = "posoco-kit-deepseek",
) -> @profile.ModelProfile {
  {
    id: "deepseek",
    matches: deepseek_matches,
    compact_threshold: Some(DEEPSEEK_COMPACT_THRESHOLD),
    prepare_request: fn(messages, tools, options, _req_ctx) {
      let ordered = canonical_tool_order(tools)
      let wire_messages = messages.copy()
      let injected = inject_convergence &&
        ordered.length() > 0 &&
        repeated_tool_calls(messages)
      if injected {
        wire_messages.push(
          @posoco.Message::UserMessage(content=[
            @posoco.Content::Text(convergence_instruction()),
          ]),
        )
      }
      {
        messages: wire_messages,
        tools: ordered,
        options,
        strip_injected_tail: injected,
      }
    },
    wire_hooks: fn(_req_ctx) {
      {
        patch_body: fn(body, rctx) {
          deepseek_patch_chat_body(body, rctx, prompt_profile~)
        },
        inspect_stream: Some(fn(acc, done) {
          match policy.observe(acc, done~) {
            None => @profile.StreamVerdict::Continue
            Some(breach) => {
              if breach is ReasoningBreach::RepetitionDetected {
                ctx.warn(
                  source~,
                  code="deepseek.reasoning_repetition_detected",
                  message="Repeated reasoning suffix detected; aborting stream",
                )
              }
              @profile.StreamVerdict::Abort(
                category=breach.category(),
                message=breach.message(),
              )
            }
          }
        }),
        on_http_error: None,
        explicit_terminal_required: fn(rctx) {
          if rctx.capabilities.wire != @profile.WireProtocol::ChatCompletions {
            return false
          }
          rctx.thinking &&
          rctx.effort != Some("none") &&
          rctx.effort != Some("off")
        },
      }
    },
    should_retry_low_effort: fn(completion, _req_ctx) {
      policy.recover_on_reasoning_exhaustion &&
      can_retry_reasoning_exhaustion(completion)
    },
    compact: Some(deepseek_compact),
  }
}
