///|
/// Serialise a `Content` enum to JSON.
/// - `Text(s)`  → `{"type": "text", "text": s}`
/// - `Image(media_type, data)` → `{"type": "image", "media_type": mt, "data": d}`
fn content_to_json(content : @posoco.Content) -> Json {
  match content {
    @posoco.Content::Text(text) =>
      Json::object(
        Map::from_array([
          ("type", Json::string("text")),
          ("text", Json::string(text)),
        ]),
      )
    @posoco.Content::Image(media_type~, data~) =>
      Json::object(
        Map::from_array([
          ("type", Json::string("image")),
          ("media_type", Json::string(media_type)),
          ("data", Json::string(data)),
        ]),
      )
  }
}

///|
/// Parse a `Content` JSON back to `Content`. Returns `None` on shape mismatch.
/// Accepts both the new kernel shape (`media_type`/`data`) and the legacy
/// `url`/`mime` shape so older session files still load.
fn content_from_json(json : Json) -> @posoco.Content? {
  match json {
    Json::Object(map) =>
      if map.contains("type") {
        match map["type"] {
          Json::String(s) if s == "text" =>
            match map.get("text") {
              Some(Json::String(t)) => Some(@posoco.Content::Text(t))
              _ => None
            }
          Json::String(s) if s == "image" =>
            match (map.get("media_type"), map.get("data")) {
              (Some(Json::String(mt)), Some(Json::String(d))) =>
                Some(@posoco.Content::Image(media_type=mt, data=d))
              _ =>
                // Legacy shape: url + mime. Map url→data, mime→media_type so
                // old files continue to load.
                match (map.get("url"), map.get("mime")) {
                  (Some(Json::String(url)), Some(Json::String(mime))) =>
                    Some(@posoco.Content::Image(media_type=mime, data=url))
                  _ => None
                }
            }
          _ => None
        }
      } else {
        None
      }
    _ => None
  }
}

///|
/// Serialise a `ToolCall` to JSON.
/// The disk key is `id` (legacy stable format); the kernel field is `call_id`.
/// `arguments` is already a `Json` so it is inserted verbatim.
fn tool_call_to_json(call : @posoco.ToolCall) -> Json {
  Json::object(
    Map::from_array([
      ("id", Json::string(call.call_id.to_string())),
      ("name", Json::string(call.name.to_string())),
      ("arguments", call.arguments),
    ]),
  )
}

///|
/// Parse a `ToolCall` JSON. Returns `None` on shape mismatch.
/// Accepts either `id` (legacy disk key) or `call_id` (kernel field name) so
/// files written by either naming scheme load.
fn tool_call_from_json(json : Json) -> @posoco.ToolCall? {
  match json {
    Json::Object(map) => {
      let id_str = match map.get("id") {
        Some(Json::String(s)) => Some(s)
        _ =>
          match map.get("call_id") {
            Some(Json::String(s)) => Some(s)
            _ => None
          }
      }
      let name_str = match map.get("name") {
        Some(Json::String(s)) => Some(s)
        _ => None
      }
      let arguments = map.get("arguments")
      match (id_str, name_str, arguments) {
        (Some(id), Some(name), Some(args)) =>
          Some(@posoco.ToolCall::{
            call_id: @posoco.CallId::unchecked(id),
            name: @posoco.ToolName::unchecked(name),
            arguments: args,
          })
        _ => None
      }
    }
    _ => None
  }
}

