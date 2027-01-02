///|
/// `SwarmExtension` — universal Posoco extension orchestrating ephemeral
/// `MapReduce`, `BestOfN`, and `ReviewPanel` Swarms with a single aggregated
/// `swarm` tool (zero resident bloat when mounted in `deferred`), zero-token
/// `/swarm` `CommandPort`, `SwarmStore` persistence, and `posoco_ext_swarm:run@1`
/// `UiResource`.

///|
pub struct SwarmExtension {
  runner : &SwarmWorkerRunner
  workspace_provider : &SwarmWorkspaceLeaseProvider
  store : &SwarmStore
  budget : SwarmBudget
  session_id : String
  bg_group : @async.TaskGroup?
  mut ui_resources : @posoco.UiResources?
  mut active_resource_ref : @posoco.UiResourceRef?
  mut board_resource_ref : @posoco.UiResourceRef?
  mut ui : &@posoco.UiPort?
  mut wakeup : @posoco.WakeupPort?
  mut session_host : &SwarmSessionHost?
  mut on_board_changed : ((SwarmBoardState) -> Unit)?
  mut on_run_changed : ((SwarmRunSnapshot) -> Unit)?
  mut board : SwarmBoardState?
  mut confirm_override : (async (String) -> Result[Bool, String] noraise)?
  runs : Map[String, SwarmRunSnapshot]
  priv active_controls : Map[String, ActiveRunControl]
  priv shard_specs : Map[String, Array[SwarmShardSpec]]
  mut active_run_id : String?
  mut next_run_seq : Int32
}

///|
pub fn SwarmExtension::new(
  runner : &SwarmWorkerRunner,
  workspace_provider? : &SwarmWorkspaceLeaseProvider,
  store? : &SwarmStore,
  budget? : SwarmBudget,
  session_id~ : String = "",
  bg_group? : @async.TaskGroup,
) -> SwarmExtension {
  let provider : &SwarmWorkspaceLeaseProvider = match workspace_provider {
    Some(p) => p
    None =>
      SharedReadOnlyWorkspaceProvider::new() as &SwarmWorkspaceLeaseProvider
  }
  let backing_store : &SwarmStore = match store {
    Some(s) => s
    None => MemorySwarmStore::new() as &SwarmStore
  }
  let b = match budget {
    Some(v) => v
    None => SwarmBudget::default()
  }
  {
    runner,
    workspace_provider: provider,
    store: backing_store,
    budget: b,
    session_id,
    bg_group,
    ui_resources: None,
    active_resource_ref: None,
    board_resource_ref: None,
    ui: None,
    wakeup: None,
    session_host: None,
    on_board_changed: None,
    on_run_changed: None,
    board: None,
    confirm_override: None,
    runs: Map::from_array([]),
    active_controls: Map::from_array([]),
    shard_specs: Map::from_array([]),
    active_run_id: None,
    next_run_seq: 0,
  }
}

///|
/// Override the host `WakeupPort` (primarily for unit tests).
pub fn SwarmExtension::set_wakeup_override(
  self : SwarmExtension,
  wakeup : @posoco.WakeupPort?,
) -> Unit {
  self.wakeup = wakeup
}

///|
pub fn SwarmExtension::set_confirm_override(
  self : SwarmExtension,
  handler : (async (String) -> Result[Bool, String] noraise)?,
) -> Unit {
  self.confirm_override = handler
}

///|
pub fn SwarmExtension::set_on_run_changed(
  self : SwarmExtension,
  cb : ((SwarmRunSnapshot) -> Unit)?,
) -> Unit {
  self.on_run_changed = cb
}

///|
pub fn SwarmExtension::budget(self : SwarmExtension) -> SwarmBudget {
  self.budget
}

///|
pub fn SwarmExtension::get_run(
  self : SwarmExtension,
  run_id : String,
) -> SwarmRunSnapshot? {
  self.runs.get(run_id)
}

