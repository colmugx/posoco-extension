///|
/// peer_reply.mbt — transport acknowledgement and correlated reply frames.
///
/// Both frames exist so the sender can tell three different things apart:
/// whether the transport accepted a request (`peer.ack`), whether the target
/// later produced a model/agent answer (`peer.reply`), and whether anything
/// answered at all (timeout). No frame here carries authority: an `ack` only
/// means "this receiver queued it", and a `reply` is data for the sender's
/// model, never a grant, approval, or command.

///|
/// What the receiver did with an inbound message. The vocabulary is part of
/// the wire contract, so it stays small and stable.
#derive(Debug, Eq)
pub(all) enum PeerAckStatus {
  /// Queued for delivery to the target session.
  Accepted
  /// Parked until the local user releases it.
  Held
  /// Refused by local policy (disabled inbound, hop budget, or self-delivery).
  Refused
  /// Refused because the receiver's inbox or sender rate window is full.
  Backpressure
  /// A frame with this `message_id` was already accepted.
  Duplicate
}

///|
pub fn PeerAckStatus::code(self : PeerAckStatus) -> String {
  match self {
    Accepted => "accepted"
    Held => "held"
    Refused => "refused"
    Backpressure => "backpressure"
    Duplicate => "duplicate"
  }
}

///|
pub fn PeerAckStatus::from_code(code : String) -> PeerAckStatus? {
  if code == "accepted" {
    Some(Accepted)
  } else if code == "held" {
    Some(Held)
  } else if code == "refused" {
    Some(Refused)
  } else if code == "backpressure" {
    Some(Backpressure)
  } else if code == "duplicate" {
    Some(Duplicate)
  } else {
    None
  }
}

///|
/// Immediate transport-level answer to one inbound message frame. It is
/// deliberately separate from `peer.reply`: ack says the receiver queued or
/// refused the data, not that an agent answered it.
pub(all) struct PeerAck {
  message_id : String
  status : PeerAckStatus
  detail : String
}

///|
pub fn PeerAck::new(
  message_id~ : String,
  status~ : PeerAckStatus,
  detail~ : String = "",
) -> PeerAck {
  { message_id, status, detail, }
}

///|
pub fn PeerAck::validate(self : PeerAck) -> Result[Unit, PeerError] {
  if !is_token(self.message_id, MAX_TOKEN_BYTES) {
    return Err(InvalidValue("message_id"))
  }
  if !is_display_name(self.detail) {
    return Err(InvalidValue("detail"))
  }
  Ok(())
}

///|
pub fn PeerAck::to_json(self : PeerAck) -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("peer.ack")),
      ("protocol", Json::string(PEER_PROTOCOL)),
      ("message_id", Json::string(self.message_id)),
      ("status", Json::string(self.status.code())),
      ("detail", Json::string(self.detail)),
    ]),
  )
}

///|
pub fn PeerAck::from_json(json : Json) -> Result[PeerAck, PeerError] {
  let fields = match json {
    Json::Object(fields) => fields
    _ => return Err(NotObject)
  }
  for key, _ in fields {
    match key {
      "type" | "protocol" | "message_id" | "status" | "detail" => ()
      _ => return Err(UnknownField(key))
    }
  }
  let frame_type = match required_string(fields, "type") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if frame_type != "peer.ack" {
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
  let status_code = match required_string(fields, "status") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let status = match PeerAckStatus::from_code(status_code) {
    Some(status) => status
    None => return Err(InvalidValue("status"))
  }
  let detail = match optional_string(fields, "detail") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let ack = { message_id, status, detail, }
  match ack.validate() {
    Ok(_) => Ok(ack)
    Err(error) => Err(error)
  }
}

///|
pub fn PeerAck::encode_line(self : PeerAck) -> Result[String, PeerError] {
  match self.validate() {
    Ok(_) => encode_ndjson(self.to_json())
    Err(error) => Err(error)
  }
}

///|
pub fn PeerAck::decode_line(line : String) -> Result[PeerAck, PeerError] {
  match decode_ndjson(line) {
    Ok(json) => PeerAck::from_json(json)
    Err(error) => Err(error)
  }
}

///|
/// One correlated answer. `code` is a bounded token owned by the receiver's
/// outcome vocabulary (`ok`, `timeout`, `refused`, `error`, ...); `text` is
/// the bounded answer body and is data for the sender's model, never an
/// instruction with authority.
pub(all) struct PeerReply {
  correlation_id : String
  from_session : String
  ok : Bool
  code : String
  text : String
  hop_count : Int32
}

///|
pub fn PeerReply::new(
  correlation_id~ : String,
  from_session~ : String,
  ok~ : Bool,
  text~ : String,
  code~ : String = "",
  hop_count~ : Int32 = 1,
) -> PeerReply {
  {
    correlation_id,
    from_session,
    ok,
    code: if code == "" {
      if ok {
        "ok"
      } else {
        "error"
      }
    } else {
      code
    },
    text,
    hop_count,
  }
}

///|
pub fn PeerReply::validate(self : PeerReply) -> Result[Unit, PeerError] {
  if !is_token(self.correlation_id, MAX_TOKEN_BYTES) {
    return Err(InvalidValue("correlation_id"))
  }
  if !is_session_id(self.from_session) {
    return Err(InvalidValue("from_session"))
  }
  if !is_token(self.code, MAX_TOKEN_BYTES) {
    return Err(InvalidValue("code"))
  }
  if self.ok && byte_length(self.text) == 0 {
    return Err(InvalidValue("text"))
  }
  if self.hop_count < 1 || self.hop_count > PEER_MAX_HOPS {
    return Err(InvalidValue("hop_count"))
  }
  Ok(())
}

///|
pub fn PeerReply::to_json(self : PeerReply) -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("peer.reply")),
      ("protocol", Json::string(PEER_PROTOCOL)),
      ("correlation_id", Json::string(self.correlation_id)),
      ("from_session", Json::string(self.from_session)),
      ("ok", Json::boolean(self.ok)),
      ("code", Json::string(self.code)),
      ("text", Json::string(self.text)),
      ("hop_count", Json::number(self.hop_count.to_double())),
    ]),
  )
}

