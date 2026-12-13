///|
/// Bidirectional NDJSON JSON-RPC 2.0 ACP v1 client over native subprocess
/// stdio (`moonbitlang/core/async/process`) or an in-memory mock transport.
///
/// Advertises ZERO client tools (`fs.readTextFile=false`, `fs.writeTextFile=false`,
/// `terminal=false`) so external ACP agents keep their own native toolset intact
/// while still receiving shared MCP servers and host orchestration MCP endpoints.

///|
pub(all) struct AcpTransport {
  read_line : async () -> String? noraise
  write_line : async (String) -> Result[Unit, String] noraise
  close : () -> Unit
}

///|
pub(all) struct AcpClientCallbacks {
  on_update : (String, AcpSessionUpdate) -> Unit
  on_permission : async (AcpPermissionRequest) -> AcpPermissionOutcome noraise
}

///|
pub fn AcpClientCallbacks::default() -> AcpClientCallbacks {
  {
    on_update: fn(_, _) { () },
    on_permission: fn(_) -> AcpPermissionOutcome noraise {
      AcpPermissionOutcome::Cancelled
    },
  }
}

///|
pub struct AcpClient {
  agent_id : String
  priv transport : AcpTransport
  priv callbacks : AcpClientCallbacks
  priv mut next_id : Int64
  priv pending : Map[Int64, @fuwaroid.OneShot[Result[Json, String]]]
  priv mut closed : Bool
  priv mut reader_started : Bool
  priv mut initialized : Bool
  priv mut supports_load_session : Bool
}

///|
pub fn AcpClient::from_transport(
  agent_id : String,
  transport : AcpTransport,
  callbacks~ : AcpClientCallbacks = AcpClientCallbacks::default(),
) -> AcpClient {
  {
    agent_id,
    transport,
    callbacks,
    next_id: 0L,
    pending: Map::from_array([]),
    closed: false,
    reader_started: false,
    initialized: false,
    supports_load_session: false,
  }
}

///|
/// Spawn a native ACP agent subprocess (`command`, `args`, `cwd`, `extra_env`)
/// inside `group` with raw unbuffered stdin/stdout NDJSON pipes.
pub async fn AcpClient::spawn(
  group : @async.TaskGroup,
  cfg : AcpAgentConfig,
  cwd~ : String = "",
  callbacks~ : AcpClientCallbacks = AcpClientCallbacks::default(),
) -> Result[AcpClient, String] noraise {
  let cmd = cfg.command.trim().to_owned()
  if cmd.is_empty() {
    return Err("acp_host: agent command must not be empty")
  }
  let (child_stdin_end, child_stdin) = @process.write_to_process() catch {
    err => return Err("acp_host: stdin pipe failed: " + err.to_string())
  }
  let (child_stdout, child_stdout_end) = @process.read_from_process() catch {
    err => {
      child_stdin.close()
      return Err("acp_host: stdout pipe failed: " + err.to_string())
    }
  }
  defer child_stdin_end.close()
  defer child_stdout_end.close()
  let cwd_opt : StringView? = if cwd.trim().is_empty() {
    None
  } else {
    Some(cwd.trim().to_owned())
  }
  let extra_env_opt : Map[String, String]? = if cfg.env.is_empty() {
    None
  } else {
    Some(cfg.env)
  }
  let proc = @process.spawn(
    group,
    cmd,
    cfg.args,
    extra_env?=extra_env_opt,
    inherit_env=true,
    cwd?=cwd_opt,
    stdin=@process.ProcessInput::Shared(child_stdin_end),
    stdout=@process.ProcessOutput::Shared(child_stdout_end),
    stderr=@process.ProcessOutput::Stderr,
    no_wait=true,
  ) catch {
    err => {
      child_stdin.close()
      child_stdout.close()
      return Err("acp_host: spawn '\{cmd}' failed: " + err.to_string())
    }
  }

  let line_buf : Ref[String] = { val: "", }
  let transport : AcpTransport = {
    read_line: async fn() -> String? noraise {
      while true {
        match line_buf.val.find("\n") {
          Some(nl) => {
            let line = line_buf.val[:nl].to_owned().trim().to_owned()
            line_buf.val = line_buf.val[nl + 1:].to_owned()
            if !line.is_empty() {
              return Some(line)
            }
          }
          None => {
            let chunk = FixedArray::make(8192, b'\x00')
            let n = child_stdout.read_into(chunk.mut_view()) catch { _ => 0 }
            if n <= 0 {
              let rem = line_buf.val.trim().to_owned()
              line_buf.val = ""
              return if rem.is_empty() { None } else { Some(rem) }
            }
            let text = @utf8.decode_lossy(Bytes::from_array(chunk[:n]))
            line_buf.val = line_buf.val + text
          }
        }
      }
      None
    },
    write_line: async fn(line : String) -> Result[Unit, String] noraise {
      let bytes = @utf8.encode(line + "\n")
      child_stdin.write(bytes) catch {
        _ => return Err("acp_host: write failed")
      }
      Ok(())
    },
    close: fn() {
      child_stdin.close()
      child_stdout.close()
      proc.cancel()
    },
  }
  let client = AcpClient::from_transport(cfg.id, transport, callbacks~)
  client.start_reader(group)
  Ok(client)
}