///|
pub fn SwarmExtension::active_run(self : SwarmExtension) -> SwarmRunSnapshot? {
  match self.active_run_id {
    Some(id) => self.runs.get(id)
    None => None
  }
}

///|
fn SwarmExtension::publish_run(
  self : SwarmExtension,
  snap : SwarmRunSnapshot,
) -> Unit {
  self.runs[snap.run_id] = snap
  self.active_run_id = Some(snap.run_id)
  match self.on_run_changed {
    Some(cb) => cb(snap)
    None => ()
  }
  match self.ui_resources {
    Some(res) =>
      match
        res.publish(
          draft=swarm_run_ui_resource_draft(snap, session_id=self.session_id),
        ) {
        Ok(published) => self.active_resource_ref = Some(published.resource)
        Err(_) => ()
      }
    None => ()
  }
}

///|
fn SwarmExtension::persist_active(self : SwarmExtension) -> Unit {
  if self.session_id.is_empty() {
    return
  }
  match self.active_run() {
    Some(snap) => ignore(self.store.save(self.session_id, snap.to_json()))
    None => ()
  }
}

///|
/// Restore the last persisted Swarm snapshot for `session_id` (if any).
pub fn SwarmExtension::load_persisted(
  self : SwarmExtension,
  session_id : String,
) -> SwarmRunSnapshot? {
  let raw = match self.store.load(session_id) {
    Ok(Some(json)) => json
    _ => return None
  }
  match SwarmRunSnapshot::from_json(raw) {
    Ok(snap) => {
      self.runs[snap.run_id] = snap
      self.active_run_id = Some(snap.run_id)
      Some(snap)
    }
    Err(_) => None
  }
}

///|
fn opt_str(fields : Map[String, Json], key : String) -> String? {
  match fields.get(key) {
    Some(Json::String(s)) if !s.trim().is_empty() => Some(s.trim().to_owned())
    _ => None
  }
}

///|
fn opt_bool(fields : Map[String, Json], key : String, default : Bool) -> Bool {
  match fields.get(key) {
    Some(Json::True) => true
    Some(Json::False) => false
    _ => default
  }
}

///|
fn parse_shards_from_json(
  fields : Map[String, Json],
  goal : String,
  strategy : SwarmStrategy,
) -> Array[SwarmShardSpec] {
  let out : Array[SwarmShardSpec] = []
  match fields.get("shards") {
    Some(Json::Array(items)) =>
      for i in 0..<items.length() {
        match items[i] {
          Json::String(s) if !s.trim().is_empty() => {
            let text = s.trim().to_owned()
            out.push({
              shard_key: "shard-" + (i + 1).to_string(),
              label: text,
              prompt: text,
              model_hint: None,
              dimension: None,
            })
          }
          Json::Object(obj) => {
            let label = opt_str(obj, "label").unwrap_or(
              "shard-" + (i + 1).to_string(),
            )
            let prompt = opt_str(obj, "prompt").unwrap_or(goal)
            let shard_key = opt_str(obj, "shard_key").unwrap_or(
              "shard-" + (i + 1).to_string(),
            )
            out.push({
              shard_key,
              label,
              prompt,
              model_hint: opt_str(obj, "model_hint"),
              dimension: opt_str(obj, "dimension"),
            })
          }
          _ => ()
        }
      }
    _ => ()
  }
  if out.is_empty() {
    match strategy {
      ReviewPanel =>
        for d in ["security", "performance", "architecture", "tests"] {
          out.push({
            shard_key: d,
            label: d,
            prompt: "Review (\{d}) for: \{goal}",
            model_hint: None,
            dimension: Some(d),
          })
        }
      BestOfN =>
        for i in 1..<=2 {
          out.push({
            shard_key: "candidate-" + i.to_string(),
            label: "Candidate " + i.to_string(),
            prompt: "Solve independently (approach \{i}): \{goal}",
            model_hint: None,
            dimension: None,
          })
        }
      MapReduce => ()
    }
  }
  out
}