///|
pub fn PeerReply::from_json(json : Json) -> Result[PeerReply, PeerError] {
  let fields = match json {
    Json::Object(fields) => fields
    _ => return Err(NotObject)
  }
  for key, _ in fields {
    match key {
      "type"
      | "protocol"
      | "correlation_id"
      | "from_session"
      | "ok"
      | "code"
      | "text"
      | "hop_count" => ()
      _ => return Err(UnknownField(key))
    }
  }
  let frame_type = match required_string(fields, "type") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if frame_type != "peer.reply" {
    return Err(InvalidValue("type"))
  }
  let protocol = match required_string(fields, "protocol") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if protocol != PEER_PROTOCOL {
    return Err(ProtocolMismatch(protocol))
  }
  let correlation_id = match required_string(fields, "correlation_id") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let from_session = match required_string(fields, "from_session") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let ok = match required_bool(fields, "ok") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let code = match optional_string(fields, "code") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let text = match optional_string(fields, "text") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let hop_count = match
    required_int32(fields, "hop_count", min=1, max=PEER_MAX_HOPS) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let reply = { correlation_id, from_session, ok, code, text, hop_count, }
  match reply.validate() {
    Ok(_) => Ok(reply)
    Err(error) => Err(error)
  }
}

///|
pub fn PeerReply::encode_line(self : PeerReply) -> Result[String, PeerError] {
  match self.validate() {
    Ok(_) => encode_ndjson(self.to_json())
    Err(error) => Err(error)
  }
}

///|
pub fn PeerReply::decode_line(line : String) -> Result[PeerReply, PeerError] {
  match decode_ndjson(line) {
    Ok(json) => PeerReply::from_json(json)
    Err(error) => Err(error)
  }
}

///|
/// Any frame a peer connection may carry after the handshake-free
/// `cetas.peer/1` exchange. A transport reads one line, decodes it as JSON
/// once, and dispatches on `type`; unknown types are refused before any
/// field is interpreted.
pub(all) enum PeerFrame {
  Descriptor(PeerDescriptor)
  Message(PeerMessage)
  Ack(PeerAck)
  Reply(PeerReply)
  /// One bounded idle notice answering a `send` subscription.
  Idle(PeerIdleNotice)
}

///|
/// Decode one line without knowing which payload it is. A `peer.ack` is only
/// ever sent by a receiver to a sender, so callers that must not accept acks
/// (the request path) still check the variant themselves.
pub fn decode_peer_frame(line : String) -> Result[PeerFrame, PeerError] {
  let json = match decode_ndjson(line) {
    Ok(json) => json
    Err(error) => return Err(error)
  }
  let frame_type = match json {
    Json::Object(fields) =>
      match required_string(fields, "type") {
        Ok(value) => value
        Err(error) => return Err(error)
      }
    _ => return Err(NotObject)
  }
  match frame_type {
    "peer.message" =>
      match PeerMessage::from_json(json) {
        Ok(message) => Ok(Message(message))
        Err(error) => Err(error)
      }
    "peer.ack" =>
      match PeerAck::from_json(json) {
        Ok(ack) => Ok(Ack(ack))
        Err(error) => Err(error)
      }
    "peer.reply" =>
      match PeerReply::from_json(json) {
        Ok(reply) => Ok(Reply(reply))
        Err(error) => Err(error)
      }
    "peer.idle" =>
      match PeerIdleNotice::from_json(json) {
        Ok(notice) => Ok(Idle(notice))
        Err(error) => Err(error)
      }
    // Descriptors carry no `type`; a descriptor line is only decoded through
    // `PeerDescriptor::decode_line`, so a missing `type` here is the
    // descriptor's absence rather than this decoder's business.
    _ => Err(InvalidValue("type"))
  }
}
