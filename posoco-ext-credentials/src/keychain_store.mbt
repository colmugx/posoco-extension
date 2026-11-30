///|
priv trait KeychainBackend {
  fn read(Self, String, String) -> Bytes? raise @keychain.KeychainError
  fn write(Self, String, String, Bytes) -> Unit raise @keychain.KeychainError
  fn delete(Self, String, String) -> Unit raise @keychain.KeychainError
}

///|
priv struct SystemKeychain {}

///|
impl KeychainBackend for SystemKeychain with fn read(_self, service, account) {
  @keychain.read(service, account)
}

///|
impl KeychainBackend for SystemKeychain with fn write(
  _self,
  service,
  account,
  value,
) {
  @keychain.write(service, account, value)
}

///|
impl KeychainBackend for SystemKeychain with fn delete(_self, service, account) {
  @keychain.delete(service, account)
}

///|
/// Stores one tagged credential per provider in the user's default macOS Keychain.
pub struct KeychainProviderCredentialStore {
  priv service : String
  priv backend : &KeychainBackend
}

///|
/// Use a stable, application-specific service name. Construction does not
/// access the Keychain; unsupported platforms report an error on use.
pub fn KeychainProviderCredentialStore::KeychainProviderCredentialStore(
  service~ : String,
) -> KeychainProviderCredentialStore {
  { service, backend: (SystemKeychain::{ } : &KeychainBackend), }
}

///|
/// Checks whether this build has the Keychain backend, not whether the user's
/// Keychain is unlocked or accessible.
pub fn KeychainProviderCredentialStore::supported() -> Bool {
  @keychain.supported()
}

///|
fn keychain_store_error(
  op : String,
  error : @keychain.KeychainError,
) -> @oauth.OAuthError {
  let detail = match error {
    UnsupportedPlatform(..) => "unsupported platform; requires macOS native"
    InvalidArgument(..) => "invalid Keychain argument"
    KeychainFailure(status~, ..) => "OSStatus \{status}"
  }
  @oauth.OAuthError::HttpError("Keychain credential \{op} failed: \{detail}")
}

///|
fn decode_keychain_record(
  bytes : Bytes,
) -> @oauth.ProviderCredential raise @oauth.OAuthError {
  let text = @utf8.decode(bytes, ignore_bom=true) catch {
    _ =>
      raise @oauth.OAuthError::ParseError(
        "Keychain credential record is not valid UTF-8",
      )
  }
  parse_credential_record(text, None) catch {
    @posoco.CompositionError::ManifestSchemaError(detail~, ..) =>
      raise @oauth.OAuthError::ParseError("Keychain " + detail)
    _ =>
      raise @oauth.OAuthError::ParseError(
        "Keychain credential record is unreadable",
      )
  }
}

///|
fn valid_credential_text(text : String) -> Bool {
  for i = 0; i < text.length(); {
    match text.get_char(i) {
      Some(c) => continue i + (if c.to_int() > 0xffff { 2 } else { 1 })
      None => break false
    }
  } nobreak {
    true
  }
}

///|
fn encode_keychain_record(
  credential : @oauth.ProviderCredential,
) -> Bytes raise @oauth.OAuthError {
  let (valid, metadata) = match credential {
    ApiKey(key) => (valid_credential_text(key.secret), key.metadata)
    OAuth(token) =>
      (
        valid_credential_text(token.access_token) &&
        valid_credential_text(token.refresh_token) &&
        valid_credential_text(token.token_type),
        token.metadata,
      )
  }
  let invalid_metadata = metadata
    .iter()
    .any(pair => {
      let (key, value) = pair
      !valid_credential_text(key) || !valid_credential_text(value)
    })
  if !valid || invalid_metadata {
    raise @oauth.OAuthError::ParseError(
      "Keychain credential record contains invalid Unicode",
    )
  }
  @utf8.encode(encode_provider_credential(credential))
}

///|
pub impl @oauth.ProviderCredentialStore for KeychainProviderCredentialStore with fn read(
  self,
  provider_id,
) {
  let value = self.backend.read(self.service, provider_id) catch {
    error => raise keychain_store_error("read", error)
  }
  match value {
    None => None
    Some(bytes) => Some(decode_keychain_record(bytes))
  }
}

///|
pub impl @oauth.ProviderCredentialStore for KeychainProviderCredentialStore with fn write(
  self,
  provider_id,
  credential,
) {
  let bytes = encode_keychain_record(credential)
  self.backend.write(self.service, provider_id, bytes) catch {
    error => raise keychain_store_error("write", error)
  }
}

///|
pub impl @oauth.ProviderCredentialStore for KeychainProviderCredentialStore with fn delete(
  self,
  provider_id,
) {
  self.backend.delete(self.service, provider_id) catch {
    error => raise keychain_store_error("delete", error)
  }
}

///|
pub extend KeychainProviderCredentialStore with @oauth.ProviderCredentialStore::{
  delete,
  read,
  write,
}
