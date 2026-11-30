///|
extern "c" fn backend_supported() -> Bool = "posoco_keychain_supported"

///|
#borrow(service, account, status)
extern "c" fn read_ffi(
  service : String,
  account : String,
  status : Ref[Int32],
) -> Bytes = "posoco_keychain_read"

///|
#borrow(service, account, value, label, comment)
extern "c" fn write_ffi(
  service : String,
  account : String,
  value : Bytes,
  label : String,
  comment : String,
  metadata : Int32,
) -> Int32 = "posoco_keychain_write"

///|
#borrow(service, account)
extern "c" fn backend_delete(service : String, account : String) -> Int32 = "posoco_keychain_delete"

///|
fn backend_read(service : String, account : String) -> (Int32, Bytes) {
  let status = Ref(0)
  let value = read_ffi(service, account, status)
  (status.val, value)
}

///|
fn backend_write(
  service : String,
  account : String,
  value : Bytes,
  label : String?,
  comment : String?,
) -> Int32 {
  let metadata = (if label is Some(_) { 1 } else { 0 }) |
    (if comment is Some(_) { 2 } else { 0 })
  write_ffi(
    service,
    account,
    value,
    label.unwrap_or(""),
    comment.unwrap_or(""),
    metadata,
  )
}