///|
fn swarm_tool_schema() -> Json {
  Json::object({
    "type": Json::string("object"),
    "properties": Json::object({
      "action": Json::object({
        "type": Json::string("string"),
        "enum": Json::array([
          Json::string("run"),
          Json::string("status"),
          Json::string("select_winner"),
          Json::string("deliver"),
          Json::string("discard"),
          Json::string("cancel"),
          Json::string("clear"),
          Json::string("retry_worker"),
          Json::string("add"),
          Json::string("post"),
          Json::string("read"),
          Json::string("title"),
          Json::string("plan"),
          Json::string("kill"),
          Json::string("channel"),
          Json::string("end"),
        ]),
        "description": Json::string(
          "Swarm operation: run/status/select_winner/deliver/discard/cancel/clear/retry_worker for one-shot runs, or add/post/read/title/plan/kill/channel/end for persistent board swarms.",
        ),
      }),
      "goal": Json::object({
        "type": Json::string("string"),
        "description": Json::string("High-level objective for action='run'."),
      }),
      "strategy": Json::object({
        "type": Json::string("string"),
        "enum": Json::array([
          Json::string("review_panel"),
          Json::string("map_reduce"),
          Json::string("best_of_n"),
        ]),
        "description": Json::string(
          "Execution strategy for action='run' (default: 'review_panel').",
        ),
      }),
      "shards": Json::object({
        "type": Json::string("array"),
        "description": Json::string(
          "Parallel shards/candidates as strings or {shard_key, label, prompt, model_hint, dimension} objects.",
        ),
      }),
      "write_mode": Json::object({
        "type": Json::string("boolean"),
        "description": Json::string(
          "Set true when MapReduce shards modify files and require isolated workspace leases.",
        ),
      }),
      "background": Json::object({
        "type": Json::string("boolean"),
        "description": Json::string(
          "Run workers asynchronously in the background and wake the coordinator on completion (default: true).",
        ),
      }),
      "run_id": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "Optional Swarm run id (defaults to active run).",
        ),
      }),
      "worker_id": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "Target worker id for select_winner or single-worker deliver.",
        ),
      }),
      "name": Json::object({
        "type": Json::string("string"),
        "description": Json::string("Board member name for add/kill/channel."),
      }),
      "brief": Json::object({
        "type": Json::string("string"),
        "description": Json::string("Assignment brief for board action='add'."),
      }),
      "parent": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "Parent member name for action='add' (default: coordinator).",
        ),
      }),
      "group": Json::object({
        "type": Json::string("string"),
        "description": Json::string("Optional group tag for @group routing."),
      }),
      "isolated": Json::object({
        "type": Json::string("boolean"),
        "description": Json::string(
          "Allocate an isolated writable workspace (jj workspace or git worktree) for action='add'.",
        ),
      }),
      "from": Json::object({
        "type": Json::string("string"),
        "description": Json::string("Sender member name for action='post'."),
      }),
      "text": Json::object({
        "type": Json::string("string"),
        "description": Json::string("Message body for action='post'."),
      }),
      "to": Json::object({
        "type": Json::string("array"),
        "description": Json::string(
          "Optional explicit recipient names for action='post'.",
        ),
      }),
      "channel": Json::object({
        "type": Json::string("string"),
        "description": Json::string("Channel name for post/read/channel."),
      }),
      "channels": Json::object({
        "type": Json::string("array"),
        "description": Json::string(
          "Initial subscribed channels for action='add'.",
        ),
      }),
      "title": Json::object({
        "type": Json::string("string"),
        "description": Json::string("Board title for action='title'."),
      }),
      "steps": Json::object({
        "type": Json::string("array"),
        "description": Json::string("Plan steps for action='plan'."),
      }),
      "since_seq": Json::object({
        "type": Json::string("integer"),
        "description": Json::string("Read posts after this sequence number."),
      }),
      "limit": Json::object({
        "type": Json::string("integer"),
        "description": Json::string("Max posts to return for action='read'."),
      }),
      "actor": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "Caller member name for action='kill' authorization.",
        ),
      }),
      "join": Json::object({
        "type": Json::string("boolean"),
        "description": Json::string("True to join channel, false to leave."),
      }),
    }),
    "required": Json::array([Json::string("action")]),
  })
}

