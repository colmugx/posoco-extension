///|
/// peer_codec.mbt — the NDJSON line codec shared by every peer payload.
///
/// One frame is one UTF-8 JSON object on one line. The codec owns the size
/// bound and the single-line rule; it does not know which typed payload the
/// object carries, so callers decode the JSON value with the type they expect.

///|
/// Count container nesting while ignoring brackets inside JSON strings. This
/// is a pre-parse guard, not a validator: it only answers "too deep?".
fn nesting_within_limit(line : String, limit : Int32) -> Bool {
  let mut depth = 0
  let mut in_string = false
  let mut escaped = false
  for ch in line {
    if in_string {
      if escaped {
        escaped = false
      } else if ch == '\\' {
        escaped = true
      } else if ch == '"' {
        in_string = false
      }
    } else {
      match ch {
        '"' => in_string = true
        '[' | '{' => {
          depth = depth + 1
          if depth > limit {
            return false
          }
        }
        ']' | '}' => depth = depth - 1
        _ => ()
      }
    }
  }
  true
}

///|
/// Encode one JSON value as a single NDJSON line, without the terminating
/// `\n`. The encoder refuses rather than emits a line above
/// `PEER_MAX_FRAME_BYTES`; truncation would turn a protocol error into silent
/// data loss.
pub fn encode_ndjson(json : Json) -> Result[String, PeerError] {
  let line = json.stringify()
  let bytes = byte_length(line)
  if bytes > PEER_MAX_FRAME_BYTES {
    return Err(FrameTooLarge(bytes))
  }
  if line.contains("\n") || line.contains("\r") {
    return Err(NotSingleLine)
  }
  Ok(line)
}

///|
/// Decode exactly one NDJSON line into a JSON value.
///
/// Strict on purpose: over-size lines, embedded newlines, blank lines,
/// duplicate object keys, and nesting beyond the core parser's depth limit
/// are all refused instead of being repaired, because a lenient reader is
/// where framing bugs become protocol confusion.
pub fn decode_ndjson(line : String) -> Result[Json, PeerError] {
  let bytes = byte_length(line)
  if bytes > PEER_MAX_FRAME_BYTES {
    return Err(FrameTooLarge(bytes))
  }
  if line.contains("\n") || line.contains("\r") {
    return Err(NotSingleLine)
  }
  if line.trim().length() == 0 {
    return Err(MalformedJson)
  }
  if !nesting_within_limit(line, MAX_JSON_NESTING) {
    return Err(MalformedJson)
  }
  let json = @json.parse(line, reject_duplicate_keys=true) catch {
    _ => return Err(MalformedJson)
  }
  Ok(json)
}

///|
/// Incremental NDJSON framer for a byte stream. It splits on `\n` and enforces
/// the frame bound on both completed lines and the pending remainder, so a
/// peer that never sends a newline cannot grow the buffer without limit. It
/// never interprets the frames it returns.
pub struct PeerNdjsonFramer {
  mut pending : String
}

///|
pub fn PeerNdjsonFramer::new() -> PeerNdjsonFramer {
  { pending: "", }
}

///|
/// Feed a chunk and return the lines it completed, each without its `\n`.
/// A refused line clears the buffer: after a framing violation the stream is
/// unusable and the caller must close the connection or resnapshot.
pub fn PeerNdjsonFramer::feed(
  self : PeerNdjsonFramer,
  chunk : String,
) -> Result[Array[String], PeerError] {
  self.pending = self.pending + chunk
  let lines : Array[String] = []
  while true {
    let view = self.pending[:]
    match view.find("\n") {
      None => break
      Some(index) => {
        let line = view[:index]
        let size = byte_length(line)
        if size > PEER_MAX_FRAME_BYTES {
          self.pending = ""
          return Err(FrameTooLarge(size))
        }
        lines.push(line.to_owned())
        self.pending = view[index + 1:].to_owned()
      }
    }
  }
  let pending_size = byte_length(self.pending)
  if pending_size > PEER_MAX_FRAME_BYTES {
    self.pending = ""
    return Err(FrameTooLarge(pending_size))
  }
  Ok(lines)
}

///|
/// Flush a trailing line that arrived without a terminating `\n`. An empty
/// remainder yields no line; an oversized one is refused like any other.
pub fn PeerNdjsonFramer::finish(
  self : PeerNdjsonFramer,
) -> Result[Array[String], PeerError] {
  if self.pending == "" {
    return Ok([])
  }
  let line = self.pending
  self.pending = ""
  let size = byte_length(line)
  if size > PEER_MAX_FRAME_BYTES {
    return Err(FrameTooLarge(size))
  }
  Ok([line])
}
