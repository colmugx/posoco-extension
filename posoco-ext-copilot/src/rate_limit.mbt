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
/// `ModelPort` decorator for Copilot slots. It forwards `chat`, `compact`, and
/// `provider_config` to the wrapped wire port, renews a rotating OAuth grant
/// before a call would spend an expired access token, and enriches
/// `RateLimited` errors with authoritative reset timestamps from Copilot quota
/// snapshots.
pub(all) struct CopilotRateLimitModelPort {
  inner : &@posoco.ModelPort
  /// The grant every Copilot slot in one catalog shares: one rotation is
  /// visible to its siblings and costs exactly one refresh token.
  live : Ref[@oauth.Credential]
  /// Provider that rotates the grant; `None` fails closed at expiry instead of
  /// retrying with a dead access token.
  oauth : &@oauth.OAuthProvider?
  /// Where a rotated grant is written. `None` keeps it in memory only.
  store : &@oauth.ProviderCredentialStore?
  transport : &@oauth.OAuthHttpTransport
  now_ms : () -> Int64
}

///|
pub fn CopilotRateLimitModelPort::CopilotRateLimitModelPort(
  inner~ : &@posoco.ModelPort,
  live~ : Ref[@oauth.Credential],
  oauth~ : &@oauth.OAuthProvider? = None,
  store~ : &@oauth.ProviderCredentialStore? = None,
  transport~ : &@oauth.OAuthHttpTransport = @oauth.DefaultOAuthHttpTransport::DefaultOAuthHttpTransport(),
  now_ms~ : () -> Int64 = fn() { @async.now() },
) -> CopilotRateLimitModelPort {
  { inner, live, oauth, store, transport, now_ms, }
}

///|
/// Stable text for a failed renewal. `OAuthError` carries no `Display` in this
/// package's scope, and the two message-bearing variants are the only ones a
/// host needs for a bug report.
fn oauth_error_detail(error : @oauth.OAuthError) -> String {
  match error {
    @oauth.OAuthError::HttpError(message) => "http: " + message
    @oauth.OAuthError::ParseError(message) => "parse: " + message
    @oauth.OAuthError::AuthPending => "authorization pending"
    @oauth.OAuthError::SlowDown => "slow down"
    @oauth.OAuthError::AccessDenied => "access denied"
    @oauth.OAuthError::ExpiredToken => "expired grant"
    @oauth.OAuthError::InvalidGrant => "invalid grant"
    @oauth.OAuthError::Cancelled => "cancelled"
  }
}

///|
/// Replace the shared grant when its access token reached the expiry margin.
/// A sibling slot may rotate first; GitHub then rejects our refresh token, so a
/// rejected refresh re-reads the shared grant and keeps an advanced one rather
/// than failing a call another slot already fixed.
async fn CopilotRateLimitModelPort::ensure_fresh(
  self : CopilotRateLimitModelPort,
) -> Unit raise @posoco.ModelError {
  let snapshot = self.live.val
  if !snapshot.is_expired((@async.now() / 1000L).to_int()) {
    return
  }
  let oauth = match self.oauth {
    Some(oauth) => oauth
    None =>
      raise @posoco.ModelError::Transport(
        "GitHub Copilot grant expired and this host cannot rotate it; log in again",
      )
  }
  // A sibling slot may win the race. GitHub invalidates the previous pair, so
  // a rejected refresh keeps an already-rotated shared grant instead of
  // failing a call another slot just fixed.
  let outcome : Result[@oauth.Credential, @oauth.OAuthError] = Ok(
    oauth.refresh(snapshot),
  ) catch {
    error => Err(error)
  }
  let renewed = match outcome {
    Ok(updated) => updated
    Err(@oauth.OAuthError::InvalidGrant) => {
      let advanced = self.live.val
      if advanced.access_token != snapshot.access_token {
        return
      }
      raise @posoco.ModelError::Transport(
        "GitHub Copilot grant was revoked or expired; log in again",
      )
    }
    Err(error) =>
      raise @posoco.ModelError::Transport(
        "GitHub Copilot grant renewal failed: " + oauth_error_detail(error),
      )
  }
  // Serve the rotated token even when persisting it fails: this process stays
  // usable, and the persistence failure is reported rather than reappearing as
  // a silent re-login tomorrow.
  self.live.val = renewed
  match self.store {
    Some(store) =>
      store.write(
        copilot_provider_id,
        @oauth.ProviderCredential::OAuth(renewed),
      ) catch {
        _ =>
          raise @posoco.ModelError::Transport(
            "GitHub Copilot rotated grant could not be persisted; log in again after this session",
          )
      }
    None => ()
  }
  copilot_register_quota_source(renewed.access_token, self.transport)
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
  self.ensure_fresh()
  let result = Ok(self.inner.chat(scope, messages, tools, options, stream)) catch {
    error => Err(error)
  }
  match result {
    Ok(value) => value
    Err(@posoco.ModelError::RateLimited(info)) => {
      let enriched = copilot_enrich_rate_limit(
        self.live.val.access_token,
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
  self.ensure_fresh()
  let result = Ok(self.inner.compact(scope, messages, tools, options, trigger)) catch {
    error => Err(error)
  }
  match result {
    Ok(value) => value
    Err(@posoco.ModelError::RateLimited(info)) => {
      let enriched = copilot_enrich_rate_limit(
        self.live.val.access_token,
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
