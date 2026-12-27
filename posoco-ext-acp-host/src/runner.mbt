///|
/// High-level ACP session runner managing live per-session ACP client
/// connections, resume/new negotiation, streaming updates, permission prompts,
/// cancellation, and clean teardown.

///|
priv struct ActiveAcpEntry {
  agent_id : String
  cwd : String
  acp_session_id : String
  client : AcpClient
  mut active_turn : Bool
}

///|
struct AcpHostRunner {
  agents : Map[String, AcpAgentConfig]
  agent_caps : Map[String, AcpSessionCapabilities]
  sessions : Map[String, ActiveAcpEntry]
  transport_factory : (async (AcpAgentConfig, String, AcpClientCallbacks) -> Result[
    AcpClient,
    String,
  ] noraise)?
}

///|
pub fn AcpHostRunner::new(
  transport_factory~ : (async (AcpAgentConfig, String, AcpClientCallbacks) -> Result[
    AcpClient,
    String,
  ] noraise)? = None,
) -> AcpHostRunner {
  {
    agents: Map::from_array([]),
    agent_caps: Map::from_array([]),
    sessions: Map::from_array([]),
    transport_factory,
  }
}

///|
pub fn AcpHostRunner::sync_agents(
  self : AcpHostRunner,
  configs : Array[AcpAgentConfig],
) -> Unit {
  self.agents.clear()
  for cfg in configs {
    if cfg.enabled {
      let id = normalize_agent_id(cfg.id)
      if !id.is_empty() {
        self.agents[id] = { ..cfg, id, }
      }
    }
  }
}

///|
pub fn AcpHostRunner::get_agent(
  self : AcpHostRunner,
  agent_id : String,
) -> AcpAgentConfig? {
  self.agents.get(normalize_agent_id(agent_id))
}

///|
pub fn AcpHostRunner::is_busy(
  self : AcpHostRunner,
  host_session_id : String,
) -> Bool {
  match self.sessions.get(host_session_id) {
    Some(e) => e.active_turn
    None => false
  }
}

///|
/// Discover an enabled ACP agent's advertised model & effort options by
/// running a lightweight `initialize` + `session/new` handshake with zero
/// prompts and closing the subprocess immediately afterwards.
pub async fn AcpHostRunner::probe_models(
  self : AcpHostRunner,
  group : @async.TaskGroup,
  agent_id : String,
  cwd : String,
  timeout_ms~ : Int32 = 15000,
) -> Result[AcpSessionCapabilities, String] noraise {
  let norm_agent = normalize_agent_id(agent_id)
  let cfg = match self.agents.get(norm_agent) {
    Some(c) => c
    None =>
      return Err(
        "ACP agent '\{norm_agent}' is not enabled; add and enable it in Settings -> ACP",
      )
  }
  let callbacks = AcpClientCallbacks::default()
  let client = match self.transport_factory {
    Some(factory) =>
      match factory(cfg, cwd, callbacks) {
        Ok(c) => c
        Err(err) => return Err(err)
      }
    None =>
      match AcpClient::spawn(group, cfg, cwd~, callbacks~) {
        Ok(c) => c
        Err(err) => return Err(err)
      }
  }
  let done = Ref(false)
  let timed_out = Ref(false)
  let timeout_task : @async.Task[Unit]? = if timeout_ms > 0 {
    Some(
      group.spawn(no_wait=true, allow_failure=true, async fn() {
        @async.sleep(timeout_ms)
        if !done.val {
          timed_out.val = true
          client.close()
        }
      }),
    )
  } else {
    None
  }
  defer {
    done.val = true
    match timeout_task {
      Some(t) => t.cancel()
      None => ()
    }
  }
  match client.initialize() {
    Err(err) => {
      done.val = true
      client.close()
      return Err(
        if timed_out.val {
          "ACP model probe timed out for '\{norm_agent}'"
        } else {
          err
        },
      )
    }
    Ok(_) => ()
  }
  let res = client.new_session_detailed(cwd, mcp_servers=[])
  done.val = true
  client.close()
  match res {
    Ok(caps) => {
      self.agent_caps[norm_agent] = caps
      Ok(caps)
    }
    Err(err) =>
      Err(
        if timed_out.val {
          "ACP model probe timed out for '\{norm_agent}'"
        } else {
          err
        },
      )
  }
}

