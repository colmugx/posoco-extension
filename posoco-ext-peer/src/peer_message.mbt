///|
/// peer_message.mbt — the versioned `cetas.peer/1` message frame.
///
/// A message frame is data handed to another Cetas session. It is never an
/// instruction channel: the receiver must wrap it in a `trust=false`
/// provenance envelope, must not treat its fields as host configuration, and
/// must re-authorize anything it chooses to do. The `from_*` fields describe
/// the sender for display; they are not authenticated claims and the receiver
/// must prefer the transport-verified identity.

///|
/// What the sender is asking the target to do.
#derive(Debug, Eq)
pub(all) enum PeerMessageKind {
  /// One-way text delivery; no reply is expected.
  Send
  /// Correlated request expecting a reply within `timeout_ms`.
  Ask
  /// Request that the target derive a bounded subagent task and return a
  /// summary. The target still owns approval, permissions, and budgets.
  Delegate
}

///|
pub fn PeerMessageKind::code(self : PeerMessageKind) -> String {
  match self {
    Send => "send"
    Ask => "ask"
    Delegate => "delegate"
  }
}

///|
pub fn PeerMessageKind::from_code(code : String) -> PeerMessageKind? {
  if code == "send" {
    Some(Send)
  } else if code == "ask" {
    Some(Ask)
  } else if code == "delegate" {
    Some(Delegate)
  } else {
    None
  }
}

///|
/// One peer message. `reply_endpoint` is where the target *should* reply, not
/// where it must: a receiver must only reply over an authenticated connection
/// or an endpoint it re-verified itself, never because the frame named it.
///
/// `notify_when_idle` on a one-way `send` subscribes to exactly one
/// `peer.idle` notice, correlated by `correlation_id` and bounded by
/// `timeout_ms`. Both fields are mandatory for a subscription and refused
/// together on `ask`/`delegate`, which already answer through a reply.
pub(all) struct PeerMessage {
  message_id : String
  correlation_id : String
  kind : PeerMessageKind
  from_session : String
  from_name : String
  from_surface : PeerSurface
  from_cwd : String
  reply_endpoint : String
  notify_when_idle : Bool
  hop_count : Int32
  text : String
  timeout_ms : Int32?
}

///|
pub fn PeerMessage::new(
  message_id~ : String,
  kind~ : PeerMessageKind,
  from_session~ : String,
  from_surface~ : PeerSurface,
  from_cwd~ : String,
  text~ : String,
  correlation_id~ : String = "",
  from_name~ : String = "",
  reply_endpoint~ : String = "",
  notify_when_idle~ : Bool = false,
  hop_count~ : Int32 = 1,
  timeout_ms~ : Int32? = None,
) -> PeerMessage {
  {
    message_id,
    correlation_id,
    kind,
    from_session,
    from_name,
    from_surface,
    from_cwd,
    reply_endpoint,
    notify_when_idle,
    hop_count,
    text,
    timeout_ms,
  }
}

///|
fn PeerMessage::has_required_correlation(self : PeerMessage) -> Bool {
  match self.kind {
    Send =>
      self.correlation_id == "" ||
      is_token(self.correlation_id, MAX_TOKEN_BYTES)
    Ask | Delegate => is_token(self.correlation_id, MAX_TOKEN_BYTES)
  }
}

///|
/// Only a one-way `send` may subscribe to a notice: `ask`/`delegate` already
/// resolve through a correlated reply, so a second notification channel would
/// make one request answerable twice. A subscription must name the correlation
/// id its notice echoes, which is what makes the notice correlatable rather
/// than merely addressable.
fn PeerMessage::has_allowed_notification(self : PeerMessage) -> Bool {
  match self.kind {
    Send =>
      if self.notify_when_idle {
        is_token(self.correlation_id, MAX_TOKEN_BYTES)
      } else {
        true
      }
    Ask | Delegate => !self.notify_when_idle
  }
}

///|
fn PeerMessage::has_allowed_timeout(self : PeerMessage) -> Bool {
  match self.kind {
    // A one-way frame carries no deadline. The single exception is an idle
    // subscription, whose deadline is the bound on how long the target may
    // keep the reply connection open, so it is required rather than optional.
    Send =>
      match self.timeout_ms {
        None => !self.notify_when_idle
        Some(timeout_ms) =>
          self.notify_when_idle &&
          timeout_ms > 0 &&
          timeout_ms <= MAX_TIMEOUT_MS
      }
    Ask =>
      match self.timeout_ms {
        Some(timeout_ms) => timeout_ms > 0 && timeout_ms <= MAX_TIMEOUT_MS
        None => false
      }
    Delegate =>
      match self.timeout_ms {
        Some(timeout_ms) => timeout_ms > 0 && timeout_ms <= MAX_TIMEOUT_MS
        None => true
      }
  }
}

///|
fn PeerMessage::has_reply_endpoint(self : PeerMessage) -> Bool {
  match self.kind {
    Send => self.reply_endpoint == "" || is_endpoint(self.reply_endpoint)
    Ask | Delegate => is_endpoint(self.reply_endpoint)
  }
}

