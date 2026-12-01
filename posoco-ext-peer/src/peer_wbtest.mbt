///|
/// peer_wbtest.mbt — protocol-only tests for the M7 `cetas.peer/1` slice.
///
/// These tests never open a socket, acquire a lease, or compose a host. They
/// pin the wire contract: what a well-formed frame looks like, which malformed
/// frames are refused, and where the 1 MiB and hop bounds sit.

///|
fn sample_descriptor() -> PeerDescriptor {
  PeerDescriptor::new(
    session_id="cetas-1764515000-0",
    name="payments-api",
    surface=Go,
    pid=48210,
    cwd="/Users/dev/project-backend",
    model="anthropic/claude-sonnet-4-5",
    permission_mode="workspace_write",
    busy=false,
    endpoint="uds:/Users/dev/.cetas/peers/cetas-1764515000-0.sock",
    started_at_ms=1764515000123L,
    capabilities=[Send, Ask, Delegate, NotifyWhenIdle],
  )
}

///|
fn sample_message(kind : PeerMessageKind) -> PeerMessage {
  let (correlation_id, timeout_ms) = match kind {
    Send => ("", None)
    Ask => ("corr_01", Some(30000))
    Delegate => ("task_01", Some(600000))
  }
  PeerMessage::new(
    message_id="msg_98a1f",
    kind~,
    correlation_id~,
    from_session="cetas-1764514000-0",
    from_name="frontend-tui",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    reply_endpoint="uds:/Users/dev/.cetas/peers/cetas-1764514000-0.sock",
    notify_when_idle=false,
    hop_count=1,
    text="tenant_id 字段迁移完成了吗？前端准备对齐类型定义。",
    timeout_ms~,
  )
}

///|
fn descriptor_fields() -> Map[String, Json] {
  match sample_descriptor().to_json() {
    Json::Object(fields) => fields
    _ => abort("descriptor must encode to an object")
  }
}

///|
fn[T] expect_code(result : Result[T, PeerError], code : String) -> Unit raise {
  match result {
    Ok(_) => fail("expected refusal " + code + ", got Ok")
    Err(error) => assert_eq(error.code(), code)
  }
}

///|
fn feed_lines(framer : PeerNdjsonFramer, chunk : String) -> Array[String] raise {
  match framer.feed(chunk) {
    Ok(lines) => lines
    Err(error) => fail("unexpected framing refusal: " + error.detail())
  }
}

///|
test "descriptor round-trips through exactly one NDJSON line" {
  let descriptor = sample_descriptor()
  let line = match descriptor.encode_line() {
    Ok(line) => line
    Err(error) => fail("descriptor encode failed: " + error.detail())
  }
  assert_false(line.contains("\n"))
  assert_false(line.contains("\r"))
  let decoded = match PeerDescriptor::decode_line(line) {
    Ok(decoded) => decoded
    Err(error) => fail("descriptor decode failed: " + error.detail())
  }
  assert_eq(decoded.session_id, descriptor.session_id)
  assert_eq(decoded.name, descriptor.name)
  assert_eq(decoded.surface, Go)
  assert_eq(decoded.pid, descriptor.pid)
  assert_eq(decoded.cwd, descriptor.cwd)
  assert_eq(decoded.model, descriptor.model)
  assert_eq(decoded.permission_mode, descriptor.permission_mode)
  assert_eq(decoded.busy, descriptor.busy)
  assert_eq(decoded.endpoint, descriptor.endpoint)
  assert_eq(decoded.started_at_ms, descriptor.started_at_ms)
  assert_eq(decoded.capabilities, descriptor.capabilities)
}

///|
test "descriptor refuses a protocol major it does not speak" {
  let fields = descriptor_fields()
  fields["protocol"] = Json::string("cetas.peer/2")
  expect_code(
    PeerDescriptor::from_json(Json::object(fields)),
    "protocol_mismatch",
  )
}

///|
test "descriptor requires every mandatory field" {
  let fields = descriptor_fields()
  fields.remove("busy")
  expect_code(PeerDescriptor::from_json(Json::object(fields)), "missing_field")
}