///|
fn upsert_turn_tool(
  tools : Array[AcpTurnToolRecord],
  upd : AcpSessionUpdate,
) -> Unit {
  let cid = upd.tool_call_id.trim().to_owned()
  if cid.is_empty() {
    return
  }
  for i = 0; i < tools.length(); i = i + 1 {
    if tools[i].tool_call_id == cid {
      let prev = tools[i]
      tools[i] = {
        tool_call_id: cid,
        title: if !upd.title.trim().is_empty() {
          upd.title.trim().to_owned()
        } else {
          prev.title
        },
        kind: if !upd.tool_kind.trim().is_empty() {
          upd.tool_kind.trim().to_owned()
        } else {
          prev.kind
        },
        status: if !upd.status.trim().is_empty() {
          upd.status.trim().to_owned()
        } else {
          prev.status
        },
        raw_input: match upd.raw_input {
          Some(v) => Some(v)
          None => prev.raw_input
        },
        raw_output: match upd.raw_output {
          Some(v) => Some(v)
          None => prev.raw_output
        },
      }
      return
    }
  }
  tools.push({
    tool_call_id: cid,
    title: upd.title.trim().to_owned(),
    kind: upd.tool_kind.trim().to_owned(),
    status: if upd.status.trim().is_empty() {
      "running"
    } else {
      upd.status.trim().to_owned()
    },
    raw_input: upd.raw_input,
    raw_output: upd.raw_output,
  })
}

///|
/// Execute one turn against an external ACP agent, reusing a warm connection
/// when available (keeping Orchestrator and in-process session state warm) or
/// resuming `resume_acp_session_id`, streaming updates & permission prompts
/// through `on_update` / `on_permission`.
pub async fn AcpHostRunner::run_turn(
  self : AcpHostRunner,
  group : @async.TaskGroup,
  host_session_id : String,
  agent_id : String,
  cwd : String,
  prompt : String,
  resume_acp_session_id~ : String = "",
  mode~ : String = "",
  model~ : String = "",
  effort~ : String = "",
  model_config_id~ : String = "",
  effort_config_id~ : String = "",
  mcp_servers~ : Array[AcpMcpServerConfig] = [],
  on_bound~ : (String) -> Unit = fn(_) { () },
  on_update~ : (AcpSessionUpdate) -> Unit = fn(_) { () },
  on_permission~ : async (AcpPermissionRequest) -> AcpPermissionOutcome noraise = fn(
    _,
  ) -> AcpPermissionOutcome noraise {
    AcpPermissionOutcome::Cancelled
  },
) -> Result[AcpTurnResult, String] noraise {
  let norm_agent = normalize_agent_id(agent_id)
  let cfg = match self.agents.get(norm_agent) {
    Some(c) => c
    None =>
      return Err(
        "ACP agent '\{norm_agent}' is not enabled; add and enable it in Settings -> ACP",
      )
  }
  match self.sessions.get(host_session_id) {
    Some(existing) if existing.active_turn =>
      return Err(
        "a turn is already running in ACP session '\{host_session_id}'",
      )
    _ => ()
  }

  let assistant_buf = StringBuilder()
  let reasoning_buf = StringBuilder()
  let tool_calls : Array[AcpTurnToolRecord] = []
  let callbacks : AcpClientCallbacks = {
    on_update: fn(_acp_sid, upd) {
      if upd.kind == "agent_message_chunk" && !upd.text.is_empty() {
        assistant_buf.write_string(upd.text)
      } else if upd.kind == "agent_thought_chunk" && !upd.text.is_empty() {
        reasoning_buf.write_string(upd.text)
      } else if upd.kind == "tool_call" || upd.kind == "tool_call_update" {
        upsert_turn_tool(tool_calls, upd)
      }
      on_update(upd)
    },
    on_permission,
  }

  let mut resolved_model_cid = model_config_id.trim().to_owned()
  let mut resolved_effort_cid = effort_config_id.trim().to_owned()
  match self.agent_caps.get(norm_agent) {
    Some(cached) => {
      if resolved_model_cid.is_empty() {
        resolved_model_cid = cached.model_config_id
      }
      if resolved_effort_cid.is_empty() {
        resolved_effort_cid = cached.effort_config_id
      }
    }
    None => ()
  }

  // Reuse an existing warm connection for the same session/agent/cwd so
  // multi-turn conversations (and Orchestrator state) avoid cold subprocess
  // respawns on every turn.
  let entry : ActiveAcpEntry = match self.sessions.get(host_session_id) {
    Some(existing) if !existing.client.is_closed() &&
      existing.agent_id == norm_agent &&
      existing.cwd == cwd &&
      (
        resume_acp_session_id.trim().is_empty() ||
        resume_acp_session_id.trim().to_owned() == existing.acp_session_id
      ) => {
      existing.client.set_callbacks(callbacks)
      existing.active_turn = true
      existing
    }
    prev_opt => {
      let mut prev_acp_sid = ""
      match prev_opt {
        Some(existing) => {
          if existing.agent_id == norm_agent && existing.cwd == cwd {
            prev_acp_sid = existing.acp_session_id
          }
          existing.client.close()
          self.sessions.remove(host_session_id)
        }
        None => ()
      }
      let client = match self.transport_factory {
        Some(factory) =>
          match factory(cfg, cwd, callbacks) {
            Ok(c) => c
            Err(err) => return Err(err)
          }
        None =>
          match AcpClient::spawn(group, cfg, cwd~, callbacks~) {
            Ok(c) => c
            Err(err) => return Err(err)
          }
      }
      match self.agent_caps.get(norm_agent) {
        Some(cached) => client.seed_capabilities(cached)
        None => ()
      }
      match client.initialize() {
        Err(err) => {
          client.close()
          return Err(err)
        }
        Ok(_) => ()
      }
      let target_resume = if !resume_acp_session_id.trim().is_empty() {
        resume_acp_session_id.trim().to_owned()
      } else {
        prev_acp_sid
      }
      let acp_sid = if !target_resume.is_empty() {
        match client.resume_session(target_resume, cwd, mcp_servers~) {
          Ok(sid) => sid
          Err(_) =>
            match client.new_session_detailed(cwd, mcp_servers~) {
              Ok(caps) => {
                self.agent_caps[norm_agent] = caps
                caps.session_id
              }
              Err(err) => {
                client.close()
                return Err(err)
              }
            }
        }
      } else {
        match client.new_session_detailed(cwd, mcp_servers~) {
          Ok(caps) => {
            self.agent_caps[norm_agent] = caps
            caps.session_id
          }
          Err(err) => {
            client.close()
            return Err(err)
          }
        }
      }
      on_bound(acp_sid)
      {
        agent_id: norm_agent,
        cwd,
        acp_session_id: acp_sid,
        client,
        active_turn: true,
      }
    }
  }

  self.sessions[host_session_id] = entry
  let cur_caps = entry.client.capabilities()
  if !model.trim().is_empty() &&
    model.trim().to_owned() != cur_caps.current_model_id {
    ignore(
      entry.client.set_model(
        entry.acp_session_id,
        model.trim().to_owned(),
        model_config_id=resolved_model_cid,
      ),
    )
  }
  // Re-read capabilities after `set_model` so models without effort (such as
  // Orchestrator) are never sent stale `thought_level` RPCs.
  let post_model_caps = entry.client.capabilities()
  if !effort.trim().is_empty() &&
    effort.trim().to_owned() != post_model_caps.current_effort {
    ignore(
      entry.client.set_effort(
        entry.acp_session_id,
        effort.trim().to_owned(),
        effort_config_id=resolved_effort_cid,
      ),
    )
  }
  if !mode.trim().is_empty() &&
    mode.trim().to_owned() != post_model_caps.current_mode_id {
    ignore(entry.client.set_mode(entry.acp_session_id, mode.trim().to_owned()))
  }
  let stop_res = entry.client.prompt(entry.acp_session_id, prompt)
  entry.active_turn = false
  if entry.client.is_closed() {
    self.sessions.remove(host_session_id)
  }
  match stop_res {
    Err(err) => Err(err)
    Ok(stop_reason) =>
      Ok({
        acp_session_id: entry.acp_session_id,
        stop_reason,
        assistant_text: assistant_buf.to_string(),
        reasoning_text: reasoning_buf.to_string(),
        tool_calls,
      })
  }
}