///|
/// Check every invariant the codec enforces. Kind-specific requirements (a
/// correlation id and deadline for `ask`, an endpoint when a reply is
/// expected, no deadline for a one-way `send` unless it subscribes to one
/// bounded idle notice) are enforced here so neither side can act on a frame
/// whose state machine is undefined.
pub fn PeerMessage::validate(self : PeerMessage) -> Result[Unit, PeerError] {
  if !is_token(self.message_id, MAX_TOKEN_BYTES) {
    return Err(InvalidValue("message_id"))
  }
  if !self.has_required_correlation() {
    return Err(InvalidValue("correlation_id"))
  }
  if !is_session_id(self.from_session) {
    return Err(InvalidValue("from_session"))
  }
  if !is_display_name(self.from_name) {
    return Err(InvalidValue("from_name"))
  }
  if !is_absolute_path(self.from_cwd) {
    return Err(InvalidValue("from_cwd"))
  }
  if !self.has_reply_endpoint() {
    return Err(InvalidValue("reply_endpoint"))
  }
  if self.hop_count < 1 || self.hop_count > PEER_MAX_HOPS {
    return Err(InvalidValue("hop_count"))
  }
  if byte_length(self.text) == 0 {
    return Err(InvalidValue("text"))
  }
  if !self.has_allowed_timeout() {
    return Err(InvalidValue("timeout_ms"))
  }
  if !self.has_allowed_notification() {
    return Err(InvalidValue("notify_when_idle"))
  }
  Ok(())
}

///|
/// Refuse self-delivery before a frame is queued. A session talking to itself
/// is always a bug or a loop, and the check belongs to the protocol rather
/// than to each transport.
pub fn PeerMessage::ensure_deliverable(
  self : PeerMessage,
  target_session_id : String,
) -> Result[Unit, PeerError] {
  if self.from_session == target_session_id {
    Err(SelfDelivery)
  } else {
    Ok(())
  }
}

///|
pub fn PeerMessage::to_json(self : PeerMessage) -> Json {
  let fields : Array[(String, Json)] = [
    ("type", Json::string("peer.message")),
    ("protocol", Json::string(PEER_PROTOCOL)),
    ("message_id", Json::string(self.message_id)),
    ("kind", Json::string(self.kind.code())),
    ("from_session", Json::string(self.from_session)),
    ("from_name", Json::string(self.from_name)),
    ("from_surface", Json::string(self.from_surface.code())),
    ("from_cwd", Json::string(self.from_cwd)),
    ("reply_endpoint", Json::string(self.reply_endpoint)),
    ("notify_when_idle", Json::boolean(self.notify_when_idle)),
    ("hop_count", Json::number(self.hop_count.to_double())),
    ("text", Json::string(self.text)),
  ]
  if self.correlation_id != "" {
    fields.push(("correlation_id", Json::string(self.correlation_id)))
  }
  match self.timeout_ms {
    Some(timeout_ms) =>
      fields.push(("timeout_ms", Json::number(timeout_ms.to_double())))
    None => ()
  }
  Json::object(Map::from_array(fields))
}

///|
fn optional_int32(
  fields : Map[String, Json],
  key : String,
) -> Result[Int32?, PeerError] {
  match fields.get(key) {
    None | Some(Json::Null) => Ok(None)
    Some(json) => {
      let number = match integer_number(key, json) {
        Ok(value) => value
        Err(error) => return Err(error)
      }
      if number < 1.0 || number > MAX_TIMEOUT_MS.to_double() {
        return Err(InvalidValue(key))
      }
      Ok(Some(number.to_int()))
    }
  }
}

///|
/// Decode a message frame from an already-parsed JSON value. The
/// `type`/`protocol` pair is checked before any other field so a future frame
/// type cannot be mistaken for this one.
pub fn PeerMessage::from_json(json : Json) -> Result[PeerMessage, PeerError] {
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
      | "kind"
      | "from_session"
      | "from_name"
      | "from_surface"
      | "from_cwd"
      | "reply_endpoint"
      | "notify_when_idle"
      | "hop_count"
      | "text"
      | "timeout_ms" => ()
      _ => return Err(UnknownField(key))
    }
  }
  let frame_type = match required_string(fields, "type") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if frame_type != "peer.message" {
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
  let correlation_id = match optional_string(fields, "correlation_id") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let kind_code = match required_string(fields, "kind") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let kind = match PeerMessageKind::from_code(kind_code) {
    Some(kind) => kind
    None => return Err(InvalidValue("kind"))
  }
  let from_session = match required_string(fields, "from_session") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let from_name = match optional_string(fields, "from_name") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let from_surface_code = match required_string(fields, "from_surface") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let from_surface = match PeerSurface::from_code(from_surface_code) {
    Some(surface) => surface
    None => return Err(InvalidValue("from_surface"))
  }
  let from_cwd = match required_string(fields, "from_cwd") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let reply_endpoint = match optional_string(fields, "reply_endpoint") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let notify_when_idle = match fields.get("notify_when_idle") {
    Some(Json::True) => true
    Some(Json::False) => false
    Some(Json::Null) | None => false
    Some(_) => return Err(WrongType("notify_when_idle"))
  }
  let hop_count = match
    required_int32(fields, "hop_count", min=1, max=PEER_MAX_HOPS) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let text = match required_string(fields, "text") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let timeout_ms = match optional_int32(fields, "timeout_ms") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let message = {
    message_id,
    correlation_id,
    kind,
    from_session,
    from_name,
    from_surface,
    from_cwd,
    reply_endpoint,
    notify_when_idle,
    hop_count,
    text,
    timeout_ms,
  }
  match message.validate() {
    Ok(_) => Ok(message)
    Err(error) => Err(error)
  }
}

///|
/// Validate and encode the message as one NDJSON line, without `\n`.
pub fn PeerMessage::encode_line(
  self : PeerMessage,
) -> Result[String, PeerError] {
  match self.validate() {
    Ok(_) => encode_ndjson(self.to_json())
    Err(error) => Err(error)
  }
}

///|
/// Decode one NDJSON line as a `cetas.peer/1` message frame.
pub fn PeerMessage::decode_line(
  line : String,
) -> Result[PeerMessage, PeerError] {
  match decode_ndjson(line) {
    Ok(json) => PeerMessage::from_json(json)
    Err(error) => Err(error)
  }
}
