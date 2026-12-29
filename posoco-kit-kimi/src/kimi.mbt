///|
/// Kimi / Moonshot model-family rules: identity matching, tool_call_id
/// sanitization, Responses wire hygiene, prompt_cache_key derivation and
/// rejection learning, and KimiXml compaction.

///|
/// Default Kimi auto-compact trigger threshold (85% of context window).
pub const KIMI_COMPACT_THRESHOLD : Double = 0.85

///|
/// Match Kimi and Moonshot model identities, including model-named routing
/// groups (`group/kimi-k2.5`, `auto/kimi-k3`, `moonshotai/kimi-k2.5`,
/// `k3-256k`).
pub fn kimi_matches(identity : @profile.ModelIdentity) -> Bool {
  let slug = identity.slug
  slug.has_prefix("kimi") ||
  slug.has_prefix("moonshot") ||
  slug.has_prefix("k3-") ||
  slug == "k3"
}

///|
/// Sanitize a tool call id to `[A-Za-z0-9_-]`, capped at 64 chars.
pub fn sanitize_tool_call_id(id : String) -> String {
  let buf = StringBuilder()
  for ch in id {
    if (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_' ||
      ch == '-' {
      buf.write_char(ch)
    } else {
      buf.write_char('_')
    }
  }
  let sanitized = buf.to_string()
  if sanitized.length() > 64 {
    sanitized[:64].to_owned()
  } else {
    sanitized
  }
}

///|
/// Sanitize `call_id` fields across assistant tool calls and tool messages.
pub fn kimi_sanitize_messages(
  messages : Array[@posoco.Message],
) -> Array[@posoco.Message] {
  messages.map(fn(msg) {
    match msg {
      @posoco.Message::AssistantMessage(
        content~,
        tool_calls~,
        reasoning~,
        finish_reason~,
      ) =>
        if tool_calls.is_empty() {
          msg
        } else {
          let sanitized_calls = tool_calls.map(fn(tc) {
            {
              ..tc,
              call_id: @posoco.CallId::unchecked(
                sanitize_tool_call_id(tc.call_id.to_string()),
              ),
            }
          })
          @posoco.Message::AssistantMessage(
            content~,
            tool_calls=sanitized_calls,
            reasoning~,
            finish_reason~,
          )
        }
      @posoco.Message::ToolMessage(call_id~, tool_name~, outcome~) =>
        @posoco.Message::ToolMessage(
          call_id=@posoco.CallId::unchecked(
            sanitize_tool_call_id(call_id.to_string()),
          ),
          tool_name~,
          outcome~,
        )
      other => other
    }
  })
}

///|
/// Lift any system-role items out of Responses `input` into top-level
/// `instructions` when `instructions` is not already populated.
fn lift_system_items_to_instructions(body : Map[String, Json]) -> Unit {
  if body.contains("instructions") {
    return
  }
  guard body.get("input") is Some(Json::Array(items)) else { return }
  let instructions : Array[String] = []
  let kept : Array[Json] = []
  for item in items {
    match item {
      Json::Object(fields) if fields.get("role") == Some(Json::string("system")) =>
        match fields.get("content") {
          Some(Json::String(text)) if !text.is_empty() =>
            instructions.push(text)
          Some(Json::Array(blocks)) => {
            let buf = StringBuilder()
            for block in blocks {
              match block {
                Json::Object(bf) =>
                  match bf.get("text") {
                    Some(Json::String(t)) => buf.write_string(t)
                    _ => ()
                  }
                _ => ()
              }
            }
            let text = buf.to_string()
            if !text.is_empty() {
              instructions.push(text)
            }
          }
          _ => ()
        }
      other => kept.push(other)
    }
  }
  if !instructions.is_empty() {
    body["instructions"] = Json::string(instructions.join("\n\n"))
    body["input"] = Json::array(kept)
  }
}

///|
/// Sanitize call_id fields inside an already-encoded Responses `input` array.
fn sanitize_responses_input_call_ids(body : Map[String, Json]) -> Unit {
  guard body.get("input") is Some(Json::Array(items)) else { return }
  for item in items {
    guard item is Json::Object(fields) else { continue }
    match fields.get("type") {
      Some(Json::String("function_call"))
      | Some(Json::String("function_call_output")) =>
        match fields.get("call_id") {
          Some(Json::String(id)) =>
            fields["call_id"] = Json::string(sanitize_tool_call_id(id))
          _ => ()
        }
      _ => ()
    }
  }
}

///|
/// Patch a request body for Kimi/Moonshot models.
/// On Responses wire, strips documented 400 parameters (`temperature`, `top_p`,
/// `tool_choice`), lifts system items into `instructions`, and sanitizes
/// `call_id`s. Injects `prompt_cache_key` only when permitted by the endpoint
/// and not previously rejected.
pub fn kimi_patch_wire_body(
  body : Map[String, Json],
  req_ctx : @profile.RequestContext,
  send_prompt_cache_key~ : Bool = true,
  rejection_state~ : Ref[Bool]? = None,
) -> Unit {
  let rejected = match rejection_state {
    Some(state) => state.val
    None => false
  }
  if req_ctx.capabilities.wire == @profile.WireProtocol::Responses {
    ignore(body.remove("temperature"))
    ignore(body.remove("top_p"))
    ignore(body.remove("tool_choice"))
    lift_system_items_to_instructions(body)
    sanitize_responses_input_call_ids(body)
  }
  if !req_ctx.is_compact &&
    send_prompt_cache_key &&
    !rejected &&
    req_ctx.capabilities.allows_prompt_cache_key &&
    !body.contains("prompt_cache_key") {
    match req_ctx.session_id {
      Some(sid) if !sid.is_empty() =>
        body["prompt_cache_key"] = Json::string(
          @chatkit.derive_prompt_cache_key(sid),
        )
      _ => ()
    }
  }
}

///|
/// Record a `prompt_cache_key` rejection response body when the upstream
/// explicitly rejects that parameter.
pub fn kimi_learn_prompt_cache_key_rejection(
  rejection_state : Ref[Bool],
  body_text : String,
) -> Unit {
  if !rejection_state.val && @chatkit.is_prompt_cache_key_rejection(body_text) {
    rejection_state.val = true
  }
}