///|
pub impl @posoco.ToolProvider for SwarmExtension with fn list_tools(
  _self : SwarmExtension,
) -> Array[@posoco.ToolDef] {
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("swarm"),
      description="Orchestrate ephemeral parallel Agent Swarms (review_panel, map_reduce, best_of_n) with bounded concurrency, critical-path tracking, and distilled Context-Sharding summaries.",
      input_schema=swarm_tool_schema(),
      owner=@posoco.OwnerId::unchecked(EXTENSION_ID),
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some(EXTENSION_ID),
    ),
  ]
}

///|
pub impl @posoco.ToolProvider for SwarmExtension with fn execute(
  self : SwarmExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let tool_name = ctx.name.to_string()
  if tool_name != "swarm" {
    raise @posoco.RuntimeError::UnknownTool(tool_name)
  }
  let fields = match ctx.arguments {
    Json::Object(f) => f
    _ => Map::from_array([])
  }
  let action = opt_str(fields, "action").unwrap_or("status").to_lower()
  match action {
    "run" => {
      let goal = match opt_str(fields, "goal") {
        Some(g) => g
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="swarm action='run' requires a non-empty 'goal'",
            structured=None,
          )
      }
      let strat_raw = opt_str(fields, "strategy").unwrap_or("review_panel")
      let strategy = match SwarmStrategy::parse(strat_raw) {
        Some(s) => s
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="unsupported Swarm strategy '\{strat_raw}' (expected review_panel, map_reduce, or best_of_n)",
            structured=None,
          )
      }
      let write_mode = opt_bool(fields, "write_mode", false)
      let background = opt_bool(fields, "background", true)
      let shards = parse_shards_from_json(fields, goal, strategy)
      match self.start_run(goal, strategy, shards, write_mode~, background~) {
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        Ok(snap) =>
          if snap.status == SwarmRunStatus::Running {
            let meta = Json::object({
              "run_id": Json::string(snap.run_id),
              "strategy": Json::string(snap.strategy.as_word()),
              "status": Json::string(snap.status.as_word()),
              "background": Json::boolean(true),
              "worker_count": Json::number(snap.workers.length().to_double()),
            })
            @posoco.ToolOutcome::Success(
              content="Swarm [\{snap.run_id}] launched in background (\{snap.workers.length()} worker(s)). Main thread is now free; you will be woken automatically when workers settle.",
              structured=Some(meta),
            )
          } else {
            let meta = Json::object({
              "run_id": Json::string(snap.run_id),
              "strategy": Json::string(snap.strategy.as_word()),
              "status": Json::string(snap.status.as_word()),
              "critical_path_ms": Json::number(
                snap.critical_path_ms.to_double(),
              ),
              "total_tokens": Json::number(snap.total_tokens.to_double()),
            })
            @posoco.ToolOutcome::Success(
              content=snap.reduced_summary,
              structured=Some(meta),
            )
          }
      }
    }
    "status" =>
      if opt_str(fields, "run_id") is None {
        match self.board {
          Some(b) => {
            let mut active_w = 0
            let mut done_w = 0
            for m in b.members {
              if m.role == SwarmMemberRole::Worker &&
                m.state != SwarmMemberState::Killed {
                active_w += 1
                if m.done {
                  done_w += 1
                }
              }
            }
            @posoco.ToolOutcome::Success(
              content="Board '\{b.title}' [\{b.swarm_id}] active=\{b.active} workers=\{done_w}/\{active_w} done posts=\{b.posts.length()}",
              structured=Some(b.to_json()),
            )
          }
          None =>
            match self.resolve_run_id(fields) {
              Err(err) =>
                @posoco.ToolOutcome::ToolReportedError(
                  content=err,
                  structured=None,
                )
              Ok(id) =>
                match self.runs.get(id) {
                  None =>
                    @posoco.ToolOutcome::ToolReportedError(
                      content="Swarm run '\{id}' not found",
                      structured=None,
                    )
                  Some(snap) =>
                    @posoco.ToolOutcome::Success(
                      content="[\{snap.run_id}] \{snap.strategy.as_word()} status=\{snap.status.as_word()} critical_path=\{snap.critical_path_ms}ms tokens=\{snap.total_tokens}/\{snap.budget.max_total_tokens}\n\{snap.reduced_summary}",
                      structured=None,
                    )
                }
            }
        }
      } else {
        match self.resolve_run_id(fields) {
          Err(err) =>
            @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
          Ok(id) =>
            match self.runs.get(id) {
              None =>
                @posoco.ToolOutcome::ToolReportedError(
                  content="Swarm run '\{id}' not found",
                  structured=None,
                )
              Some(snap) =>
                @posoco.ToolOutcome::Success(
                  content="[\{snap.run_id}] \{snap.strategy.as_word()} status=\{snap.status.as_word()} critical_path=\{snap.critical_path_ms}ms tokens=\{snap.total_tokens}/\{snap.budget.max_total_tokens}\n\{snap.reduced_summary}",
                  structured=None,
                )
            }
        }
      }
    "add" => {
      let name = opt_str(fields, "name").unwrap_or("")
      let brief = opt_str(fields, "brief").unwrap_or("")
      let parent = opt_str(fields, "parent").unwrap_or("coordinator")
      let group = opt_str(fields, "group").unwrap_or("")
      let channels = json_str_array(fields.get("channels"))
      let isolated = opt_bool(fields, "isolated", false)
      let model_hint = opt_str(fields, "model_hint")
      match
        self.board_add_member(
          name~,
          brief~,
          parent~,
          group~,
          channels~,
          isolated~,
          model_hint~,
        ) {
        Ok(m) =>
          @posoco.ToolOutcome::Success(
            content="Added board worker '\{m.name}' (session=\{m.session_id}).",
            structured=Some(m.to_json()),
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "post" => {
      let from = opt_str(fields, "from").unwrap_or("coordinator")
      let text = opt_str(fields, "text").unwrap_or("")
      let to = json_str_array(fields.get("to"))
      let channel = opt_str(fields, "channel").unwrap_or("")
      match self.board_post(from~, text~, to~, channel~) {
        Ok(p) => {
          let to_list = p.to.join(", ")
          @posoco.ToolOutcome::Success(
            content="Posted #\{p.seq} to [\{to_list}].",
            structured=Some(p.to_json()),
          )
        }
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "read" => {
      let since_seq = int_field(fields, "since_seq", 0)
      let limit = int_field(fields, "limit", 30)
      let channel = opt_str(fields, "channel").unwrap_or("")
      let posts = self.board_read(since_seq~, limit~, channel~)
      let lines = posts.map(fn(p) { "#\{p.seq} \{p.from}: \{p.text}" })
      @posoco.ToolOutcome::Success(
        content=if lines.is_empty() {
          "No matching board posts."
        } else {
          lines.join("\n")
        },
        structured=Some(Json::array(posts.map(fn(p) { p.to_json() }))),
      )
    }
    "title" => {
      let title = opt_str(fields, "title").unwrap_or("")
      match self.board_set_title(title) {
        Ok(b) =>
          @posoco.ToolOutcome::Success(
            content="Board title set to '\{b.title}'.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "plan" => {
      let goal = opt_str(fields, "goal").unwrap_or("")
      let steps = json_str_array(fields.get("steps"))
      match self.board_set_plan(goal, steps) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Updated Swarm board plan.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "kill" => {
      let target = match opt_str(fields, "name") {
        Some(t) => t
        None => opt_str(fields, "target").unwrap_or("")
      }
      let actor = opt_str(fields, "actor").unwrap_or("coordinator")
      match self.board_kill_member(actor~, target~) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Killed board worker '\{target}'.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "channel" => {
      let name = opt_str(fields, "name").unwrap_or("")
      let channel = opt_str(fields, "channel").unwrap_or("")
      let join = opt_bool(fields, "join", true)
      match self.board_set_channel(name, channel, join~) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Updated channel #\{channel} for '\{name}'.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "end" =>
      match self.board_end() {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Swarm board ended and leases released.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    "select_winner"
    | "deliver"
    | "discard"
    | "cancel"
    | "clear"
    | "retry_worker" => {
      let ui_action = match action {
        "select_winner" => "swarm.winner.select"
        "retry_worker" => "swarm.worker.retry"
        other => "swarm." + other
      }
      match self.apply_ui_action(ui_action, Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Swarm action '\{action}' completed.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    other =>
      @posoco.ToolOutcome::ToolReportedError(
        content="unknown swarm action '\{other}'",
        structured=None,
      )
  }
}

///|
pub impl @posoco.CommandPort for SwarmExtension with fn commands(
  _self : SwarmExtension,
) -> Array[@posoco.CommandDef] {
  [
    @posoco.CommandDef::{
      id: "swarm",
      label: "Agent Swarm",
      description: "Launch or control ephemeral Swarm runs (review, map, bestof, status, deliver, discard, cancel, clear).",
      category: "swarm",
      ctype: @posoco.CommandType::Action,
      params: [
        @posoco.CommandParam::{
          name: "action",
          label: "Action",
          description: "Subcommand: status, review, bestof, deliver, discard, cancel, or clear.",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: Some(Json::string("status")),
          choices: Some([
            "status", "review", "bestof", "deliver", "discard", "cancel", "clear",
          ]),
          positional: true,
        },
        @posoco.CommandParam::{
          name: "target",
          label: "Target / Goal",
          description: "Goal description (review/bestof) or worker id (deliver).",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: None,
          choices: None,
          positional: true,
        },
      ],
      aliases: ["sw"],
      shortcut: None,
      icon: None,
      visible: true,
      metadata: None,
    },
  ]
}

///|
pub impl @posoco.CommandPort for SwarmExtension with fn invoke(
  self : SwarmExtension,
  id : String,
  args : Json,
) -> @posoco.CommandOutcome raise @posoco.CommandError {
  if id != "swarm" && id != "sw" {
    raise @posoco.CommandError::NotFound(id)
  }
  let (action, target) = match args {
    Json::Object(f) =>
      (
        opt_str(f, "action").unwrap_or("status").to_lower(),
        opt_str(f, "target"),
      )
    Json::String(s) => {
      let clean = s.trim().to_owned()
      if clean.is_empty() {
        ("status", None)
      } else {
        match clean.find(" ") {
          Some(idx) =>
            (
              clean[:idx].to_owned().trim().to_owned().to_lower(),
              Some(clean[idx + 1:].to_owned().trim().to_owned()),
            )
          None => (clean.to_lower(), None)
        }
      }
    }
    _ => ("status", None)
  }
  match action {
    "status" =>
      match self.active_run() {
        Some(snap) =>
          @posoco.CommandOutcome::Success(
            feedback="[\{snap.run_id}] \{snap.strategy.as_word()} status=\{snap.status.as_word()} critical_path=\{snap.critical_path_ms}ms tokens=\{snap.total_tokens}/\{snap.budget.max_total_tokens}",
            structured=None,
            ui_hint=None,
          )
        None =>
          @posoco.CommandOutcome::Success(
            feedback="No active Swarm runs.",
            structured=None,
            ui_hint=None,
          )
      }
    "review" => {
      let goal = target.unwrap_or("Current workspace changes")
      let shards = parse_shards_from_json(
        Map::from_array([]),
        goal,
        SwarmStrategy::ReviewPanel,
      )
      match
        self.start_run(
          goal,
          SwarmStrategy::ReviewPanel,
          shards,
          write_mode=false,
        ) {
        Ok(snap) =>
          @posoco.CommandOutcome::Success(
            feedback=snap.reduced_summary,
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "bestof" => {
      let goal = match target {
        Some(g) => g
        None =>
          return @posoco.CommandOutcome::Failure(
            reason="/swarm bestof requires a goal",
          )
      }
      let shards = parse_shards_from_json(
        Map::from_array([]),
        goal,
        SwarmStrategy::BestOfN,
      )
      match
        self.start_run(goal, SwarmStrategy::BestOfN, shards, write_mode=true) {
        Ok(snap) =>
          @posoco.CommandOutcome::Success(
            feedback=snap.reduced_summary,
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "deliver" => {
      let payload = match target {
        Some(w) => Json::object({ "worker_id": Json::string(w) })
        None => Json::object({})
      }
      match self.apply_ui_action("swarm.deliver", Some(payload)) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Delivered Swarm workspace(s).",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "discard" | "cancel" | "stop" | "clear" => {
      let normalized = if action == "stop" { "cancel" } else { action }
      match self.apply_ui_action("swarm." + normalized, None) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Swarm run \{normalized} completed.",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    other =>
      @posoco.CommandOutcome::Failure(reason="unknown /swarm action '\{other}'")
  }
}

///|
pub impl @posoco.Lifecycle for SwarmExtension with fn on_compose(
  self : SwarmExtension,
  ctx : @posoco.CompositionView,
) -> Unit raise @posoco.CompositionError {
  self.ui_resources = ctx.ui_resources()
  self.ui = ctx.ui()
  self.wakeup = ctx.wakeup()
  match self.ui_resources {
    Some(res) =>
      ignore(
        res.set_action_handler(handler=invocation => {
          self.apply_ui_action(invocation.action, invocation.payload)
        }),
      )
    None => ()
  }
}

///|
pub impl @posoco.Lifecycle for SwarmExtension with fn on_shutdown(
  self : SwarmExtension,
) -> Unit {
  for _, snap in self.runs {
    if snap.status == SwarmRunStatus::Running ||
      snap.status == SwarmRunStatus::AwaitingSelection {
      for w in snap.workers {
        match w.workspace {
          Some(lease) => ignore(self.workspace_provider.release(lease))
          None => ()
        }
      }
    }
  }
  match self.board {
    Some(state) if state.active => self.release_board_leases(state)
    _ => ()
  }
  self.ui_resources = None
  self.ui = None
  self.wakeup = None
  self.session_host = None
}

///|
pub impl @posoco.Extension for SwarmExtension with fn extension_id(
  _self : SwarmExtension,
) -> String {
  EXTENSION_ID
}

///|
pub impl @posoco.Extension for SwarmExtension with fn manifest(
  self : SwarmExtension,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id=EXTENSION_ID,
    requires=[@posoco.Capability::Ui, @posoco.Capability::Wakeup],
    tools=[self as &@posoco.ToolProvider],
    lifecycle=[self as &@posoco.Lifecycle],
    commands=[self as &@posoco.CommandPort],
  )
}

///|
pub extend SwarmExtension with @posoco.ToolProvider::{list_tools, execute}

///|
pub extend SwarmExtension with @posoco.CommandPort::{commands, invoke}

///|
pub extend SwarmExtension with @posoco.Lifecycle::{on_compose, on_shutdown}

///|
pub extend SwarmExtension with @posoco.Extension::{extension_id, manifest}
