///|
/// The client id belongs to an OAuth application authorized for this integration.
/// Do not reuse another editor's identity. All credential-bearing requests use
/// fixed GitHub origins; enterprise-specific domains are deliberately deferred.
pub(all) struct CopilotOAuth {
  client_id : String
  transport : &@oauth.OAuthHttpTransport
}

///|
pub fn CopilotOAuth::CopilotOAuth(
  client_id : String,
  transport~ : &@oauth.OAuthHttpTransport,
) -> CopilotOAuth {
  { client_id, transport, }
}

///|
let copilot_provider_id : String = "github-copilot"

///|
let copilot_exchange_url : String = "https://api.github.com/copilot_internal/v2/token"

///|
fn copilot_json_object(body : String) -> Map[String, Json] raise @oauth.OAuthError {
  let value = @json.parse(body) catch {
    _ => raise @oauth.OAuthError::ParseError("invalid Copilot OAuth JSON")
  }
  match value {
    Json::Object(fields) => fields
    _ => raise @oauth.OAuthError::ParseError("expected Copilot OAuth object")
  }
}

///|
fn copilot_string(value : Json?) -> String? {
  match value {
    Some(Json::String(text)) if text.length() > 0 => Some(text)
    _ => None
  }
}

///|
fn copilot_required_string(fields : Map[String, Json], key : String) -> String raise @oauth.OAuthError {
  match copilot_string(fields.get(key)) {
    Some(value) => value
    None => raise @oauth.OAuthError::ParseError("missing OAuth field: " + key)
  }
}

///|
fn copilot_positive_int(value : Json?) -> Int32? {
  match value {
    Some(Json::Number(n, ..)) => {
      if n.is_nan() || n.is_inf() || n <= 0.0 || n > 2147483647.0 {
        return None
      }
      let i = n.to_int()
      if i.to_double() == n { Some(i) } else { None }
    }
    _ => None
  }
}

///|
/// Only these exact origins may receive the short-lived inference credential.
fn copilot_api_origin(token : String) -> String? {
  let mut origin : String? = None
  for field in token.split(";") {
    if field.has_prefix("proxy-ep=") {
      if origin is Some(_) {
        return None
      }
      origin = match field.to_owned() {
        "proxy-ep=proxy.individual.githubcopilot.com" => Some("https://api.individual.githubcopilot.com")
        "proxy-ep=proxy.business.githubcopilot.com" => Some("https://api.business.githubcopilot.com")
        "proxy-ep=proxy.enterprise.githubcopilot.com" => Some("https://api.enterprise.githubcopilot.com")
        _ => return None
      }
    }
  }
  origin
}

///|
fn copilot_session_credential(
  payload : Map[String, Json],
  github_token : String,
  now_secs : Int32,
) -> @oauth.Credential raise @oauth.OAuthError {
  let token = copilot_required_string(payload, "token")
  let expiry = match copilot_positive_int(payload.get("expires_at")) {
    Some(value) if value.to_int64() > now_secs.to_int64() + 300L => value - 300
    _ => raise @oauth.OAuthError::ParseError("invalid Copilot session expiry")
  }
  match copilot_api_origin(token) {
    None => raise @oauth.OAuthError::ParseError("missing or untrusted Copilot inference origin")
    Some(_) => ()
  }
  // refresh_token is the GitHub OAuth grant, not a Copilot session token.
  // Only the short-lived token is passed to the model port.
  @oauth.Credential::Credential(
    access_token=token,
    refresh_token=github_token,
    expires_at=expiry,
  )
}

///|
fn copilot_headers() -> Map[String, String] {
  Map([("Accept", "application/json"), ("User-Agent", "posoco-ext-copilot")])
}

///|
async fn CopilotOAuth::post_form(
  self : CopilotOAuth,
  url : String,
  body : String,
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  let headers = copilot_headers()
  headers["Content-Type"] = "application/x-www-form-urlencoded"
  self.transport.post(@oauth.OAuthHttpRequest::{ url, body, headers, })
}

///|
async fn CopilotOAuth::exchange(
  self : CopilotOAuth,
  github_token : String,
) -> @oauth.Credential raise @oauth.OAuthError {
  if github_token.length() == 0 {
    raise @oauth.OAuthError::InvalidGrant
  }
  let headers = copilot_headers()
  headers["Authorization"] = "Bearer " + github_token
  let response = self.transport.get(copilot_exchange_url, headers)
  if response.status == 401 {
    raise @oauth.OAuthError::InvalidGrant
  }
  if response.status == 403 || response.status == 404 {
    raise @oauth.OAuthError::HttpError(
      "Copilot inference access unavailable for this account/application (HTTP " +
      response.status.to_string() + "); check subscription, organization policy and OAuth application access",
    )
  }
  if response.status < 200 || response.status >= 300 {
    raise @oauth.OAuthError::HttpError("Copilot session exchange HTTP status=" + response.status.to_string())
  }
  let credential = copilot_session_credential(
    copilot_json_object(response.body),
    github_token,
    (@async.now() / 1000L).to_int(),
  )
  self.with_account_catalog(credential)
}

