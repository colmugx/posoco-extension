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
let copilot_user_url : String = "https://api.github.com/copilot_internal/user"

///|
fn copilot_json_object(
  body : String,
) -> Map[String, Json] raise @oauth.OAuthError {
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
fn copilot_required_string(
  fields : Map[String, Json],
  key : String,
) -> String raise @oauth.OAuthError {
  match copilot_string(fields.get(key)) {
    Some(value) => value
    None => raise @oauth.OAuthError::ParseError("missing OAuth field: " + key)
  }
}

///|
fn copilot_is_true(value : Json?) -> Bool {
  match value {
    Some(Json::True) => true
    _ => false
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
/// Accept only canonical HTTPS GitHub Copilot origins, never an arbitrary
/// URL from account metadata. Custom enterprise domains need a separate
/// explicit trust configuration.
fn copilot_api_origin(value : String) -> String? {
  let origin = match value.strip_suffix("/") {
    Some(trimmed) => trimmed.to_owned()
    None => value
  }
  match origin {
    "https://api.githubcopilot.com"
    | "https://api.individual.githubcopilot.com"
    | "https://api.business.githubcopilot.com"
    | "https://api.enterprise.githubcopilot.com" => Some(origin)
    _ => None
  }
}

///|
fn copilot_credential_origin(credential : @oauth.Credential) -> String? {
  if credential.metadata_value("copilot_auth_kind") != Some("direct_oauth_v1") {
    return None
  }
  match credential.metadata_value("copilot_api_origin") {
    Some(value) => copilot_api_origin(value)
    None => None
  }
}

///|
fn copilot_user_credential(
  fields : Map[String, Json],
  github_token : String,
  refresh_token~ : String = "",
  expires_at~ : Int32 = 0,
) -> @oauth.Credential raise @oauth.OAuthError {
  if github_token.length() == 0 {
    raise @oauth.OAuthError::InvalidGrant
  }
  if !copilot_is_true(fields.get("chat_enabled")) {
    raise @oauth.OAuthError::HttpError(
      "GitHub did not confirm Copilot chat entitlement for this account/application",
    )
  }
  let endpoints = match fields.get("endpoints") {
    Some(Json::Object(value)) => value
    _ => Map([])
  }
  let origin = match endpoints.get("api") {
    None => "https://api.githubcopilot.com"
    Some(Json::String(value)) =>
      match copilot_api_origin(value) {
        Some(value) => value
        None =>
          raise @oauth.OAuthError::ParseError(
            "untrusted Copilot inference origin",
          )
      }
    _ => raise @oauth.OAuthError::ParseError("invalid Copilot inference origin")
  }
  // OpenCode's direct user-OAuth contract: no short-lived editor session token
  // and no fabricated refresh token. A rotating application supplies its own
  // pair, which rides along with the grant unchanged.
  @oauth.Credential::Credential(
    access_token=github_token,
    refresh_token~,
    expires_at~,
    metadata=Map([
      ("copilot_auth_kind", "direct_oauth_v1"),
      ("copilot_api_origin", origin),
    ]),
  )
}

///|
/// A rotating application returns a refresh token and an access-token
/// lifetime; a non-expiring one returns neither. A lifetime without a refresh
/// token would strand the credential the moment it expires, so it is rejected
/// here instead of being stored and discovered later.
fn copilot_grant_rotation(
  payload : Map[String, Json],
) -> (String, Int32) raise @oauth.OAuthError {
  let refresh_token = copilot_string(payload.get("refresh_token")).unwrap_or("")
  let expires_in = match payload.get("expires_in") {
    None => 0
    Some(_) =>
      match copilot_positive_int(payload.get("expires_in")) {
        Some(value) => value
        None =>
          raise @oauth.OAuthError::ParseError("invalid GitHub grant expiry")
      }
  }
  if expires_in == 0 {
    return (refresh_token, 0)
  }
  if refresh_token.length() == 0 {
    raise @oauth.OAuthError::ParseError(
      "expiring GitHub grant without a refresh token",
    )
  }
  let now_secs = (@async.now() / 1000L).to_int()
  (refresh_token, now_secs + expires_in)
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
/// Probe entitlement and account endpoint using the Posoco application's
/// user grant, then verify model discovery. Do not fall back to another
/// application's identity or to the editor token exchange.
async fn CopilotOAuth::authorize_account(
  self : CopilotOAuth,
  github_token : String,
  refresh_token~ : String = "",
  expires_at~ : Int32 = 0,
) -> @oauth.Credential raise @oauth.OAuthError {
  if github_token.length() == 0 {
    raise @oauth.OAuthError::InvalidGrant
  }
  let headers = copilot_headers()
  headers["Authorization"] = "Bearer " + github_token
  headers["X-GitHub-Api-Version"] = "2025-04-01"
  let response = self.transport.get(copilot_user_url, headers)
  if response.status == 401 {
    raise @oauth.OAuthError::InvalidGrant
  }
  if response.status == 403 || response.status == 404 {
    raise @oauth.OAuthError::HttpError(
      "Copilot inference access unavailable for this account/application (HTTP " +
      response.status.to_string() +
      "); check subscription, organization policy and Posoco application access",
    )
  }
  if response.status < 200 || response.status >= 300 {
    raise @oauth.OAuthError::HttpError(
      "Copilot entitlement HTTP status=" + response.status.to_string(),
    )
  }
  let credential = copilot_user_credential(
    copilot_json_object(response.body),
    github_token,
    refresh_token~,
    expires_at~,
  )
  self.with_account_catalog(credential)
}

///|
pub impl @oauth.OAuthProvider for CopilotOAuth with fn provider_id(
  _self : CopilotOAuth,
) -> String {
  copilot_provider_id
}

///|
pub impl @oauth.OAuthProvider for CopilotOAuth with fn login(
  self : CopilotOAuth,
  interaction : &@oauth.AuthInteraction,
) -> @oauth.Credential raise @oauth.OAuthError {
  if self.client_id.trim().length() == 0 {
    raise @oauth.OAuthError::ParseError(
      "Posoco GitHub OAuth client id is required",
    )
  }
  if interaction.is_cancelled() {
    raise @oauth.OAuthError::Cancelled
  }
  let client = "client_id=" + @oauth.oauth_form_url_encode(self.client_id)
  let start = self.post_form(
    "https://github.com/login/device/code",
    client + "&scope=read%3Auser",
  )
  if start.status < 200 || start.status >= 300 {
    raise @oauth.OAuthError::HttpError(
      "GitHub device authorization HTTP status=" + start.status.to_string(),
    )
  }
  let fields = copilot_json_object(start.body)
  let device = copilot_required_string(fields, "device_code")
  let code = copilot_required_string(fields, "user_code")
  let verification = copilot_required_string(fields, "verification_uri")
  if verification != "https://github.com/login/device" {
    raise @oauth.OAuthError::ParseError(
      "unexpected GitHub device verification URL",
    )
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
      client +
      "&device_code=" +
      @oauth.oauth_form_url_encode(device) +
      "&grant_type=" +
      @oauth.oauth_form_url_encode(
        "urn:ietf:params:oauth:grant-type:device_code",
      ),
    )
    if response.status >= 500 || response.status == 429 {
      raise @oauth.OAuthError::HttpError(
        "GitHub OAuth polling HTTP status=" + response.status.to_string(),
      )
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
          raise @oauth.OAuthError::HttpError(
            "GitHub OAuth polling HTTP status=" + response.status.to_string(),
          )
        }
        if interaction.is_cancelled() {
          raise @oauth.OAuthError::Cancelled
        }
        if @async.now() >= deadline {
          raise @oauth.OAuthError::ExpiredToken
        }
        // An expiring application returns the refresh token and lifetime that
        // must stay attached to this grant; a non-expiring one returns neither.
        let (refresh_token, expires_at) = copilot_grant_rotation(payload)
        return self.authorize_account(
          copilot_required_string(payload, "access_token"),
          refresh_token~,
          expires_at~,
        )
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
  if copilot_credential_origin(credential) is None {
    raise @oauth.OAuthError::InvalidGrant
  }
  // Rotate before probing: an expired access token cannot read the account
  // endpoint, and GitHub invalidates the previous pair once a refresh lands.
  if credential.refresh_token.length() > 0 &&
    credential.is_expired((@async.now() / 1000L).to_int()) {
    let rotated = @oauth.run_refresh_flow(
      token_endpoint="https://github.com/login/oauth/access_token",
      client_id=self.client_id,
      refresh_token=credential.refresh_token,
      transport=self.transport,
    )
    return self.authorize_account(
      rotated.access_token,
      refresh_token=rotated.refresh_token,
      expires_at=rotated.expires_at,
    )
  }
  self.authorize_account(
    credential.access_token,
    refresh_token=credential.refresh_token,
    expires_at=credential.expires_at,
  )
}

///|
pub impl @oauth.OAuthProvider for CopilotOAuth with fn to_auth(
  _self : CopilotOAuth,
  credential : @oauth.Credential,
) -> @oauth.AuthHeader {
  @oauth.AuthHeader::Bearer(credential.access_token)
}

///|
pub extend CopilotOAuth with @oauth.OAuthProvider::{
  provider_id,
  login,
  refresh,
  to_auth,
}
