///|
/// Host-side secret materializer bridging `posoco-kit-keychain` into Fuwabox's
/// trusted `SecretBroker` boundary. Never discloses secret material in errors.

///|
pub(open) trait HostSecretResolver {
  fn resolve_secret(Self, secret_id : String) -> Result[String, String]
}

///|
/// Reads UTF-8 secrets from the macOS user default Keychain under a fixed
/// service namespace (e.g. `posoco.fuwabox`), mapping `secret_id` -> `account`.
pub struct KeychainSecretResolver {
  service : String
}

///|
pub fn KeychainSecretResolver::new(
  service~ : String = "posoco.fuwabox",
) -> KeychainSecretResolver {
  { service, }
}

///|
pub fn KeychainSecretResolver::is_supported(
  _self : KeychainSecretResolver,
) -> Bool {
  @keychain.supported()
}

///|
pub impl HostSecretResolver for KeychainSecretResolver with fn resolve_secret(
  self : KeychainSecretResolver,
  secret_id : String,
) -> Result[String, String] {
  let clean_id = secret_id.trim().to_owned()
  if clean_id.is_empty() {
    return Err("secret_id must not be empty")
  }
  if !@keychain.supported() {
    return Err("fail-closed: OS keychain backend is unsupported on this host")
  }
  let raw = @keychain.read(self.service, clean_id) catch {
    @keychain.KeychainError::UnsupportedPlatform(detail~) =>
      return Err("keychain unsupported: " + detail)
    @keychain.KeychainError::InvalidArgument(detail~) =>
      return Err("keychain invalid key: " + detail)
    @keychain.KeychainError::KeychainFailure(op~, status~) =>
      return Err(
        "keychain " + op + " failed (status=" + status.to_string() + ")",
      )
  }
  match raw {
    None => Err("secret not found in keychain: " + clean_id)
    Some(bytes) => Ok(@utf8.decode_lossy(bytes))
  }
}

///|
pub extend KeychainSecretResolver with HostSecretResolver::{resolve_secret}
