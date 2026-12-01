///|
/// peer_reply_wbtest.mbt — ack/reply frames and the discriminated frame
/// decoder. Transport-level acceptance and the model answer are separate
/// states on the wire, so they are tested separately.

///|
fn sample_ack(status : PeerAckStatus) -> PeerAck {
  PeerAck::new(message_id="msg_98a1f", status~, detail="inbox queued")
}

///|
fn sample_reply() -> PeerReply {
  PeerReply::new(
    correlation_id="corr_01",
    from_session="cetas-1764515000-0",
    ok=true,
    text="迁移完成，类型定义已对齐。",
    hop_count=2,
  )
}

///|
test "ack round-trips every stable status" {
  for
    status in [
      PeerAckStatus::Accepted,
      PeerAckStatus::Held,
      PeerAckStatus::Refused,
      PeerAckStatus::Backpressure,
      PeerAckStatus::Duplicate,
    ] {
    let ack = sample_ack(status)
    let line = match ack.encode_line() {
      Ok(line) => line
      Err(error) => fail("ack encode failed: " + error.detail())
    }
    assert_false(line.contains("\n"))
    let decoded = match PeerAck::decode_line(line) {
      Ok(decoded) => decoded
      Err(error) => fail("ack decode failed: " + error.detail())
    }
    assert_eq(decoded.message_id, ack.message_id)
    assert_eq(decoded.status, status)
    assert_eq(decoded.detail, ack.detail)
  }
}

///|
test "ack refuses statuses outside the wire vocabulary" {
  let ack = sample_ack(PeerAckStatus::Accepted)
  let fields = match ack.to_json() {
    Json::Object(fields) => fields
    _ => abort("ack must be an object")
  }
  fields["status"] = Json::string("maybe")
  expect_code(PeerAck::from_json(Json::object(fields)), "invalid_value")
}

///|
test "ack refuses an unknown frame type and a foreign protocol" {
  let ack = sample_ack(PeerAckStatus::Held)
  let fields = match ack.to_json() {
    Json::Object(fields) => fields
    _ => abort("ack must be an object")
  }
  fields["type"] = Json::string("peer.message")
  expect_code(PeerAck::from_json(Json::object(fields)), "invalid_value")
  let fields = match ack.to_json() {
    Json::Object(fields) => fields
    _ => abort("ack must be an object")
  }
  fields["protocol"] = Json::string("cetas.peer/2")
  expect_code(PeerAck::from_json(Json::object(fields)), "protocol_mismatch")
}

///|
test "reply defaults its code from ok and round-trips" {
  let reply = sample_reply()
  assert_eq(reply.code, "ok")
  let line = match reply.encode_line() {
    Ok(line) => line
    Err(error) => fail("reply encode failed: " + error.detail())
  }
  let decoded = match PeerReply::decode_line(line) {
    Ok(decoded) => decoded
    Err(error) => fail("reply decode failed: " + error.detail())
  }
  assert_eq(decoded.correlation_id, reply.correlation_id)
  assert_eq(decoded.from_session, reply.from_session)
  assert_eq(decoded.ok, true)
  assert_eq(decoded.code, "ok")
  assert_eq(decoded.text, reply.text)
  assert_eq(decoded.hop_count, 2)
}

///|
test "failed reply may omit text but a successful one may not" {
  let failed = PeerReply::new(
    correlation_id="corr_02",
    from_session="cetas-1764515000-0",
    ok=false,
    text="",
    code="timeout",
  )
  assert_true(failed.encode_line() is Ok(_))
  let empty_ok = PeerReply::new(
    correlation_id="corr_03",
    from_session="cetas-1764515000-0",
    ok=true,
    text="",
  )
  expect_code(empty_ok.encode_line(), "invalid_value")
}

///|
test "reply requires a correlation token and a bounded hop count" {
  let reply = sample_reply()
  let fields = match reply.to_json() {
    Json::Object(fields) => fields
    _ => abort("reply must be an object")
  }
  fields.remove("correlation_id")
  expect_code(PeerReply::from_json(Json::object(fields)), "missing_field")
  let fields = match reply.to_json() {
    Json::Object(fields) => fields
    _ => abort("reply must be an object")
  }
  fields["hop_count"] = Json::number(9)
  expect_code(PeerReply::from_json(Json::object(fields)), "invalid_value")
}

///|
test "reply refuses a sender identity that could escape the registry" {
  let reply = PeerReply::new(
    correlation_id="corr_04",
    from_session="../../etc/passwd",
    ok=true,
    text="x",
  )
  expect_code(reply.encode_line(), "invalid_value")
}

///|
test "frame decoder dispatches on type and refuses unknown types" {
  let message = sample_message(PeerMessageKind::Send)
  let encoded = match message.encode_line() {
    Ok(line) => line
    Err(error) => fail("message encode failed: " + error.detail())
  }
  match decode_peer_frame(encoded) {
    Ok(Message(decoded)) => assert_eq(decoded.message_id, message.message_id)
    _ => fail("message frame did not decode as a message")
  }
  let ack = sample_ack(PeerAckStatus::Accepted)
  let encoded = match ack.encode_line() {
    Ok(line) => line
    Err(error) => fail("ack encode failed: " + error.detail())
  }
  match decode_peer_frame(encoded) {
    Ok(Ack(decoded)) => assert_eq(decoded.status, Accepted)
    _ => fail("ack frame did not decode as an ack")
  }
  let reply = sample_reply()
  let encoded = match reply.encode_line() {
    Ok(line) => line
    Err(error) => fail("reply encode failed: " + error.detail())
  }
  match decode_peer_frame(encoded) {
    Ok(Reply(decoded)) => assert_eq(decoded.correlation_id, "corr_01")
    _ => fail("reply frame did not decode as a reply")
  }
  let line = "{\"type\":\"peer.invite\",\"protocol\":\"cetas.peer/1\"}"
  expect_code(decode_peer_frame(line), "invalid_value")
}

///|
test "frame decoder enforces the 1 MiB bound before dispatching" {
  let text = "x".repeat(PEER_MAX_FRAME_BYTES.to_int() + 1)
  expect_code(
    decode_peer_frame("{\"type\":\"peer.reply\",\"text\":\"" + text + "\"}"),
    "frame_too_large",
  )
}
