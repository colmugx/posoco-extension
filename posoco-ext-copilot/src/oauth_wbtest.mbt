///|
test "Copilot account endpoint is a strict HTTPS allowlist" {
  assert_eq(
    copilot_api_origin("https://api.githubcopilot.com/"),
    Some("https://api.githubcopilot.com"),
  )
  assert_eq(
    copilot_api_origin("https://api.individual.githubcopilot.com"),
    Some("https://api.individual.githubcopilot.com"),
  )
  assert_eq(
    copilot_api_origin("https://api.business.githubcopilot.com"),
    Some("https://api.business.githubcopilot.com"),
  )
  assert_eq(
    copilot_api_origin("https://api.enterprise.githubcopilot.com"),
    Some("https://api.enterprise.githubcopilot.com"),
  )
  assert_eq(copilot_api_origin("https://api.githubcopilot.com.evil.test"), None)
  assert_eq(copilot_api_origin("https://api.githubcopilot.com@evil.test"), None)
  assert_eq(copilot_api_origin("http://api.githubcopilot.com"), None)
  assert_eq(copilot_api_origin("https://api.githubcopilot.com/models"), None)
}

///|
test "direct OAuth credential is scoped to entitlement and origin" {
  let body =
    #|{"chat_enabled":true,"endpoints":{"api":"https://api.business.githubcopilot.com/"}}
  let fields = copilot_json_object(body)
  let credential = copilot_user_credential(fields, "fake-grant")
  assert_eq(credential.access_token, "fake-grant")
  assert_eq(credential.refresh_token, "")
  assert_eq(credential.expires_at, 0)
  assert_eq(
    copilot_credential_origin(credential),
    Some("https://api.business.githubcopilot.com"),
  )
  let denied = try {
    ignore(
      copilot_user_credential(
        copilot_json_object("{\"chat_enabled\":false}"),
        "fake-grant",
      ),
    )
    false
  } catch {
    @oauth.OAuthError::HttpError(_) => true
    _ => false
  }
  assert_true(denied)
}

///|
struct CopilotTestTransport {
  posts : Array[@oauth.OAuthHttpRequest]
  gets : Array[(String, Map[String, String])]
  entitlement_status : Int32
}

///|
pub impl @oauth.OAuthHttpTransport for CopilotTestTransport with fn post(
  self : CopilotTestTransport,
  request : @oauth.OAuthHttpRequest,
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  self.posts.push(request)
  let device =
    #|{"device_code":"dev&code","user_code":"USER-CODE","verification_uri":"https://github.com/login/device","expires_in":900,"interval":1}
  let grant =
    #|{"access_token":"fake-github-grant","token_type":"bearer","scope":"read:user"}
  let body = if request.url == "https://github.com/login/device/code" {
    device
  } else {
    grant
  }
  @oauth.OAuthHttpResponse::{ status: 200, body, }
}

///|
pub impl @oauth.OAuthHttpTransport for CopilotTestTransport with fn get(
  self : CopilotTestTransport,
  url : String,
  headers : Map[String, String],
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  self.gets.push((url, headers))
  if url == copilot_user_url {
    let body =
      #|{"chat_enabled":true,"endpoints":{"api":"https://api.individual.githubcopilot.com"}}
    @oauth.OAuthHttpResponse::{ status: self.entitlement_status, body, }
  } else {
    let body =
      #|{"data":[{"id":"fake-chat","model_picker_enabled":true,"policy":{"state":"enabled"},"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/chat/completions"]}]}
    @oauth.OAuthHttpResponse::{ status: 200, body, }
  }
}