///|
pub fn AcpClient::is_closed(self : AcpClient) -> Bool {
  self.closed
}

///|
pub fn AcpClient::close(self : AcpClient) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  (self.transport.close)()
  let waiters : Array[(Int64, @fuwaroid.OneShot[Result[Json, String]])] = []
  for id, gate in self.pending {
    waiters.push((id, gate))
  }
  self.pending.clear()
  for pair in waiters {
    ignore(pair.1.complete(Err("acp_host: transport closed")))
  }
}

///|
fn json_str(fields : Map[String, Json], key : String) -> String {
  match fields.get(key) {
    Some(Json::String(s)) => s
    _ => ""
  }
}

///|
fn json_int64(fields : Map[String, Json], key : String) -> Int64 {
  match fields.get(key) {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => 0L
  }
}

///|
fn parse_session_update(params : Json) -> (String, AcpSessionUpdate)? {
  let root = match params {
    Json::Object(m) => m
    _ => return None
  }
  let acp_sid = json_str(root, "sessionId")
  let u = match root.get("update") {
    Some(Json::Object(m)) => m
    _ => return None
  }
  let kind = json_str(u, "sessionUpdate")
  if kind.is_empty() {
    return None
  }
  let text = match u.get("content") {
    Some(Json::Object(cm)) => json_str(cm, "text")
    _ => ""
  }
  let locations = match u.get("locations") {
    Some(Json::Array(arr)) => arr
    _ => []
  }
  Some(
    (
      acp_sid,
      {
        kind,
        text,
        tool_call_id: json_str(u, "toolCallId"),
        title: json_str(u, "title"),
        tool_kind: json_str(u, "kind"),
        status: json_str(u, "status"),
        raw_input: u.get("rawInput"),
        raw_output: u.get("rawOutput"),
        locations,
        current_mode_id: json_str(u, "currentModeId"),
        used_tokens: json_int64(u, "used"),
        window_size: json_int64(u, "size"),
      },
    ),
  )
}

///|
fn parse_permission_request(params : Json) -> AcpPermissionRequest? {
  let root = match params {
    Json::Object(m) => m
    _ => return None
  }
  let acp_session_id = json_str(root, "sessionId")
  let (tool_call_id, title, kind) = match root.get("toolCall") {
    Some(Json::Object(tc)) =>
      (json_str(tc, "toolCallId"), json_str(tc, "title"), json_str(tc, "kind"))
    _ => ("", "", "")
  }
  let options : Array[AcpPermissionOption] = []
  match root.get("options") {
    Some(Json::Array(arr)) =>
      for item in arr {
        match item {
          Json::Object(om) =>
            options.push({
              option_id: json_str(om, "optionId"),
              name: json_str(om, "name"),
              kind: json_str(om, "kind"),
            })
          _ => ()
        }
      }
    _ => ()
  }
  Some({ acp_session_id, tool_call_id, title, kind, options, })
}