///|
/// Serialise a `Message` to JSON. Optional fields are omitted when empty/None
/// to keep output compact and stable.
fn message_to_json(msg : @posoco.Message) -> Json {
  match msg {
    @posoco.Message::SystemMessage(content~) => {
      let base = Map::from_array([
        ("role", Json::string("system")),
        ("content", Json::array(content.map(content_to_json))),
      ])
      Json::object(base)
    }
    @posoco.Message::UserMessage(content~) => {
      let base = Map::from_array([
        ("role", Json::string("user")),
        ("content", Json::array(content.map(content_to_json))),
      ])
      Json::object(base)
    }
    @posoco.Message::AssistantMessage(
      content~,
      tool_calls~,
      reasoning~,
      finish_reason~,
    ) => {
      let base = Map::from_array([
        ("role", Json::string("assistant")),
        ("content", Json::array(content.map(content_to_json))),
      ])
      if !tool_calls.is_empty() {
        base["tool_calls"] = Json::array(tool_calls.map(tool_call_to_json))
      }
      match reasoning {
        Some(r) => {
          base["reasoning_content"] = Json::string(r.content)
          // Provider-defined replay payload (e.g. OpenAI reasoning items);
          // persisted verbatim, absent on legacy files.
          match r.raw {
            Some(raw) => base["reasoning_raw"] = raw
            None => ()
          }
        }
        None => ()
      }
      // finish_reason: write when non-default so default Stop does not bloat
      // the on-disk shape. Legacy files had no finish_reason field; absent
      // means Stop on read.
      match finish_reason {
        @posoco.FinishReason::Stop => ()
        @posoco.FinishReason::Length =>
          base["finish_reason"] = Json::string("length")
        @posoco.FinishReason::ToolCalls =>
          base["finish_reason"] = Json::string("tool_calls")
        @posoco.FinishReason::Other(s) =>
          base["finish_reason"] = Json::string(s)
      }
      base["finish_reason_v2"] = finish_json_v2(finish_reason)
      Json::object(base)
    }
    @posoco.Message::ToolMessage(call_id~, tool_name~, outcome~) => {
      // Map the new ToolMessage ADT back onto the legacy disk shape:
      //   tool_call_id ← call_id
      //   name         ← tool_name
      //   content[0]   ← outcome.content (for Success / ToolReportedError)
      // Other outcome variants serialise their summary as the text content so
      // the message is still human-readable on disk. Attachment blocks
      // (SuccessWithAttachments) follow the text block in the content array;
      // readers that only take content[0] stay compatible.
      let content_text = outcome_content_text(outcome)
      let blocks : Array[Json] = [
        content_to_json(@posoco.Content::Text(content_text)),
      ]
      for block in outcome_attachments(outcome) {
        blocks.push(content_to_json(block))
      }
      let base = Map::from_array([
        ("role", Json::string("tool")),
        ("content", Json::array(blocks)),
        ("tool_call_id", Json::string(call_id.to_string())),
        ("name", Json::string(tool_name.to_string())),
      ])
      // Compat contract: is_error is written only when true; absent means
      // success, so legacy files stay valid and older readers ignore the
      // unknown field.
      if outcome.is_failure() {
        base["is_error"] = Json::boolean(true)
      }
      base["outcome_v2"] = outcome_json_v2(outcome)
      Json::object(base)
    }
  }
}

///|
/// Extract a human-readable content string from a `ToolOutcome`. Used when
/// serialising `ToolMessage` to the legacy `content` field.
fn outcome_content_text(outcome : @posoco.ToolOutcome) -> String {
  match outcome {
    @posoco.ToolOutcome::Success(content~, ..) => content
    @posoco.ToolOutcome::ToolReportedError(content~, ..) => content
    other => other.summary()
  }
}

///|
/// Attachment blocks of a successful outcome (empty for everything else).
fn outcome_attachments(outcome : @posoco.ToolOutcome) -> Array[@posoco.Content] {
  match outcome {
    @posoco.ToolOutcome::SuccessWithAttachments(attachments~, ..) => attachments
    _ => []
  }
}

///|
fn parse_content_array(arr : Array[Json]) -> Array[@posoco.Content]? {
  let result : Array[@posoco.Content] = []
  for item in arr {
    match content_from_json(item) {
      Some(c) => result.push(c)
      None => return None
    }
  }
  Some(result)
}

///|
fn parse_tool_call_array(arr : Array[Json]) -> Array[@posoco.ToolCall]? {
  let result : Array[@posoco.ToolCall] = []
  for item in arr {
    match tool_call_from_json(item) {
      Some(c) => result.push(c)
      None => return None
    }
  }
  Some(result)
}

///|
/// Parse the `finish_reason` JSON value. Defaults to `Stop` when absent or
/// unrecognised — matching the legacy "no field" semantics.
fn finish_reason_from_json(json : Json?) -> @posoco.FinishReason {
  match json {
    None => @posoco.FinishReason::Stop
    Some(Json::String(s)) =>
      match s {
        "stop" => @posoco.FinishReason::Stop
        "length" => @posoco.FinishReason::Length
        "tool_calls" => @posoco.FinishReason::ToolCalls
        other => @posoco.FinishReason::Other(other)
      }
    _ => @posoco.FinishReason::Stop
  }
}

