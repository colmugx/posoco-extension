///|
fn backend_supported() -> Bool {
  false
}

///|
fn backend_read(_service : String, _account : String) -> (Int32, Bytes) {
  (unsupported_status, b"")
}

///|
fn backend_write(
  _service : String,
  _account : String,
  _value : Bytes,
  _label : String?,
  _comment : String?,
) -> Int32 {
  unsupported_status
}

///|
fn backend_delete(_service : String, _account : String) -> Int32 {
  unsupported_status
}
