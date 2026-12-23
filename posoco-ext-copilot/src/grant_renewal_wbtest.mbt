///|
/// Grant renewal for long sessions: the access token a rotating GitHub
/// application issues expires after hours, so a slot must rotate it before the
/// call would spend a dead token.

///|
fn copilot_renewal_credential(
  access_token : String,
  refresh_token : String,
  expires_at : Int32,
) -> @oauth.Credential {
  @oauth.Credential::Credential(
    access_token~,
    refresh_token~,
    expires_at~,
    metadata=Map([
      ("copilot_auth_kind", "direct_oauth_v1"),
      ("copilot_api_origin", "https://api.githubcopilot.com"),
    ]),
  )
}

///|
fn copilot_expired_at_now() -> Int32 {
  (@async.now() / 1000L).to_int() - 1
}

///|
async fn copilot_rate_limited_call(port : &@posoco.ModelPort) -> Unit {
  ignore(
    port.chat(
      copilot_test_scope(),
      [][:],
      [],
      copilot_test_options(),
      @posoco.StreamMode::NoStream,
    ),
  ) catch {
    _ => ()
  }
}

///|
async test "an expired shared grant is rotated once before the call" {
  let rotated =
    #|{"access_token":"new-grant","refresh_token":"new-refresh","expires_in":28800,"token_type":"bearer"}
  let transport = CopilotRotatingTransport::{
    posts: [],
    gets: [],
    refresh_body: rotated,
  }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth : &@oauth.OAuthProvider = CopilotOAuth(
    "posoco-test-client",
    transport=borrowed,
  )
  let store = @oauth.InMemoryProviderCredentialStore::InMemoryProviderCredentialStore()
  let borrowed_store : &@oauth.ProviderCredentialStore = store
  let live : Ref[@oauth.Credential] = {
    val: copilot_renewal_credential(
      "stale-grant",
      "old-refresh",
      copilot_expired_at_now(),
    ),
  }
  let inner : &@posoco.ModelPort = FakeRateLimitedPort::{
    error: @posoco.ModelError::RateLimited({
      message: "429 rate limited",
      reset_at_ms: Some(1L),
      provider_code: Some("429"),
    }),
  }
  let port : &@posoco.ModelPort = CopilotRateLimitModelPort(
    inner~,
    live~,
    oauth=Some(oauth),
    store=Some(borrowed_store),
    transport=borrowed,
  )
  copilot_rate_limited_call(port)
  assert_eq(live.val.access_token, "new-grant")
  assert_eq(live.val.refresh_token, "new-refresh")
  assert_eq(transport.posts.length(), 1)
  let stored = store.read("github-copilot") catch { _ => None }
  guard stored is Some(@oauth.ProviderCredential::OAuth(persisted)) else {
    fail("expected the rotated grant to be persisted")
  }
  assert_eq(persisted.refresh_token, "new-refresh")
  // The next call spends the fresh token: no second rotation, no churn.
  copilot_rate_limited_call(port)
  assert_eq(transport.posts.length(), 1)
}

///|
async test "a live grant is never spent" {
  let transport = CopilotRotatingTransport::{
    posts: [],
    gets: [],
    refresh_body: "",
  }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let oauth : &@oauth.OAuthProvider = CopilotOAuth(
    "posoco-test-client",
    transport=borrowed,
  )
  let live : Ref[@oauth.Credential] = {
    val: copilot_renewal_credential(
      "live-grant",
      "keep-me",
      (@async.now() / 1000L).to_int() + 3600,
    ),
  }
  let inner : &@posoco.ModelPort = FakeRateLimitedPort::{
    error: @posoco.ModelError::RateLimited({
      message: "429 rate limited",
      reset_at_ms: Some(1L),
      provider_code: Some("429"),
    }),
  }
  let port : &@posoco.ModelPort = CopilotRateLimitModelPort(
    inner~,
    live~,
    oauth=Some(oauth),
    transport=borrowed,
  )
  copilot_rate_limited_call(port)
  assert_eq(transport.posts.length(), 0)
  assert_eq(live.val.refresh_token, "keep-me")
}

///|
/// A rotating application invalidates the previous pair, so a second slot that
/// rotates at the same moment gets `bad_refresh_token`. The call must ride the
/// grant its sibling already landed instead of failing.
struct CopilotRacingTransport {
  mut posts : Int32
  live : Ref[@oauth.Credential]
}

///|
pub impl @oauth.OAuthHttpTransport for CopilotRacingTransport with fn post(
  self : CopilotRacingTransport,
  request : @oauth.OAuthHttpRequest,
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  ignore(request)
  self.posts = self.posts + 1
  self.live.val = copilot_renewal_credential(
    "sibling-grant",
    "sibling-refresh",
    (@async.now() / 1000L).to_int() + 28800,
  )
  let body =
    #|{"error":"bad_refresh_token"}
  @oauth.OAuthHttpResponse::{ status: 200, body, }
}

///|
async test "a sibling rotation wins the race instead of failing the call" {
  let stale : Ref[@oauth.Credential] = {
    val: copilot_renewal_credential(
      "stale-grant",
      "old-refresh",
      copilot_expired_at_now(),
    ),
  }
  let racing = CopilotRacingTransport::{ posts: 0, live: stale, }
  let borrowed : &@oauth.OAuthHttpTransport = racing
  let oauth : &@oauth.OAuthProvider = CopilotOAuth(
    "posoco-test-client",
    transport=borrowed,
  )
  let inner : &@posoco.ModelPort = FakeRateLimitedPort::{
    error: @posoco.ModelError::RateLimited({
      message: "429 rate limited",
      reset_at_ms: Some(1L),
      provider_code: Some("429"),
    }),
  }
  let port : &@posoco.ModelPort = CopilotRateLimitModelPort(
    inner~,
    live=racing.live,
    oauth=Some(oauth),
    transport=borrowed,
  )
  copilot_rate_limited_call(port)
  assert_eq(racing.posts, 1)
  assert_eq(racing.live.val.access_token, "sibling-grant")
}

///|
async test "an expired grant without a rotator fails loudly" {
  let live : Ref[@oauth.Credential] = {
    val: copilot_renewal_credential(
      "stale-grant",
      "old-refresh",
      copilot_expired_at_now(),
    ),
  }
  let inner : &@posoco.ModelPort = FakeRateLimitedPort::{
    error: @posoco.ModelError::RateLimited({
      message: "429 rate limited",
      reset_at_ms: Some(1L),
      provider_code: Some("429"),
    }),
  }
  let port : &@posoco.ModelPort = CopilotRateLimitModelPort(inner~, live~)
  let message = try {
    ignore(
      port.chat(
        copilot_test_scope(),
        [][:],
        [],
        copilot_test_options(),
        @posoco.StreamMode::NoStream,
      ),
    )
    ""
  } catch {
    @posoco.ModelError::Transport(detail) => detail
    _ => "unexpected error variant"
  }
  assert_true(message.contains("cannot rotate"))
}