///|
pub fn AcpClient::start_reader(
  self : AcpClient,
  group : @async.TaskGroup,
) -> Unit {
  if self.reader_started {
    return
  }
  self.reader_started = true
  group.spawn_bg(no_wait=true, async fn() {
    while !self.closed {
      let line = match (self.transport.read_line)() {
        Some(l) => l
        None => break
      }
      let msg = @json.parse(line) catch { _ => continue }
      let fields = match msg {
        Json::Object(m) => m
        _ => continue
      }
      let method_name = json_str(fields, "method")
      let has_id = fields.contains("id")
      if !method_name.is_empty() && !has_id {
        // Incoming notification (e.g. `session/update`).
        if method_name == "session/update" {
          match fields.get("params") {
            Some(params) =>
              match parse_session_update(params) {
                Some((acp_sid, upd)) => (self.callbacks.on_update)(acp_sid, upd)
                None => ()
              }
            None => ()
          }
        }
        continue
      }
      if !method_name.is_empty() && has_id {
        // Incoming reverse request from agent (e.g. `session/request_permission`).
        let req_id = fields.get("id").unwrap_or(Json::null())
        let params = fields.get("params").unwrap_or(Json::null())
        group.spawn_bg(no_wait=true, async fn() {
          let reply : Json = if method_name == "session/request_permission" {
            match parse_permission_request(params) {
              Some(req) => {
                let outcome = (self.callbacks.on_permission)(req)
                let outcome_json = match outcome {
                  AcpPermissionOutcome::Selected(opt_id) =>
                    Json::object(
                      Map::from_array([
                        ("outcome", Json::string("selected")),
                        ("optionId", Json::string(opt_id)),
                      ]),
                    )
                  AcpPermissionOutcome::Cancelled =>
                    Json::object(
                      Map::from_array([("outcome", Json::string("cancelled"))]),
                    )
                }
                Json::object(
                  Map::from_array([
                    ("jsonrpc", Json::string("2.0")),
                    ("id", req_id),
                    (
                      "result",
                      Json::object(Map::from_array([("outcome", outcome_json)])),
                    ),
                  ]),
                )
              }
              None =>
                Json::object(
                  Map::from_array([
                    ("jsonrpc", Json::string("2.0")),
                    ("id", req_id),
                    (
                      "error",
                      Json::object(
                        Map::from_array([
                          ("code", Json::number(-32602.0)),
                          ("message", Json::string("invalid permission params")),
                        ]),
                      ),
                    ),
                  ]),
                )
            }
          } else {
            // Never expose host fs/terminal tools to external ACP agents.
            Json::object(
              Map::from_array([
                ("jsonrpc", Json::string("2.0")),
                ("id", req_id),
                (
                  "error",
                  Json::object(
                    Map::from_array([
                      ("code", Json::number(-32601.0)),
                      (
                        "message",
                        Json::string("method not supported: " + method_name),
                      ),
                    ]),
                  ),
                ),
              ]),
            )
          }
          ignore((self.transport.write_line)(reply.stringify()))
        })
        continue
      }
      if has_id {
        // Response to an outbound request from this client.
        let id_num : Int64? = match fields.get("id") {
          Some(Json::Number(n, ..)) => Some(n.to_int64())
          _ => None
        }
        match id_num {
          Some(rid) =>
            match self.pending.get(rid) {
              Some(gate) => {
                self.pending.remove(rid)
                match fields.get("error") {
                  Some(Json::Object(em)) => {
                    let msg = json_str(em, "message")
                    ignore(
                      gate.complete(
                        Err(if msg.is_empty() { "acp rpc error" } else { msg }),
                      ),
                    )
                  }
                  _ => {
                    let res = fields.get("result").unwrap_or(Json::null())
                    ignore(gate.complete(Ok(res)))
                  }
                }
              }
              None => ()
            }
          None => ()
        }
      }
    }
    self.close()
  })
}

///|
async fn AcpClient::call(
  self : AcpClient,
  method_name : String,
  params : Json,
) -> Result[Json, String] noraise {
  if self.closed {
    return Err("acp_host: transport closed")
  }
  self.next_id += 1L
  let rid = self.next_id
  let gate : @fuwaroid.OneShot[Result[Json, String]] = @fuwaroid.OneShot::OneShot()
  self.pending[rid] = gate
  let req = Json::object(
    Map::from_array([
      ("jsonrpc", Json::string("2.0")),
      ("id", Json::number(rid.to_double())),
      ("method", Json::string(method_name)),
      ("params", params),
    ]),
  )
  match (self.transport.write_line)(req.stringify()) {
    Err(err) => {
      self.pending.remove(rid)
      return Err(err)
    }
    Ok(_) => ()
  }
  let res : Result[Json, String] = gate.wait() catch {
    err => Err("acp_host: call aborted: " + err.to_string())
  }
  self.pending.remove(rid)
  res
}

