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
}

///|
fn copilot_object(value : Json?) -> Map[String, Json] {
  match value {
    Some(Json::Object(fields)) => fields
    _ => Map([])
  }
}

///|
fn copilot_wire(endpoints : Json?) -> (@custom.CustomProtocol, String)? {
  let paths = match endpoints {
    Some(Json::Array(values)) => values.filter_map(fn(value) {
      copilot_string(Some(value))
    })
    _ => return None
  }
  if paths.contains("/v1/messages") {
    Some((@custom.CustomProtocol::Messages, "/v1"))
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
fn parse_copilot_models(payload : Map[String, Json]) -> Array[CopilotModel] raise @oauth.OAuthError {
  let entries = match payload.get("data") {
    Some(Json::Array(values)) => values
    _ => raise @oauth.OAuthError::ParseError("Copilot models response has no data array")
  }
  let models : Array[CopilotModel] = []
  let seen : Map[String, Unit] = Map([])
  for entry in entries {
    let fields = copilot_object(Some(entry))
    let id = match copilot_string(fields.get("id")) {
      Some(id) => id
      None => continue
    }
    if seen.contains(id) || !copilot_is_true(fields.get("model_picker_enabled")) {
      continue
    }
    let policy = copilot_object(fields.get("policy"))
    match fields.get("policy") {
      None | Some(Json::Null) => ()
      Some(_) if copilot_string(policy.get("state")) == Some("enabled") => ()
      _ => continue
    }
    let capabilities = copilot_object(fields.get("capabilities"))
    // The current partner catalog does not require capabilities.type.
    // Reject an explicit non-chat type, but accept absent type only with
    // explicit tool support and a recognized chat endpoint below.
    match capabilities.get("type") {
      None | Some(Json::String("chat")) => ()
      _ => continue
    }
    let supports = copilot_object(capabilities.get("supports"))
    // Posoco's agent loop needs tool calls. Do not expose classifiers or
    // unverified models, even when the subscription has another auto route.
    if !copilot_is_true(supports.get("tool_calls")) {
      continue
    }
    let (protocol, prefix) = match copilot_wire(fields.get("supported_endpoints")) {
      Some(wire) => wire
      None => continue
    }
    let limits = copilot_object(capabilities.get("limits"))
    models.push({
      id,
      protocol,
      prefix,
      context_window: match copilot_positive_int(limits.get("max_context_window_tokens")) {
        Some(value) => Some(value)
        None => copilot_positive_int(limits.get("max_prompt_tokens"))
      },
      supports_images: copilot_is_true(supports.get("vision")),
      max_output_tokens: copilot_positive_int(limits.get("max_output_tokens")),
    })
    seen[id] = ()
  }
  models
}

///|
fn copilot_catalog_snapshot(models : Array[CopilotModel]) -> String {
  Json::array(models.map(fn(model) {
    Json::object(Map([
      ("id", Json::string(model.id)),
      ("protocol", Json::string(model.protocol.to_id())),
      ("prefix", Json::string(model.prefix)),
      ("context_window", match model.context_window {
        Some(value) => Json::number(value.to_double())
        None => Json::null()
      }),
      ("supports_images", model.supports_images.to_json()),
      ("max_output_tokens", match model.max_output_tokens {
        Some(value) => Json::number(value.to_double())
        None => Json::null()
      }),
    ]))
  })).stringify()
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
      Some(value) => match @custom.custom_protocol_of_id(value) {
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
    models.push({
      id,
      protocol,
      prefix,
      context_window: copilot_positive_int(fields.get("context_window")),
      supports_images: copilot_is_true(fields.get("supports_images")),
      max_output_tokens: copilot_positive_int(fields.get("max_output_tokens")),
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
    None => raise @oauth.OAuthError::ParseError("untrusted Copilot catalog origin")
  }
  let headers = copilot_headers()
  headers["Authorization"] = "Bearer " + credential.access_token
  headers["X-GitHub-Api-Version"] = "2026-08-01"
  let response = self.transport.get(origin + "/models", headers)
  if response.status < 200 || response.status >= 300 {
    raise @oauth.OAuthError::HttpError("Copilot models HTTP status=" + response.status.to_string())
  }
  let models = parse_copilot_models(copilot_json_object(response.body))
  if models.is_empty() {
    raise @oauth.OAuthError::HttpError("No selectable Copilot chat model with tool calls and a supported endpoint")
  }
  let metadata : Map[String, String] = Map([])
  for key, value in credential.metadata {
    metadata[key] = value
  }
  metadata["copilot_models_v1"] = copilot_catalog_snapshot(models)
  { ..credential, metadata, }
}
