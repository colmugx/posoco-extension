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
  priv mut callbacks : AcpClientCallbacks
  priv mut next_id : Int64
  priv pending : Map[Int64, @fuwaroid.OneShot[Result[Json, String]]]
  priv mut closed : Bool
  priv mut reader_started : Bool
  priv mut reader_task : @async.Task[Unit]?
  priv on_reader_exit : () -> Unit
  priv mut initialized : Bool
  priv mut supports_load_session : Bool
  priv mut capabilities : AcpSessionCapabilities
  priv mut has_dynamic_config : Bool
}

///|
fn AcpClient::from_transport_with_cleanup(
  agent_id : String,
  transport : AcpTransport,
  callbacks~ : AcpClientCallbacks = AcpClientCallbacks::default(),
  on_reader_exit~ : () -> Unit = fn() { () },
) -> AcpClient {
  {
    agent_id,
    transport,
    callbacks,
    next_id: 0L,
    pending: Map::from_array([]),
    closed: false,
    reader_started: false,
    reader_task: None,
    on_reader_exit,
    initialized: false,
    supports_load_session: false,
    capabilities: AcpSessionCapabilities::empty(),
    has_dynamic_config: false,
  }
}

///|
pub fn AcpClient::from_transport(
  agent_id : String,
  transport : AcpTransport,
  callbacks~ : AcpClientCallbacks = AcpClientCallbacks::default(),
) -> AcpClient {
  AcpClient::from_transport_with_cleanup(agent_id, transport, callbacks~)
}

///|
pub fn AcpClient::set_callbacks(
  self : AcpClient,
  callbacks : AcpClientCallbacks,
) -> Unit {
  self.callbacks = callbacks
}

///|
pub fn AcpClient::capabilities(self : AcpClient) -> AcpSessionCapabilities {
  self.capabilities
}

///|
pub fn AcpClient::seed_capabilities(
  self : AcpClient,
  caps : AcpSessionCapabilities,
) -> Unit {
  let prev = self.capabilities
  self.capabilities = {
    session_id: if !prev.session_id.is_empty() {
      prev.session_id
    } else {
      caps.session_id
    },
    current_model_id: if !prev.current_model_id.is_empty() {
      prev.current_model_id
    } else {
      caps.current_model_id
    },
    models: if !prev.models.is_empty() {
      prev.models
    } else {
      caps.models
    },
    model_config_id: if !prev.model_config_id.is_empty() {
      prev.model_config_id
    } else {
      caps.model_config_id
    },
    effort_config_id: if !prev.effort_config_id.is_empty() {
      prev.effort_config_id
    } else {
      caps.effort_config_id
    },
    efforts: if !prev.efforts.is_empty() {
      prev.efforts
    } else {
      caps.efforts
    },
    current_effort: if !prev.current_effort.is_empty() {
      prev.current_effort
    } else {
      caps.current_effort
    },
    mode_config_id: if !prev.mode_config_id.is_empty() {
      prev.mode_config_id
    } else {
      caps.mode_config_id
    },
    modes: if !prev.modes.is_empty() {
      prev.modes
    } else {
      caps.modes
    },
    current_mode_id: if !prev.current_mode_id.is_empty() {
      prev.current_mode_id
    } else {
      caps.current_mode_id
    },
  }
}

