///|
test "Copilot inference origin is an exact allowlist" {
  assert_eq(copilot_api_origin("tid=test;proxy-ep=proxy.individual.githubcopilot.com;exp=2000"), Some("https://api.individual.githubcopilot.com"))
  assert_eq(copilot_api_origin("proxy-ep=proxy.business.githubcopilot.com"), Some("https://api.business.githubcopilot.com"))
  assert_eq(copilot_api_origin("proxy-ep=proxy.enterprise.githubcopilot.com"), Some("https://api.enterprise.githubcopilot.com"))
  assert_eq(copilot_api_origin("proxy-ep=proxy.individual.githubcopilot.com.evil.test"), None)
  assert_eq(copilot_api_origin("proxy-ep=proxy.individual.githubcopilot.com@evil.test"), None)
  assert_eq(copilot_api_origin("proxy-ep=proxy.individual.githubcopilot.com;proxy-ep=proxy.business.githubcopilot.com"), None)
  assert_eq(copilot_api_origin("token-without-origin"), None)
}

///|
test "Copilot credential separates GitHub grant and short-lived inference token" {
  let token = "tid=test;proxy-ep=proxy.individual.githubcopilot.com"
  let payload = Map([
    ("token", Json::string(token)),
    ("expires_at", Json::number(2000.0)),
  ])
  let credential = copilot_session_credential(payload, "github-grant", 1000)
  assert_eq(credential.access_token, token)
  assert_eq(credential.refresh_token, "github-grant")
  assert_eq(credential.expires_at, 1700)
}

///|
test "Copilot credential rejects untrusted or nearly expired sessions" {
  let payload = Map([
    ("token", Json::string("proxy-ep=evil.test")),
    ("expires_at", Json::number(2000.0)),
  ])
  let rejected = try {
    ignore(copilot_session_credential(payload, "grant", 1000))
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
  payload["token"] = Json::string("proxy-ep=proxy.individual.githubcopilot.com")
  payload["expires_at"] = Json::number(1299.0)
  let expired = try {
    ignore(copilot_session_credential(payload, "grant", 1000))
    false
  } catch {
    _ => true
  }
  assert_true(expired)
}

///|
struct CopilotTestTransport {
  posts : Array[@oauth.OAuthHttpRequest]
  gets : Array[(String, Map[String, String])]
  exchange_status : Int32
}

///|
pub impl @oauth.OAuthHttpTransport for CopilotTestTransport with fn post(
  self : CopilotTestTransport,
  request : @oauth.OAuthHttpRequest,
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  self.posts.push(request)
  let body = if request.url == "https://github.com/login/device/code" {
    #|{"device_code":"dev&code","user_code":"USER-CODE","verification_uri":"https://github.com/login/device","expires_in":900,"interval":1}
  } else {
    #|{"access_token":"fake-github-grant","token_type":"bearer","scope":"read:user"}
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
  if url == copilot_exchange_url {
    let body = Json::object(Map([
      ("token", Json::string("tid=fake;proxy-ep=proxy.individual.githubcopilot.com")),
      ("expires_at", Json::number((@async.now() / 1000L).to_double() + 3600.0)),
    ])).stringify()
    @oauth.OAuthHttpResponse::{ status: self.exchange_status, body, }
  } else {
    let body =
      #|{"data":[{"id":"fake-chat","model_picker_enabled":true,"policy":{"state":"enabled"},"capabilities":{"type":"chat","supports":{"tool_calls":true}},"supported_endpoints":["/chat/completions"]}]}
    @oauth.OAuthHttpResponse::{ status: 200, body, }
  }
}

///|
async test "Copilot device login uses app identity then separates grant and session" {
  let transport = CopilotTestTransport::{ posts: [], gets: [], exchange_status: 200, }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth = CopilotOAuth("posoco-test-client", transport=borrowed)
  let interaction : &@oauth.AuthInteraction = @oauth.NoopAuthInteraction::NoopAuthInteraction()
  let credential = oauth.login(interaction)
  assert_eq(transport.posts.length(), 2)
  assert_eq(transport.posts[0].body, "client_id=posoco-test-client&scope=read%3Auser")
  assert_true(transport.posts[1].body.contains("device_code=dev%26code"))
  assert_eq(transport.gets.length(), 2)
  assert_eq(transport.gets[0].0, copilot_exchange_url)
  assert_eq(transport.gets[0].1.get("Authorization"), Some("Bearer fake-github-grant"))
  assert_eq(transport.gets[1].0, "https://api.individual.githubcopilot.com/models")
  assert_eq(transport.gets[1].1.get("Authorization"), Some("Bearer " + credential.access_token))
  assert_eq(credential.refresh_token, "fake-github-grant")
  assert_eq(copilot_cached_models(credential).length(), 1)
  let renewed = oauth.refresh(credential)
  assert_eq(renewed.refresh_token, credential.refresh_token)
  assert_eq(transport.posts.length(), 2)
  assert_eq(transport.gets.length(), 4)
}

///|
async test "Copilot exchange denial stops before inference catalog and never changes identity" {
  let transport = CopilotTestTransport::{ posts: [], gets: [], exchange_status: 404, }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth = CopilotOAuth("posoco-test-client", transport=borrowed)
  let credential = @oauth.Credential::Credential(
    access_token="old",
    refresh_token="fake-github-grant",
    expires_at=0,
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
