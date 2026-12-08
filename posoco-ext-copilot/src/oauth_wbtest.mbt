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
