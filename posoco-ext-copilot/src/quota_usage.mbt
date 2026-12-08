///|
/// GitHub Copilot subscription quota reporting backed by
/// `GET https://api.github.com/copilot_internal/user`.
///
/// The endpoint returns `quota_snapshots` (`premium_interactions`, `chat`,
/// `completions`) alongside `quota_reset_date_utc` / `quota_reset_date`.
/// Missing or malformed quota snapshots fail explicitly rather than
/// fabricating `0%` readings.

///|
#derive(Eq, Debug)
pub(all) struct CopilotQuotaWindow {
  used_percent : Double
  remaining : Int32?
  entitlement : Int32?
  unlimited : Bool
  overage_permitted : Bool
  reset_at_ms : Int64?
  rate_limited : Bool
}

///|
pub extend CopilotQuotaWindow with Eq::{not_equal, equal}

///|
pub extend CopilotQuotaWindow with @moonbitlang/core/debug.Debug::{to_repr}

///|
#derive(Eq, Debug)
pub(all) struct CopilotUsage {
  premium_interactions : CopilotQuotaWindow?
  chat : CopilotQuotaWindow?
  completions : CopilotQuotaWindow?
  reset_at_ms : Int64?
  fetched_at_ms : Int64
}

///|
pub extend CopilotUsage with Eq::{not_equal, equal}

///|
pub extend CopilotUsage with @moonbitlang/core/debug.Debug::{to_repr}

///|
fn copilot_non_negative_double(value : Json?) -> Double? {
  match value {
    Some(Json::Number(n, ..)) =>
      if n >= 0.0 && n == n && n < 1.0e15 {
        Some(n)
      } else {
        None
      }
    _ => None
  }
}

///|
fn copilot_non_negative_int(value : Json?) -> Int32? {
  match value {
    Some(Json::Number(n, ..)) => {
      if n.is_nan() || n.is_inf() || n < 0.0 || n > 2147483647.0 {
        return None
      }
      let i = n.to_int()
      if i.to_double() == n {
        Some(i)
      } else {
        None
      }
    }
    _ => None
  }
}

///|
fn clamp_percent(value : Double) -> Double {
  if value < 0.0 {
    0.0
  } else if value > 100.0 {
    100.0
  } else {
    value
  }
}

///|
fn parse_copilot_reset_ms(fields : Map[String, Json]) -> Int64? {
  match copilot_string(fields.get("quota_reset_date_utc")) {
    Some(text) =>
      match @ratelimit.parse_reset_timestamp(text, now_ms=0L) {
        Some(ts) => return Some(ts)
        None => ()
      }
    None => ()
  }
  match copilot_string(fields.get("quota_reset_date")) {
    Some(text) =>
      match @ratelimit.parse_reset_timestamp(text, now_ms=0L) {
        Some(ts) => Some(ts)
        None => @ratelimit.parse_reset_timestamp(text + "T00:00:00Z", now_ms=0L)
      }
    None => None
  }
}

///|
fn parse_copilot_quota_window(
  fields : Map[String, Json],
  label : String,
  fallback_reset_at_ms : Int64?,
) -> Result[CopilotQuotaWindow, String] {
  let unlimited = copilot_is_true(fields.get("unlimited"))
  let overage_permitted = copilot_is_true(fields.get("overage_permitted"))
  let remaining = copilot_non_negative_int(fields.get("remaining"))
  let entitlement = copilot_non_negative_int(fields.get("entitlement"))
  let reset_at_ms = match copilot_string(fields.get("timestamp_utc")) {
    Some(text) =>
      match @ratelimit.parse_reset_timestamp(text, now_ms=0L) {
        Some(ts) => Some(ts)
        None => fallback_reset_at_ms
      }
    None => fallback_reset_at_ms
  }
  let used_percent = if unlimited {
    0.0
  } else {
    match copilot_non_negative_double(fields.get("percent_remaining")) {
      Some(pct_remaining) => clamp_percent(100.0 - pct_remaining)
      None =>
        match (entitlement, remaining) {
          (Some(total), Some(rem)) if total > 0 => {
            let used = total - rem
            clamp_percent(used.to_double() * 100.0 / total.to_double())
          }
          _ =>
            return Err(
              "Copilot quota snapshot \{label} is missing percent_remaining and entitlement/remaining",
            )
        }
    }
  }
  let exhausted = !unlimited && (used_percent >= 100.0 || remaining == Some(0))
  let rate_limited = exhausted && !overage_permitted
  Ok({
    used_percent,
    remaining,
    entitlement,
    unlimited,
    overage_permitted,
    reset_at_ms,
    rate_limited,
  })
}