///|
test "descriptor refuses fields outside the versioned schema" {
  let fields = descriptor_fields()
  fields["transcript"] = Json::string("secret")
  match PeerDescriptor::from_json(Json::object(fields)) {
    Ok(_) => fail("unknown field must be refused")
    Err(error) => {
      assert_eq(error.code(), "unknown_field")
      assert_eq(error.detail(), "peer frame has unknown field: transcript")
    }
  }
}

///|
test "descriptor refuses wrong JSON types" {
  let fields = descriptor_fields()
  fields["pid"] = Json::string("48210")
  expect_code(PeerDescriptor::from_json(Json::object(fields)), "wrong_type")
}

///|
test "descriptor refuses non-integral and out-of-range numbers" {
  let fractional = descriptor_fields()
  fractional["pid"] = Json::number(48.5)
  expect_code(
    PeerDescriptor::from_json(Json::object(fractional)),
    "invalid_value",
  )
  let negative = descriptor_fields()
  negative["pid"] = Json::number(-1.0)
  expect_code(
    PeerDescriptor::from_json(Json::object(negative)),
    "invalid_value",
  )
  let imprecise = descriptor_fields()
  imprecise["started_at_ms"] = Json::number(9007199254740992.0)
  expect_code(
    PeerDescriptor::from_json(Json::object(imprecise)),
    "invalid_value",
  )
}

///|
test "descriptor publishes go and js surfaces only" {
  let fields = descriptor_fields()
  fields["surface"] = Json::string("cetas-acp")
  expect_code(PeerDescriptor::from_json(Json::object(fields)), "invalid_value")
  let js = descriptor_fields()
  js["surface"] = Json::string("cetas-js")
  assert_true(PeerDescriptor::from_json(Json::object(js)) is Ok(_))
}

///|
test "descriptor refuses session ids that could escape the peers directory" {
  for hostile in ["../escape", "a/b", "..", ".", "with space", "trailing/"] {
    let fields = descriptor_fields()
    fields["session_id"] = Json::string(hostile)
    expect_code(
      PeerDescriptor::from_json(Json::object(fields)),
      "invalid_value",
    )
  }
}

///|
test "descriptor refuses non-local and relative endpoints" {
  for
    hostile in [
      "tcp:127.0.0.1:9000", "http://localhost/sock", "uds:relative/peer.sock", "uds:/Users/dev/.cetas/peers/../escape.sock",
      "pipe:\\\\.\\pipe\\other-service", "",
    ] {
    let fields = descriptor_fields()
    fields["endpoint"] = Json::string(hostile)
    expect_code(
      PeerDescriptor::from_json(Json::object(fields)),
      "invalid_value",
    )
  }
  let pipe = descriptor_fields()
  pipe["endpoint"] = Json::string("pipe:\\\\.\\pipe\\cetas-peer-4242")
  assert_true(PeerDescriptor::from_json(Json::object(pipe)) is Ok(_))
}

///|
test "descriptor refuses control characters and overlong aliases" {
  let control = descriptor_fields()
  control["name"] = Json::string("line\nbreak")
  expect_code(PeerDescriptor::from_json(Json::object(control)), "invalid_value")
  let overlong = descriptor_fields()
  overlong["name"] = Json::string(String::make(65, 'a'))
  expect_code(
    PeerDescriptor::from_json(Json::object(overlong)),
    "invalid_value",
  )
}

///|
test "descriptor refuses duplicate and unknown capabilities" {
  let duplicate = descriptor_fields()
  duplicate["capabilities"] = Json::array([
    Json::string("peer.send"),
    Json::string("peer.send"),
  ])
  expect_code(
    PeerDescriptor::from_json(Json::object(duplicate)),
    "invalid_value",
  )
  let unknown = descriptor_fields()
  unknown["capabilities"] = Json::array([Json::string("peer.transcript")])
  expect_code(PeerDescriptor::from_json(Json::object(unknown)), "invalid_value")
  let not_array = descriptor_fields()
  not_array["capabilities"] = Json::string("peer.send")
  expect_code(PeerDescriptor::from_json(Json::object(not_array)), "wrong_type")
}