///|
async test "Posoco OAuth grant is used directly for account and model discovery" {
  let transport = CopilotTestTransport::{
    posts: [],
    gets: [],
    entitlement_status: 200,
  }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth = CopilotOAuth("posoco-test-client", transport=borrowed)
  let interaction : &@oauth.AuthInteraction = @oauth.NoopAuthInteraction::NoopAuthInteraction()
  let credential = oauth.login(interaction)
  assert_eq(transport.posts.length(), 2)
  assert_eq(
    transport.posts[0].body,
    "client_id=posoco-test-client&scope=read%3Auser",
  )
  assert_true(transport.posts[1].body.contains("device_code=dev%26code"))
  assert_eq(transport.gets.length(), 2)
  assert_eq(transport.gets[0].0, copilot_user_url)
  assert_eq(
    transport.gets[1].0,
    "https://api.individual.githubcopilot.com/models",
  )
  for item in transport.gets {
    assert_eq(item.1.get("Authorization"), Some("Bearer fake-github-grant"))
    assert_eq(item.1.get("User-Agent"), Some("posoco-ext-copilot"))
    assert_eq(item.1.get("Editor-Version"), None)
    assert_eq(item.1.get("Copilot-Integration-Id"), None)
  }
  assert_eq(credential.refresh_token, "")
  assert_eq(copilot_cached_models(credential).length(), 1)
  assert_eq(
    copilot_credential_origin(credential),
    Some("https://api.individual.githubcopilot.com"),
  )
  let renewed = oauth.refresh(credential)
  assert_eq(renewed.access_token, credential.access_token)
  assert_eq(transport.posts.length(), 2)
  assert_eq(transport.gets.length(), 4)
}

///|
async test "Copilot access denial stops before model discovery without identity fallback" {
  let transport = CopilotTestTransport::{
    posts: [],
    gets: [],
    entitlement_status: 403,
  }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth = CopilotOAuth("posoco-test-client", transport=borrowed)
  let credential = copilot_user_credential(
    copilot_json_object("{\"chat_enabled\":true}"),
    "fake-github-grant",
  )
  let denied = try {
    ignore(oauth.refresh(credential))
    false
  } catch {
    @oauth.OAuthError::HttpError(_) => true
    _ => false
  }
  assert_true(denied)
  assert_eq(transport.gets.length(), 1)
  assert_eq(transport.posts.length(), 0)
}

///|
/// A rotating application answers the same token endpoint with a new pair, so
/// the transport keys on the grant type in the request body.
struct CopilotRotatingTransport {
  posts : Array[@oauth.OAuthHttpRequest]
  gets : Array[(String, Map[String, String])]
  refresh_body : String
}

///|
pub impl @oauth.OAuthHttpTransport for CopilotRotatingTransport with fn post(
  self : CopilotRotatingTransport,
  request : @oauth.OAuthHttpRequest,
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  self.posts.push(request)
  let device =
    #|{"device_code":"dev-code","user_code":"USER-CODE","verification_uri":"https://github.com/login/device","expires_in":900,"interval":1}
  let grant =
    #|{"access_token":"fake-github-grant","refresh_token":"fake-refresh","expires_in":28800,"token_type":"bearer","scope":"read:user"}
  let body = if request.url == "https://github.com/login/device/code" {
    device
  } else if request.body.contains("grant_type=refresh_token") {
    self.refresh_body
  } else {
    grant
  }
  @oauth.OAuthHttpResponse::{ status: 200, body, }
}

///|
pub impl @oauth.OAuthHttpTransport for CopilotRotatingTransport with fn get(
  self : CopilotRotatingTransport,
  url : String,
  headers : Map[String, String],
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  self.gets.push((url, headers))
  let account =
    #|{"chat_enabled":true,"endpoints":{"api":"https://api.individual.githubcopilot.com"}}
  let models =
    #|{"data":[{"id":"fake-chat","model_picker_enabled":true,"policy":{"state":"enabled"},"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/chat/completions"]}]}
  let body = if url == copilot_user_url { account } else { models }
  @oauth.OAuthHttpResponse::{ status: 200, body, }
}

///|
fn copilot_expired_credential(refresh_token : String) -> @oauth.Credential {
  @oauth.Credential::Credential(
    access_token="stale-grant",
    refresh_token~,
    expires_at=(@async.now() / 1000L).to_int() - 1,
    metadata=Map([
      ("copilot_auth_kind", "direct_oauth_v1"),
      ("copilot_api_origin", "https://api.githubcopilot.com"),
    ]),
  )
}

