///|
/// peer_protocol.mbt — the host-neutral Cetas M7 (`cetas.peer/1`) wire
/// contract.
///
/// This package is protocol only. It owns the versioned descriptor and message
/// frames, their strict NDJSON line codec, and the bounded validators both
/// sides must agree on. It ships no transport, no lease, no endpoint, no inbox,
/// and no host wiring: registering, connecting, waking, and delegating belong
/// to the Go and JS adapters in later slices. Decoding a descriptor never
/// proves a peer is reachable, authenticated, or trustworthy.

///|
/// The only protocol version this package accepts or emits. A descriptor or
/// frame carrying any other value is refused before its fields are
/// interpreted, so a future major version can never be half-understood.
pub const PEER_PROTOCOL : String = "cetas.peer/1"

///|
/// Hard ceiling for one NDJSON line in UTF-8 bytes, excluding the terminating
/// `\n`. Envelope and text share the budget because the encoded line is what
/// crosses the transport. Payloads above this are refused, never truncated.
pub const PEER_MAX_FRAME_BYTES : Int32 = 1048576

///|
/// Hop budget after which a receiver must hold a message for explicit user
/// release instead of accepting it. The codec accepts up to
/// `PEER_MAX_HOPS`; the gap exists so the inbox can apply its hold policy
/// without the codec silently discarding the frame.
pub const PEER_HOLD_HOPS : Int32 = 4

///|
/// Codec-level hop ceiling. A frame beyond this is malformed rather than
/// merely held: no loop-prevention policy can bound it usefully.
pub const PEER_MAX_HOPS : Int32 = 8

///|
const MAX_SESSION_ID_BYTES : Int32 = 128

///|
const MAX_TOKEN_BYTES : Int32 = 128

///|
const MAX_NAME_BYTES : Int32 = 64

///|
const MAX_PATH_BYTES : Int32 = 4096

///|
const MAX_MODEL_BYTES : Int32 = 128

///|
const MAX_PERMISSION_MODE_BYTES : Int32 = 32

///|
const MAX_TIMEOUT_MS : Int32 = 600000

///|
/// Deepest JSON container nesting a peer frame may use. Descriptors and
/// messages nest two levels; the ceiling exists so a hostile line cannot
/// drive the recursive parser into the stack.
const MAX_JSON_NESTING : Int32 = 32

///|
/// Largest integral JSON number that survives a `Double` round trip intact.
/// `started_at_ms` rides in a JSON number, so anything above this would be
/// silently rounded.
const MAX_EXACT_JSON_INT : Int64 = 9007199254740991L

///|
/// A Cetas surface that may publish or accept peer traffic.
///
/// Only `cetas-go` and `cetas-js` are approved hosts for M7. ACP, Web, Run,
/// and Memoh are deliberately absent so they cannot gain discoverability or
/// delegation through a permissive decoder; adding a surface is a protocol
/// change paired with that host's adapter review.
#derive(Debug, Eq)
pub(all) enum PeerSurface {
  Js
  Go
}

///|
pub fn PeerSurface::code(self : PeerSurface) -> String {
  match self {
    Js => "cetas-js"
    Go => "cetas-go"
  }
}

///|
pub fn PeerSurface::from_code(code : String) -> PeerSurface? {
  if code == "cetas-js" {
    Some(Js)
  } else if code == "cetas-go" {
    Some(Go)
  } else {
    None
  }
}

///|
/// A capability a peer advertises in its descriptor. These are claims about
/// the sender's own host, not grants: the receiver still owns approval,
/// permissions, workspace boundaries, and budgets.
#derive(Debug, Eq)
pub(all) enum PeerCapability {
  Send
  Ask
  Delegate
  NotifyWhenIdle
}

///|
pub fn PeerCapability::code(self : PeerCapability) -> String {
  match self {
    Send => "peer.send"
    Ask => "peer.ask"
    Delegate => "peer.delegate"
    NotifyWhenIdle => "notify_when_idle"
  }
}

///|
pub fn PeerCapability::from_code(code : String) -> PeerCapability? {
  if code == "peer.send" {
    Some(Send)
  } else if code == "peer.ask" {
    Some(Ask)
  } else if code == "peer.delegate" {
    Some(Delegate)
  } else if code == "notify_when_idle" {
    Some(NotifyWhenIdle)
  } else {
    None
  }
}

///|
/// A typed protocol refusal. Codes are part of the wire contract and must stay
/// stable; the payload is diagnostic and may grow.
#derive(Debug, Eq)
pub(all) enum PeerError {
  /// The frame or descriptor names a protocol this package does not speak.
  ProtocolMismatch(String)
  /// One NDJSON line exceeded `PEER_MAX_FRAME_BYTES`; the size is reported.
  FrameTooLarge(Int32)
  /// The caller passed more than one physical line to the line decoder.
  NotSingleLine
  /// The line is not a single JSON value (including duplicate keys).
  MalformedJson
  /// The JSON value is not an object.
  NotObject
  /// A required field is absent.
  MissingField(String)
  /// A field outside the versioned schema is present.
  UnknownField(String)
  /// A field exists with the wrong JSON type.
  WrongType(String)
  /// A field exists with a value the schema rejects.
  InvalidValue(String)
  /// The frame claims to originate from its own destination session.
  SelfDelivery
}