///|
async fn AcpClient::notify(
  self : AcpClient,
  method_name : String,
  params : Json,
) -> Result[Unit, String] noraise {
  if self.closed {
    return Err("acp_host: transport closed")
  }
  let notif = Json::object(
    Map::from_array([
      ("jsonrpc", Json::string("2.0")),
      ("method", Json::string(method_name)),
      ("params", params),
    ]),
  )
  (self.transport.write_line)(notif.stringify())
}

///|
/// ACP v1 `initialize`: explicitly declares ZERO client-hosted fs/terminal
/// tools so external ACP agents (`agy`, etc.) stay on their native toolset.
pub async fn AcpClient::initialize(
  self : AcpClient,
  client_name~ : String = "scena",
  client_version~ : String = "0.1.0",
) -> Result[Json, String] noraise {
  if self.initialized {
    return Ok(Json::object(Map::from_array([])))
  }
  let params = Json::object(
    Map::from_array([
      ("protocolVersion", Json::number(ACP_PROTOCOL_VERSION.to_double())),
      (
        "clientCapabilities",
        Json::object(
          Map::from_array([
            (
              "fs",
              Json::object(
                Map::from_array([
                  ("readTextFile", Json::boolean(false)),
                  ("writeTextFile", Json::boolean(false)),
                ]),
              ),
            ),
            ("terminal", Json::boolean(false)),
          ]),
        ),
      ),
      (
        "clientInfo",
        Json::object(
          Map::from_array([
            ("name", Json::string(client_name)),
            ("version", Json::string(client_version)),
          ]),
        ),
      ),
    ]),
  )
  match self.call("initialize", params) {
    Err(err) => Err(err)
    Ok(res) => {
      self.initialized = true
      match res {
        Json::Object(fields) =>
          match fields.get("agentCapabilities") {
            Some(Json::Object(caps)) =>
              self.supports_load_session = caps.get("loadSession") ==
                Some(Json::boolean(true))
            _ => ()
          }
        _ => ()
      }
      Ok(res)
    }
  }
}

///|
fn parse_config_select_options(
  raw_opts : Json,
  group_prefix : String,
  out : Array[(String, String, String, String)],
) -> Unit {
  match raw_opts {
    Json::Array(items) =>
      for item in items {
        match item {
          Json::Object(om) =>
            match om.get("options") {
              Some(nested) => {
                let grp_name = {
                  let n = json_str(om, "name")
                  if !n.is_empty() {
                    n
                  } else {
                    json_str(om, "group")
                  }
                }
                parse_config_select_options(nested, grp_name, out)
              }
              None => {
                let val = json_str(om, "value")
                if !val.is_empty() {
                  let name = {
                    let n = json_str(om, "name")
                    if !n.is_empty() {
                      n
                    } else {
                      val
                    }
                  }
                  let desc = json_str(om, "description")
                  out.push((val, name, desc, group_prefix))
                }
              }
            }
          _ => ()
        }
      }
    _ => ()
  }
}