///|
pub impl @oauth.OAuthProvider for CopilotOAuth with fn provider_id(_self : CopilotOAuth) -> String {
  copilot_provider_id
}

///|
pub impl @oauth.OAuthProvider for CopilotOAuth with fn login(
  self : CopilotOAuth,
  interaction : &@oauth.AuthInteraction,
) -> @oauth.Credential raise @oauth.OAuthError {
  if self.client_id.trim().length() == 0 {
    raise @oauth.OAuthError::ParseError("Posoco GitHub OAuth client id is required")
  }
  if interaction.is_cancelled() {
    raise @oauth.OAuthError::Cancelled
  }
  let client = "client_id=" + @oauth.oauth_form_url_encode(self.client_id)
  let start = self.post_form("https://github.com/login/device/code", client + "&scope=read%3Auser")
  if start.status < 200 || start.status >= 300 {
    raise @oauth.OAuthError::HttpError("GitHub device authorization HTTP status=" + start.status.to_string())
  }
  let fields = copilot_json_object(start.body)
  let device = copilot_required_string(fields, "device_code")
  let code = copilot_required_string(fields, "user_code")
  let verification = copilot_required_string(fields, "verification_uri")
  if verification != "https://github.com/login/device" {
    raise @oauth.OAuthError::ParseError("unexpected GitHub device verification URL")
  }
  let expires = match copilot_positive_int(fields.get("expires_in")) {
    Some(value) if value <= 1800 => value
    _ => raise @oauth.OAuthError::ParseError("invalid GitHub device expiry")
  }
  let mut interval = match copilot_positive_int(fields.get("interval")) {
    Some(value) if value <= expires => value
    _ => raise @oauth.OAuthError::ParseError("invalid GitHub device interval")
  }
  let deadline = @async.now() + expires.to_int64() * 1000L
  interaction.notify(@oauth.AuthMessage::DeviceCode(verification, code))
  while @async.now() < deadline {
    if interaction.is_cancelled() {
      raise @oauth.OAuthError::Cancelled
    }
    if @async.now() + interval.to_int64() * 1000L >= deadline {
      raise @oauth.OAuthError::ExpiredToken
    }
    @async.sleep(interval * 1000)
    if interaction.is_cancelled() {
      raise @oauth.OAuthError::Cancelled
    }
    if @async.now() >= deadline {
      raise @oauth.OAuthError::ExpiredToken
    }
    let response = self.post_form(
      "https://github.com/login/oauth/access_token",
      client + "&device_code=" + @oauth.oauth_form_url_encode(device) +
      "&grant_type=" + @oauth.oauth_form_url_encode("urn:ietf:params:oauth:grant-type:device_code"),
    )
    if response.status >= 500 || response.status == 429 {
      raise @oauth.OAuthError::HttpError("GitHub OAuth polling HTTP status=" + response.status.to_string())
    }
    let payload = copilot_json_object(response.body)
    match copilot_string(payload.get("error")) {
      Some("authorization_pending") => ()
      Some("slow_down") => {
        let minimum = interval + 5
        interval = match copilot_positive_int(payload.get("interval")) {
          Some(value) if value > minimum => value
          _ => minimum
        }
      }
      Some("access_denied") => raise @oauth.OAuthError::AccessDenied
      Some("expired_token") => raise @oauth.OAuthError::ExpiredToken
      Some(_) => raise @oauth.OAuthError::InvalidGrant
      None => {
        if response.status < 200 || response.status >= 300 {
          raise @oauth.OAuthError::HttpError("GitHub OAuth polling HTTP status=" + response.status.to_string())
        }
        if interaction.is_cancelled() {
          raise @oauth.OAuthError::Cancelled
        }
        if @async.now() >= deadline {
          raise @oauth.OAuthError::ExpiredToken
        }
        // OAuth App grants need not include refresh_token or expires_in.
        // GitHub App rotating user grants require a separate implementation.
        if payload.get("refresh_token") is Some(_) || payload.get("expires_in") is Some(_) {
          raise @oauth.OAuthError::ParseError("rotating GitHub App grants are not supported yet")
        }
        return self.exchange(copilot_required_string(payload, "access_token"))
      }
    }
  }
  raise @oauth.OAuthError::ExpiredToken
}

///|
pub impl @oauth.OAuthProvider for CopilotOAuth with fn refresh(
  self : CopilotOAuth,
  credential : @oauth.Credential,
) -> @oauth.Credential raise @oauth.OAuthError {
  self.exchange(credential.refresh_token)
}

///|
pub impl @oauth.OAuthProvider for CopilotOAuth with fn to_auth(
  _self : CopilotOAuth,
  credential : @oauth.Credential,
) -> @oauth.AuthHeader {
  @oauth.AuthHeader::Bearer(credential.access_token)
}

///|
pub extend CopilotOAuth with @oauth.OAuthProvider::{provider_id, login, refresh, to_auth}
