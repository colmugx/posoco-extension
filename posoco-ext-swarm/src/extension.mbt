///|
/// `SwarmExtension` — Posoco extension implementing `Extension`, `Lifecycle`,
/// `ToolProvider`, `CommandPort`, and `SystemPromptContributor`.
/// Orchestrates ephemeral `MapReduce`, `BestOfN`, and `ReviewPanel` Swarms with
/// bounded concurrency, critical-path tracking, pluggable workspace leases,
/// live `UiResource` HUD updates, bidirectional `UiHost` actions, and batch
/// `UiPort` confirmation governance.

///|
pub struct SwarmExtension {
  runner : &SwarmWorkerRunner
  workspace_provider : &SwarmWorkspaceLeaseProvider
  mut budget : SwarmBudget
  session_id : String
  mut ui_resources : @posoco.UiResources?
  mut ui : &@posoco.UiPort?
  mut confirm_override : (async (String) -> Result[Bool, String])?
  runs : Map[String, SwarmRunSnapshot]
  mut active_run_id : String?
  mut next_run_seq : Int32
}

///|
pub fn SwarmExtension::new(
  runner : &SwarmWorkerRunner,
  workspace_provider? : &SwarmWorkspaceLeaseProvider,
  budget? : SwarmBudget,
  session_id~ : String = "",
) -> SwarmExtension {
  let provider : &SwarmWorkspaceLeaseProvider = match workspace_provider {
    Some(p) => p
    None => SharedReadOnlyWorkspaceProvider::new() as &SwarmWorkspaceLeaseProvider
  }
  let b = match budget {
    Some(v) => v
    None => SwarmBudget::default()
  }
  {
    runner,
    workspace_provider: provider,
    budget: b,
    session_id,
    ui_resources: None,
    ui: None,
    confirm_override: None,
    runs: Map::from_array([]),
    active_run_id: None,
    next_run_seq: 0,
  }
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
  match self.ui_resources {
    Some(res) =>
      ignore(
        res.publish(
          draft=swarm_run_ui_resource_draft(snap, session_id=self.session_id),
        ),
      )
    None => ()
  }
}

///|
/// Batch-level `UiPort` confirmation gate. Used once before launching a
/// write-mode Swarm and once before delivering a selected workspace.
async fn SwarmExtension::confirm_batch(
  self : SwarmExtension,
  prompt : String,
) -> Result[Unit, String] noraise {
  if !self.budget.require_ui_confirmation {
    return Ok(())
  }
  match self.confirm_override {
    Some(f) =>
      match f(prompt) {
        Ok(true) => return Ok(())
        Ok(false) => return Err("User declined Swarm action: " + prompt)
        Err(err) => return Err(err)
      }
    None => ()
  }
  match self.ui {
    None =>
      Err(
        "UiPort confirmation required for write-mode Swarm action, but no UiPort is attached",
      )
    Some(ui) => {
      let resp = ui.request(@posoco.UiRequest::Confirm(prompt~)) catch {
        _ =>
          return Err(
            "UiPort confirmation cancelled or unsupported in current host",
          )
      }
      match resp {
        @posoco.UiResponse::Yes => Ok(())
        _ => Err("User declined Swarm action: " + prompt)
      }
    }
  }
}

///|
async fn SwarmExtension::release_all_leases(
  self : SwarmExtension,
  workers : Array[SwarmWorkerRecord],
  skip_worker_id? : String,
) -> Unit noraise {
  for w in workers {
    match skip_worker_id {
      Some(skip) if w.worker_id == skip => continue
      _ => ()
    }
    match w.workspace {
      Some(lease) => ignore(self.workspace_provider.release(lease))
      None => ()
    }
  }
}

