///|
/// peer_idle_wbtest.mbt — the one-shot idle notice frame.
///
/// A subscription is only useful if the notice it produces is strictly
/// correlated, strictly bounded, and strictly local. These tests pin the frame
/// shape, the refusal vocabulary, and the answer check the sender applies.

///|
fn sample_notice() -> PeerIdleNotice {
  PeerIdleNotice::new(
    message_id="msg_notice_01",
    correlation_id="corr_notice_01",
    from_session="cetas-1764515000-0",
    idle_at_ms=1764515019123L,
  )
}

///|
fn notice_fields() -> Map[String, Json] {
  match sample_notice().to_json() {
    Json::Object(fields) => fields
    _ => abort("an idle notice must encode to an object")
  }
}

///|
test "idle notice round-trips through exactly one NDJSON line" {
  let notice = sample_notice()
  let line = match notice.encode_line() {
    Ok(line) => line
    Err(error) => fail("notice encode failed: " + error.detail())
  }
  assert_false(line.contains("\n"))
  let decoded = match PeerIdleNotice::decode_line(line) {
    Ok(decoded) => decoded
    Err(error) => fail("notice decode failed: " + error.detail())
  }
  assert_eq(decoded.message_id, notice.message_id)
  assert_eq(decoded.correlation_id, notice.correlation_id)
  assert_eq(decoded.from_session, notice.from_session)
  assert_eq(decoded.idle_at_ms, notice.idle_at_ms)
}

///|
test "idle notice answers only the subscription it echoes" {
  let notice = sample_notice()
  let subscription = sample_subscription()
  let matching : PeerMessage = {
    ..subscription,
    message_id: notice.message_id,
    correlation_id: notice.correlation_id,
  }
  assert_true(notice.answers(matching))
  assert_false(notice.answers(subscription))
  assert_false(notice.answers({ ..matching, message_id: "msg_other", }))
  assert_false(notice.answers({ ..matching, correlation_id: "corr_other", }))
}

///|
test "idle notice refuses fields outside its schema" {
  let fields = notice_fields()
  fields["reply_endpoint"] = Json::string("uds:/tmp/elsewhere.sock")
  expect_code(PeerIdleNotice::from_json(Json::object(fields)), "unknown_field")
}

///|
test "idle notice checks its header before any other field" {
  let wrong_type = notice_fields()
  wrong_type["type"] = Json::string("peer.reply")
  expect_code(
    PeerIdleNotice::from_json(Json::object(wrong_type)),
    "invalid_value",
  )
  let wrong_protocol = notice_fields()
  wrong_protocol["protocol"] = Json::string("cetas.peer/2")
  expect_code(
    PeerIdleNotice::from_json(Json::object(wrong_protocol)),
    "protocol_mismatch",
  )
}

///|
test "idle notice refuses ids that could escape the registry" {
  let traversal = notice_fields()
  traversal["from_session"] = Json::string("../escape")
  expect_code(
    PeerIdleNotice::from_json(Json::object(traversal)),
    "invalid_value",
  )
  let empty_correlation = notice_fields()
  empty_correlation["correlation_id"] = Json::string("")
  expect_code(
    PeerIdleNotice::from_json(Json::object(empty_correlation)),
    "invalid_value",
  )
}

///|
test "idle notice keeps its observation time inside the exact JSON range" {
  let zero = notice_fields()
  zero["idle_at_ms"] = Json::number(0.0)
  expect_code(PeerIdleNotice::from_json(Json::object(zero)), "invalid_value")
  let fractional = notice_fields()
  fractional["idle_at_ms"] = Json::number(1.5)
  expect_code(
    PeerIdleNotice::from_json(Json::object(fractional)),
    "invalid_value",
  )
  let beyond = notice_fields()
  beyond["idle_at_ms"] = Json::number(9007199254740992.0)
  expect_code(PeerIdleNotice::from_json(Json::object(beyond)), "invalid_value")
}
