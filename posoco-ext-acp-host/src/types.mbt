///|
/// Domain-agnostic ACP v1 Client/Host types: agent registry config, local
/// binary probe status, shared MCP server descriptors, session updates, and
/// permission reverse-request payloads. Zero Scena coupling.

///|
pub const ORCHESTRATION_MCP_SERVER_NAME : String = "scena-orchestration"

///|
pub const ACP_PROTOCOL_VERSION : Int32 = 1

///|
#derive(Eq, @debug.Debug)
pub(all) struct AcpAgentConfig {
  id : String
  name : String
  command : String
  args : Array[String]
  env : Map[String, String]
  auth_hint : String
  enabled : Bool
  preset : String
}

///|
pub fn normalize_agent_id(raw : String) -> String {
  let trimmed = raw.trim().to_owned().to_lower()
  if trimmed.has_prefix("acp:") {
    trimmed[4:].to_owned().trim().to_owned()
  } else {
    trimmed
  }
}

///|
pub fn AcpAgentConfig::engine_name(self : AcpAgentConfig) -> String {
  let id = normalize_agent_id(self.id)
  if id.is_empty() {
    "scena"
  } else {
    "acp:" + id
  }
}

///|
pub fn AcpAgentConfig::to_json(self : AcpAgentConfig) -> Json {
  let fields : Array[(String, Json)] = [
    ("id", Json::string(self.id)),
    ("name", Json::string(self.name)),
    ("command", Json::string(self.command)),
    ("args", Json::array(self.args.map(fn(s) { Json::string(s) }))),
    ("enabled", Json::boolean(self.enabled)),
  ]
  if !self.env.is_empty() {
    let env_map : Map[String, Json] = Map::from_array([])
    for k, v in self.env {
      env_map[k] = Json::string(v)
    }
    fields.push(("env", Json::object(env_map)))
  }
  if !self.auth_hint.is_empty() {
    fields.push(("auth_hint", Json::string(self.auth_hint)))
  }
  if !self.preset.is_empty() {
    fields.push(("preset", Json::string(self.preset)))
  }
  Json::object(Map::from_array(fields))
}

///|
pub fn AcpAgentConfig::from_json(raw : Json) -> AcpAgentConfig? {
  match raw {
    Json::Object(fields) => {
      let id = match fields.get("id") {
        Some(Json::String(s)) => normalize_agent_id(s)
        _ => ""
      }
      if id.is_empty() {
        return None
      }
      let command = match fields.get("command") {
        Some(Json::String(s)) => s.trim().to_owned()
        _ => ""
      }
      let name = match fields.get("name") {
        Some(Json::String(s)) if !s.trim().is_empty() => s.trim().to_owned()
        _ => id
      }
      let args : Array[String] = []
      match fields.get("args") {
        Some(Json::Array(items)) =>
          for item in items {
            match item {
              Json::String(s) => args.push(s)
              _ => ()
            }
          }
        _ => ()
      }
      let env : Map[String, String] = Map::from_array([])
      match fields.get("env") {
        Some(Json::Object(em)) =>
          for k, v in em {
            match v {
              Json::String(sv) => env[k] = sv
              _ => ()
            }
          }
        _ => ()
      }
      let auth_hint = match fields.get("auth_hint") {
        Some(Json::String(s)) => s.trim().to_owned()
        _ => ""
      }
      let enabled = match fields.get("enabled") {
        Some(v) => v == Json::boolean(true)
        None => false
      }
      let preset = match fields.get("preset") {
        Some(Json::String(s)) => s.trim().to_owned()
        _ => ""
      }
      Some({ id, name, command, args, env, auth_hint, enabled, preset, })
    }
    _ => None
  }
}

///|
#derive(Eq, @debug.Debug)
pub(all) struct AcpProbeStatus {
  id : String
  available : Bool
  resolved_path : String
  auth_hint : String
  error : String
}

///|
pub fn AcpProbeStatus::to_json(self : AcpProbeStatus) -> Json {
  let fields : Array[(String, Json)] = [
    ("id", Json::string(self.id)),
    ("available", Json::boolean(self.available)),
  ]
  if !self.resolved_path.is_empty() {
    fields.push(("resolved_path", Json::string(self.resolved_path)))
  }
  if !self.auth_hint.is_empty() {
    fields.push(("auth_hint", Json::string(self.auth_hint)))
  }
  if !self.error.is_empty() {
    fields.push(("error", Json::string(self.error)))
  }
  Json::object(Map::from_array(fields))
}

///|
#derive(Eq, @debug.Debug)
pub(all) struct AcpMcpServerConfig {
  kind : String // "" (stdio) | "http" | "sse"
  name : String
  command : String
  args : Array[String]
  env : Array[(String, String)]
  url : String
  headers : Array[(String, String)]
}

///|
pub fn AcpMcpServerConfig::http(
  name : String,
  url : String,
  headers~ : Array[(String, String)] = [],
) -> AcpMcpServerConfig {
  { kind: "http", name, command: "", args: [], env: [], url, headers, }
}

///|
pub fn AcpMcpServerConfig::stdio(
  name : String,
  command : String,
  args~ : Array[String] = [],
  env~ : Array[(String, String)] = [],
) -> AcpMcpServerConfig {
  { kind: "", name, command, args, env, url: "", headers: [], }
}