///|
/// Execute an ephemeral Swarm run with bounded concurrency waves, critical-path
/// accounting, token/wall-time circuit breaking, and automatic lease cleanup
/// for read-only runs.
pub async fn SwarmExtension::start_run(
  self : SwarmExtension,
  goal : String,
  strategy : SwarmStrategy,
  shards : Array[SwarmShardSpec],
  write_mode~ : Bool = false,
) -> Result[SwarmRunSnapshot, String] noraise {
  let clean_goal = goal.trim().to_owned()
  if clean_goal.is_empty() {
    return Err("Swarm run requires a non-empty goal")
  }
  if shards.is_empty() {
    return Err("Swarm run requires at least one shard/candidate")
  }
  if shards.length() > self.budget.max_workers {
    return Err(
      "Swarm shard count (\{shards.length()}) exceeds budget.max_workers (\{self.budget.max_workers})",
    )
  }
  let effective_write = match strategy {
    ReviewPanel => false
    BestOfN => true
    MapReduce => write_mode
  }
  let isolation = if effective_write {
    SwarmIsolationMode::IsolatedWorkspace
  } else {
    SwarmIsolationMode::SharedReadOnly
  }
  if effective_write {
    let prompt = "Launch \{strategy.as_word()} Swarm with \{shards.length()} isolated worker(s) via '\{self.workspace_provider.provider_name()}' (max_tokens=\{self.budget.max_total_tokens}) for: \{clean_goal}?"
    match self.confirm_batch(prompt) {
      Err(err) => return Err(err)
      Ok(_) => ()
    }
  }

  self.next_run_seq += 1
  let run_id = "swarm-" + self.next_run_seq.to_string()
  let workers : Array[SwarmWorkerRecord] = []
  for i in 0..<shards.length() {
    let s = shards[i]
    let wid = "w" + (i + 1).to_string()
    workers.push({
      worker_id: wid,
      shard_key: s.shard_key,
      label: s.label,
      model_hint: s.model_hint,
      status: SwarmWorkerStatus::Queued,
      workspace: None,
      summary: "",
      tokens_used: 0,
      duration_ms: 0L,
      passed_checks: None,
      diff: None,
      error: None,
    })
  }

  let mut snap : SwarmRunSnapshot = {
    run_id,
    goal: clean_goal,
    strategy,
    isolation,
    status: SwarmRunStatus::Running,
    budget: self.budget,
    workers,
    critical_path_ms: 0L,
    total_tokens: 0,
    selected_worker_id: None,
    reduced_summary: "",
    error: None,
  }
  self.publish_run(snap)

  let wave_size = if self.budget.max_concurrency > 0 {
    self.budget.max_concurrency
  } else {
    1
  }
  let mut critical_path_ms = 0L
  let mut total_tokens : Int32 = 0
  let mut budget_tripped : String? = None
  let mut idx = 0

  while idx < shards.length() {
    match budget_tripped {
      Some(_) => {
        workers[idx] = { ..workers[idx], status: SwarmWorkerStatus::Cancelled }
        idx += 1
        continue
      }
      None => ()
    }
    let wave_end = if idx + wave_size < shards.length() {
      idx + wave_size
    } else {
      shards.length()
    }
    let mut wave_max_ms = 0L
    for j in idx..<wave_end {
      let s = shards[j]
      let wid = workers[j].worker_id
      let lease_res = self.workspace_provider.acquire(
        run_id,
        wid,
        !effective_write,
      )
      let lease = match lease_res {
        Ok(l) => l
        Err(err) => {
          workers[j] = {
            ..workers[j],
            status: SwarmWorkerStatus::Failed,
            error: Some(err),
          }
          continue
        }
      }
      workers[j] = {
        ..workers[j],
        status: SwarmWorkerStatus::Running,
        workspace: Some(lease),
      }
      snap = { ..snap, workers: workers.copy() }
      self.publish_run(snap)

      let req : SwarmWorkerRequest = {
        run_id,
        worker_id: wid,
        shard_key: s.shard_key,
        label: s.label,
        prompt: s.prompt,
        model_hint: s.model_hint,
        read_only: !effective_write,
        workspace: Some(lease),
      }
      match self.runner.run_worker(req) {
        Ok(out) => {
          if out.duration_ms > wave_max_ms {
            wave_max_ms = out.duration_ms
          }
          total_tokens += out.tokens_used
          workers[j] = {
            ..workers[j],
            status: SwarmWorkerStatus::Succeeded,
            summary: out.summary,
            tokens_used: out.tokens_used,
            duration_ms: out.duration_ms,
            passed_checks: out.passed_checks,
            diff: out.diff,
          }
        }
        Err(err) =>
          workers[j] = {
            ..workers[j],
            status: SwarmWorkerStatus::Failed,
            error: Some(err),
          }
      }
      if total_tokens > self.budget.max_total_tokens {
        budget_tripped = Some(
          "Swarm token budget exceeded (\{total_tokens} > \{self.budget.max_total_tokens})",
        )
        break
      }
    }
    critical_path_ms += wave_max_ms
    if critical_path_ms > self.budget.max_wall_ms && budget_tripped is None {
      budget_tripped = Some(
        "Swarm wall-time budget exceeded (\{critical_path_ms}ms > \{self.budget.max_wall_ms}ms)",
      )
    }
    idx = wave_end
  }

  let mut any_succeeded = false
  let mut default_winner : String? = None
  for w in workers {
    if w.status == SwarmWorkerStatus::Succeeded {
      any_succeeded = true
      if default_winner is None {
        default_winner = Some(w.worker_id)
      } else if w.passed_checks == Some(true) {
        default_winner = Some(w.worker_id)
      }
    }
  }

  let final_status = if !any_succeeded {
    SwarmRunStatus::Failed
  } else if effective_write {
    SwarmRunStatus::AwaitingSelection
  } else {
    SwarmRunStatus::Completed
  }

  if !effective_write || !any_succeeded {
    self.release_all_leases(workers)
  }

  let reduced = reduce_swarm_outputs(strategy, clean_goal, workers)
  let final_snap : SwarmRunSnapshot = {
    ..snap,
    status: final_status,
    workers: workers.copy(),
    critical_path_ms,
    total_tokens,
    selected_worker_id: if effective_write { default_winner } else { None },
    reduced_summary: reduced,
    error: budget_tripped,
  }
  self.publish_run(final_snap)
  Ok(final_snap)
}

