///|
/// Typed rate-limit recovery decorator for GitHub Copilot slots.
///
/// When the underlying `CustomModelPort` raises `ModelError::RateLimited`
/// without a `reset_at_ms`, this decorator probes `/copilot_internal/user`
/// and populates `reset_at_ms` from the exhausted quota snapshot
/// (`premium_interactions` -> `chat` -> `completions`) so the host's
/// rate-limit guard can schedule exact automatic recovery. A failed probe or
/// non-exhausted snapshot keeps the original error untouched — never a
/// fabricated reset timestamp.

///|
fn copilot_binding_reset(usage : CopilotUsage) -> Int64? {
  match usage.premium_interactions {
    Some(window) if window.rate_limited =>
      match window.reset_at_ms {
        Some(ts) => return Some(ts)
        None => return usage.reset_at_ms
      }
    _ => ()
  }
  match usage.chat {
    Some(window) if window.rate_limited =>
      match window.reset_at_ms {
        Some(ts) => return Some(ts)
        None => return usage.reset_at_ms
      }
    _ => ()
  }
  match usage.completions {
    Some(window) if window.rate_limited =>
      match window.reset_at_ms {
        Some(ts) => return Some(ts)
        None => return usage.reset_at_ms
      }
    _ => ()
  }
  None
}

///|
async fn copilot_enrich_rate_limit(
  access_token : String,
  transport : &@oauth.OAuthHttpTransport,
  now_ms : () -> Int64,
  info : @posoco.RateLimitInfo,
) -> @posoco.ModelError {
  match info.reset_at_ms {
    Some(_) => @posoco.ModelError::RateLimited(info)
    None =>
      match fetch_copilot_usage(access_token, transport~, now_ms~) {
        Ok(usage) =>
          match copilot_binding_reset(usage) {
            Some(reset_at_ms) =>
              @posoco.ModelError::RateLimited({
                ..info,
                reset_at_ms: Some(reset_at_ms),
              })
            None => @posoco.ModelError::RateLimited(info)
          }
        Err(_) => @posoco.ModelError::RateLimited(info)
      }
  }
}

///|
/// `ModelPort` decorator that forwards `chat`, `compact`, and
/// `provider_config` to the wrapped wire port and enriches `RateLimited`
/// errors with authoritative reset timestamps from Copilot quota snapshots.
pub(all) struct CopilotRateLimitModelPort {
  inner : &@posoco.ModelPort
  access_token : String
  transport : &@oauth.OAuthHttpTransport
  now_ms : () -> Int64
}

///|
pub fn CopilotRateLimitModelPort::CopilotRateLimitModelPort(
  inner~ : &@posoco.ModelPort,
  access_token~ : String,
  transport~ : &@oauth.OAuthHttpTransport = @oauth.DefaultOAuthHttpTransport::DefaultOAuthHttpTransport(),
  now_ms~ : () -> Int64 = fn() { @async.now() },
) -> CopilotRateLimitModelPort {
  { inner, access_token, transport, now_ms, }
}

///|
pub impl @posoco.ModelPort for CopilotRateLimitModelPort with fn chat(
  self : CopilotRateLimitModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  stream : @posoco.StreamMode,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  let result = Ok(self.inner.chat(scope, messages, tools, options, stream)) catch {
    error => Err(error)
  }
  match result {
    Ok(value) => value
    Err(@posoco.ModelError::RateLimited(info)) => {
      let enriched = copilot_enrich_rate_limit(
        self.access_token,
        self.transport,
        self.now_ms,
        info,
      ) catch {
        _ => @posoco.ModelError::RateLimited(info)
      }
      raise enriched
    }
    Err(error) => raise error
  }
}

///|
pub impl @posoco.ModelPort for CopilotRateLimitModelPort with fn compact(
  self : CopilotRateLimitModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  trigger : @posoco.CompactTrigger,
) -> @posoco.CompactResult raise @posoco.ModelError {
  let result = Ok(self.inner.compact(scope, messages, tools, options, trigger)) catch {
    error => Err(error)
  }
  match result {
    Ok(value) => value
    Err(@posoco.ModelError::RateLimited(info)) => {
      let enriched = copilot_enrich_rate_limit(
        self.access_token,
        self.transport,
        self.now_ms,
        info,
      ) catch {
        _ => @posoco.ModelError::RateLimited(info)
      }
      raise enriched
    }
    Err(error) => raise error
  }
}

///|
pub impl @posoco.ModelPort for CopilotRateLimitModelPort with fn provider_config(
  self : CopilotRateLimitModelPort,
) -> @posoco.ProviderConfig {
  self.inner.provider_config()
}

///|
pub extend CopilotRateLimitModelPort with @posoco.ModelPort::{
  provider_config,
  chat,
  compact,
}