///|
/// Parse ACP v1 `session/new` capabilities: supports both stable
/// `configOptions` (`category: "model"` / `"thought_level"`, flat or grouped)
/// and legacy `models.availableModels`.
pub fn parse_session_new_capabilities(
  fields : Map[String, Json],
) -> AcpSessionCapabilities {
  let session_id = json_str(fields, "sessionId")
  let mut current_model_id = ""
  let mut model_config_id = ""
  let mut effort_config_id = ""
  let mut current_effort = ""
  let efforts : Array[String] = []
  let models : Array[AcpModelOption] = []
  match fields.get("configOptions") {
    Some(Json::Array(opts)) =>
      for item in opts {
        match item {
          Json::Object(cm) => {
            let cid = json_str(cm, "id")
            let cat = json_str(cm, "category").to_lower()
            let cur_val = json_str(cm, "currentValue")
            let is_model = cat == "model" || cid.to_lower() == "model"
            let is_effort = cat == "thought_level" ||
              cid.to_lower() == "effort" ||
              cid.to_lower() == "reasoning_effort" ||
              cid.to_lower() == "thought_level"
            if is_model {
              model_config_id = if cid.is_empty() { "model" } else { cid }
              if !cur_val.is_empty() {
                current_model_id = cur_val
              }
              match cm.get("options") {
                Some(raw_opts) => {
                  let parsed : Array[(String, String, String, String)] = []
                  parse_config_select_options(raw_opts, "", parsed)
                  for entry in parsed {
                    models.push({
                      id: entry.0,
                      name: entry.1,
                      description: entry.2,
                      group: entry.3,
                      efforts: [],
                      default_effort: "",
                    })
                  }
                }
                None => ()
              }
            } else if is_effort {
              effort_config_id = if cid.is_empty() { "effort" } else { cid }
              if !cur_val.is_empty() {
                current_effort = cur_val
              }
              match cm.get("options") {
                Some(raw_opts) => {
                  let parsed : Array[(String, String, String, String)] = []
                  parse_config_select_options(raw_opts, "", parsed)
                  for entry in parsed {
                    efforts.push(entry.0)
                  }
                }
                None => ()
              }
            }
          }
          _ => ()
        }
      }
    _ => ()
  }
  // Legacy / unstable ACP `models: { currentModelId, availableModels }` fallback.
  if models.is_empty() {
    match fields.get("models") {
      Some(Json::Object(mm)) => {
        let cur = json_str(mm, "currentModelId")
        if !cur.is_empty() {
          current_model_id = cur
        }
        match mm.get("availableModels") {
          Some(Json::Array(arr)) =>
            for item in arr {
              match item {
                Json::Object(mo) => {
                  let mid = {
                    let v = json_str(mo, "modelId")
                    if !v.is_empty() {
                      v
                    } else {
                      json_str(mo, "id")
                    }
                  }
                  if !mid.is_empty() {
                    let name = {
                      let n = json_str(mo, "name")
                      if !n.is_empty() {
                        n
                      } else {
                        mid
                      }
                    }
                    let desc = json_str(mo, "description")
                    models.push({
                      id: mid,
                      name,
                      description: desc,
                      group: "",
                      efforts: [],
                      default_effort: "",
                    })
                  }
                }
                _ => ()
              }
            }
          _ => ()
        }
      }
      _ => ()
    }
  }
  if !efforts.is_empty() {
    for i = 0; i < models.length(); i = i + 1 {
      let m = models[i]
      if m.efforts.is_empty() {
        models[i] = { ..m, efforts, default_effort: current_effort, }
      }
    }
  }
  {
    session_id,
    current_model_id,
    models,
    model_config_id,
    effort_config_id,
    efforts,
    current_effort,
  }
}

///|
pub async fn AcpClient::new_session_detailed(
  self : AcpClient,
  cwd : String,
  mcp_servers~ : Array[AcpMcpServerConfig] = [],
) -> Result[AcpSessionCapabilities, String] noraise {
  let params = Json::object(
    Map::from_array([
      ("cwd", Json::string(cwd)),
      ("mcpServers", Json::array(mcp_servers.map(fn(m) { m.to_wire_json() }))),
    ]),
  )
  match self.call("session/new", params) {
    Err(err) => Err(err)
    Ok(Json::Object(fields)) => {
      let caps = parse_session_new_capabilities(fields)
      if caps.session_id.is_empty() {
        Err("acp_host: session/new returned empty sessionId")
      } else {
        Ok(caps)
      }
    }
    Ok(_) => Err("acp_host: session/new returned unexpected response")
  }
}

///|
pub async fn AcpClient::new_session(
  self : AcpClient,
  cwd : String,
  mcp_servers~ : Array[AcpMcpServerConfig] = [],
) -> Result[String, String] noraise {
  match self.new_session_detailed(cwd, mcp_servers~) {
    Ok(caps) => Ok(caps.session_id)
    Err(err) => Err(err)
  }
}

///|
pub async fn AcpClient::resume_session(
  self : AcpClient,
  acp_session_id : String,
  cwd : String,
  mcp_servers~ : Array[AcpMcpServerConfig] = [],
) -> Result[String, String] noraise {
  let params = Json::object(
    Map::from_array([
      ("sessionId", Json::string(acp_session_id)),
      ("cwd", Json::string(cwd)),
      ("mcpServers", Json::array(mcp_servers.map(fn(m) { m.to_wire_json() }))),
    ]),
  )
  match self.call("session/resume", params) {
    Ok(Json::Object(fields)) => {
      let sid = json_str(fields, "sessionId")
      Ok(if sid.is_empty() { acp_session_id } else { sid })
    }
    Ok(_) => Ok(acp_session_id)
    Err(err) =>
      if self.supports_load_session {
        match self.call("session/load", params) {
          Ok(_) => Ok(acp_session_id)
          Err(_) => Err(err)
        }
      } else {
        Err(err)
      }
  }
}