///|
/// Parse a `/copilot_internal/user` payload into structured Copilot quota
/// windows without performing I/O.
pub fn parse_copilot_usage(
  payload : Json,
  fetched_at_ms~ : Int64,
) -> Result[CopilotUsage, String] {
  let root = match payload {
    Json::Object(fields) => fields
    _ => return Err("Copilot user response must be a JSON object")
  }
  let reset_at_ms = parse_copilot_reset_ms(root)
  let snapshots = match root.get("quota_snapshots") {
    Some(Json::Object(fields)) => fields
    _ => return Err("Copilot user response is missing quota_snapshots")
  }
  let premium_interactions = match snapshots.get("premium_interactions") {
    Some(Json::Object(fields)) =>
      match
        parse_copilot_quota_window(fields, "premium_interactions", reset_at_ms) {
        Ok(window) => Some(window)
        Err(err) => return Err(err)
      }
    None | Some(Json::Null) => None
    Some(_) =>
      return Err(
        "Copilot quota_snapshots.premium_interactions must be an object",
      )
  }
  let chat = match snapshots.get("chat") {
    Some(Json::Object(fields)) =>
      match parse_copilot_quota_window(fields, "chat", reset_at_ms) {
        Ok(window) => Some(window)
        Err(err) => return Err(err)
      }
    None | Some(Json::Null) => None
    Some(_) => return Err("Copilot quota_snapshots.chat must be an object")
  }
  let completions = match snapshots.get("completions") {
    Some(Json::Object(fields)) =>
      match parse_copilot_quota_window(fields, "completions", reset_at_ms) {
        Ok(window) => Some(window)
        Err(err) => return Err(err)
      }
    None | Some(Json::Null) => None
    Some(_) =>
      return Err("Copilot quota_snapshots.completions must be an object")
  }
  if premium_interactions is None && chat is None && completions is None {
    return Err("Copilot quota_snapshots contains no recognized quota windows")
  }
  Ok({ premium_interactions, chat, completions, reset_at_ms, fetched_at_ms, })
}

///|
/// Fetch and decode live Copilot subscription quota from
/// `/copilot_internal/user` using the provider's OAuth transport.
pub async fn fetch_copilot_usage(
  access_token : String,
  transport~ : &@oauth.OAuthHttpTransport = @oauth.DefaultOAuthHttpTransport::DefaultOAuthHttpTransport(),
  now_ms~ : () -> Int64 = fn() { @async.now() },
) -> Result[CopilotUsage, String] {
  if access_token.length() == 0 {
    return Err("Copilot quota probe requires a non-empty OAuth access token")
  }
  let headers = copilot_headers()
  headers["Authorization"] = "Bearer " + access_token
  headers["X-GitHub-Api-Version"] = "2025-04-01"
  let fetched_at_ms = now_ms()
  let response = transport.get(copilot_user_url, headers) catch {
    @oauth.OAuthError::HttpError(detail) =>
      return Err("Copilot usage request failed: " + detail)
    @oauth.OAuthError::ParseError(detail) =>
      return Err("Copilot usage parse error: " + detail)
    @oauth.OAuthError::InvalidGrant =>
      return Err("Copilot usage request failed: invalid grant")
    @oauth.OAuthError::AccessDenied =>
      return Err("Copilot usage request failed: access denied")
    @oauth.OAuthError::ExpiredToken =>
      return Err("Copilot usage request failed: expired token")
    @oauth.OAuthError::Cancelled =>
      return Err("Copilot usage request failed: cancelled")
    _ => return Err("Copilot usage request failed")
  }
  if response.status < 200 || response.status >= 300 {
    return Err("Copilot usage HTTP status=" + response.status.to_string())
  }
  let payload = @json.parse(response.body) catch {
    err => return Err("Copilot usage JSON parse failed: " + err.to_string())
  }
  parse_copilot_usage(payload, fetched_at_ms~)
}

///|
fn copilot_window_reading(
  window : String,
  data : CopilotQuotaWindow,
  fetched_at_ms : Int64,
) -> @posoco.QuotaReading {
  {
    window,
    used_percent: Some(data.used_percent),
    amount: None,
    available: Some(!data.rate_limited),
    reset_at_ms: data.reset_at_ms,
    fetched_at_ms,
  }
}

///|
/// Pull-style quota source implementing both `@posoco.QuotaPort` and
/// `@devkit.QuotaSource` so hosts and `/status` can read live Copilot
/// subscription allowances (`premium_interactions`, `chat`, `completions`).
pub(all) struct CopilotQuotaSource {
  access_token : String
  transport : &@oauth.OAuthHttpTransport
  now_ms : () -> Int64
}

///|
pub fn CopilotQuotaSource::CopilotQuotaSource(
  access_token~ : String,
  transport~ : &@oauth.OAuthHttpTransport = @oauth.DefaultOAuthHttpTransport::DefaultOAuthHttpTransport(),
  now_ms~ : () -> Int64 = fn() { @async.now() },
) -> CopilotQuotaSource {
  { access_token, transport, now_ms, }
}

///|
pub impl @posoco.QuotaPort for CopilotQuotaSource with fn read_quota(
  self : CopilotQuotaSource,
) -> Result[Array[@posoco.QuotaReading], String] {
  match
    fetch_copilot_usage(
      self.access_token,
      transport=self.transport,
      now_ms=self.now_ms,
    ) {
    Err(message) => Err(message)
    Ok(usage) => {
      let readings : Array[@posoco.QuotaReading] = []
      match usage.premium_interactions {
        Some(window) =>
          readings.push(
            copilot_window_reading(
              "premium_interactions",
              window,
              usage.fetched_at_ms,
            ),
          )
        None => ()
      }
      match usage.chat {
        Some(window) =>
          readings.push(
            copilot_window_reading("chat", window, usage.fetched_at_ms),
          )
        None => ()
      }
      match usage.completions {
        Some(window) =>
          readings.push(
            copilot_window_reading("completions", window, usage.fetched_at_ms),
          )
        None => ()
      }
      Ok(readings)
    }
  }
}

///|
pub impl @devkit.QuotaSource for CopilotQuotaSource with fn read(
  self : CopilotQuotaSource,
) -> Result[Array[@posoco.QuotaReading], String] {
  self.read_quota()
}

///|
pub extend CopilotQuotaSource with @posoco.QuotaPort::{read_quota}

///|
pub extend CopilotQuotaSource with @devkit.QuotaSource::{read}