///|
/// Parse a `Message` JSON. Unknown optional fields are silently skipped;
/// missing required fields (`role`, `content`) or shape mismatches return `None`.
///
/// The role tag drives which `Message` variant is constructed. For
/// `assistant`, optional `tool_calls` / `reasoning_content` / `reasoning_raw`
/// / `finish_reason` are decoded. For `tool`, `tool_call_id` and `name` plus
/// the first content
/// text are mapped onto `ToolMessage(call_id, tool_name, outcome)`.
fn message_from_json(json : Json) -> @posoco.Message? {
  match json {
    Json::Object(map) =>
      if !map.contains("role") || !map.contains("content") {
        None
      } else {
        let role = match map["role"] {
          Json::String(s) => Some(s)
          _ => None
        }
        let content_arr = match map["content"] {
          Json::Array(arr) => parse_content_array(arr)
          _ => None
        }
        match (role, content_arr) {
          (Some(r), Some(content)) =>
            match r {
              "system" => Some(@posoco.Message::SystemMessage(content~))
              "user" => Some(@posoco.Message::UserMessage(content~))
              "assistant" => {
                let tool_calls : Array[@posoco.ToolCall] = match
                  map.get("tool_calls") {
                  Some(Json::Array(arr)) =>
                    match parse_tool_call_array(arr) {
                      Some(parsed) => parsed
                      None => return None
                    }
                  _ => []
                }
                let reasoning = match map.get("reasoning_content") {
                  Some(Json::String(s)) => {
                    // Provider replay payload rides along verbatim; absent on
                    // legacy files and for text-only reasoning providers.
                    let raw = map.get("reasoning_raw")
                    Some(@posoco.Reasoning::{ content: s, raw, })
                  }
                  _ => None
                }
                let finish_reason = match map.get("finish_reason_v2") {
                  Some(raw) =>
                    match finish_from_json_v2(raw) {
                      Some(reason) => reason
                      None => return None
                    }
                  None => finish_reason_from_json(map.get("finish_reason"))
                }
                Some(
                  @posoco.Message::AssistantMessage(
                    content~,
                    tool_calls~,
                    reasoning~,
                    finish_reason~,
                  ),
                )
              }
              "tool" => {
                let call_id_str = match map.get("tool_call_id") {
                  Some(Json::String(s)) => s
                  _ => return None
                }
                let tool_name_str = match map.get("name") {
                  Some(Json::String(s)) => s
                  _ => ""
                }
                // Best-effort content text for the outcome payload: the
                // first Text block; every further block (legacy files have
                // none) is an attachment of a SuccessWithAttachments outcome.
                let mut content_text = ""
                let attachments : Array[@posoco.Content] = []
                for block in content {
                  match block {
                    @posoco.Content::Text(t) =>
                      if content_text == "" {
                        content_text = t
                      } else {
                        attachments.push(block)
                      }
                    other => attachments.push(other)
                  }
                }
                // is_error is only ever written as true; absent (legacy
                // files) or anything else means success. Errors never carry
                // attachments (producer contract).
                let outcome = match map.get("is_error") {
                  Some(Json::True) =>
                    @posoco.ToolOutcome::ToolReportedError(
                      content=content_text,
                      structured=None,
                    )
                  _ =>
                    if attachments.is_empty() {
                      @posoco.ToolOutcome::Success(
                        content=content_text,
                        structured=None,
                      )
                    } else {
                      @posoco.ToolOutcome::SuccessWithAttachments(
                        content=content_text,
                        structured=None,
                        attachments~,
                      )
                    }
                }
                let outcome = match map.get("outcome_v2") {
                  Some(raw) =>
                    match outcome_from_json_v2(raw) {
                      Some(parsed) => parsed
                      None => return None
                    }
                  None => outcome
                }
                Some(
                  @posoco.Message::ToolMessage(
                    call_id=@posoco.CallId::unchecked(call_id_str),
                    tool_name=@posoco.ToolName::unchecked(tool_name_str),
                    outcome~,
                  ),
                )
              }
              _ => None
            }
          _ => None
        }
      }
    _ => None
  }
}

///|
/// Render a full `Session` to a JSONL string. Always non-empty (at minimum
/// one metadata line). Lines are joined by `\n` and the result ends with `\n`
/// so a truncate-rewrite is just one write call.
pub fn session_to_jsonl(session : @posoco.Session) -> String {
  let metadata_json = Json::object(session.metadata)
  let buf = StringBuilder()
  buf.write_string(metadata_json.stringify())
  for msg in session.messages {
    buf.write_char('\n')
    buf.write_string(message_to_json(msg).stringify())
  }
  buf.write_char('\n')
  buf.to_string()
}

