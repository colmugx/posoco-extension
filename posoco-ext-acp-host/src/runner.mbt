///|
/// High-level ACP session runner managing live per-session ACP client
/// connections, resume/new negotiation, streaming updates, permission prompts,
/// cancellation, and clean teardown.

///|
priv struct ActiveAcpEntry {
  agent_id : String
  acp_session_id : String
  client : AcpClient
  mut active_turn : Bool
}

///|
pub struct AcpHostRunner {
  priv agents : Map[String, AcpAgentConfig]
  priv sessions : Map[String, ActiveAcpEntry]
  priv transport_factory : (async (AcpAgentConfig, String, AcpClientCallbacks) -> Result[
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
  if timeout_ms > 0 {
    group.spawn_bg(no_wait=true, async fn() {
      @async.sleep(timeout_ms)
      if !done.val {
        timed_out.val = true
        client.close()
      }
    })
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
    Ok(caps) => Ok(caps)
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
/// Execute one turn against an external ACP agent, reusing a warm connection or
/// resuming `resume_acp_session_id` when available, streaming updates &
/// permission prompts through `on_update` / `on_permission`.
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
  let callbacks : AcpClientCallbacks = {
    on_update: fn(_acp_sid, upd) {
      if upd.kind == "agent_message_chunk" && !upd.text.is_empty() {
        assistant_buf.write_string(upd.text)
      } else if upd.kind == "agent_thought_chunk" && !upd.text.is_empty() {
        reasoning_buf.write_string(upd.text)
      }
      on_update(upd)
    },
    on_permission,
  }

  let mut model_config_id = ""
  let mut effort_config_id = ""
  // Always establish a fresh callbacks-bound client if none exists or closed or agent switched.
  let entry : ActiveAcpEntry = match self.sessions.get(host_session_id) {
    Some(existing) if !existing.client.is_closed() &&
      existing.agent_id == norm_agent => {
      // Reuse warm client; update callbacks via fresh turn-scoped wrapper if needed.
      // Because callbacks capture the turn's accumulators, recreate when a new turn starts
      // ONLY if we cannot swap callbacks; instead keep per-turn client lightweight or
      // close & resume seamlessly so callbacks are always turn-exact!
      existing.client.close()
      self.sessions.remove(host_session_id)
      let prev_acp_sid = existing.acp_session_id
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
      match client.initialize() {
        Err(err) => {
          client.close()
          return Err(err)
        }
        Ok(_) => ()
      }
      let target_resume = if !resume_acp_session_id.is_empty() {
        resume_acp_session_id
      } else {
        prev_acp_sid
      }
      let acp_sid = if !target_resume.is_empty() {
        match client.resume_session(target_resume, cwd, mcp_servers~) {
          Ok(sid) => sid
          Err(_) =>
            match client.new_session_detailed(cwd, mcp_servers~) {
              Ok(caps) => {
                model_config_id = caps.model_config_id
                effort_config_id = caps.effort_config_id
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
            model_config_id = caps.model_config_id
            effort_config_id = caps.effort_config_id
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
        acp_session_id: acp_sid,
        client,
        active_turn: true,
      }
    }
    _ => {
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
      match client.initialize() {
        Err(err) => {
          client.close()
          return Err(err)
        }
        Ok(_) => ()
      }
      let acp_sid = if !resume_acp_session_id.trim().is_empty() {
        match
          client.resume_session(
            resume_acp_session_id.trim().to_owned(),
            cwd,
            mcp_servers~,
          ) {
          Ok(sid) => sid
          Err(_) =>
            match client.new_session_detailed(cwd, mcp_servers~) {
              Ok(caps) => {
                model_config_id = caps.model_config_id
                effort_config_id = caps.effort_config_id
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
            model_config_id = caps.model_config_id
            effort_config_id = caps.effort_config_id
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
        acp_session_id: acp_sid,
        client,
        active_turn: true,
      }
    }
  }

  self.sessions[host_session_id] = entry
  if !mode.trim().is_empty() {
    ignore(entry.client.set_mode(entry.acp_session_id, mode.trim().to_owned()))
  }
  if !model.trim().is_empty() {
    ignore(
      entry.client.set_model(
        entry.acp_session_id,
        model.trim().to_owned(),
        model_config_id~,
      ),
    )
  }
  if !effort.trim().is_empty() {
    ignore(
      entry.client.set_effort(
        entry.acp_session_id,
        effort.trim().to_owned(),
        effort_config_id~,
      ),
    )
  }
  let stop_res = entry.client.prompt(entry.acp_session_id, prompt)
  entry.active_turn = false
  match stop_res {
    Err(err) => Err(err)
    Ok(stop_reason) =>
      Ok({
        acp_session_id: entry.acp_session_id,
        stop_reason,
        assistant_text: assistant_buf.to_string(),
        reasoning_text: reasoning_buf.to_string(),
      })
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
