///|
/// Account-scoped catalog snapshot. Never store raw server responses, tokens,
/// or arbitrary endpoint URLs in the snapshot. Unknown wires stay hidden.
priv struct CopilotModel {
  id : String
  protocol : @custom.CustomProtocol
  prefix : String
  context_window : Int32?
  supports_images : Bool
  max_output_tokens : Int32?
  thinking_efforts : Array[String]
}

///|
fn copilot_object(value : Json?) -> Map[String, Json] {
  match value {
    Some(Json::Object(fields)) => fields
    _ => Map([])
  }
}

///|
/// A catalog entry's declared wires. Absent or empty `supported_endpoints` means
/// the account did not declare any, and Copilot's classic `/chat/completions`
/// surface is what remains; a declared but unrecognized wire is rejected rather
/// than guessed.
fn copilot_wire(endpoints : Json?) -> (@custom.CustomProtocol, String)? {
  let paths = match endpoints {
    Some(Json::Array(values)) =>
      values.filter_map(fn(value) { copilot_string(Some(value)) })
    None | Some(Json::Null) =>
      return Some((@custom.CustomProtocol::ChatCompletions, ""))
    _ => return None
  }
  if paths.is_empty() {
    return Some((@custom.CustomProtocol::ChatCompletions, ""))
  }
  if paths.contains("/v1/messages") {
    Some((@custom.CustomProtocol::Messages, "/v1"))
  } else if paths.contains("/v1/chat/completions") {
    Some((@custom.CustomProtocol::ChatCompletions, "/v1"))
  } else if paths.contains("/v1/responses") {
    Some((@custom.CustomProtocol::Responses, "/v1"))
  } else if paths.contains("/responses") {
    Some((@custom.CustomProtocol::Responses, ""))
  } else if paths.contains("/messages") {
    Some((@custom.CustomProtocol::Messages, ""))
  } else if paths.contains("/chat/completions") {
    Some((@custom.CustomProtocol::ChatCompletions, ""))
  } else {
    None
  }
}

///|
/// Resolve one model's wire and endpoint prefix, honoring per-model
/// `protocol_overrides` first and falling back to the account catalog wire.
pub fn resolve_copilot_wire(
  model_id : String,
  default_protocol : @custom.CustomProtocol,
  default_prefix : String,
  overrides~ : Map[String, String] = Map([]),
) -> (@custom.CustomProtocol, String) {
  match overrides.get(model_id) {
    Some(id) =>
      match @custom.custom_protocol_of_id(id) {
        Some(@custom.CustomProtocol::Messages) =>
          (
            @custom.CustomProtocol::Messages,
            if default_protocol == @custom.CustomProtocol::Messages {
              default_prefix
            } else {
              "/v1"
            },
          )
        Some(protocol) => (protocol, "")
        None => (default_protocol, default_prefix)
      }
    None => (default_protocol, default_prefix)
  }
}

///|
/// Extract selectable reasoning effort levels from `/models` capability flags.
/// Accepts explicit `capabilities.supports.reasoning_effort` string arrays or
/// `capabilities.supports.adaptive_thinking: true`.
fn copilot_thinking_efforts(supports : Map[String, Json]) -> Array[String] {
  let levels : Array[String] = []
  let seen : Map[String, Unit] = Map([])
  match supports.get("reasoning_effort") {
    Some(Json::Array(values)) =>
      for value in values {
        match copilot_string(Some(value)) {
          Some(level) => {
            let trimmed = level.trim().to_owned()
            if trimmed.length() > 0 && !seen.contains(trimmed) {
              seen[trimmed] = ()
              levels.push(trimmed)
            }
          }
          None => ()
        }
      }
    _ => ()
  }
  if !levels.is_empty() {
    return levels
  }
  if copilot_is_true(supports.get("adaptive_thinking")) {
    return ["low", "medium", "high"]
  }
  []
}

///|
fn copilot_default_effort(levels : Array[String]) -> String? {
  if levels.is_empty() {
    return None
  }
  if levels.contains("medium") {
    return Some("medium")
  }
  Some(levels[0])
}