///|
fn AcpClient::apply_config_update(
  self : AcpClient,
  next : AcpSessionCapabilities,
  has_config_options : Bool,
) -> Unit {
  let prev = self.capabilities
  let session_id = if !next.session_id.is_empty() {
    next.session_id
  } else {
    prev.session_id
  }
  let models = if !next.models.is_empty() { next.models } else { prev.models }
  let model_config_id = if !next.model_config_id.is_empty() {
    next.model_config_id
  } else {
    prev.model_config_id
  }
  let current_model_id = if !next.current_model_id.is_empty() {
    next.current_model_id
  } else {
    prev.current_model_id
  }
  let mode_config_id = if !next.mode_config_id.is_empty() {
    next.mode_config_id
  } else {
    prev.mode_config_id
  }
  let modes = if !next.modes.is_empty() { next.modes } else { prev.modes }
  let current_mode_id = if !next.current_mode_id.is_empty() {
    next.current_mode_id
  } else {
    prev.current_mode_id
  }
  // When the agent sends an explicit `configOptions` array (e.g., switching to
  // Orchestrator which omits `thought_level`), honor the absence of effort.
  let (effort_config_id, efforts, current_effort) = if has_config_options {
    self.has_dynamic_config = true
    (next.effort_config_id, next.efforts, next.current_effort)
  } else {
    (
      if !next.effort_config_id.is_empty() {
        next.effort_config_id
      } else {
        prev.effort_config_id
      },
      if !next.efforts.is_empty() {
        next.efforts
      } else {
        prev.efforts
      },
      if !next.current_effort.is_empty() {
        next.current_effort
      } else {
        prev.current_effort
      },
    )
  }
  self.capabilities = {
    session_id,
    current_model_id,
    models,
    model_config_id,
    effort_config_id,
    efforts,
    current_effort,
    mode_config_id,
    modes,
    current_mode_id,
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
    no_console_window=true,
    cancel_handler=@process.graceful_cancel(timeout=500),
    no_wait=true,
  ) catch {
    err => {
      child_stdin.close()
      child_stdout.close()
      return Err("acp_host: spawn '\{cmd}' failed: " + err.to_string())
    }
  }

  // Buffer raw bytes until newline (`0x0A`) before UTF-8 decoding so
  // multi-byte UTF-8 sequences (e.g. CJK characters) split across 8KB pipe
  // reads never corrupt NDJSON frames.
  let closing = Ref(false)
  let stdin_writing = Ref(false)
  let stdin_close_pending = Ref(false)
  let stdin_closed = Ref(false)
  let stdout_closed = Ref(false)
  let close_stdin_now = fn() {
    if !stdin_closed.val {
      stdin_closed.val = true
      child_stdin.close()
    }
  }
  let close_stdout_now = fn() {
    if !stdout_closed.val {
      stdout_closed.val = true
      child_stdout.close()
    }
  }
  let byte_buf : Array[Byte] = []
  let transport : AcpTransport = {
    read_line: async fn() -> String? noraise {
      while true {
        let mut nl : Int32 = -1
        for i = 0; i < byte_buf.length(); i = i + 1 {
          if byte_buf[i] == b'\n' {
            nl = i
            break
          }
        }
        if nl >= 0 {
          let end_idx = if nl > 0 && byte_buf[nl - 1] == b'\r' {
            nl - 1
          } else {
            nl
          }
          let line_bytes = Bytes::makei(end_idx, fn(i) { byte_buf[i] })
          let rem_len = byte_buf.length() - (nl + 1)
          let rest : Array[Byte] = Array::makei(rem_len, fn(i) {
            byte_buf[nl + 1 + i]
          })
          byte_buf.clear()
          for b in rest {
            byte_buf.push(b)
          }
          let line = @utf8.decode_lossy(line_bytes).trim().to_owned()
          if !line.is_empty() {
            return Some(line)
          }
          continue
        }
        let chunk = FixedArray::make(8192, b'\x00')
        let n = child_stdout.read_into(chunk.mut_view()) catch { _ => 0 }
        if n <= 0 {
          if closing.val || byte_buf.is_empty() {
            return None
          }
          let rem_bytes = Bytes::makei(byte_buf.length(), fn(i) { byte_buf[i] })
          byte_buf.clear()
          let rem = @utf8.decode_lossy(rem_bytes).trim().to_owned()
          return if rem.is_empty() { None } else { Some(rem) }
        }
        for i = 0; i < n; i = i + 1 {
          byte_buf.push(chunk[i])
        }
      }
      None
    },
    write_line: async fn(line : String) -> Result[Unit, String] noraise {
      if closing.val || stdin_closed.val || stdin_close_pending.val {
        return Err("acp_host: transport closed")
      }
      stdin_writing.val = true
      defer {
        stdin_writing.val = false
        if stdin_close_pending.val {
          close_stdin_now()
        }
      }
      let bytes = @utf8.encode(line + "\n")
      child_stdin.write(bytes) catch {
        _ => return Err("acp_host: write failed")
      }
      Ok(())
    },
    close: fn() {
      closing.val = true
      if stdin_writing.val {
        stdin_close_pending.val = true
      } else {
        close_stdin_now()
      }
      proc.cancel()
    },
  }
  let client = AcpClient::from_transport_with_cleanup(
    cfg.id,
    transport,
    callbacks~,
    on_reader_exit=close_stdout_now,
  )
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
  match self.reader_task {
    Some(task) => task.cancel()
    None => ()
  }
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
  let plan_entries : Array[AcpPlanEntry] = []
  if kind == "plan" {
    match u.get("entries") {
      Some(Json::Array(arr)) =>
        for item in arr {
          match item {
            Json::Object(em) => {
              let content = json_str(em, "content").trim().to_owned()
              if !content.is_empty() {
                plan_entries.push({
                  content,
                  priority: json_str(em, "priority"),
                  status: json_str(em, "status"),
                })
              }
            }
            _ => ()
          }
        }
      _ => ()
    }
  }
  let config_options : AcpSessionCapabilities? = if kind ==
    "config_option_update" {
    Some(parse_session_new_capabilities(u))
  } else {
    None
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
        plan_entries,
        config_options,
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
  let task = group.spawn(no_wait=true, allow_failure=true, async fn() {
    defer {
      self.reader_task = None
      (self.on_reader_exit)()
    }
    while !self.closed {
      let line = match (self.transport.read_line)() {
        Some(l) => l
        None => break
      }
      if self.closed {
        break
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
                Some((acp_sid, upd)) => {
                  match upd.config_options {
                    Some(next_caps) => self.apply_config_update(next_caps, true)
                    None =>
                      if upd.kind == "current_mode_update" &&
                        !upd.current_mode_id.is_empty() {
                        self.capabilities = {
                          ..self.capabilities,
                          current_mode_id: upd.current_mode_id,
                        }
                      }
                  }
                  (self.callbacks.on_update)(acp_sid, upd)
                }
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
    self.reader_task = None
    self.close()
  })
  self.reader_task = Some(task)
  if self.closed {
    task.cancel()
  }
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
fn push_unique_str(out : Array[String], val : String) -> Unit {
  let clean = val.trim().to_owned()
  if clean.is_empty() {
    return
  }
  for existing in out {
    if existing.to_lower() == clean.to_lower() {
      return
    }
  }
  out.push(clean)
}

///|
/// Parse ACP v1 `session/new` (or `config_option_update`) capabilities:
/// supports both stable `configOptions` (`category: "model"` / `"thought_level"`
/// / `"mode"`, flat or grouped) and legacy `models.availableModels` / `modes`.
///
/// When both `configOptions` models (base IDs) and `models.availableModels`
/// (per-effort variant IDs such as `<base>-low`, `<base>-high`, `<base>-xhigh`)
/// are present, derives each model's exact supported efforts so models without
/// effort variants (such as Orchestrator) expose `efforts = []`.
pub fn parse_session_new_capabilities(
  fields : Map[String, Json],
) -> AcpSessionCapabilities {
  let session_id = json_str(fields, "sessionId")
  let mut current_model_id = ""
  let mut model_config_id = ""
  let mut effort_config_id = ""
  let mut current_effort = ""
  let mut mode_config_id = ""
  let mut current_mode_id = ""
  let efforts : Array[String] = []
  let modes : Array[String] = []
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
            let is_mode = cat == "mode" || cid.to_lower() == "mode"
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
                    push_unique_str(efforts, entry.0)
                  }
                }
                None => ()
              }
            } else if is_mode {
              mode_config_id = if cid.is_empty() { "mode" } else { cid }
              if !cur_val.is_empty() {
                current_mode_id = cur_val
              }
              match cm.get("options") {
                Some(raw_opts) => {
                  let parsed : Array[(String, String, String, String)] = []
                  parse_config_select_options(raw_opts, "", parsed)
                  for entry in parsed {
                    push_unique_str(modes, entry.0)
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
  // Parse `modes: { currentModeId, availableModes }`.
  match fields.get("modes") {
    Some(Json::Object(mm)) => {
      let cur = json_str(mm, "currentModeId")
      if current_mode_id.is_empty() && !cur.is_empty() {
        current_mode_id = cur
      }
      match mm.get("availableModes") {
        Some(Json::Array(arr)) =>
          for item in arr {
            match item {
              Json::Object(mo) => push_unique_str(modes, json_str(mo, "id"))
              _ => ()
            }
          }
        _ => ()
      }
    }
    _ => ()
  }
  // Collect legacy / unstable ACP `models.availableModels` both as fallback and
  // as per-model effort variant inventory when paired with `configOptions`.
  let avail_ids : Map[String, Bool] = Map::from_array([])
  let legacy_models : Array[AcpModelOption] = []
  let mut legacy_current_model = ""
  match fields.get("models") {
    Some(Json::Object(mm)) => {
      legacy_current_model = json_str(mm, "currentModelId")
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
                  avail_ids[mid.to_lower()] = true
                  let name = {
                    let n = json_str(mo, "name")
                    if !n.is_empty() {
                      n
                    } else {
                      mid
                    }
                  }
                  let desc = json_str(mo, "description")
                  legacy_models.push({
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
  if models.is_empty() {
    if current_model_id.is_empty() && !legacy_current_model.is_empty() {
      current_model_id = legacy_current_model
    }
    for m in legacy_models {
      models.push(m)
    }
  }
  // When `configOptions` provided base model IDs and `availableModels` also
  // enumerates `<base>-<effort>` variants, assign each model its exact
  // supported efforts instead of blindly broadcasting the initial model's
  // effort list onto effort-less models like Orchestrator.
  if !efforts.is_empty() && !models.is_empty() {
    let candidate_efforts : Array[String] = []
    for e in efforts {
      push_unique_str(candidate_efforts, e)
    }
    for
      std_e in [
        "off", "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra",
      ] {
      push_unique_str(candidate_efforts, std_e)
    }
    let mut saw_variant_matrix = false
    let per_model_efforts : Array[Array[String]] = []
    for m in models {
      let base_low = m.id.to_lower()
      let found : Array[String] = []
      for e in candidate_efforts {
        if avail_ids.contains(base_low + "-" + e.to_lower()) {
          found.push(e)
        }
      }
      if !found.is_empty() {
        saw_variant_matrix = true
      }
      per_model_efforts.push(found)
    }
    for i = 0; i < models.length(); i = i + 1 {
      let m = models[i]
      if m.efforts.is_empty() {
        let model_effs = if saw_variant_matrix {
          per_model_efforts[i]
        } else {
          efforts
        }
        let def_eff = if model_effs.is_empty() {
          ""
        } else if !current_effort.is_empty() &&
          model_effs.any(fn(e) { e.to_lower() == current_effort.to_lower() }) {
          current_effort
        } else {
          model_effs[model_effs.length() / 2]
        }
        models[i] = { ..m, efforts: model_effs, default_effort: def_eff, }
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
    mode_config_id,
    modes,
    current_mode_id,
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
        self.apply_config_update(caps, fields.contains("configOptions"))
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
      let caps = parse_session_new_capabilities(fields)
      self.apply_config_update(caps, fields.contains("configOptions"))
      let sid = json_str(fields, "sessionId")
      Ok(if sid.is_empty() { acp_session_id } else { sid })
    }
    Ok(_) => Ok(acp_session_id)
    Err(err) =>
      if self.supports_load_session {
        match self.call("session/load", params) {
          Ok(Json::Object(fields)) => {
            let caps = parse_session_new_capabilities(fields)
            self.apply_config_update(caps, fields.contains("configOptions"))
            Ok(acp_session_id)
          }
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
    Ok(Json::Object(fields)) => {
      if fields.contains("configOptions") {
        let caps = parse_session_new_capabilities(fields)
        self.apply_config_update(caps, true)
      }
      Ok(())
    }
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
  let resolved_cid = if !model_config_id.trim().is_empty() {
    model_config_id.trim().to_owned()
  } else {
    self.capabilities.model_config_id.trim().to_owned()
  }
  if !resolved_cid.is_empty() {
    match self.set_config_option(acp_session_id, resolved_cid, trimmed) {
      Ok(_) => {
        self.capabilities = { ..self.capabilities, current_model_id: trimmed, }
        return Ok(())
      }
      Err(_) => ()
    }
    let params = Json::object(
      Map::from_array([
        ("sessionId", Json::string(acp_session_id)),
        ("modelId", Json::string(trimmed)),
      ]),
    )
    match self.call("session/set_model", params) {
      Ok(_) => {
        self.capabilities = { ..self.capabilities, current_model_id: trimmed, }
        Ok(())
      }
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
      Ok(_) => {
        self.capabilities = { ..self.capabilities, current_model_id: trimmed, }
        Ok(())
      }
      Err(_) =>
        match self.set_config_option(acp_session_id, "model", trimmed) {
          Ok(_) => {
            self.capabilities = {
              ..self.capabilities,
              current_model_id: trimmed,
            }
            Ok(())
          }
          Err(err) => Err(err)
        }
    }
  }
}

///|
pub async fn AcpClient::set_effort(
  self : AcpClient,
  acp_session_id : String,
  effort : String,
  effort_config_id~ : String = "",
) -> Result[Unit, String] noraise {
  let trimmed = effort.trim().to_owned()
  if trimmed.is_empty() {
    return Ok(())
  }
  // If the agent dynamically reported `configOptions` for the current model
  // without an effort / thought_level option (e.g., Orchestrator), skip sending
  // a doomed RPC rather than fighting the agent.
  if self.has_dynamic_config &&
    self.capabilities.effort_config_id.trim().is_empty() &&
    self.capabilities.efforts.is_empty() {
    return Ok(())
  }
  let cid = if !self.capabilities.effort_config_id.trim().is_empty() {
    self.capabilities.effort_config_id.trim().to_owned()
  } else if !effort_config_id.trim().is_empty() {
    effort_config_id.trim().to_owned()
  } else {
    ""
  }
  if !cid.is_empty() {
    return self.set_config_option(acp_session_id, cid, trimmed)
  }
  match self.set_config_option(acp_session_id, "thought_level", trimmed) {
    Ok(_) => Ok(())
    Err(_) => self.set_config_option(acp_session_id, "effort", trimmed)
  }
}

///|
pub async fn AcpClient::set_mode(
  self : AcpClient,
  acp_session_id : String,
  mode_id : String,
) -> Result[Unit, String] noraise {
  let trimmed = mode_id.trim().to_owned()
  if trimmed.is_empty() {
    return Ok(())
  }
  let mode_cid = self.capabilities.mode_config_id.trim().to_owned()
  if !mode_cid.is_empty() {
    match self.set_config_option(acp_session_id, mode_cid, trimmed) {
      Ok(_) => {
        self.capabilities = { ..self.capabilities, current_mode_id: trimmed, }
        return Ok(())
      }
      Err(_) => ()
    }
  }
  let params = Json::object(
    Map::from_array([
      ("sessionId", Json::string(acp_session_id)),
      ("modeId", Json::string(trimmed)),
    ]),
  )
  match self.call("session/set_mode", params) {
    Ok(_) => {
      self.capabilities = { ..self.capabilities, current_mode_id: trimmed, }
      Ok(())
    }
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
