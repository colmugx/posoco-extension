///|
/// DeepSeek model-family matching and wire-level request shaping.

///|
/// Returns true when `identity` names a DeepSeek model (including model-named
/// routing groups such as `group/deepseek-v4.1-flash`).
pub fn deepseek_matches(identity : @profile.ModelIdentity) -> Bool {
  identity.slug.has_prefix("deepseek")
}

///|
/// V4.1 renderer maps seven advertised levels onto three prompt values.
/// Canonicalize only when the operator explicitly selected that profile;
/// unknown hosted API aliases retain their original effort strings.
pub fn deepseek_v41_canonical_effort(effort : String) -> String {
  match effort {
    "minimal" | "low" => "low"
    "medium" | "high" | "xhigh" => "high"
    "max" | "ultra" => "max"
    other => other
  }
}

///|
/// Resolve DeepSeek's wire `thinking` object and optional `reasoning_effort`.
/// An empty/off effort switches thinking off with `{type: "disabled"}`.
pub fn deepseek_thinking_config(
  thinking : Bool,
  effort : String?,
  prompt_profile~ : String = "unknown",
) -> (Json, String?) {
  let effort_off = match effort {
    Some("") | Some("none") | Some("off") => true
    _ => false
  }
  let enabled = thinking && !effort_off
  if !enabled {
    return (Json::object({ "type": Json::string("disabled") }), None)
  }
  let mapped = match effort {
    Some(value) if !value.is_empty() =>
      Some(
        if prompt_profile == "v4.1" {
          deepseek_v41_canonical_effort(value)
        } else {
          value
        },
      )
    _ => None
  }
  (Json::object({ "type": Json::string("enabled") }), mapped)
}

///|
/// Strip `reasoning_content` from assistant history messages that carry no
/// `tool_calls` when the current request has no tools (DeepSeek prefix-cache
/// hygiene: reasoning_content is ignored and pollutes the cache without tools).
fn strip_unused_reasoning_content(body : Map[String, Json]) -> Unit {
  match body.get("messages") {
    Some(Json::Array(messages)) => {
      for msg in messages {
        guard msg is Json::Object(fields) else { continue }
        if fields.get("role") != Some(Json::string("assistant")) {
          continue
        }
        let has_tools = match fields.get("tool_calls") {
          Some(Json::Array(arr)) => !arr.is_empty()
          _ => false
        }
        if !has_tools {
          ignore(fields.remove("reasoning_content"))
        }
      }
      body["messages"] = Json::array(messages)
    }
    _ => ()
  }
}

///|
/// Patch a Chat Completions request body for DeepSeek models.
/// Respects `wire_owns_reasoning_schema` (e.g. OpenRouter) and
/// `allows_vendor_body_fields` (e.g. gateway-translated / routing groups).
pub fn deepseek_patch_chat_body(
  body : Map[String, Json],
  req_ctx : @profile.RequestContext,
  prompt_profile~ : String = "unknown",
) -> Unit {
  if req_ctx.capabilities.wire != @profile.WireProtocol::ChatCompletions {
    return
  }
  if req_ctx.capabilities.wire_owns_reasoning_schema {
    return
  }
  if !req_ctx.tools_present {
    strip_unused_reasoning_content(body)
  }
  if !req_ctx.capabilities.allows_vendor_body_fields {
    return
  }
  let (thinking_json, effort_str) = deepseek_thinking_config(
    req_ctx.thinking,
    req_ctx.effort,
    prompt_profile~,
  )
  body["thinking"] = thinking_json
  match effort_str {
    Some(e) => body["reasoning_effort"] = Json::string(e)
    None => ignore(body.remove("reasoning_effort"))
  }
}
