///|
/// The host setting that selects where provider credentials are stored.
pub const CREDENTIAL_BACKEND_SETTING : String = "credential_backend"

///|
/// A credential storage choice. It does not imply availability on this host.
#derive(Eq)
pub(all) enum CredentialBackend {
  File
  Keychain
}

///|
pub extend CredentialBackend with Eq::{equal, not_equal}

///|
/// The stable identifier used in settings and in `/credentials` arguments.
pub fn CredentialBackend::id(self : CredentialBackend) -> String {
  match self {
    File => "file"
    Keychain => "keychain"
  }
}

///|
fn credential_backend_from_json(value : Json) -> CredentialBackend? {
  match value {
    String("file") => Some(File)
    String("keychain") => Some(Keychain)
    _ => None
  }
}

///|
pub(all) suberror CredentialBackendConfigError {
  InvalidSettingsObject
  InvalidBackend
}

///|
pub impl Show for CredentialBackendConfigError with fn output(self, logger) {
  logger.write_string(
    match self {
      InvalidSettingsObject => "credential settings must be a JSON object"
      InvalidBackend =>
        "invalid credential_backend setting; expected file or keychain"
    },
  )
}

///|
/// Reads the credential backend choice from a host settings object. Only an
/// absent field defaults to `File`; malformed settings are never ignored.
pub fn parse_credential_backend(
  settings : Json,
) -> CredentialBackend raise CredentialBackendConfigError {
  guard settings is Object(fields) else { raise InvalidSettingsObject }
  match fields.get(CREDENTIAL_BACKEND_SETTING) {
    None => File
    Some(value) =>
      match credential_backend_from_json(value) {
        Some(backend) => backend
        None => raise InvalidBackend
      }
  }
}