///|
test "expiring grant without a refresh token is rejected" {
  assert_eq(
    copilot_grant_rotation(copilot_json_object("{\"refresh_token\":\"r\"}")),
    ("r", 0),
  )
  let rejected = try {
    ignore(
      copilot_grant_rotation(copilot_json_object("{\"expires_in\":28800}")),
    )
    false
  } catch {
    @oauth.OAuthError::ParseError(_) => true
    _ => false
  }
  assert_true(rejected)
}

///|
async test "an expiring grant keeps its rotation fields in the credential" {
  let transport = CopilotRotatingTransport::{
    posts: [],
    gets: [],
    refresh_body: "",
  }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth = CopilotOAuth("posoco-test-client", transport=borrowed)
  let interaction : &@oauth.AuthInteraction = @oauth.NoopAuthInteraction::NoopAuthInteraction()
  let credential = oauth.login(interaction)
  assert_eq(credential.access_token, "fake-github-grant")
  assert_eq(credential.refresh_token, "fake-refresh")
  assert_true(credential.expires_at > (@async.now() / 1000L).to_int())
  assert_eq(
    copilot_credential_origin(credential),
    Some("https://api.individual.githubcopilot.com"),
  )
}

///|
async test "an expired rotating grant refreshes before probing the account" {
  let rotated_grant =
    #|{"access_token":"new-grant","refresh_token":"new-refresh","expires_in":28800,"token_type":"bearer"}
  let transport = CopilotRotatingTransport::{
    posts: [],
    gets: [],
    refresh_body: rotated_grant,
  }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth = CopilotOAuth("posoco-test-client", transport=borrowed)
  let renewed = oauth.refresh(copilot_expired_credential("old-refresh"))
  assert_eq(renewed.access_token, "new-grant")
  assert_eq(renewed.refresh_token, "new-refresh")
  assert_true(renewed.expires_at > (@async.now() / 1000L).to_int())
  assert_eq(transport.posts.length(), 1)
  let body = transport.posts[0].body
  assert_eq(
    transport.posts[0].url,
    "https://github.com/login/oauth/access_token",
  )
  assert_true(body.contains("grant_type=refresh_token"))
  assert_true(body.contains("refresh_token=old-refresh"))
  assert_true(body.contains("client_id=posoco-test-client"))
  assert_false(body.contains("client_secret"))
  assert_eq(transport.gets.length(), 2)
  assert_eq(transport.gets[0].1.get("Authorization"), Some("Bearer new-grant"))
  assert_eq(
    copilot_credential_origin(renewed),
    Some("https://api.individual.githubcopilot.com"),
  )
}

///|
async test "a live rotating grant re-probes without spending its refresh token" {
  let transport = CopilotRotatingTransport::{
    posts: [],
    gets: [],
    refresh_body: "",
  }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth = CopilotOAuth("posoco-test-client", transport=borrowed)
  let live = @oauth.Credential::Credential(
    access_token="stale-grant",
    refresh_token="keep-me",
    expires_at=(@async.now() / 1000L).to_int() + 3600,
    metadata=Map([
      ("copilot_auth_kind", "direct_oauth_v1"),
      ("copilot_api_origin", "https://api.githubcopilot.com"),
    ]),
  )
  let renewed = oauth.refresh(live)
  assert_eq(transport.posts.length(), 0)
  assert_eq(renewed.refresh_token, "keep-me")
  assert_eq(renewed.expires_at, live.expires_at)
}

///|
async test "a revoked refresh token surfaces as InvalidGrant" {
  let revoked =
    #|{"error":"bad_refresh_token"}
  let transport = CopilotRotatingTransport::{
    posts: [],
    gets: [],
    refresh_body: revoked,
  }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth = CopilotOAuth("posoco-test-client", transport=borrowed)
  let denied = try {
    ignore(oauth.refresh(copilot_expired_credential("dead-refresh")))
    false
  } catch {
    @oauth.OAuthError::InvalidGrant => true
    _ => false
  }
  assert_true(denied)
  assert_eq(transport.gets.length(), 0)
}