///|
fn SwarmExtension::resolve_run_id(
  self : SwarmExtension,
  fields : Map[String, Json],
) -> Result[String, String] {
  match opt_str(fields, "run_id") {
    Some(id) => Ok(id)
    None =>
      match self.active_run_id {
        Some(id) => Ok(id)
        None => Err("no active Swarm run")
      }
  }
}

///|
/// Handle bidirectional `UiHost` `ui_resource_action` invocations from Cetas /
/// Scena UI surfaces and republish the updated `posoco_ext_swarm:run@1` draft.
pub async fn SwarmExtension::apply_ui_action(
  self : SwarmExtension,
  action : String,
  payload : Json?,
) -> Result[Unit, String] noraise {
  let fields = match payload {
    Some(Json::Object(f)) => f
    _ => Map::from_array([])
  }
  let run_id = match self.resolve_run_id(fields) {
    Ok(id) => id
    Err(err) => return Err(err)
  }
  let snap = match self.runs.get(run_id) {
    Some(s) => s
    None => return Err("Swarm run '\{run_id}' not found")
  }
  match action {
    "swarm.winner.select" => {
      let worker_id = match opt_str(fields, "worker_id") {
        Some(w) => w
        None => return Err("swarm.winner.select requires 'worker_id'")
      }
      let mut found = false
      for w in snap.workers {
        if w.worker_id == worker_id && w.status == SwarmWorkerStatus::Succeeded {
          found = true
        }
      }
      if !found {
        return Err("succeeded worker '\{worker_id}' not found in '\{run_id}'")
      }
      self.publish_run({ ..snap, selected_worker_id: Some(worker_id) })
      Ok(())
    }
    "swarm.deliver" => {
      let target_wid = match opt_str(fields, "worker_id") {
        Some(w) => w
        None =>
          match snap.selected_worker_id {
            Some(w) => w
            None =>
              return Err(
                "swarm.deliver requires 'worker_id' or a pre-selected winner",
              )
          }
      }
      let mut winner_lease : SwarmWorkspaceLease? = None
      for w in snap.workers {
        if w.worker_id == target_wid {
          winner_lease = w.workspace
        }
      }
      let lease = match winner_lease {
        Some(l) => l
        None =>
          return Err(
            "worker '\{target_wid}' has no workspace lease to deliver",
          )
      }
      match
        self.confirm_batch(
          "Deliver winning Swarm worker '\{target_wid}' from run '\{run_id}' and discard all other candidates?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      match self.workspace_provider.deliver(lease) {
        Err(err) => Err(err)
        Ok(detail) => {
          self.release_all_leases(snap.workers)
          let updated_workers = snap.workers.map(fn(w) {
            if w.worker_id == target_wid {
              { ..w, status: SwarmWorkerStatus::Selected }
            } else if w.status == SwarmWorkerStatus::Succeeded {
              { ..w, status: SwarmWorkerStatus::Discarded }
            } else {
              w
            }
          })
          self.publish_run({
            ..snap,
            status: SwarmRunStatus::Completed,
            selected_worker_id: Some(target_wid),
            workers: updated_workers,
            reduced_summary: snap.reduced_summary + "\nDelivered: " + detail,
          })
          Ok(())
        }
      }
    }
    "swarm.discard" | "swarm.cancel" => {
      for w in snap.workers {
        if w.status == SwarmWorkerStatus::Running {
          self.runner.cancel_worker(run_id, w.worker_id)
        }
      }
      self.release_all_leases(snap.workers)
      let updated_workers = snap.workers.map(fn(w) {
        match w.status {
          Running | Queued => { ..w, status: SwarmWorkerStatus::Cancelled }
          Succeeded => { ..w, status: SwarmWorkerStatus::Discarded }
          _ => w
        }
      })
      self.publish_run({
        ..snap,
        status: SwarmRunStatus::Cancelled,
        workers: updated_workers,
      })
      Ok(())
    }
    "swarm.worker.stop" => {
      let worker_id = match opt_str(fields, "worker_id") {
        Some(w) => w
        None => return Err("swarm.worker.stop requires 'worker_id'")
      }
      self.runner.cancel_worker(run_id, worker_id)
      let updated_workers = snap.workers.map(fn(w) {
        if w.worker_id == worker_id {
          { ..w, status: SwarmWorkerStatus::Cancelled }
        } else {
          w
        }
      })
      self.publish_run({ ..snap, workers: updated_workers })
      Ok(())
    }
    other => Err("unknown swarm ui action '\{other}'")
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
      ReviewPanel => {
        let dims = ["security", "performance", "architecture", "tests"]
        for d in dims {
          out.push({
            shard_key: d,
            label: d,
            prompt: "Review (\{d}) for: \{goal}",
            model_hint: None,
            dimension: Some(d),
          })
        }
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
fn str_prop(description : String) -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("string")),
      ("description", Json::string(description)),
    ]),
  )
}