///|
test "descriptor accepts an empty alias and an unknown model" {
  let descriptor = PeerDescriptor::new(
    session_id="cetas-1764515000-1",
    surface=Js,
    pid=1,
    cwd="/Users/dev/project-web",
    permission_mode="readonly",
    endpoint="uds:/Users/dev/.cetas/peers/cetas-1764515000-1.sock",
    started_at_ms=1L,
  )
  assert_true(descriptor.validate() is Ok(_))
  let line = match descriptor.encode_line() {
    Ok(line) => line
    Err(error) => fail("descriptor encode failed: " + error.detail())
  }
  assert_true(PeerDescriptor::decode_line(line) is Ok(_))
}

///|
test "send frame round-trips without correlation id or deadline" {
  let message = sample_message(Send)
  let line = match message.encode_line() {
    Ok(line) => line
    Err(error) => fail("message encode failed: " + error.detail())
  }
  assert_false(line.contains("\n"))
  let decoded = match PeerMessage::decode_line(line) {
    Ok(decoded) => decoded
    Err(error) => fail("message decode failed: " + error.detail())
  }
  assert_eq(decoded.kind, Send)
  assert_eq(decoded.message_id, message.message_id)
  assert_eq(decoded.correlation_id, "")
  assert_eq(decoded.from_session, message.from_session)
  assert_eq(decoded.from_surface, Js)
  assert_eq(decoded.notify_when_idle, false)
  assert_eq(decoded.hop_count, 1)
  assert_eq(decoded.timeout_ms, None)
  assert_eq(decoded.text, message.text)
}

///|
/// One one-way frame that subscribes to a bounded idle notice.
fn sample_subscription() -> PeerMessage {
  PeerMessage::new(
    message_id="msg_idle_01",
    kind=Send,
    correlation_id="corr_idle_01",
    from_session="cetas-1764514000-0",
    from_name="frontend-tui",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    reply_endpoint="uds:/Users/dev/.cetas/peers/cetas-1764514000-0.sock",
    notify_when_idle=true,
    hop_count=1,
    text="tell me when you are idle",
    timeout_ms=Some(30000),
  )
}

///|
test "one-way send round-trips a bounded idle subscription" {
  let message = sample_subscription()
  assert_true(message.validate() is Ok(_))
  let line = match message.encode_line() {
    Ok(line) => line
    Err(error) => fail("message encode failed: " + error.detail())
  }
  let decoded = match PeerMessage::decode_line(line) {
    Ok(decoded) => decoded
    Err(error) => fail("message decode failed: " + error.detail())
  }
  assert_eq(decoded.notify_when_idle, true)
  assert_eq(decoded.correlation_id, "corr_idle_01")
  assert_eq(decoded.timeout_ms, Some(30000))
  match decoded.idle_subscription() {
    Ok(Some((correlation_id, timeout_ms))) => {
      assert_eq(correlation_id, "corr_idle_01")
      assert_eq(timeout_ms, 30000)
    }
    _ => fail("a subscription must expose its correlation id and deadline")
  }
  // A plain one-way frame subscribes to nothing, so it exposes no deadline.
  match sample_message(Send).idle_subscription() {
    Ok(None) => ()
    _ => fail("a plain send must not expose an idle subscription")
  }
}

///|
test "an idle subscription needs a correlation id and a deadline" {
  let subscription = sample_subscription()
  expect_code(
    { ..subscription, correlation_id: "", }.validate(),
    "invalid_value",
  )
  expect_code({ ..subscription, timeout_ms: None, }.validate(), "invalid_value")
  // A deadline on a one-way frame is only meaningful as a subscription bound.
  expect_code(
    { ..sample_message(Send), timeout_ms: Some(30000), }.validate(),
    "invalid_value",
  )
}