///|
pub async fn AcpHostRunner::set_session_mode(
  self : AcpHostRunner,
  host_session_id : String,
  mode : String,
) -> Unit noraise {
  if mode.trim().is_empty() {
    return
  }
  match self.sessions.get(host_session_id) {
    Some(entry) if !entry.client.is_closed() =>
      ignore(
        entry.client.set_mode(entry.acp_session_id, mode.trim().to_owned()),
      )
    _ => ()
  }
}

///|
pub fn AcpHostRunner::close_session(
  self : AcpHostRunner,
  host_session_id : String,
) -> Unit {
  match self.sessions.get(host_session_id) {
    Some(entry) => {
      self.sessions.remove(host_session_id)
      entry.client.close()
    }
    None => ()
  }
}

///|
pub async fn AcpHostRunner::cancel_session(
  self : AcpHostRunner,
  host_session_id : String,
) -> Unit noraise {
  match self.sessions.get(host_session_id) {
    Some(entry) => {
      ignore(entry.client.cancel(entry.acp_session_id))
      entry.active_turn = false
    }
    None => ()
  }
}

///|
pub fn AcpHostRunner::shutdown(self : AcpHostRunner) -> Unit {
  let list : Array[ActiveAcpEntry] = []
  for _, e in self.sessions {
    list.push(e)
  }
  self.sessions.clear()
  for e in list {
    e.client.close()
  }
}
