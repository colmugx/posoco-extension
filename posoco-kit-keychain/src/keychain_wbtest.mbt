///|
test "only item-not-found represents an absent item" {
  assert_true(read_result(item_not_found, b"") is None)
  assert_true(read_result(0, b"") is Some(b""))
  delete_result(item_not_found)
  delete_result(0)

  try read_result(-25308, b"must not appear in the error") catch {
    KeychainFailure(op="read", status=-25308) => ()
    err => raise err
  } noraise {
    _ => fail("a denied read must not look like a missing item")
  }
  try delete_result(-25294) catch {
    KeychainFailure(op="delete", status=-25294) => ()
    err => raise err
  } noraise {
    _ => fail("a missing Keychain must not look like a missing item")
  }
  try check_status("write", item_not_found) catch {
    KeychainFailure(op="write", status=-25300) => ()
    err => raise err
  } noraise {
    _ => fail("a failed write must not be reported as success")
  }
}
