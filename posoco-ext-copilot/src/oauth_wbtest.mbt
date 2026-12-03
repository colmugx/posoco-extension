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