///|
fn decode_journal_bytes(
  path : String,
  bytes : Bytes,
) -> String raise @posoco.SessionError {
  @utf8.decode(bytes[:]) catch {
    error => {
      // Only an unterminated record after the header can be a torn UTF-8 write.
      if bytes.rev_find(b"\n"[:]) is Some(last) && last + 1 < bytes.length() {
        let prefix = @utf8.decode(bytes[:last + 1]) catch {
          e =>
            raise @posoco.SessionError::Load(
              "jsonl: invalid UTF-8 in " +
              path +
              ": " +
              @debug.Repr(e).to_string(),
            )
        }
        if !prefix.trim().is_empty() {
          return prefix
        }
      }
      raise @posoco.SessionError::Load(
        "jsonl: invalid UTF-8 in " +
        path +
        ": " +
        @debug.Repr(error).to_string(),
      )
    }
  }
}

///|
/// Parse a JSONL string back to a `Session`.
///
/// Rules:
/// - Empty / whitespace-only input → empty session (no error). This matches
///   SessionPort::load's "file does not exist → empty session" contract.
/// - First non-empty line must be the metadata object.
/// - Subsequent lines are parsed as messages; a malformed complete line aborts
///   with `Err(Load(...))` so the caller can surface real corruption loudly.
/// - A malformed final physical line is ignored only when the file does not
///   end in `\n`. This is the torn-tail shape left when a process dies during
///   an append; recovery returns the last fully persisted message boundary.
// This public parser deliberately returns Result as ordinary corruption/recovery data.
// Callers distinguish torn-tail recovery from a valid loaded Session without throwing.
#warnings("-result_error_return")
pub fn session_from_jsonl(
  content : String,
) -> Result[@posoco.Session, @posoco.SessionError] {
  let lines = content.split("\n").to_array()
  let non_empty : Array[(Int32, StringView)] = []
  for i, line in lines {
    if !line.trim(chars=" \t\r").is_empty() {
      non_empty.push((i, line))
    }
  }
  if non_empty.is_empty() {
    return Ok(@posoco.Session::{ messages: [], metadata: Map::from_array([]), })
  }
  // First non-empty line: metadata object. `@json.parse` raises ParseError.
  let metadata_parse : Result[Json, Error] = Ok(@json.parse(non_empty[0].1)) catch {
    e => Err(e)
  }
  let metadata : Map[String, Json] = match metadata_parse {
    Ok(Json::Object(m)) => m
    Ok(_) =>
      return Err(
        @posoco.SessionError::Load("jsonl: metadata line is not a JSON object"),
      )
    Err(e) =>
      return Err(
        @posoco.SessionError::Load("jsonl: failed to parse metadata line: \{e}"),
      )
  }
  let messages : Array[@posoco.Message] = []
  for i = 1; i < non_empty.length(); i = i + 1 {
    let (physical, line) = non_empty[i]
    let json_parse : Result[Json, Error] = Ok(@json.parse(line)) catch {
      e => Err(e)
    }
    let json = match json_parse {
      Ok(j) => j
      Err(e) =>
        if physical == lines.length() - 1 {
          return Ok(@posoco.Session::{ messages, metadata, })
        } else {
          return Err(
            @posoco.SessionError::Load(
              "jsonl: failed to parse message line: \{e}",
            ),
          )
        }
    }
    match message_from_json(json) {
      Some(msg) => messages.push(msg)
      None =>
        if physical == lines.length() - 1 {
          return Ok(@posoco.Session::{ messages, metadata, })
        } else {
          return Err(
            @posoco.SessionError::Load(
              "jsonl: malformed message at line \{physical + 1}",
            ),
          )
        }
    }
  }
  Ok(@posoco.Session::{ messages, metadata, })
}

///|
/// Compute the file path for a session id under a root directory.
/// The id is used verbatim as the filename stem (caller is responsible for
/// sanitising; this is intentionally simple — no path escaping).
pub fn jsonl_session_path(root_dir : String, id : String) -> String {
  "\{root_dir}/\{id}.jsonl"
}

///|
/// Compute the path of a companion file living beside a session's JSONL
/// history: same root, same id stem, caller-chosen extension. Hosts keep
/// side state (e.g. `<id>.host.json`) through this so it tracks the store's
/// file layout if that ever changes. Same rule as `jsonl_session_path`: the
/// id must pass `validate_session_id` — gate before use.
pub fn companion_path(
  root_dir : String,
  id : String,
  ext~ : String = "host.json",
) -> String {
  "\{root_dir}/\{id}.\{ext}"
}