///|
test "only a one-way send may subscribe to an idle notice" {
  for kind in [PeerMessageKind::Ask, PeerMessageKind::Delegate] {
    let subscription = sample_subscription()
    let framed : PeerMessage = {
      ..subscription,
      kind,
      correlation_id: "corr_01",
      timeout_ms: Some(30000),
    }
    expect_code(framed.validate(), "invalid_value")
  }
}

///|
test "ask and delegate frames keep their correlation and deadline" {
  for kind in [PeerMessageKind::Ask, PeerMessageKind::Delegate] {
    let message = sample_message(kind)
    let line = match message.encode_line() {
      Ok(line) => line
      Err(error) => fail("message encode failed: " + error.detail())
    }
    let decoded = match PeerMessage::decode_line(line) {
      Ok(decoded) => decoded
      Err(error) => fail("message decode failed: " + error.detail())
    }
    assert_eq(decoded.kind, kind)
    assert_eq(decoded.correlation_id, message.correlation_id)
    assert_eq(decoded.timeout_ms, message.timeout_ms)
    assert_eq(decoded.reply_endpoint, message.reply_endpoint)
  }
}

///|
test "ask requires a correlation id and a deadline" {
  let no_correlation = PeerMessage::new(
    message_id="msg_1",
    kind=Ask,
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    reply_endpoint="uds:/Users/dev/.cetas/peers/cetas-1764514000-0.sock",
    text="ping",
    timeout_ms=Some(1000),
  )
  expect_code(no_correlation.validate(), "invalid_value")
  let no_deadline = PeerMessage::new(
    message_id="msg_1",
    kind=Ask,
    correlation_id="corr_1",
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    reply_endpoint="uds:/Users/dev/.cetas/peers/cetas-1764514000-0.sock",
    text="ping",
  )
  expect_code(no_deadline.validate(), "invalid_value")
  let no_reply = PeerMessage::new(
    message_id="msg_1",
    kind=Ask,
    correlation_id="corr_1",
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    text="ping",
    timeout_ms=Some(1000),
  )
  expect_code(no_reply.validate(), "invalid_value")
}

///|
test "send refuses a deadline because no reply is expected" {
  let message = PeerMessage::new(
    message_id="msg_1",
    kind=Send,
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    text="hello",
    timeout_ms=Some(1000),
  )
  expect_code(message.validate(), "invalid_value")
}

///|
test "hop budget is bounded by the codec and held before the ceiling" {
  let held = PeerMessage::new(
    message_id="msg_1",
    kind=Send,
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    text="forwarded",
    hop_count=PEER_HOLD_HOPS + 1,
  )
  assert_true(held.validate() is Ok(_))
  let beyond = PeerMessage::new(
    message_id="msg_1",
    kind=Send,
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    text="forwarded",
    hop_count=PEER_MAX_HOPS + 1,
  )
  expect_code(beyond.validate(), "invalid_value")
}

///|
test "message refuses empty text and malformed sender identity" {
  let empty = PeerMessage::new(
    message_id="msg_1",
    kind=Send,
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    text="",
  )
  expect_code(empty.validate(), "invalid_value")
  let relative_cwd = PeerMessage::new(
    message_id="msg_1",
    kind=Send,
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="project-web",
    text="hello",
  )
  expect_code(relative_cwd.validate(), "invalid_value")
  let traversal = PeerMessage::new(
    message_id="msg_1",
    kind=Send,
    from_session="../escape",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    text="hello",
  )
  expect_code(traversal.validate(), "invalid_value")
}

///|
test "self delivery is refused by the protocol, not by each transport" {
  let message = sample_message(Send)
  expect_code(message.ensure_deliverable(message.from_session), "self_delivery")
  assert_true(message.ensure_deliverable("cetas-1764515000-0") is Ok(_))
}

///|
test "frame type and protocol are checked before any other field" {
  let fields = match sample_message(Send).to_json() {
    Json::Object(fields) => fields
    _ => abort("message must encode to an object")
  }
  fields["type"] = Json::string("peer.reply")
  expect_code(PeerMessage::from_json(Json::object(fields)), "invalid_value")
  let protocol = match sample_message(Send).to_json() {
    Json::Object(fields) => fields
    _ => abort("message must encode to an object")
  }
  protocol["protocol"] = Json::string("cetas.peer/2")
  expect_code(
    PeerMessage::from_json(Json::object(protocol)),
    "protocol_mismatch",
  )
}

