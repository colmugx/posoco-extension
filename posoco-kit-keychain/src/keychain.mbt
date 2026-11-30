///|
/// Errors from the Keychain backend. Library-generated errors never include
/// keys, metadata, or stored values.
pub(all) suberror KeychainError {
  UnsupportedPlatform(detail~ : String)
  InvalidArgument(detail~ : String)
  KeychainFailure(op~ : String, status~ : Int32)
}

///|
let unsupported_status : Int32 = -2147483648

///|
let item_not_found : Int32 = -25300

///|
fn check_status(op : String, status : Int32) -> Unit raise KeychainError {
  if status == unsupported_status {
    raise UnsupportedPlatform(detail="requires the macOS native backend")
  }
  if status != 0 {
    raise KeychainFailure(op~, status~)
  }
}

///|
fn read_result(status : Int32, value : Bytes) -> Bytes? raise KeychainError {
  if status == item_not_found {
    None
  } else {
    check_status("read", status)
    Some(value)
  }
}

///|
fn delete_result(status : Int32) -> Unit raise KeychainError {
  if status != item_not_found {
    check_status("delete", status)
  }
}

///|
fn validate_text(text : String, field : String) -> Unit raise KeychainError {
  for i = 0; i < text.length(); {
    match text.get_char(i) {
      Some(c) if c.to_int() == 0 =>
        raise InvalidArgument(detail="\{field} must not contain NUL")
      Some(c) => continue i + (if c.to_int() > 0xffff { 2 } else { 1 })
      None => raise InvalidArgument(detail="\{field} must be valid Unicode")
    }
  }
}

///|
fn validate_key(service : String, account : String) -> Unit raise KeychainError {
  if service.is_empty() {
    raise InvalidArgument(detail="service must not be empty")
  }
  if account.is_empty() {
    raise InvalidArgument(detail="account must not be empty")
  }
  // The file-based SecItem shim widens the search list for this Apple namespace.
  if service.has_prefix("ProtectedCloudStorage") {
    raise InvalidArgument(detail="service uses a reserved Keychain namespace")
  }
  validate_text(service, "service")
  validate_text(account, "account")
}

///|
/// Reports whether the backend is available on this build. It does not probe
/// the user's Keychain or guarantee that a specific operation is authorized.
pub fn supported() -> Bool {
  backend_supported()
}

///|
/// Reads a generic password from the current user's default file-based
/// Keychain. Returns `None` only if the item was not found.
pub fn read(service : String, account : String) -> Bytes? raise KeychainError {
  validate_key(service, account)
  let (status, value) = backend_read(service, account)
  read_result(status, value)
}

///|
/// Writes nonempty bytes as a generic password. Omitted metadata is preserved
/// on update. On insert, an omitted label defaults to `service: account`.
pub fn write(
  service : String,
  account : String,
  value : Bytes,
  label? : String,
  comment? : String,
) -> Unit raise KeychainError {
  validate_key(service, account)
  if value.is_empty() {
    raise InvalidArgument(detail="value must not be empty")
  }
  if label is Some(text) {
    validate_text(text, "label")
  }
  if comment is Some(text) {
    validate_text(text, "comment")
  }
  check_status("write", backend_write(service, account, value, label, comment))
}

///|
/// Deletes a generic password from the current user's default file-based
/// Keychain. Deleting an absent item succeeds.
pub fn delete(service : String, account : String) -> Unit raise KeychainError {
  validate_key(service, account)
  delete_result(backend_delete(service, account))
}
