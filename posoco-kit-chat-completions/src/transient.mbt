///|
/// Transient-failure classification shared by every chat-completions
/// provider: the HTTP/SSE message shapes this kit's http_utils and SSE
/// processors produce. The router-level retry policy (posoco-ext-llm) keys
/// off this predicate, so a provider inherits retrying by emitting these
/// shapes — no per-provider retry wrapper.
///
/// Retryable:
/// - `ResponseParse` "SSE truncated" — marker-less stream EOF.
/// - `Transport` "stage=read_stream" — mid-stream connection reset.
/// - `Transport` with an HTTP 408 or 5xx status (`status=NNN`, `status_NNN`,
///   `status: NNN`, `HTTP NNN`, `HTTP status: NNN`).
/// - `Transport` without any HTTP status marker — connection-establishment and
///   transfer-phase network noise (DNS resolution failures, connection
///   refused, connect/read timeouts, socket resets before a status exists),
///   unless the message marks a deterministic outcome
///   (`deterministic_transport`).
///
/// Never retryable: `RateLimited` (429 belongs to the rate-limit resume
/// domain), marked 401/403 and other deterministic 4xx, `RequestBuild`,
/// ordinary parse failures, provider-declared terminal failures
/// (`category=provider_error` / `category=not_completed` /
/// `stage=response.error`), client/URL construction failures
/// (`stage=create_client` / `stage=split_url`), and user-initiated
/// cancellations ("cancel"/"abort" in the transport detail).
pub fn is_transient_model_error(error : @posoco.ModelError) -> Bool {
  match error {
    @posoco.ModelError::ResponseParse(msg) => msg.contains("SSE truncated")
    @posoco.ModelError::Transport(msg) => transient_transport(msg)
    _ => false
  }
}

///|
/// Transport-verdict rules, most-specific first:
/// 1. user-initiated cancellations never retry;
/// 2. mid-stream read resets stay retryable (existing contract);
/// 3. a parsed 408/5xx HTTP status is retryable;
/// 4. any other parsed HTTP status is a deterministic HTTP verdict — 429 and
///    other 4xx fail fast;
/// 5. unmarked transport failures are network noise and retry unless the
///    message marks a deterministic outcome.
fn transient_transport(msg : String) -> Bool {
  if cancellation_text(msg) {
    return false
  }
  if msg.contains("stage=read_stream") {
    return true
  }
  if transient_status(msg) {
    return true
  }
  match extract_http_status(msg) {
    Some(_) => false
    None => !deterministic_transport(msg)
  }
}

///|
/// Deterministic unmarked transport outcomes retrying cannot fix:
/// - provider-declared terminal failures (SSE error events,
///   `response.failed`/`response.incomplete`, structured API errors) are the
///   provider's answer, not network noise;
/// - client construction and URL shaping are configuration errors;
/// - user-initiated cancellations must never restart the turn.
fn deterministic_transport(msg : String) -> Bool {
  msg.contains("category=provider_error") ||
  msg.contains("category=not_completed") ||
  msg.contains("stage=response.error") ||
  msg.contains("stage=create_client") ||
  msg.contains("stage=split_url") ||
  cancellation_text(msg)
}

///|
fn cancellation_text(msg : String) -> Bool {
  let lower = msg.to_lower()
  lower.contains("cancel") || lower.contains("abort")
}

///|
/// Parse an HTTP status code from the common provider/gateway diagnostic shapes:
/// - `status=502`, `status_503`, `status: 503`, `status:503`
/// - `http status: 502`, `http status 502`, `http 502`
/// Returns `None` when no 3-digit HTTP status marker (100..599) is present.
pub fn extract_http_status(msg : String) -> Int32? {
  let lower = msg.to_lower()
  for
    prefix in [
      "status=", "status_", "status:", "http status:", "http status ", "http ",
    ] {
    match find_status_after(lower, prefix) {
      Some(code) => return Some(code)
      None => ()
    }
  }
  None
}

///|
fn find_status_after(text : String, prefix : String) -> Int32? {
  let mut search_from = 0
  let n = text.length()
  let plen = prefix.length()
  while search_from + plen <= n {
    let slice = text.clamped_view(start=search_from).to_owned()
    let found = match slice.find(prefix) {
      Some(rel) => search_from + rel
      None => return None
    }
    let mut i = found + plen
    while i < n && text[i] == ' ' {
      i += 1
    }
    let mut value = 0
    let mut count = 0
    while i < n && count < 3 {
      let ch = text[i]
      if ch >= '0' && ch <= '9' {
        value = value * 10 + (ch - '0').to_int()
        count += 1
        i += 1
      } else {
        break
      }
    }
    let boundary_ok = i >= n || text[i] < '0' || text[i] > '9'
    if count == 3 && boundary_ok && value >= 100 && value <= 599 {
      return Some(value)
    }
    search_from = found + plen
  }
  None
}

///|
fn transient_status(msg : String) -> Bool {
  match extract_http_status(msg) {
    Some(code) => code == 408 || (code >= 500 && code <= 599)
    None => false
  }
}
