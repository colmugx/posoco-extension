///|
/// ACP registry persistence (`acp.json`), non-invasive PATH availability probe
/// (never spawns the agent binary), and shared MCP server discovery/merging.

///|
fn sort_agent_configs(agents : Array[AcpAgentConfig]) -> Array[AcpAgentConfig] {
  let out = agents.copy()
  out.sort_by(fn(a, b) { a.id.compare(b.id) })
  out
}

///|
pub async fn load_acp_registry(
  fs : &@workspace.WorkspaceFs,
  path : String,
) -> Result[Array[AcpAgentConfig], String] noraise {
  let trimmed = path.trim().to_owned()
  if trimmed.is_empty() {
    return Ok([])
  }
  let raw = match @workspace.read_file_result(fs, trimmed) {
    Content(text) => text
    Missing => return Ok([])
    Failed(msg) => return Err(msg)
  }
  let parsed = @json.parse(raw) catch {
    err => return Err("parse acp.json: " + err.to_string())
  }
  let out : Array[AcpAgentConfig] = []
  let seen : Map[String, Bool] = Map::from_array([])
  match parsed {
    Json::Object(fields) =>
      match fields.get("agents") {
        Some(Json::Array(items)) =>
          for item in items {
            match AcpAgentConfig::from_json(item) {
              Some(cfg) if !seen.contains(cfg.id) => {
                seen[cfg.id] = true
                out.push(cfg)
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  Ok(sort_agent_configs(out))
}

///|
pub async fn save_acp_registry(
  fs : &@workspace.WorkspaceFs,
  path : String,
  agents : Array[AcpAgentConfig],
) -> Result[Array[AcpAgentConfig], String] noraise {
  let trimmed = path.trim().to_owned()
  if trimmed.is_empty() {
    return Err("acp_host: acp.json path is empty")
  }
  let cleaned : Array[AcpAgentConfig] = []
  let seen : Map[String, Bool] = Map::from_array([])
  for agent in agents {
    let id = normalize_agent_id(agent.id)
    if id.is_empty() {
      return Err("acp_host: agent id must not be empty")
    }
    let cmd = agent.command.trim().to_owned()
    if cmd.is_empty() {
      return Err("acp_host: agent '\{id}' command must not be empty")
    }
    if seen.contains(id) {
      continue
    }
    seen[id] = true
    let name = if agent.name.trim().is_empty() {
      id
    } else {
      agent.name.trim().to_owned()
    }
    cleaned.push({ ..agent, id, name, command: cmd, })
  }
  let sorted = sort_agent_configs(cleaned)
  let doc = Json::object(
    Map::from_array([("agents", Json::array(sorted.map(fn(a) { a.to_json() })))]),
  )
  let content = doc.stringify(indent=2) + "\n"
  match trimmed.rev_find("/") {
    Some(idx) if idx > 0 => {
      let dir = trimmed[:idx].to_owned()
      fs.mkdir(dir, recursive=true) catch {
        _ => ()
      }
    }
    _ => ()
  }
  fs.write_file_atomic(trimmed, content) catch {
    err => return Err("write acp.json: " + err.to_string())
  }
  Ok(sorted)
}

///|
pub fn enabled_acp_agents(
  agents : Array[AcpAgentConfig],
) -> Array[AcpAgentConfig] {
  agents.filter(fn(a) { a.enabled })
}

///|
/// Non-invasive local binary availability check via `PATH` filesystem lookup.
/// Strictly NEVER spawns or executes the configured ACP binary.
pub async fn probe_agent(
  fs : &@workspace.WorkspaceFs,
  cfg : AcpAgentConfig,
) -> AcpProbeStatus noraise {
  let id = normalize_agent_id(cfg.id)
  let target = cfg.command.trim().to_owned()
  if target.is_empty() {
    return {
      id,
      available: false,
      resolved_path: "",
      auth_hint: cfg.auth_hint,
      error: "command must not be empty",
    }
  }
  if target.contains("/") || target.contains("\\") {
    let exists = fs.exists(target) catch { _ => false }
    if exists {
      return {
        id,
        available: true,
        resolved_path: target,
        auth_hint: cfg.auth_hint,
        error: "",
      }
    }
    return {
      id,
      available: false,
      resolved_path: "",
      auth_hint: cfg.auth_hint,
      error: "command not found: " + target,
    }
  }
  let path_env = @env.get_env_var("PATH").unwrap_or("")
  let sep = if path_env.contains(";") && !path_env.contains(":") {
    ";"
  } else {
    ":"
  }
  for part in path_env.split(sep) {
    let dir = part.to_owned().trim().to_owned()
    if dir.is_empty() {
      continue
    }
    let candidate = if dir.has_suffix("/") {
      dir + target
    } else {
      dir + "/" + target
    }
    let exists = fs.exists(candidate) catch { _ => false }
    if exists {
      return {
        id,
        available: true,
        resolved_path: candidate,
        auth_hint: cfg.auth_hint,
        error: "",
      }
    }
  }
  {
    id,
    available: false,
    resolved_path: "",
    auth_hint: cfg.auth_hint,
    error: "executable file not found in PATH",
  }
}

///|
fn parse_mcp_entry(name : String, raw : Json) -> AcpMcpServerConfig? {
  let trimmed = name.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  let fields = match raw {
    Json::Object(m) => m
    _ => return None
  }
  if fields.get("disabled") == Some(Json::boolean(true)) {
    return None
  }
  let kind = match fields.get("type") {
    Some(Json::String(s)) => s.trim().to_owned().to_lower()
    _ => ""
  }
  let url = match fields.get("url") {
    Some(Json::String(s)) => s.trim().to_owned()
    _ => ""
  }
  let cmd = match fields.get("command") {
    Some(Json::String(s)) => s.trim().to_owned()
    _ => ""
  }
  if kind == "http" ||
    kind == "sse" ||
    (kind.is_empty() && !url.is_empty() && cmd.is_empty()) {
    if url.is_empty() {
      return None
    }
    let eff_kind = if kind.is_empty() { "http" } else { kind }
    let headers : Array[(String, String)] = []
    match fields.get("headers") {
      Some(Json::Object(hm)) => {
        for k, v in hm {
          match v {
            Json::String(sv) => headers.push((k, sv))
            _ => ()
          }
        }
        headers.sort_by(fn(a, b) { a.0.compare(b.0) })
      }
      _ => ()
    }
    return Some({
      kind: eff_kind,
      name: trimmed,
      command: "",
      args: [],
      env: [],
      url,
      headers,
    })
  }
  if cmd.is_empty() {
    return None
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
  let env : Array[(String, String)] = []
  match fields.get("env") {
    Some(Json::Object(em)) => {
      for k, v in em {
        match v {
          Json::String(sv) => env.push((k, sv))
          _ => ()
        }
      }
      env.sort_by(fn(a, b) { a.0.compare(b.0) })
    }
    _ => ()
  }
  Some({
    kind: "",
    name: trimmed,
    command: cmd,
    args,
    env,
    url: "",
    headers: [],
  })
}

///|
async fn read_mcp_file_entries(
  fs : &@workspace.WorkspaceFs,
  path : String,
  target : Map[String, Json],
) -> Unit noraise {
  let trimmed = path.trim().to_owned()
  if trimmed.is_empty() {
    return
  }
  let raw = match @workspace.read_file_result(fs, trimmed) {
    Content(text) => text
    _ => return
  }
  let parsed = @json.parse(raw) catch { _ => return }
  match parsed {
    Json::Object(fields) =>
      match fields.get("mcpServers") {
        Some(Json::Object(servers)) =>
          for name, entry in servers {
            target[name] = entry
          }
        _ => ()
      }
    _ => ()
  }
}

///|
/// Load enabled MCP servers from user `mcp.json` and `<cwd>/.mcp.json`
/// (workspace overrides user on name collision, disabled entries omitted).
pub async fn load_shared_mcp_servers(
  fs : &@workspace.WorkspaceFs,
  user_mcp_path : String,
  cwd : String,
) -> Array[AcpMcpServerConfig] noraise {
  let merged : Map[String, Json] = Map::from_array([])
  read_mcp_file_entries(fs, user_mcp_path, merged)
  let trimmed_cwd = cwd.trim().to_owned()
  if !trimmed_cwd.is_empty() {
    let ws_mcp = if trimmed_cwd.has_suffix("/") {
      trimmed_cwd + ".mcp.json"
    } else {
      trimmed_cwd + "/.mcp.json"
    }
    read_mcp_file_entries(fs, ws_mcp, merged)
  }
  let names : Array[String] = []
  for name, _ in merged {
    names.push(name)
  }
  names.sort_by(fn(a, b) { a.compare(b) })
  let out : Array[AcpMcpServerConfig] = []
  for name in names {
    match merged.get(name) {
      Some(entry) =>
        match parse_mcp_entry(name, entry) {
          Some(cfg) => out.push(cfg)
          None => ()
        }
      None => ()
    }
  }
  out
}

///|
/// Merge base shared MCP servers with extra injected servers (e.g., host
/// Orchestration HTTP MCP), deduplicating by server name (later overrides).
pub fn merge_mcp_servers(
  base : Array[AcpMcpServerConfig],
  extra : Array[AcpMcpServerConfig],
) -> Array[AcpMcpServerConfig] {
  let out : Array[AcpMcpServerConfig] = []
  let idx_by_name : Map[String, Int32] = Map::from_array([])
  let add_one = fn(cfg : AcpMcpServerConfig) {
    let key = cfg.name.trim().to_owned()
    if key.is_empty() {
      return
    }
    match idx_by_name.get(key) {
      Some(idx) => out[idx] = cfg
      None => {
        idx_by_name[key] = out.length()
        out.push(cfg)
      }
    }
  }
  for cfg in base {
    add_one(cfg)
  }
  for cfg in extra {
    add_one(cfg)
  }
  out
}
