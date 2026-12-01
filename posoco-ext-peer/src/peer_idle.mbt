///|
/// peer_idle.mbt — the one-shot idle notice frame (`peer.idle`).
///
/// A one-way `send` may subscribe to exactly one notice that the target writes
/// when it next reaches an idle boundary. The notice travels back on the
/// connection the request arrived on — the connection the receiver
/// authenticated — and never to a `reply_endpoint` named inside a frame, so a
/// sender cannot be redirected to an address it did not verify.
///
/// The frame reports a timing fact about the target and nothing else. It grants
/// no authority, carries no transcript content, and is bounded by the
/// subscription's own deadline and by the one-notice rule.

///|
/// One bounded idle notice. `message_id`/`correlation_id` echo the subscribing
/// frame, so a sender can prove the notice answers its own subscription even
/// after other mail crossed the same endpoint. `idle_at_ms` is the target's
/// wall-clock observation time and is diagnostic only.
pub(all) struct PeerIdleNotice {
  message_id : String
  correlation_id : String
  from_session : String
  idle_at_ms : Int64
}

///|
pub fn PeerIdleNotice::new(
  message_id~ : String,
  correlation_id~ : String,
  from_session~ : String,
  idle_at_ms~ : Int64,
) -> PeerIdleNotice {
  { message_id, correlation_id, from_session, idle_at_ms, }
}

///|
pub fn PeerIdleNotice::validate(
  self : PeerIdleNotice,
) -> Result[Unit, PeerError] {
  if !is_token(self.message_id, MAX_TOKEN_BYTES) {
    return Err(InvalidValue("message_id"))
  }
  if !is_token(self.correlation_id, MAX_TOKEN_BYTES) {
    return Err(InvalidValue("correlation_id"))
  }
  if !is_session_id(self.from_session) {
    return Err(InvalidValue("from_session"))
  }
  if self.idle_at_ms <= 0 || self.idle_at_ms > MAX_EXACT_JSON_INT {
    return Err(InvalidValue("idle_at_ms"))
  }
  Ok(())
}

///|
pub fn PeerIdleNotice::to_json(self : PeerIdleNotice) -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("peer.idle")),
      ("protocol", Json::string(PEER_PROTOCOL)),
      ("message_id", Json::string(self.message_id)),
      ("correlation_id", Json::string(self.correlation_id)),
      ("from_session", Json::string(self.from_session)),
      ("idle_at_ms", Json::number(self.idle_at_ms.to_double())),
    ]),
  )
}

///|
pub fn PeerIdleNotice::from_json(
  json : Json,
) -> Result[PeerIdleNotice, PeerError] {
  let fields = match json {
    Json::Object(fields) => fields
    _ => return Err(NotObject)
  }
  for key, _ in fields {
    match key {
      "type"
      | "protocol"
      | "message_id"
      | "correlation_id"
      | "from_session"
      | "idle_at_ms" => ()
      _ => return Err(UnknownField(key))
    }
  }
  let frame_type = match required_string(fields, "type") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if frame_type != "peer.idle" {
    return Err(InvalidValue("type"))
  }
  let protocol = match required_string(fields, "protocol") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if protocol != PEER_PROTOCOL {
    return Err(ProtocolMismatch(protocol))
  }
  let message_id = match required_string(fields, "message_id") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let correlation_id = match required_string(fields, "correlation_id") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let from_session = match required_string(fields, "from_session") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let idle_at_ms = match
    required_int64(fields, "idle_at_ms", min=1L, max=MAX_EXACT_JSON_INT) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let notice = { message_id, correlation_id, from_session, idle_at_ms, }
  match notice.validate() {
    Ok(_) => Ok(notice)
    Err(error) => Err(error)
  }
}

///|
pub fn PeerIdleNotice::encode_line(
  self : PeerIdleNotice,
) -> Result[String, PeerError] {
  match self.validate() {
    Ok(_) => encode_ndjson(self.to_json())
    Err(error) => Err(error)
  }
}

///|
pub fn PeerIdleNotice::decode_line(
  line : String,
) -> Result[PeerIdleNotice, PeerError] {
  match decode_ndjson(line) {
    Ok(json) => PeerIdleNotice::from_json(json)
    Err(error) => Err(error)
  }
}

///|
/// The subscription a message frame carries, if any: the correlation id the
/// notice must echo plus the deadline the target may keep the connection open.
/// `None` means the frame asks for no notice.
pub fn PeerMessage::idle_subscription(
  self : PeerMessage,
) -> Result[(String, Int32)?, PeerError] {
  if !self.notify_when_idle {
    return Ok(None)
  }
  match self.timeout_ms {
    Some(timeout_ms) =>
      if is_token(self.correlation_id, MAX_TOKEN_BYTES) {
        Ok(Some((self.correlation_id, timeout_ms)))
      } else {
        Err(InvalidValue("correlation_id"))
      }
    // An unbounded subscription is refused by `validate` too; this keeps the
    // accessor total for callers that read a hand-built message.
    None => Err(InvalidValue("timeout_ms"))
  }
}

///|
/// Check that a notice answers this subscription. A sender compares the echoed
/// ids with its own frame and refuses a notice that names another request,
/// another session, or an id it never issued.
pub fn PeerIdleNotice::answers(
  self : PeerIdleNotice,
  subscription : PeerMessage,
) -> Bool {
  self.message_id == subscription.message_id &&
  self.correlation_id == subscription.correlation_id
}