///|
fn schema_obj(
  props : Array[(String, Json)],
  required : Array[String],
) -> Json {
  let req_json = required.map(fn(r) { Json::string(r) })
  Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      ("properties", Json::object(Map::from_array(props))),
      ("required", Json::array(req_json)),
    ]),
  )
}

///|
fn swarm_tool_def(
  name : String,
  description : String,
  input_schema : Json,
  policy : @posoco.ExecutionPolicy,
) -> @posoco.ToolDef {
  @posoco.ToolDef(
    name=@posoco.ToolName::unchecked(name),
    description~,
    input_schema~,
    owner=@posoco.OwnerId::unchecked(EXTENSION_ID),
    policy~,
    provenance=Some(EXTENSION_ID),
  )
}

///|
fn swarm_tool_defs() -> Array[@posoco.ToolDef] {
  let shards_prop = Json::object(
    Map::from_array([
      ("type", Json::string("array")),
      (
        "description",
        Json::string(
          "List of shard strings or {label, prompt, model_hint, dimension} objects.",
        ),
      ),
    ]),
  )
  let write_mode_prop = Json::object(
    Map::from_array([
      ("type", Json::string("boolean")),
      (
        "description",
        Json::string(
          "True when MapReduce shards modify files and require isolated workspace leases.",
        ),
      ),
    ]),
  )
  [
    swarm_tool_def(
      "swarm_run",
      "Launch an ephemeral Swarm run (`review_panel`, `map_reduce`, or `best_of_n`) with bounded concurrency, critical-path tracking, and Context-Sharding reduction.",
      schema_obj(
        [
          ("goal", str_prop("High-level objective for the Swarm run.")),
          (
            "strategy",
            str_prop("Strategy: 'review_panel', 'map_reduce', or 'best_of_n'."),
          ),
          ("shards", shards_prop),
          ("write_mode", write_mode_prop),
        ],
        ["goal", "strategy"],
      ),
      @posoco.ExecutionPolicy::Sequential,
    ),
    swarm_tool_def(
      "swarm_status",
      "Inspect the active or specified Swarm run's progress, critical-path latency, token usage, and per-worker summaries.",
      schema_obj([("run_id", str_prop("Optional Swarm run id."))], []),
      @posoco.ExecutionPolicy::Parallel,
    ),
    swarm_tool_def(
      "swarm_select_winner",
      "Select the winning candidate worker in a `best_of_n` or write-mode Swarm awaiting settlement.",
      schema_obj(
        [
          ("run_id", str_prop("Optional Swarm run id (defaults to active).")),
          ("worker_id", str_prop("Winning worker id (e.g. 'w1').")),
        ],
        ["worker_id"],
      ),
      @posoco.ExecutionPolicy::Sequential,
    ),
    swarm_tool_def(
      "swarm_deliver",
      "Deliver the selected winning Swarm worker's isolated workspace (gated by UiPort confirmation) and discard all other candidates.",
      schema_obj(
        [
          ("run_id", str_prop("Optional Swarm run id (defaults to active).")),
          ("worker_id", str_prop("Optional worker id override.")),
        ],
        [],
      ),
      @posoco.ExecutionPolicy::Sequential,
    ),
    swarm_tool_def(
      "swarm_discard",
      "Discard a Swarm run and release all workspace leases.",
      schema_obj([("run_id", str_prop("Optional Swarm run id."))], []),
      @posoco.ExecutionPolicy::Sequential,
    ),
    swarm_tool_def(
      "swarm_cancel",
      "Cancel a running Swarm and stop active workers.",
      schema_obj([("run_id", str_prop("Optional Swarm run id."))], []),
      @posoco.ExecutionPolicy::Sequential,
    ),
  ]
}

