///|
/// peer_descriptor.mbt — the versioned `cetas.peer/1` session descriptor.
///
/// A descriptor is the only thing a peer publishes about itself before any
/// message is exchanged. It carries identity and reachability metadata, never
/// transcript content or credentials, and every field is bounded so a hostile
/// or stale `<session_id>.json` cannot become an unbounded read or a path
/// escape.

///|
/// One session's published peer metadata. Immutable: the host rewrites the
/// whole descriptor atomically (presence transitions are a fresh descriptor,
/// not a mutation of a shared one).
pub(all) struct PeerDescriptor {
  session_id : String
  name : String
  surface : PeerSurface
  pid : Int32
  cwd : String
  model : String
  permission_mode : String
  busy : Bool
  endpoint : String
  started_at_ms : Int64
  capabilities : Array[PeerCapability]
}

///|
/// Build a descriptor. `session_id`, `surface`, `pid`, `cwd`, `endpoint`,
/// `started_at_ms`, and `permission_mode` are required because omitting any of
/// them would make the peer either unreachable or unclassifiable. `name` and
/// `model` are optional descriptive metadata and may be empty.
pub fn PeerDescriptor::new(
  session_id~ : String,
  surface~ : PeerSurface,
  pid~ : Int32,
  cwd~ : String,
  endpoint~ : String,
  started_at_ms~ : Int64,
  permission_mode~ : String,
  name~ : String = "",
  model~ : String = "",
  busy~ : Bool = false,
  capabilities~ : Array[PeerCapability] = [],
) -> PeerDescriptor {
  {
    session_id,
    name,
    surface,
    pid,
    cwd,
    model,
    permission_mode,
    busy,
    endpoint,
    started_at_ms,
    capabilities,
  }
}

///|
/// Check every invariant the codec enforces. `to_json` does not validate, so
/// hosts that build a descriptor in memory must run this before publishing it;
/// `encode_line` and `from_json` both do it for them.
pub fn PeerDescriptor::validate(
  self : PeerDescriptor,
) -> Result[Unit, PeerError] {
  if !is_session_id(self.session_id) {
    return Err(InvalidValue("session_id"))
  }
  if !is_display_name(self.name) {
    return Err(InvalidValue("name"))
  }
  if !is_absolute_path(self.cwd) {
    return Err(InvalidValue("cwd"))
  }
  if !is_model_id(self.model) {
    return Err(InvalidValue("model"))
  }
  if !is_permission_mode(self.permission_mode) {
    return Err(InvalidValue("permission_mode"))
  }
  if !is_endpoint(self.endpoint) {
    return Err(InvalidValue("endpoint"))
  }
  if self.pid <= 0 || self.pid.to_int64() > MAX_EXACT_JSON_INT {
    return Err(InvalidValue("pid"))
  }
  if self.started_at_ms <= 0 || self.started_at_ms > MAX_EXACT_JSON_INT {
    return Err(InvalidValue("started_at_ms"))
  }
  let codes : Array[String] = []
  for capability in self.capabilities {
    let code = capability.code()
    if codes.contains(code) {
      return Err(InvalidValue("capabilities"))
    }
    codes.push(code)
  }
  Ok(())
}

///|
/// Project the descriptor onto its on-wire shape. Field names are the
/// `cetas.peer/1` schema; unknown-field decoding in `from_json` mirrors this
/// list exactly, so the two must change together.
pub fn PeerDescriptor::to_json(self : PeerDescriptor) -> Json {
  let capabilities = self.capabilities.map(capability => {
    Json::string(capability.code())
  })
  Json::object(
    Map::from_array([
      ("protocol", Json::string(PEER_PROTOCOL)),
      ("session_id", Json::string(self.session_id)),
      ("name", Json::string(self.name)),
      ("surface", Json::string(self.surface.code())),
      ("pid", Json::number(self.pid.to_double())),
      ("cwd", Json::string(self.cwd)),
      ("model", Json::string(self.model)),
      ("permission_mode", Json::string(self.permission_mode)),
      ("busy", Json::boolean(self.busy)),
      ("endpoint", Json::string(self.endpoint)),
      ("started_at_ms", Json::number(self.started_at_ms.to_double())),
      ("capabilities", Json::array(capabilities)),
    ]),
  )
}

///|
fn required_string(
  fields : Map[String, Json],
  key : String,
) -> Result[String, PeerError] {
  match fields.get(key) {
    Some(Json::String(value)) => Ok(value)
    Some(_) => Err(WrongType(key))
    None => Err(MissingField(key))
  }
}

///|
fn optional_string(
  fields : Map[String, Json],
  key : String,
) -> Result[String, PeerError] {
  match fields.get(key) {
    Some(Json::String(value)) => Ok(value)
    None | Some(Json::Null) => Ok("")
    Some(_) => Err(WrongType(key))
  }
}