///|
pub async fn AcpClient::set_config_option(
  self : AcpClient,
  acp_session_id : String,
  config_id : String,
  value : String,
) -> Result[Unit, String] noraise {
  if config_id.trim().is_empty() || value.trim().is_empty() {
    return Ok(())
  }
  let params = Json::object(
    Map::from_array([
      ("sessionId", Json::string(acp_session_id)),
      ("configId", Json::string(config_id.trim().to_owned())),
      ("value", Json::string(value.trim().to_owned())),
    ]),
  )
  match self.call("session/set_config_option", params) {
    Ok(_) => Ok(())
    Err(err) => Err(err)
  }
}

///|
/// Select a model on an ACP session using either `session/set_config_option`
/// (stable ACP v1) or `session/set_model` (legacy/unstable ACP), falling back
/// cleanly between the two when an agent only implements one.
pub async fn AcpClient::set_model(
  self : AcpClient,
  acp_session_id : String,
  model_id : String,
  model_config_id~ : String = "",
) -> Result[Unit, String] noraise {
  let trimmed = model_id.trim().to_owned()
  if trimmed.is_empty() {
    return Ok(())
  }
  if !model_config_id.trim().is_empty() {
    match
      self.set_config_option(
        acp_session_id,
        model_config_id.trim().to_owned(),
        trimmed,
      ) {
      Ok(_) => return Ok(())
      Err(_) => ()
    }
    let params = Json::object(
      Map::from_array([
        ("sessionId", Json::string(acp_session_id)),
        ("modelId", Json::string(trimmed)),
      ]),
    )
    match self.call("session/set_model", params) {
      Ok(_) => Ok(())
      Err(err) => Err(err)
    }
  } else {
    let params = Json::object(
      Map::from_array([
        ("sessionId", Json::string(acp_session_id)),
        ("modelId", Json::string(trimmed)),
      ]),
    )
    match self.call("session/set_model", params) {
      Ok(_) => Ok(())
      Err(_) => self.set_config_option(acp_session_id, "model", trimmed)
    }
  }
}

///|
pub async fn AcpClient::set_effort(
  self : AcpClient,
  acp_session_id : String,
  effort : String,
  effort_config_id~ : String = "effort",
) -> Result[Unit, String] noraise {
  let trimmed = effort.trim().to_owned()
  if trimmed.is_empty() {
    return Ok(())
  }
  let cid = if effort_config_id.trim().is_empty() {
    "effort"
  } else {
    effort_config_id.trim().to_owned()
  }
  self.set_config_option(acp_session_id, cid, trimmed)
}

///|
pub async fn AcpClient::set_mode(
  self : AcpClient,
  acp_session_id : String,
  mode_id : String,
) -> Result[Unit, String] noraise {
  if mode_id.trim().is_empty() || mode_id == "default" {
    return Ok(())
  }
  let params = Json::object(
    Map::from_array([
      ("sessionId", Json::string(acp_session_id)),
      ("modeId", Json::string(mode_id)),
    ]),
  )
  match self.call("session/set_mode", params) {
    Ok(_) => Ok(())
    Err(err) => Err(err)
  }
}

///|
pub async fn AcpClient::prompt(
  self : AcpClient,
  acp_session_id : String,
  prompt_text : String,
) -> Result[String, String] noraise {
  let params = Json::object(
    Map::from_array([
      ("sessionId", Json::string(acp_session_id)),
      (
        "prompt",
        Json::array([
          Json::object(
            Map::from_array([
              ("type", Json::string("text")),
              ("text", Json::string(prompt_text)),
            ]),
          ),
        ]),
      ),
    ]),
  )
  match self.call("session/prompt", params) {
    Err(err) => Err(err)
    Ok(Json::Object(fields)) => {
      let reason = json_str(fields, "stopReason")
      Ok(if reason.is_empty() { "end_turn" } else { reason })
    }
    Ok(_) => Ok("end_turn")
  }
}

///|
pub async fn AcpClient::cancel(
  self : AcpClient,
  acp_session_id : String,
) -> Result[Unit, String] noraise {
  self.notify(
    "session/cancel",
    Json::object(Map::from_array([("sessionId", Json::string(acp_session_id))])),
  )
}