///|
pub impl @posoco.ToolProvider for SwarmExtension with fn list_tools(
  _self : SwarmExtension,
) -> Array[@posoco.ToolDef] {
  swarm_tool_defs()
}

///|
pub impl @posoco.ToolProvider for SwarmExtension with fn execute(
  self : SwarmExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let tool_name = ctx.name.to_string()
  let fields = match ctx.arguments {
    Json::Object(f) => f
    _ => Map::from_array([])
  }
  match tool_name {
    "swarm_run" => {
      let goal = match opt_str(fields, "goal") {
        Some(g) => g
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="swarm_run requires a non-empty 'goal'",
            structured=None,
          )
      }
      let strat_raw = opt_str(fields, "strategy").unwrap_or("review_panel")
      let strategy = match SwarmStrategy::parse(strat_raw) {
        Some(s) => s
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="unsupported Swarm strategy: '\{strat_raw}' (expected review_panel, map_reduce, or best_of_n)",
            structured=None,
          )
      }
      let write_mode = opt_bool(fields, "write_mode", false)
      let shards = parse_shards_from_json(fields, goal, strategy)
      match self.start_run(goal, strategy, shards, write_mode~) {
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        Ok(snap) => {
          let meta = Json::object(
            Map::from_array([
              ("run_id", Json::string(snap.run_id)),
              ("strategy", Json::string(snap.strategy.as_word())),
              ("status", Json::string(snap.status.as_word())),
              ("critical_path_ms", Json::number(snap.critical_path_ms.to_double())),
              ("total_tokens", Json::number(snap.total_tokens.to_double())),
            ]),
          )
          @posoco.ToolOutcome::Success(
            content=snap.reduced_summary,
            structured=Some(meta),
          )
        }
      }
    }
    "swarm_status" =>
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
    "swarm_select_winner" =>
      match self.apply_ui_action("swarm.winner.select", Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Selected winning Swarm candidate.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    "swarm_deliver" =>
      match self.apply_ui_action("swarm.deliver", Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Delivered selected Swarm winner and cleaned up remaining workspaces.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    "swarm_discard" =>
      match self.apply_ui_action("swarm.discard", Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Discarded Swarm run and released all workspace leases.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    "swarm_cancel" =>
      match self.apply_ui_action("swarm.cancel", Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Cancelled Swarm run.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    _ => raise @posoco.RuntimeError::UnknownTool(tool_name)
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
      description: "Launch or control ephemeral Swarm runs (review, bestof, status, deliver, discard, cancel).",
      category: "swarm",
      ctype: @posoco.CommandType::Action,
      params: [
        @posoco.CommandParam::{
          name: "action",
          label: "Action",
          description: "Subcommand: status, review, bestof, deliver, discard, or cancel.",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: Some(Json::string("status")),
          choices: Some([
            "status", "review", "bestof", "deliver", "discard", "cancel",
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
    raise @posoco.CommandError::UnknownCommand(id)
  }
  let fields = match args {
    Json::Object(f) => f
    _ => Map::from_array([])
  }
  let action = opt_str(fields, "action").unwrap_or("status")
  let target = opt_str(fields, "target")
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
        self.start_run(goal, SwarmStrategy::ReviewPanel, shards, write_mode=false) {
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
      match self.start_run(goal, SwarmStrategy::BestOfN, shards, write_mode=true) {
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
        Some(w) => Json::object(Map::from_array([("worker_id", Json::string(w))]))
        None => Json::object(Map::from_array([]))
      }
      match self.apply_ui_action("swarm.deliver", Some(payload)) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Delivered selected Swarm winner.",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "discard" | "cancel" =>
      match self.apply_ui_action("swarm." + action, None) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Swarm run \{action}ed and leases released.",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    other =>
      @posoco.CommandOutcome::Failure(
        reason="unknown /swarm action '\{other}'",
      )
  }
}

///|
pub impl @posoco.SystemPromptContributor for SwarmExtension with fn system_prompt(
  self : SwarmExtension,
) -> String {
  "Ephemeral Agent Swarm (`swarm_run`) is available (max_workers=\{self.budget.max_workers}, max_concurrency=\{self.budget.max_concurrency}, workspace_provider=\{self.workspace_provider.provider_name()}). Skip Swarm for small single-file edits; use `review_panel` for read-only multi-angle audits, `map_reduce` for independent batch sharding, and `best_of_n` for competitive exploration on isolated workspaces followed by `swarm_deliver` or `swarm_discard`."
}

///|
pub impl @posoco.Lifecycle for SwarmExtension with fn on_compose(
  self : SwarmExtension,
  ctx : @posoco.CompositionView,
) -> Unit raise @posoco.CompositionError {
  self.ui_resources = ctx.ui_resources()
  self.ui = ctx.ui()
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
  self.runs.each(fn(_id, snap) {
    if snap.status == SwarmRunStatus::Running ||
      snap.status == SwarmRunStatus::AwaitingSelection {
      for w in snap.workers {
        match w.workspace {
          Some(lease) => ignore(self.workspace_provider.release(lease))
          None => ()
        }
      }
    }
  })
  self.ui_resources = None
  self.ui = None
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
    requires=[@posoco.Capability::Ui],
    tools=[self as &@posoco.ToolProvider],
    lifecycle=[self as &@posoco.Lifecycle],
    commands=[self as &@posoco.CommandPort],
    prompt_contributors=[self as &@posoco.SystemPromptContributor],
  )
}

///|
pub extend SwarmExtension with @posoco.ToolProvider::{list_tools, execute}

///|
pub extend SwarmExtension with @posoco.CommandPort::{commands, invoke}

///|
pub extend SwarmExtension with @posoco.SystemPromptContributor::{system_prompt}

///|
pub extend SwarmExtension with @posoco.Lifecycle::{on_compose, on_shutdown}

///|
pub extend SwarmExtension with @posoco.Extension::{extension_id, manifest}