///|
test "each payload type rejects the other payload's line" {
  let descriptor_line = match sample_descriptor().encode_line() {
    Ok(line) => line
    Err(error) => fail("descriptor encode failed: " + error.detail())
  }
  // Each payload refuses the other's fields before its own mandatory ones:
  // an unknown field means the sender speaks a different frame contract.
  expect_code(PeerMessage::decode_line(descriptor_line), "unknown_field")
  let message_line = match sample_message(Send).encode_line() {
    Ok(line) => line
    Err(error) => fail("message encode failed: " + error.detail())
  }
  expect_code(PeerDescriptor::decode_line(message_line), "unknown_field")
}

///|
test "line codec refuses embedded newlines and blank lines" {
  expect_code(decode_ndjson("{\"a\":1}\n{\"b\":2}"), "not_single_line")
  expect_code(decode_ndjson("{\"a\":1}\r\n"), "not_single_line")
  expect_code(decode_ndjson("   "), "malformed_json")
  expect_code(decode_ndjson("{"), "malformed_json")
}

///|
test "line codec refuses duplicate JSON keys" {
  expect_code(
    decode_ndjson(
      "{\"protocol\":\"cetas.peer/1\",\"protocol\":\"cetas.peer/1\"}",
    ),
    "malformed_json",
  )
}

///|
test "line codec refuses nesting beyond the parser depth limit" {
  let nested = String::make(200, '[') + String::make(200, ']')
  expect_code(decode_ndjson(nested), "malformed_json")
}

///|
test "decode refuses a line above 1 MiB" {
  let oversized = String::make(PEER_MAX_FRAME_BYTES + 1, 'a')
  expect_code(decode_ndjson(oversized), "frame_too_large")
}

///|
test "encode refuses a frame above 1 MiB" {
  let message = PeerMessage::new(
    message_id="msg_big",
    kind=Send,
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    text=String::make(PEER_MAX_FRAME_BYTES + 1, 'a'),
  )
  expect_code(message.encode_line(), "frame_too_large")
}

///|
test "a frame just under the bound still round-trips" {
  let text = String::make(900000, 'a')
  let message = PeerMessage::new(
    message_id="msg_large",
    kind=Send,
    from_session="cetas-1764514000-0",
    from_surface=Js,
    from_cwd="/Users/dev/project-web",
    text~,
  )
  let line = match message.encode_line() {
    Ok(line) => line
    Err(error) => fail("large message encode failed: " + error.detail())
  }
  assert_true(line.length() > 900000)
  let decoded = match PeerMessage::decode_line(line) {
    Ok(decoded) => decoded
    Err(error) => fail("large message decode failed: " + error.detail())
  }
  assert_eq(decoded.text, text)
}

///|
test "framer splits chunks, keeps partial lines, and flushes on finish" {
  let framer = PeerNdjsonFramer::new()
  assert_eq(feed_lines(framer, "{\"a\":1}\n{\"b\""), ["{\"a\":1}"])
  assert_eq(feed_lines(framer, ":2}\n{\"c\":3}\n"), ["{\"b\":2}", "{\"c\":3}"])
  assert_true(feed_lines(framer, "{\"d\"").length() == 0)
  let flushed = match framer.finish() {
    Ok(lines) => lines
    Err(error) => fail("unexpected framing refusal: " + error.detail())
  }
  assert_eq(flushed, ["{\"d\""])
  assert_eq(framer.finish(), Ok([]))
}

///|
test "framer refuses an unterminated line above the bound" {
  let framer = PeerNdjsonFramer::new()
  expect_code(
    framer.feed(String::make(PEER_MAX_FRAME_BYTES + 1, 'a')),
    "frame_too_large",
  )
  // A framing violation clears the buffer; the stream must be re-established.
  assert_eq(feed_lines(framer, "{\"a\":1}\n"), ["{\"a\":1}"])
}