///|
/// Bounded, token-free label for the wires an entry declared, so a zero-model
/// account can read back what GitHub actually offered.
fn copilot_endpoints_label(endpoints : Json?) -> String {
  let paths = match endpoints {
    Some(Json::Array(values)) =>
      values.filter_map(fn(value) { copilot_string(Some(value)) })
    _ => []
  }
  if paths.is_empty() {
    return "no supported_endpoints"
  }
  let label = StringBuilder()
  label.write_string("unsupported endpoints=[")
  let mut index = 0
  for path in paths {
    if index >= 3 {
      label.write_string(", ...")
      break
    }
    if index > 0 {
      label.write_string(", ")
    }
    label.write_string("\"")
    label.write_string(
      if path.length() > 48 {
        path[:48].to_owned()
      } else {
        path
      },
    )
    label.write_string("\"")
    index = index + 1
  }
  label.write_string("]")
  label.to_string()
}

///|
/// Decide whether one catalog entry can serve the agent loop. Rejections carry
/// the reason because a real account sometimes offers only entries every gate
/// refuses, and a single opaque message hides which gate fired.
fn copilot_selectable_model(
  fields : Map[String, Json],
) -> Result[CopilotModel, String] {
  let id = match copilot_string(fields.get("id")) {
    Some(id) => id
    None => return Err("missing id")
  }
  // `model_picker_enabled` is not a usability signal: GitHub returns false for
  // every model on free, student and some business plans while chat completions
  // still serve those models. Policy, tool support and the wire decide.
  let policy = copilot_object(fields.get("policy"))
  match fields.get("policy") {
    None | Some(Json::Null) => ()
    Some(_) =>
      match copilot_string(policy.get("state")) {
        Some("enabled") => ()
        Some(state) => return Err(id + ": policy state=" + state)
        None => return Err(id + ": policy state missing")
      }
  }
  let capabilities = copilot_object(fields.get("capabilities"))
  // The current partner catalog does not require capabilities.type. Reject an
  // explicit non-chat type, but accept an absent one only with explicit tool
  // support and a recognized wire below.
  match capabilities.get("type") {
    None | Some(Json::String("chat")) => ()
    Some(Json::String(kind)) => return Err(id + ": capabilities.type=" + kind)
    _ => return Err(id + ": capabilities.type is not a string")
  }
  let supports = copilot_object(capabilities.get("supports"))
  // Posoco's agent loop needs tool calls. Do not expose classifiers or
  // unverified models, even when the subscription has another auto route.
  if !copilot_is_true(supports.get("tool_calls")) {
    return Err(id + ": tool_calls not enabled")
  }
  let (protocol, prefix) = match
    copilot_wire(fields.get("supported_endpoints")) {
    Some(wire) => wire
    None =>
      return Err(
        id + ": " + copilot_endpoints_label(fields.get("supported_endpoints")),
      )
  }
  let limits = copilot_object(capabilities.get("limits"))
  Ok({
    id,
    protocol,
    prefix,
    context_window: match
      copilot_positive_int(limits.get("max_context_window_tokens")) {
      Some(value) => Some(value)
      None => copilot_positive_int(limits.get("max_prompt_tokens"))
    },
    supports_images: copilot_is_true(supports.get("vision")),
    max_output_tokens: copilot_positive_int(limits.get("max_output_tokens")),
    thinking_efforts: copilot_thinking_efforts(supports),
  })
}

///|
fn parse_copilot_models(
  payload : Map[String, Json],
) -> Array[CopilotModel] raise @oauth.OAuthError {
  let entries = match payload.get("data") {
    Some(Json::Array(values)) => values
    _ =>
      raise @oauth.OAuthError::ParseError(
        "Copilot models response has no data array",
      )
  }
  let models : Array[CopilotModel] = []
  let rejections : Array[String] = []
  let seen : Map[String, Unit] = Map([])
  for entry in entries {
    match copilot_selectable_model(copilot_object(Some(entry))) {
      Ok(model) =>
        if !seen.contains(model.id) {
          seen[model.id] = ()
          models.push(model)
        }
      Err(reason) => if rejections.length() < 3 { rejections.push(reason) }
    }
  }
  if models.is_empty() {
    let detail = StringBuilder()
    let mut index = 0
    for reason in rejections {
      if index > 0 {
        detail.write_string("; ")
      }
      detail.write_string(reason)
      index = index + 1
    }
    raise @oauth.OAuthError::ParseError(
      "no selectable Copilot chat model among " +
      entries.length().to_string() +
      " entries: " +
      detail.to_string(),
    )
  }
  models
}

