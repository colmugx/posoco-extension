///|
test "parse_copilot_usage decodes quota_snapshots and reset timestamp" {
  let raw =
    #|{
    #|  "chat_enabled": true,
    #|  "quota_reset_date_utc": "2026-12-31T00:00:00Z",
    #|  "quota_snapshots": {
    #|    "premium_interactions": {
    #|      "entitlement": 300,
    #|      "remaining": 75,
    #|      "percent_remaining": 25.0,
    #|      "unlimited": false,
    #|      "overage_permitted": false
    #|    },
    #|    "chat": {
    #|      "unlimited": true,
    #|      "overage_permitted": false
    #|    },
    #|    "completions": {
    #|      "entitlement": 2000,
    #|      "remaining": 0,
    #|      "percent_remaining": 0.0,
    #|      "unlimited": false,
    #|      "overage_permitted": false
    #|    }
    #|  }
    #|}
  let payload = @json.parse(raw)
  guard parse_copilot_usage(payload, fetched_at_ms=1000L) is Ok(usage) else {
    fail("expected valid CopilotUsage")
  }
  assert_eq(usage.fetched_at_ms, 1000L)
  assert_true(usage.reset_at_ms is Some(_))
  guard usage.premium_interactions is Some(premium) else {
    fail("expected premium_interactions window")
  }
  assert_eq(premium.used_percent, 75.0)
  assert_eq(premium.remaining, Some(75))
  assert_eq(premium.entitlement, Some(300))
  assert_false(premium.rate_limited)
  guard usage.chat is Some(chat) else { fail("expected chat window") }
  assert_true(chat.unlimited)
  assert_eq(chat.used_percent, 0.0)
  assert_false(chat.rate_limited)
  guard usage.completions is Some(completions) else {
    fail("expected completions window")
  }
  assert_eq(completions.used_percent, 100.0)
  assert_true(completions.rate_limited)
}

///|
test "parse_copilot_usage rejects missing quota_snapshots instead of fabricating zeros" {
  let payload = @json.parse("{\"chat_enabled\": true}")
  assert_true(parse_copilot_usage(payload, fetched_at_ms=1000L) is Err(_))
}

///|
struct StaticQuotaTransport {
  status : Int32
  body : String
  mut calls : Int32
}

///|
pub impl @oauth.OAuthHttpTransport for StaticQuotaTransport with fn post(
  _self : StaticQuotaTransport,
  _request : @oauth.OAuthHttpRequest,
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  @oauth.OAuthHttpResponse::{ status: 405, body: "", }
}

///|
pub impl @oauth.OAuthHttpTransport for StaticQuotaTransport with fn get(
  self : StaticQuotaTransport,
  _url : String,
  _headers : Map[String, String],
) -> @oauth.OAuthHttpResponse raise @oauth.OAuthError {
  self.calls = self.calls + 1
  @oauth.OAuthHttpResponse::{ status: self.status, body: self.body, }
}

///|
struct FakeRateLimitedPort {
  error : @posoco.ModelError
}

///|
pub impl @posoco.ModelPort for FakeRateLimitedPort with fn provider_config(
  _self : FakeRateLimitedPort,
) -> @posoco.ProviderConfig {
  @posoco.ProviderConfig::ProviderConfig(reasoning_effort_values=[])
}

///|
pub impl @posoco.ModelPort for FakeRateLimitedPort with fn chat(
  self : FakeRateLimitedPort,
  _scope : @posoco.InvocationScope,
  _messages : ArrayView[@posoco.Message],
  _tools : Array[@posoco.ToolDef],
  _options : @posoco.ChatOptions,
  _stream : @posoco.StreamMode,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  raise self.error
}

///|
pub impl @posoco.ModelPort for FakeRateLimitedPort with fn compact(
  self : FakeRateLimitedPort,
  _scope : @posoco.InvocationScope,
  _messages : ArrayView[@posoco.Message],
  _tools : Array[@posoco.ToolDef],
  _options : @posoco.ChatOptions,
  _trigger : @posoco.CompactTrigger,
) -> @posoco.CompactResult raise @posoco.ModelError {
  raise self.error
}

