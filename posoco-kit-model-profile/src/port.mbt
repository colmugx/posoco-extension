///|
/// Generic ModelPort decorator applying a `ModelProfile` around an inner wire
/// port. Transport-level hooks (`patch_body`, `inspect_stream`, `on_http_error`)
/// are obtained from `profile.hooks(ctx)` by the wire port itself.
struct ProfiledModelPort {
  inner : &@posoco.ModelPort
  profile : ModelProfile
  identity : ModelIdentity
  capabilities : EndpointCapabilities
  thinking : Bool
  effort : String?
  retry_at_low : (() -> &@posoco.ModelPort)?
  compact_call : (async (
    Array[@posoco.Message],
    Array[@posoco.ToolDef],
    @posoco.ChatOptions,
    Bool,
    Bool,
  ) -> @posoco.Completion raise @posoco.ModelError)?
  ctx : @devkit.ExtContext
  source : String
}

///|
pub fn profiled_model_port(
  inner~ : &@posoco.ModelPort,
  profile~ : ModelProfile,
  identity~ : ModelIdentity,
  capabilities~ : EndpointCapabilities,
  thinking~ : Bool = false,
  effort~ : String? = None,
  retry_at_low~ : (() -> &@posoco.ModelPort)? = None,
  compact_call~ : (async (
    Array[@posoco.Message],
    Array[@posoco.ToolDef],
    @posoco.ChatOptions,
    Bool,
    Bool,
  ) -> @posoco.Completion raise @posoco.ModelError)? = None,
  ctx~ : @devkit.ExtContext = @devkit.ExtContext::default(),
  source~ : String = "posoco-kit-model-profile",
) -> &@posoco.ModelPort {
  ProfiledModelPort::{
    inner,
    profile,
    identity,
    capabilities,
    thinking,
    effort,
    retry_at_low,
    compact_call,
    ctx,
    source,
  }
}

///|
fn ProfiledModelPort::request_context(
  self : ProfiledModelPort,
  scope : @posoco.InvocationScope,
  tools_present : Bool,
  streaming : Bool,
  is_compact~ : Bool = false,
) -> RequestContext {
  let sid = scope.session_id.to_string()
  RequestContext::RequestContext(
    identity=self.identity,
    capabilities=self.capabilities,
    session_id=if sid.is_empty() { None } else { Some(sid) },
    tools_present~,
    streaming~,
    thinking=self.thinking,
    effort=self.effort,
    is_compact~,
  )
}

///|
pub impl @posoco.ModelPort for ProfiledModelPort with fn chat(
  self : ProfiledModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  stream : @posoco.StreamMode,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  let original_messages = messages.to_owned()
  let streaming = stream is Stream(_)
  let req_ctx = self.request_context(scope, !tools.is_empty(), streaming)
  let prepared = self.profile.prepare(
    original_messages, tools, options, req_ctx,
  )
  let restore = fn(result : @posoco.ModelCallResult) {
    if prepared.strip_injected_tail {
      @posoco.ModelCallResult::{
        completion: result.completion,
        processed_messages: original_messages,
      }
    } else {
      result
    }
  }
  match stream {
    @posoco.StreamMode::NoStream => {
      let first = self.inner.chat(
        scope,
        prepared.messages[:],
        prepared.tools,
        prepared.options,
        @posoco.StreamMode::NoStream,
      )
      match self.retry_at_low {
        Some(retry) =>
          if (self.profile.should_retry_low_effort)(first.completion, req_ctx) {
            self.ctx.warn(
              source=self.source,
              code="\{self.profile.id}.reasoning_exhaustion_recovery",
              message="Retrying nonstream reasoning-only length cutoff once at low effort",
            )
            restore(
              retry().chat(
                scope,
                prepared.messages[:],
                prepared.tools,
                prepared.options,
                @posoco.StreamMode::NoStream,
              ),
            )
          } else {
            restore(first)
          }
        None => restore(first)
      }
    }
    mode =>
      restore(
        self.inner.chat(
          scope,
          prepared.messages[:],
          prepared.tools,
          prepared.options,
          mode,
        ),
      )
  }
}

///|
pub impl @posoco.ModelPort for ProfiledModelPort with fn compact(
  self : ProfiledModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  trigger : @posoco.CompactTrigger,
) -> @posoco.CompactResult raise @posoco.ModelError {
  match (self.profile.compact, self.compact_call) {
    (Some(compact_fn), Some(call_model)) => {
      let cfg = self.inner.provider_config()
      let window = match scope.pressure {
        Some(pressure) =>
          match pressure.window_tokens {
            Some(w) => Some(w)
            None => cfg.context_window
          }
        None => cfg.context_window
      }
      compact_fn({
        scope,
        messages: messages.to_owned(),
        tools,
        options,
        trigger,
        context_window: window,
        identity: self.identity,
        capabilities: self.capabilities,
        call_model,
      })
    }
    _ => self.inner.compact(scope, messages, tools, options, trigger)
  }
}

///|
pub impl @posoco.ModelPort for ProfiledModelPort with fn provider_config(
  self : ProfiledModelPort,
) -> @posoco.ProviderConfig {
  let inner_cfg = self.inner.provider_config()
  let threshold = match inner_cfg.compact_threshold {
    Some(t) => Some(t)
    None =>
      match (inner_cfg.context_window, self.profile.compact_threshold) {
        (Some(w), Some(t)) if w > 0 => Some(t)
        _ => None
      }
  }
  @posoco.ProviderConfig::ProviderConfig(
    reasoning_effort_values=inner_cfg.reasoning_effort_values,
    context_window=inner_cfg.context_window,
    compact_threshold=threshold,
  )
}

///|
pub extend ProfiledModelPort with @posoco.ModelPort::{
  provider_config,
  chat,
  compact,
}