///|
fn copilot_catalog_snapshot(models : Array[CopilotModel]) -> String {
  Json::array(
    models.map(fn(model) {
      Json::object(
        Map([
          ("id", Json::string(model.id)),
          ("protocol", Json::string(model.protocol.to_id())),
          ("prefix", Json::string(model.prefix)),
          (
            "context_window",
            match model.context_window {
              Some(value) => Json::number(value.to_double())
              None => Json::null()
            },
          ),
          ("supports_images", Json::boolean(model.supports_images)),
          (
            "max_output_tokens",
            match model.max_output_tokens {
              Some(value) => Json::number(value.to_double())
              None => Json::null()
            },
          ),
          (
            "thinking_efforts",
            Json::array(
              model.thinking_efforts.map(fn(level) { Json::string(level) }),
            ),
          ),
        ]),
      )
    }),
  ).stringify()
}

///|
fn copilot_cached_models(credential : @oauth.Credential) -> Array[CopilotModel] {
  let snapshot = match credential.metadata_value("copilot_models_v1") {
    Some(value) => value
    None => return []
  }
  let payload = @json.parse(snapshot) catch { _ => return [] }
  let entries = match payload {
    Json::Array(values) => values
    _ => return []
  }
  let models : Array[CopilotModel] = []
  let seen : Map[String, Unit] = Map([])
  for entry in entries {
    let fields = copilot_object(Some(entry))
    let id = match copilot_string(fields.get("id")) {
      Some(id) => id
      None => continue
    }
    if seen.contains(id) {
      continue
    }
    let protocol = match copilot_string(fields.get("protocol")) {
      Some(value) =>
        match @custom.custom_protocol_of_id(value) {
          Some(kind) => kind
          None => continue
        }
      None => continue
    }
    // Validate the cached path instead of trusting arbitrary metadata.
    let prefix = match (protocol, fields.get("prefix")) {
      (@custom.CustomProtocol::Messages, Some(Json::String("/v1"))) => "/v1"
      (_, Some(Json::String(""))) => ""
      _ => continue
    }
    let thinking_efforts : Array[String] = []
    match fields.get("thinking_efforts") {
      Some(Json::Array(values)) =>
        for value in values {
          match copilot_string(Some(value)) {
            Some(level) =>
              if !thinking_efforts.contains(level) {
                thinking_efforts.push(level)
              }
            None => ()
          }
        }
      _ => ()
    }
    models.push({
      id,
      protocol,
      prefix,
      context_window: copilot_positive_int(fields.get("context_window")),
      supports_images: copilot_is_true(fields.get("supports_images")),
      max_output_tokens: copilot_positive_int(fields.get("max_output_tokens")),
      thinking_efforts,
    })
    seen[id] = ()
  }
  models
}

///|
async fn CopilotOAuth::with_account_catalog(
  self : CopilotOAuth,
  credential : @oauth.Credential,
) -> @oauth.Credential raise @oauth.OAuthError {
  let origin = match copilot_credential_origin(credential) {
    Some(origin) => origin
    None =>
      raise @oauth.OAuthError::ParseError("untrusted Copilot catalog origin")
  }
  let headers = copilot_headers()
  headers["Authorization"] = "Bearer " + credential.access_token
  headers["X-GitHub-Api-Version"] = "2026-08-01"
  let response = self.transport.get(origin + "/models", headers)
  if response.status < 200 || response.status >= 300 {
    raise @oauth.OAuthError::HttpError(
      "Copilot models HTTP status=" + response.status.to_string(),
    )
  }
  let models = parse_copilot_models(copilot_json_object(response.body))
  if models.is_empty() {
    raise @oauth.OAuthError::HttpError(
      "No selectable Copilot chat model with tool calls and a supported endpoint",
    )
  }
  let metadata : Map[String, String] = Map([])
  for key, value in credential.metadata {
    metadata[key] = value
  }
  metadata["copilot_models_v1"] = copilot_catalog_snapshot(models)
  { ..credential, metadata, }
}