///|
fn required_bool(
  fields : Map[String, Json],
  key : String,
) -> Result[Bool, PeerError] {
  match fields.get(key) {
    Some(Json::True) => Ok(true)
    Some(Json::False) => Ok(false)
    Some(_) => Err(WrongType(key))
    None => Err(MissingField(key))
  }
}

///|
/// Accept only finite integral JSON numbers. A fractional, `NaN`, or infinite
/// value would otherwise silently change meaning when converted.
fn integer_number(key : String, json : Json) -> Result[Double, PeerError] {
  match json {
    Json::Number(value, ..) =>
      if value.is_finite() && value.floor() == value {
        Ok(value)
      } else {
        Err(InvalidValue(key))
      }
    _ => Err(WrongType(key))
  }
}

///|
fn required_int32(
  fields : Map[String, Json],
  key : String,
  min~ : Int32,
  max~ : Int32,
) -> Result[Int32, PeerError] {
  match fields.get(key) {
    None => Err(MissingField(key))
    Some(json) => {
      let number = match integer_number(key, json) {
        Ok(value) => value
        Err(error) => return Err(error)
      }
      if number < min.to_double() || number > max.to_double() {
        return Err(InvalidValue(key))
      }
      Ok(number.to_int())
    }
  }
}

///|
fn required_int64(
  fields : Map[String, Json],
  key : String,
  min~ : Int64,
  max~ : Int64,
) -> Result[Int64, PeerError] {
  match fields.get(key) {
    None => Err(MissingField(key))
    Some(json) => {
      let number = match integer_number(key, json) {
        Ok(value) => value
        Err(error) => return Err(error)
      }
      if number < min.to_double() || number > max.to_double() {
        return Err(InvalidValue(key))
      }
      Ok(number.to_int64())
    }
  }
}

///|
fn capabilities_field(
  fields : Map[String, Json],
) -> Result[Array[PeerCapability], PeerError] {
  let items = match fields.get("capabilities") {
    Some(Json::Array(items)) => items
    Some(_) => return Err(WrongType("capabilities"))
    None => return Err(MissingField("capabilities"))
  }
  let capabilities : Array[PeerCapability] = []
  for item in items {
    let code = match item {
      Json::String(value) => value
      _ => return Err(WrongType("capabilities"))
    }
    let capability = match PeerCapability::from_code(code) {
      Some(capability) => capability
      None => return Err(InvalidValue("capabilities"))
    }
    capabilities.push(capability)
  }
  Ok(capabilities)
}

///|
/// Decode a descriptor from an already-parsed JSON value. Unknown fields are
/// refused rather than ignored: the schema is versioned, so a field this
/// version does not understand means the sender speaks a different contract.
pub fn PeerDescriptor::from_json(
  json : Json,
) -> Result[PeerDescriptor, PeerError] {
  let fields = match json {
    Json::Object(fields) => fields
    _ => return Err(NotObject)
  }
  for key, _ in fields {
    match key {
      "protocol"
      | "session_id"
      | "name"
      | "surface"
      | "pid"
      | "cwd"
      | "model"
      | "permission_mode"
      | "busy"
      | "endpoint"
      | "started_at_ms"
      | "capabilities" => ()
      _ => return Err(UnknownField(key))
    }
  }
  let protocol = match required_string(fields, "protocol") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  if protocol != PEER_PROTOCOL {
    return Err(ProtocolMismatch(protocol))
  }
  let session_id = match required_string(fields, "session_id") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let name = match optional_string(fields, "name") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let surface_code = match required_string(fields, "surface") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let surface = match PeerSurface::from_code(surface_code) {
    Some(surface) => surface
    None => return Err(InvalidValue("surface"))
  }
  let pid = match required_int32(fields, "pid", min=1, max=2147483647) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let cwd = match required_string(fields, "cwd") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let model = match optional_string(fields, "model") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let permission_mode = match required_string(fields, "permission_mode") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let busy = match required_bool(fields, "busy") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let endpoint = match required_string(fields, "endpoint") {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let started_at_ms = match
    required_int64(fields, "started_at_ms", min=1L, max=MAX_EXACT_JSON_INT) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let capabilities = match capabilities_field(fields) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let descriptor = {
    session_id,
    name,
    surface,
    pid,
    cwd,
    model,
    permission_mode,
    busy,
    endpoint,
    started_at_ms,
    capabilities,
  }
  match descriptor.validate() {
    Ok(_) => Ok(descriptor)
    Err(error) => Err(error)
  }
}

///|
/// Validate and encode the descriptor as one NDJSON line, without `\n`.
pub fn PeerDescriptor::encode_line(
  self : PeerDescriptor,
) -> Result[String, PeerError] {
  match self.validate() {
    Ok(_) => encode_ndjson(self.to_json())
    Err(error) => Err(error)
  }
}

///|
/// Decode one NDJSON line as a `cetas.peer/1` descriptor.
pub fn PeerDescriptor::decode_line(
  line : String,
) -> Result[PeerDescriptor, PeerError] {
  match decode_ndjson(line) {
    Ok(json) => PeerDescriptor::from_json(json)
    Err(error) => Err(error)
  }
}
