///|
priv struct TestKeychain {
  items : Map[(String, String), Bytes]
  failure : @keychain.KeychainError?
}

///|
fn TestKeychain::check(
  self : TestKeychain,
) -> Unit raise @keychain.KeychainError {
  if self.failure is Some(error) {
    raise error
  }
}

///|
impl KeychainBackend for TestKeychain with fn read(self, service, account) {
  self.check()
  self.items.get((service, account))
}

///|
impl KeychainBackend for TestKeychain with fn write(
  self,
  service,
  account,
  value,
) {
  self.check()
  self.items[(service, account)] = value
}

///|
impl KeychainBackend for TestKeychain with fn delete(self, service, account) {
  self.check()
  self.items.remove((service, account))
}

///|
async test "Keychain stores the canonical tagged bytes under service and provider" {
  let items : Map[(String, String), Bytes] = Map([])
  let backend : &KeychainBackend = (
    TestKeychain::{ items, failure: None, } : &KeychainBackend)
  let app : KeychainProviderCredentialStore = { service: "app", backend, }
  let sibling : KeychainProviderCredentialStore = {
    service: "sibling",
    backend,
  }
  let store : &@oauth.ProviderCredentialStore = (
    app : &@oauth.ProviderCredentialStore)
  let account = "提供者"
  let api_key = @oauth.ProviderCredential::ApiKey(
    @oauth.ApiKeyCredential(secret="synthetic-\"🗝️\\\n\u0000", metadata={
      "label": "中文",
    }),
  )
  let oauth = @oauth.ProviderCredential::OAuth(
    @oauth.Credential(
      access_token="test-access",
      refresh_token="test-refresh",
      expires_at=42,
      metadata={ "tenant": "test" },
    ),
  )
  let api_key_text = encode_provider_credential(api_key)
  let oauth_text = encode_provider_credential(oauth)

  assert_true(store.read(account) is None)
  store.write(account, api_key)
  assert_true(items.get(("app", account)) == Some(@utf8.encode(api_key_text)))
  match store.read(account) {
    Some(value) =>
      assert_true(encode_provider_credential(value) == api_key_text)
    None => fail("expected the API key")
  }
  assert_true(sibling.read(account) is None)
  assert_true(store.read("other-provider") is None)
  sibling.write(account, api_key)
  store.write(account, oauth)
  assert_true(items.get(("app", account)) == Some(@utf8.encode(oauth_text)))
  match store.read(account) {
    Some(value) => assert_true(encode_provider_credential(value) == oauth_text)
    None => fail("expected the replacement OAuth credential")
  }
  store.delete(account)
  store.delete(account)
  assert_true(store.read(account) is None)
  assert_true(
    items.get(("sibling", account)) == Some(@utf8.encode(api_key_text)),
  )
}

///|
async test "malformed Keychain records report distinct errors without exposing data or keys" {
  let items : Map[(String, String), Bytes] = Map([])
  let store : KeychainProviderCredentialStore = {
    service: "private-service",
    backend: (TestKeychain::{ items, failure: None, } : &KeychainBackend),
  }
  let provider = "private-provider"
  for
    (record, expected) in [
      (b"\xFFprivate-payload", "Keychain credential record is not valid UTF-8"),
      (b"{private-payload", "Keychain credential record is not valid JSON"),
      (
        b"{\"method\":\"api_key\",\"credential\":\"private-payload\"}", "Keychain credential record has an invalid tagged shape",
      ),
    ] {
    items[("private-service", provider)] = record
    try store.read(provider) catch {
      @oauth.OAuthError::ParseError(detail) => assert_eq(detail, expected)
      err => raise err
    } noraise {
      _ => fail("expected a ParseError")
    }
  }
}

///|
async test "invalid Unicode is rejected before replacing a Keychain record" {
  let items : Map[(String, String), Bytes] = Map([
    (("app", "provider"), b"original"),
  ])
  let store : KeychainProviderCredentialStore = {
    service: "app",
    backend: (TestKeychain::{ items, failure: None, } : &KeychainBackend),
  }
  let invalid = "🗝".unsafe_substring(start=0, end=1)
  let credential = @oauth.ProviderCredential::ApiKey(
    @oauth.ApiKeyCredential(secret=invalid),
  )
  try store.write("provider", credential) catch {
    @oauth.OAuthError::ParseError(detail) =>
      assert_eq(detail, "Keychain credential record contains invalid Unicode")
    err => raise err
  } noraise {
    _ => fail("expected a ParseError")
  }
  assert_true(items.get(("app", "provider")) == Some(b"original"))
}

///|
async test "Keychain failures preserve operation and status without reflecting inputs" {
  let store : KeychainProviderCredentialStore = {
    service: "private-service",
    backend: (
      TestKeychain::{
        items: Map([]),
        failure: Some(
          @keychain.KeychainError::KeychainFailure(
            op="private-backend-detail",
            status=-25308,
          ),
        ),
      } : &KeychainBackend),
  }
  try store.read("private-provider") catch {
    @oauth.OAuthError::HttpError(detail) =>
      assert_eq(detail, "Keychain credential read failed: OSStatus -25308")
    err => raise err
  } noraise {
    _ => fail("a Keychain access error must not be reported as absence")
  }
  try store.write("private-provider", api_key_credential()) catch {
    @oauth.OAuthError::HttpError(detail) =>
      assert_eq(detail, "Keychain credential write failed: OSStatus -25308")
    err => raise err
  } noraise {
    _ => fail("a Keychain write error must propagate")
  }
  try store.delete("private-provider") catch {
    @oauth.OAuthError::HttpError(detail) =>
      assert_eq(detail, "Keychain credential delete failed: OSStatus -25308")
    err => raise err
  } noraise {
    _ => fail("a Keychain delete error must propagate")
  }
}
