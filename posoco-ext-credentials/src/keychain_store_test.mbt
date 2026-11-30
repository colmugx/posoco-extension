///|
async test "public Keychain store rejects invalid identifiers before accessing storage" {
  let store = @posoco-ext-credentials.KeychainProviderCredentialStore(
    service="",
  )
  try store.delete("provider") catch {
    @oauth.OAuthError::HttpError(detail) =>
      assert_eq(
        detail, "Keychain credential delete failed: invalid Keychain argument",
      )
    err => raise err
  } noraise {
    _ => fail("expected an input error")
  }
}

///|
async test "public Keychain store fails explicitly when the backend is unsupported" {
  let store = @posoco-ext-credentials.KeychainProviderCredentialStore(
    service="com.example.test",
  )
  if !@posoco-ext-credentials.KeychainProviderCredentialStore::supported() {
    let credential = @oauth.ProviderCredential::ApiKey(
      @oauth.ApiKeyCredential(secret="synthetic-only"),
    )
    let detail = "unsupported platform; requires macOS native"
    try store.read("provider") catch {
      @oauth.OAuthError::HttpError(message) =>
        assert_eq(message, "Keychain credential read failed: " + detail)
      err => raise err
    } noraise {
      _ => fail("unsupported read must not look like a missing credential")
    }
    try store.write("provider", credential) catch {
      @oauth.OAuthError::HttpError(message) =>
        assert_eq(message, "Keychain credential write failed: " + detail)
      err => raise err
    } noraise {
      _ => fail("unsupported write must not succeed")
    }
    try store.delete("provider") catch {
      @oauth.OAuthError::HttpError(message) =>
        assert_eq(message, "Keychain credential delete failed: " + detail)
      err => raise err
    } noraise {
      _ => fail("unsupported delete must not succeed")
    }
  }
}