///|
pub fn PeerError::code(self : PeerError) -> String {
  match self {
    ProtocolMismatch(_) => "protocol_mismatch"
    FrameTooLarge(_) => "frame_too_large"
    NotSingleLine => "not_single_line"
    MalformedJson => "malformed_json"
    NotObject => "not_object"
    MissingField(_) => "missing_field"
    UnknownField(_) => "unknown_field"
    WrongType(_) => "wrong_type"
    InvalidValue(_) => "invalid_value"
    SelfDelivery => "self_delivery"
  }
}

///|
pub fn PeerError::detail(self : PeerError) -> String {
  match self {
    ProtocolMismatch(value) => "unsupported peer protocol: " + value
    FrameTooLarge(size) =>
      "peer frame exceeds " +
      PEER_MAX_FRAME_BYTES.to_string() +
      " bytes: " +
      size.to_string()
    NotSingleLine => "peer frame must be exactly one line"
    MalformedJson => "peer frame is not a single well-formed JSON object"
    NotObject => "peer frame must be a JSON object"
    MissingField(key) => "peer frame is missing required field: " + key
    UnknownField(key) => "peer frame has unknown field: " + key
    WrongType(key) => "peer frame field has the wrong type: " + key
    InvalidValue(key) => "peer frame field has an invalid value: " + key
    SelfDelivery => "peer frame cannot be delivered to its own session"
  }
}

///|
fn byte_length(value : StringView) -> Int32 {
  @utf8.encode(value).length()
}

///|
fn is_token_char(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '-' ||
  ch == '_' ||
  ch == '.' ||
  ch == ':'
}

///|
fn is_control_char(ch : Char) -> Bool {
  ch < ' ' || ch == '\u{7f}'
}

///|
fn has_control_char(value : String) -> Bool {
  for ch in value {
    if is_control_char(ch) {
      return true
    }
  }
  false
}

///|
/// Session ids become file names inside `<CETAS_HOME>/peers/`, so the
/// character set is deliberately narrow and traversal spellings are refused
/// even though `/` and `\\` are already outside it.
fn is_session_id(value : String) -> Bool {
  let bytes = byte_length(value)
  if bytes == 0 || bytes > MAX_SESSION_ID_BYTES {
    return false
  }
  if value == "." || value.contains("..") {
    return false
  }
  for ch in value {
    if !is_token_char(ch) {
      return false
    }
  }
  true
}

///|
fn is_token(value : String, max : Int32) -> Bool {
  let bytes = byte_length(value)
  if bytes == 0 || bytes > max {
    return false
  }
  for ch in value {
    if !is_token_char(ch) {
      return false
    }
  }
  true
}

///|
/// Display aliases are user-facing only, so they may be absent or empty, but
/// they never carry control characters into a terminal or a log line.
fn is_display_name(value : String) -> Bool {
  if value == "" {
    return true
  }
  byte_length(value) <= MAX_NAME_BYTES && !has_control_char(value)
}

///|
fn is_absolute_path(value : StringView) -> Bool {
  if value.length() == 0 || value.length() > MAX_PATH_BYTES {
    return false
  }
  if value.has_prefix("/") {
    return true
  }
  // Windows drive paths: `C:\...` or `C:/...`.
  match (value.get_char(0), value.get_char(1), value.get_char(2)) {
    (Some(drive), Some(':'), Some(sep)) =>
      ((drive >= 'a' && drive <= 'z') || (drive >= 'A' && drive <= 'Z')) &&
      (sep == '\\' || sep == '/')
    _ => false
  }
}

///|
/// Endpoints are local-only. A descriptor may name a Unix domain socket or a
/// Windows named pipe, never TCP and never a relative path. Path traversal is
/// refused here as cheap defense in depth; the transport still verifies
/// ownership, permissions, and symlink status before connecting.
fn is_endpoint(value : String) -> Bool {
  if value == "" || has_control_char(value) {
    return false
  }
  match value.strip_prefix("uds:") {
    Some(path) => is_absolute_path(path) && !path.contains("..")
    None =>
      match value.strip_prefix("pipe:") {
        Some(name) => {
          let prefix = "\\\\.\\pipe\\cetas-peer-"
          if !name.has_prefix(prefix) {
            false
          } else {
            let rest = name[prefix.length():]
            byte_length(rest) > 0 &&
            byte_length(name) <= MAX_PATH_BYTES &&
            !rest.contains("..") &&
            !rest.contains("/") &&
            !rest.contains("\\")
          }
        }
        None => false
      }
  }
}

///|
/// `model` may be unknown (`""`), otherwise it is a provider/model slot id.
fn is_model_id(value : String) -> Bool {
  if value == "" {
    return true
  }
  let bytes = byte_length(value)
  if bytes > MAX_MODEL_BYTES {
    return false
  }
  for ch in value {
    if !is_token_char(ch) && ch != '/' {
      return false
    }
  }
  true
}

///|
/// Permission vocabulary belongs to the host's permission policy. The codec
/// only enforces a bounded lowercase token so a hostile descriptor cannot
/// smuggle prose, paths, or control characters through it.
fn is_permission_mode(value : String) -> Bool {
  let bytes = byte_length(value)
  if bytes == 0 || bytes > MAX_PERMISSION_MODE_BYTES {
    return false
  }
  for ch in value {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_' ||
      ch == '-'
    if !ok {
      return false
    }
  }
  true
}