///|
fn copilot_test_scope() -> @posoco.InvocationScope {
  @posoco.InvocationScope::{
    session_id: @posoco.SessionId::unchecked("copilot-test"),
    run_id: @posoco.RunId::unchecked("run-1"),
    effect_id: None,
    pressure: None,
  }
}

///|
fn copilot_test_options() -> @posoco.ChatOptions {
  @posoco.ChatOptions::{ temperature: None, max_output_tokens: None, }
}

///|
async test "CopilotQuotaSource exposes QuotaPort readings" {
  let body =
    #|{"quota_reset_date_utc":"2026-12-31T00:00:00Z","quota_snapshots":{"premium_interactions":{"percent_remaining":40.0,"unlimited":false,"overage_permitted":false}}}
  let transport = StaticQuotaTransport::{ status: 200, body, calls: 0, }
  let borrowed : &@oauth.OAuthHttpTransport = transport
  let source = CopilotQuotaSource(
    access_token="fake-token",
    transport=borrowed,
    now_ms=fn() { 12345L },
  )
  let quota_port : &@posoco.QuotaPort = source
  guard quota_port.read_quota() is Ok([reading]) else {
    fail("expected one reading")
  }
  assert_eq(reading.window, "premium_interactions")
  assert_eq(reading.used_percent, Some(60.0))
  assert_eq(reading.available, Some(true))
  assert_eq(reading.fetched_at_ms, 12345L)
  assert_true(reading.reset_at_ms is Some(_))
}

///|
async test "CopilotRateLimitModelPort enriches missing reset_at_ms from exhausted quota" {
  let body =
    #|{"quota_reset_date_utc":"2026-12-31T00:00:00Z","quota_snapshots":{"premium_interactions":{"percent_remaining":0.0,"remaining":0,"entitlement":300,"unlimited":false,"overage_permitted":false}}}
  let transport = StaticQuotaTransport::{ status: 200, body, calls: 0, }
  let borrowed_transport : &@oauth.OAuthHttpTransport = transport
  let inner : &@posoco.ModelPort = FakeRateLimitedPort::{
    error: @posoco.ModelError::RateLimited({
      message: "429 rate limited",
      reset_at_ms: None,
      provider_code: Some("429"),
    }),
  }
  let live : Ref[@oauth.Credential] = {
    val: @oauth.Credential::Credential(
      access_token="fake-token",
      refresh_token="",
      expires_at=0,
    ),
  }
  let port = CopilotRateLimitModelPort(
    inner~,
    live~,
    transport=borrowed_transport,
    now_ms=fn() { 1000L },
  )
  let enriched = try {
    ignore(
      port.chat(
        copilot_test_scope(),
        [][:],
        [],
        copilot_test_options(),
        @posoco.StreamMode::NoStream,
      ),
    )
    None
  } catch {
    @posoco.ModelError::RateLimited(info) => info.reset_at_ms
    _ => None
  }
  assert_true(enriched is Some(_))
  assert_eq(transport.calls, 1)
}

///|
async test "CopilotRateLimitModelPort skips probe when reset_at_ms is already present" {
  let transport = StaticQuotaTransport::{ status: 200, body: "{}", calls: 0, }
  let borrowed_transport : &@oauth.OAuthHttpTransport = transport
  let inner : &@posoco.ModelPort = FakeRateLimitedPort::{
    error: @posoco.ModelError::RateLimited({
      message: "429 rate limited",
      reset_at_ms: Some(999999L),
      provider_code: Some("429"),
    }),
  }
  let live : Ref[@oauth.Credential] = {
    val: @oauth.Credential::Credential(
      access_token="fake-token",
      refresh_token="",
      expires_at=0,
    ),
  }
  let port = CopilotRateLimitModelPort(
    inner~,
    live~,
    transport=borrowed_transport,
  )
  let kept = try {
    ignore(
      port.chat(
        copilot_test_scope(),
        [][:],
        [],
        copilot_test_options(),
        @posoco.StreamMode::NoStream,
      ),
    )
    None
  } catch {
    @posoco.ModelError::RateLimited(info) => info.reset_at_ms
    _ => None
  }
  assert_eq(kept, Some(999999L))
  assert_eq(transport.calls, 0)
}