///|
pub fn AcpMcpServerConfig::to_wire_json(self : AcpMcpServerConfig) -> Json {
  if self.kind == "http" || self.kind == "sse" {
    let hdrs : Array[Json] = self.headers.map(fn(pair) {
      Json::object(
        Map::from_array([
          ("name", Json::string(pair.0)),
          ("value", Json::string(pair.1)),
        ]),
      )
    })
    Json::object(
      Map::from_array([
        ("type", Json::string(self.kind)),
        ("name", Json::string(self.name)),
        ("url", Json::string(self.url)),
        ("headers", Json::array(hdrs)),
      ]),
    )
  } else {
    let env_arr : Array[Json] = self.env.map(fn(pair) {
      Json::object(
        Map::from_array([
          ("name", Json::string(pair.0)),
          ("value", Json::string(pair.1)),
        ]),
      )
    })
    Json::object(
      Map::from_array([
        ("name", Json::string(self.name)),
        ("command", Json::string(self.command)),
        ("args", Json::array(self.args.map(fn(a) { Json::string(a) }))),
        ("env", Json::array(env_arr)),
      ]),
    )
  }
}

///|
#derive(Eq, @debug.Debug)
pub(all) struct AcpPermissionOption {
  option_id : String
  name : String
  kind : String
}

///|
#derive(Eq, @debug.Debug)
pub(all) struct AcpPermissionRequest {
  acp_session_id : String
  tool_call_id : String
  title : String
  kind : String
  options : Array[AcpPermissionOption]
}

///|
#derive(Eq, @debug.Debug)
pub(all) enum AcpPermissionOutcome {
  Selected(String)
  Cancelled
}

///|
#derive(Eq, @debug.Debug)
pub(all) struct AcpPlanEntry {
  content : String
  priority : String
  status : String
}

///|
pub(all) struct AcpTurnToolRecord {
  tool_call_id : String
  title : String
  kind : String
  status : String
  raw_input : Json?
  raw_output : Json?
}

///|
pub(all) struct AcpSessionUpdate {
  kind : String
  text : String
  tool_call_id : String
  title : String
  tool_kind : String
  status : String
  raw_input : Json?
  raw_output : Json?
  locations : Array[Json]
  current_mode_id : String
  used_tokens : Int64
  window_size : Int64
  plan_entries : Array[AcpPlanEntry]
  config_options : AcpSessionCapabilities?
}

///|
#derive(Eq, @debug.Debug)
pub(all) struct AcpModelOption {
  id : String
  name : String
  description : String
  group : String
  efforts : Array[String]
  default_effort : String
}

///|
pub fn AcpModelOption::to_json(self : AcpModelOption) -> Json {
  let fields : Array[(String, Json)] = [
    ("id", Json::string(self.id)),
    ("name", Json::string(self.name)),
  ]
  if !self.description.is_empty() {
    fields.push(("description", Json::string(self.description)))
  }
  if !self.group.is_empty() {
    fields.push(("group", Json::string(self.group)))
  }
  if !self.efforts.is_empty() {
    fields.push(
      ("efforts", Json::array(self.efforts.map(fn(e) { Json::string(e) }))),
    )
  }
  if !self.default_effort.is_empty() {
    fields.push(("default_effort", Json::string(self.default_effort)))
  }
  Json::object(Map::from_array(fields))
}

///|
#derive(Eq, @debug.Debug)
pub(all) struct AcpSessionCapabilities {
  session_id : String
  current_model_id : String
  models : Array[AcpModelOption]
  model_config_id : String
  effort_config_id : String
  efforts : Array[String]
  current_effort : String
  mode_config_id : String
  modes : Array[String]
  current_mode_id : String
}

///|
pub fn AcpSessionCapabilities::empty(
  session_id~ : String = "",
) -> AcpSessionCapabilities {
  {
    session_id,
    current_model_id: "",
    models: [],
    model_config_id: "",
    effort_config_id: "",
    efforts: [],
    current_effort: "",
    mode_config_id: "",
    modes: [],
    current_mode_id: "",
  }
}

///|
pub(all) struct AcpTurnResult {
  acp_session_id : String
  stop_reason : String
  assistant_text : String
  reasoning_text : String
  tool_calls : Array[AcpTurnToolRecord]
}

///|
/// Curated ACP agent templates offered in Settings -> ACP. None are enabled or
/// bound by default until explicitly added by the user.
pub fn builtin_acp_presets() -> Array[AcpAgentConfig] {
  [
    {
      id: "agy",
      name: "Antigravity (agy)",
      command: "agy",
      args: ["acp"],
      env: Map::from_array([]),
      auth_hint: "agy acp --login",
      enabled: true,
      preset: "agy",
    },
    {
      id: "claude-code",
      name: "Claude Code",
      command: "claude-code-acp",
      args: [],
      env: Map::from_array([]),
      auth_hint: "claude login",
      enabled: true,
      preset: "claude-code",
    },
    {
      id: "codex",
      name: "Codex",
      command: "codex-acp",
      args: [],
      env: Map::from_array([]),
      auth_hint: "codex login",
      enabled: true,
      preset: "codex",
    },
    {
      id: "opencode",
      name: "OpenCode",
      command: "opencode",
      args: ["acp"],
      env: Map::from_array([]),
      auth_hint: "opencode auth login",
      enabled: true,
      preset: "opencode",
    },
  ]
}
