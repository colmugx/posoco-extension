///|
/// `LayerFsExtension` — Posoco extension implementing `Extension`, `Lifecycle`,
/// `ToolProvider`, `CommandPort`, and `SystemPromptContributor`, wired to:
/// - `UiResource` (`@posoco.UiResources`) for workspace, Swarm graph, and call log
/// - `UiHost` bidirectional `ui_resource_action` via `set_action_handler`
/// - `UiPort` (`@posoco.UiPort`) fail-closed confirmation on destructive actions

///|
pub struct LayerFsExtension {
  backend : &LayerFsBackend
  mut config : LayerFsConfig
  session_id : String
  mut ui_resources : @posoco.UiResources?
  mut ui : &@posoco.UiPort?
  mut confirm_override : (async (String) -> Result[Bool, String])?
  branches : Map[String, SwarmBranchRecord]
  checkpoints : Array[TurnCheckpoint]
  leases : Array[LayerFsLease]
  call_log : Array[LayerFsCallLogEntry]
  mut call_seq : Int32
  mut last_workspace : LayerFsWorkspaceSnapshot?
}

///|
pub fn LayerFsExtension::new(
  backend : &LayerFsBackend,
  config? : LayerFsConfig,
  session_id~ : String = "",
) -> LayerFsExtension {
  let cfg = match config {
    Some(c) => c
    None => LayerFsConfig::default()
  }
  {
    backend,
    config: cfg,
    session_id,
    ui_resources: None,
    ui: None,
    confirm_override: None,
    branches: Map::from_array([]),
    checkpoints: [],
    leases: [],
    call_log: [],
    call_seq: 0,
    last_workspace: None,
  }
}

///|
pub fn LayerFsExtension::config(self : LayerFsExtension) -> LayerFsConfig {
  self.config
}

///|
pub fn LayerFsExtension::call_log_entries(
  self : LayerFsExtension,
) -> Array[LayerFsCallLogEntry] {
  self.call_log.copy()
}

///|
pub fn LayerFsExtension::graph_snapshot(
  self : LayerFsExtension,
) -> LayerFsGraphSnapshot {
  let items : Array[SwarmBranchRecord] = []
  self.branches.each(fn(_k, v) { items.push(v) })
  {
    project: self.config.project,
    base_branch: self.config.base_branch,
    branches: items,
    checkpoints: self.checkpoints.copy(),
  }
}

///|
pub fn LayerFsExtension::workspace_snapshot_cached(
  self : LayerFsExtension,
) -> LayerFsWorkspaceSnapshot {
  match self.last_workspace {
    Some(snap) => snap
    None =>
      {
        project: self.config.project,
        machine: self.config.machine,
        store: self.config.store,
        base_branch: self.config.base_branch,
        doctor: LayerFsDoctorReport::unknown(),
        workspaces: [],
        orphan_count: 0,
      }
  }
}

///|
fn LayerFsExtension::record_call(
  self : LayerFsExtension,
  command : String,
  caller : String,
  exit_code : Int32,
  outcome : String,
  detail : String,
  duration_ms~ : Int64 = 0L,
) -> Unit {
  self.call_seq += 1
  self.call_log.push({
    seq: self.call_seq,
    command,
    caller,
    exit_code,
    outcome,
    duration_ms,
    detail,
  })
  let limit = if self.config.max_call_log > 0 {
    self.config.max_call_log
  } else {
    50
  }
  while self.call_log.length() > limit {
    ignore(self.call_log.remove(0))
  }
}

///|
fn LayerFsExtension::publish_all_resources(self : LayerFsExtension) -> Unit {
  match self.ui_resources {
    Some(res) => {
      ignore(
        res.publish(
          draft=workspace_ui_resource_draft(
            self.workspace_snapshot_cached(),
            session_id=self.session_id,
          ),
        ),
      )
      ignore(
        res.publish(
          draft=graph_ui_resource_draft(
            self.graph_snapshot(),
            session_id=self.session_id,
          ),
        ),
      )
      ignore(
        res.publish(
          draft=call_log_ui_resource_draft(
            self.call_log,
            session_id=self.session_id,
          ),
        ),
      )
    }
    None => ()
  }
}

///|
fn LayerFsExtension::track_lease(
  self : LayerFsExtension,
  branch : String,
  workspace_path : String,
  caller : String,
) -> Unit {
  for lease in self.leases {
    if lease.branch == branch && lease.caller == caller {
      return
    }
  }
  self.leases.push({ branch, workspace_path, caller })
}

///|
fn LayerFsExtension::drop_lease(
  self : LayerFsExtension,
  branch : String,
) -> Unit {
  let mut idx = 0
  while idx < self.leases.length() {
    if self.leases[idx].branch == branch {
      ignore(self.leases.remove(idx))
    } else {
      idx += 1
    }
  }
}

///|
/// Fail-closed `UiPort` confirmation gate for destructive or host-mutating
/// LayerFS operations (`branch.deliver`, `branch.discard`, `turn.rewind`,
/// `orphans.cleanup`).
async fn LayerFsExtension::confirm_destructive(
  self : LayerFsExtension,
  prompt : String,
) -> Result[Unit, String] noraise {
  if !self.config.require_ui_confirmation {
    return Ok(())
  }
  match self.confirm_override {
    Some(f) =>
      match f(prompt) {
        Ok(true) => return Ok(())
        Ok(false) => return Err("User declined LayerFS action: " + prompt)
        Err(err) => return Err(err)
      }
    None => ()
  }
  match self.ui {
    None =>
      Err(
        "UiPort confirmation required for destructive LayerFS action, but no UiPort is attached",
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
        _ => Err("User declined LayerFS action: " + prompt)
      }
    }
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
fn str_array(fields : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match fields.get(key) {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::String(s) => out.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn LayerFsExtension::effective_caller(
  self : LayerFsExtension,
  agent_id : String?,
) -> String {
  match agent_id {
    Some(a) if !a.trim().is_empty() =>
      self.config.caller + ":" + a.trim().to_owned()
    _ => self.config.caller
  }
}

///|
async fn LayerFsExtension::refresh_state(
  self : LayerFsExtension,
) -> Result[LayerFsWorkspaceSnapshot, String] noraise {
  match self.backend.workspace_snapshot(self.config) {
    Err(err) => {
      self.record_call(
        "workspace status",
        self.config.caller,
        1,
        "error",
        err,
      )
      self.publish_all_resources()
      Err(err)
    }
    Ok(snap) => {
      self.last_workspace = Some(snap)
      match self.backend.list_branches(self.config) {
        Ok(list) => {
          self.branches.clear()
          for b in list {
            self.branches[b.branch] = b
          }
        }
        Err(_) => ()
      }
      self.record_call(
        "workspace status",
        self.config.caller,
        0,
        "ok",
        "project=\{snap.project}, workspaces=\{snap.workspaces.length()}",
      )
      self.publish_all_resources()
      Ok(snap)
    }
  }
}

///|
/// Handle bidirectional `UiHost` `ui_resource_action` invocations from Scena /
/// Cetas UI cards and republish all affected `UiResourceDraft`s.
pub async fn LayerFsExtension::apply_ui_action(
  self : LayerFsExtension,
  action : String,
  payload : Json?,
) -> Result[Unit, String] noraise {
  let fields = match payload {
    Some(Json::Object(f)) => f
    _ => Map::from_array([])
  }
  match action {
    "doctor.run" =>
      match self.backend.doctor(self.config) {
        Err(err) => {
          self.record_call("home doctor", self.config.caller, 1, "error", err)
          self.publish_all_resources()
          Err(err)
        }
        Ok(doc) => {
          let prev = self.workspace_snapshot_cached()
          self.last_workspace = Some({ ..prev, doctor: doc })
          self.record_call(
            "home doctor",
            self.config.caller,
            0,
            "ok",
            "installed=\{doc.installed}, machine_ready=\{doc.machine_ready}, store_ready=\{doc.store_ready}",
          )
          self.publish_all_resources()
          Ok(())
        }
      }
    "project.bind" => {
      let project = match opt_str(fields, "project") {
        Some(p) => p
        None => return Err("project.bind requires 'project'")
      }
      let machine = opt_str(fields, "machine").unwrap_or(self.config.machine)
      let store = opt_str(fields, "store").unwrap_or(self.config.store)
      let base_branch = opt_str(fields, "base_branch").unwrap_or(
        self.config.base_branch,
      )
      self.config = { ..self.config, project, machine, store, base_branch }
      match self.refresh_state() {
        Ok(_) => Ok(())
        Err(err) => Err(err)
      }
    }
    "workspace.unmount" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None => return Err("workspace.unmount requires 'branch'")
      }
      match self.backend.unmount_workspace(self.config, branch, self.config.caller) {
        Err(err) => {
          self.record_call(
            "workspace unmount " + branch,
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          Err(err)
        }
        Ok(_) => {
          self.drop_lease(branch)
          self.record_call(
            "workspace unmount " + branch,
            self.config.caller,
            0,
            "ok",
            "unmounted " + branch,
          )
          ignore(self.refresh_state())
          Ok(())
        }
      }
    }
    "orphans.cleanup" => {
      match
        self.confirm_destructive(
          "Clean up orphan LayerFS leases owned by '\{self.config.caller}'?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      match self.backend.cleanup_orphans(self.config, self.config.caller) {
        Err(err) => {
          self.record_call(
            "workspace cleanup",
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          Err(err)
        }
        Ok(removed) => {
          self.record_call(
            "workspace cleanup",
            self.config.caller,
            0,
            "ok",
            "cleaned \{removed} orphan lease(s)",
          )
          ignore(self.refresh_state())
          Ok(())
        }
      }
    }
    "branch.diff" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None => return Err("branch.diff requires 'branch'")
      }
      let base = opt_str(fields, "base_branch").unwrap_or(self.config.base_branch)
      match self.backend.diff_branch(self.config, branch, base) {
        Err(err) => {
          self.record_call(
            "branch diff " + branch,
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          Err(err)
        }
        Ok(diff) => {
          match self.branches.get(branch) {
            Some(rec) =>
              self.branches[branch] = {
                ..rec,
                files_changed: diff.files_changed,
                insertions: diff.insertions,
                deletions: diff.deletions,
                summary: diff.patch_summary,
              }
            None => ()
          }
          self.record_call(
            "branch diff " + branch,
            self.config.caller,
            0,
            "ok",
            "\{diff.files_changed} files (+\{diff.insertions}/-\{diff.deletions})",
          )
          self.publish_all_resources()
          Ok(())
        }
      }
    }
    "branch.deliver" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None => return Err("branch.deliver requires 'branch'")
      }
      let target = opt_str(fields, "target_branch").unwrap_or(
        self.config.base_branch,
      )
      match
        self.confirm_destructive(
          "Deliver LayerFS branch '\{branch}' into target '\{target}'?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      match
        self.backend.deliver_branch(
          self.config,
          branch,
          target,
          self.config.caller,
        ) {
        Err(err) => {
          self.record_call(
            "branch deliver " + branch,
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          Err(err)
        }
        Ok(detail) => {
          match self.branches.get(branch) {
            Some(rec) =>
              self.branches[branch] = {
                ..rec,
                status: SwarmBranchStatus::Delivered,
                summary: detail,
              }
            None => ()
          }
          self.drop_lease(branch)
          self.record_call(
            "branch deliver " + branch,
            self.config.caller,
            0,
            "delivered",
            detail,
          )
          self.publish_all_resources()
          Ok(())
        }
      }
    }
    "branch.discard" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None => return Err("branch.discard requires 'branch'")
      }
      match
        self.confirm_destructive(
          "Discard LayerFS Swarm branch '\{branch}' and unmount its workspace?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      match
        self.backend.discard_branch(self.config, branch, self.config.caller) {
        Err(err) => {
          self.record_call(
            "branch discard " + branch,
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          Err(err)
        }
        Ok(_) => {
          match self.branches.get(branch) {
            Some(rec) =>
              self.branches[branch] = {
                ..rec,
                status: SwarmBranchStatus::Discarded,
              }
            None => ()
          }
          self.drop_lease(branch)
          self.record_call(
            "branch discard " + branch,
            self.config.caller,
            0,
            "discarded",
            "discarded " + branch,
          )
          self.publish_all_resources()
          Ok(())
        }
      }
    }
    "checkpoint.create" => {
      let branch = opt_str(fields, "branch").unwrap_or(self.config.base_branch)
      let message = opt_str(fields, "message").unwrap_or("Manual checkpoint")
      match
        self.backend.commit_workspace(
          self.config,
          branch,
          message,
          self.config.caller,
        ) {
        Err(err) => {
          self.record_call(
            "workspace commit " + branch,
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          Err(err)
        }
        Ok(cp) => {
          self.checkpoints.push(cp)
          self.record_call(
            "workspace commit " + branch,
            self.config.caller,
            0,
            "checkpoint",
            cp.commit_id + ": " + cp.label,
          )
          self.publish_all_resources()
          Ok(())
        }
      }
    }
    "turn.rewind" => {
      let branch = opt_str(fields, "branch").unwrap_or(self.config.base_branch)
      let commit_id = match opt_str(fields, "commit_id") {
        Some(c) => c
        None => return Err("turn.rewind requires 'commit_id'")
      }
      match
        self.confirm_destructive(
          "Rewind LayerFS branch '\{branch}' back to checkpoint '\{commit_id}'?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      match
        self.backend.rewind_to_checkpoint(
          self.config,
          branch,
          commit_id,
          self.config.caller,
        ) {
        Err(err) => {
          self.record_call(
            "branch rewind " + branch,
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          Err(err)
        }
        Ok(_) => {
          self.record_call(
            "branch rewind " + branch,
            self.config.caller,
            0,
            "rewound",
            "rewound \{branch} -> \{commit_id}",
          )
          self.publish_all_resources()
          Ok(())
        }
      }
    }
    "log.clear" => {
      self.call_log.clear()
      self.publish_all_resources()
      Ok(())
    }
    other => Err("unknown layerfs ui action '\{other}'")
  }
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
fn layerfs_tool_def(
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
fn layerfs_tool_defs() -> Array[@posoco.ToolDef] {
  let args_prop = Json::object(
    Map::from_array([
      ("type", Json::string("array")),
      ("items", Json::object(Map::from_array([("type", Json::string("string"))]))),
      (
        "description",
        Json::string("Command arguments (flags '--force' / '-f' are blocked)."),
      ),
    ]),
  )
  [
    layerfs_tool_def(
      "layerfs_status",
      "Inspect bound LayerFS project, machine/store doctor status, mounted workspaces, and active Swarm branch count.",
      schema_obj([], []),
      @posoco.ExecutionPolicy::Parallel,
    ),
    layerfs_tool_def(
      "layerfs_branch_fork",
      "Fork an isolated LayerFS Swarm branch and mount a dedicated workspace for a subagent or parallel worker.",
      schema_obj(
        [
          ("branch", str_prop("New LayerFS branch name (e.g. swarm/worker-1).")),
          (
            "parent_branch",
            str_prop("Optional parent branch (defaults to configured base_branch)."),
          ),
          ("agent_id", str_prop("Subagent or worker identifier.")),
          ("role", str_prop("Short role label for this Swarm worker.")),
        ],
        ["branch"],
      ),
      @posoco.ExecutionPolicy::Sequential,
    ),
    layerfs_tool_def(
      "layerfs_branch_list",
      "List all LayerFS Swarm branches tracked for the bound project along with their workspace paths and status.",
      schema_obj([], []),
      @posoco.ExecutionPolicy::Parallel,
    ),
    layerfs_tool_def(
      "layerfs_workspace_commit",
      "Create a LayerFS Turn checkpoint commit inside a workspace branch for safe rollback.",
      schema_obj(
        [
          ("branch", str_prop("Target LayerFS branch name.")),
          ("message", str_prop("Checkpoint commit message.")),
        ],
        ["message"],
      ),
      @posoco.ExecutionPolicy::Sequential,
    ),
    layerfs_tool_def(
      "layerfs_branch_diff",
      "Inspect file-level diff summary and stats between a LayerFS Swarm branch and its base branch.",
      schema_obj(
        [
          ("branch", str_prop("LayerFS branch to diff.")),
          ("base_branch", str_prop("Optional base branch to diff against.")),
        ],
        ["branch"],
      ),
      @posoco.ExecutionPolicy::Parallel,
    ),
    layerfs_tool_def(
      "layerfs_workspace_exec",
      "Execute a command inside an isolated LayerFS workspace. Blocks '--force'/'-f' and flags Exit Code 3 for state reconciliation.",
      schema_obj(
        [
          ("branch", str_prop("LayerFS branch whose mounted workspace to run in.")),
          ("program", str_prop("Executable to run inside the workspace.")),
          ("args", args_prop),
          ("agent_id", str_prop("Optional worker/agent id for caller attribution.")),
        ],
        ["branch", "program"],
      ),
      @posoco.ExecutionPolicy::Sequential,
    ),
    layerfs_tool_def(
      "layerfs_deliver",
      "Deliver a reviewed LayerFS Swarm branch back into the target branch (requires UiPort confirmation when enabled).",
      schema_obj(
        [
          ("branch", str_prop("Reviewed LayerFS branch to deliver.")),
          (
            "target_branch",
            str_prop("Target branch (defaults to configured base_branch)."),
          ),
        ],
        ["branch"],
      ),
      @posoco.ExecutionPolicy::Sequential,
    ),
    layerfs_tool_def(
      "layerfs_discard",
      "Discard a LayerFS Swarm branch and unmount its workspace (requires UiPort confirmation when enabled).",
      schema_obj([("branch", str_prop("LayerFS branch to discard."))], ["branch"]),
      @posoco.ExecutionPolicy::Sequential,
    ),
    layerfs_tool_def(
      "layerfs_rewind",
      "Rewind a LayerFS workspace branch to a prior Turn checkpoint commit (requires UiPort confirmation when enabled).",
      schema_obj(
        [
          ("branch", str_prop("LayerFS branch to rewind.")),
          ("commit_id", str_prop("Target checkpoint commit id.")),
        ],
        ["commit_id"],
      ),
      @posoco.ExecutionPolicy::Sequential,
    ),
  ]
}

///|
pub impl @posoco.ToolProvider for LayerFsExtension with fn list_tools(
  _self : LayerFsExtension,
) -> Array[@posoco.ToolDef] {
  layerfs_tool_defs()
}

///|
pub impl @posoco.ToolProvider for LayerFsExtension with fn execute(
  self : LayerFsExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let tool_name = ctx.name.to_string()
  let fields = match ctx.arguments {
    Json::Object(f) => f
    _ => Map::from_array([])
  }
  match tool_name {
    "layerfs_status" =>
      match self.refresh_state() {
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        Ok(snap) => {
          let meta = Json::object(
            Map::from_array([
              ("project", Json::string(snap.project)),
              ("machine", Json::string(snap.machine)),
              ("store", Json::string(snap.store)),
              ("base_branch", Json::string(snap.base_branch)),
              ("workspaces", Json::number(snap.workspaces.length().to_double())),
              ("branches", Json::number(self.branches.length().to_double())),
              ("orphan_count", Json::number(snap.orphan_count.to_double())),
            ]),
          )
          @posoco.ToolOutcome::Success(
            content="LayerFS project '\{snap.project}' [machine=\{snap.machine}, store=\{snap.store}]: \{snap.workspaces.length()} workspace(s), \{self.branches.length()} tracked branch(es), \{snap.orphan_count} orphan(s).",
            structured=Some(meta),
          )
        }
      }
    "layerfs_branch_fork" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs_branch_fork requires a non-empty 'branch'",
            structured=None,
          )
      }
      let parent_branch = opt_str(fields, "parent_branch").unwrap_or(
        self.config.base_branch,
      )
      let agent_id = opt_str(fields, "agent_id").unwrap_or("worker")
      let role = opt_str(fields, "role").unwrap_or("swarm")
      let caller = self.effective_caller(Some(agent_id))
      match
        self.backend.fork_branch(
          self.config,
          branch,
          parent_branch,
          agent_id,
          role,
          caller,
        ) {
        Err(err) => {
          self.record_call("branch create " + branch, caller, 1, "error", err)
          self.publish_all_resources()
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        }
        Ok(rec) => {
          self.branches[rec.branch] = rec
          self.track_lease(rec.branch, rec.workspace_path, rec.caller)
          self.record_call(
            "branch create " + rec.branch,
            rec.caller,
            0,
            "ok",
            "mounted at " + rec.workspace_path,
          )
          self.publish_all_resources()
          let meta = Json::object(
            Map::from_array([
              ("branch", Json::string(rec.branch)),
              ("parent_branch", Json::string(rec.parent_branch)),
              ("workspace_path", Json::string(rec.workspace_path)),
              ("caller", Json::string(rec.caller)),
              ("status", Json::string(rec.status.status_word())),
            ]),
          )
          @posoco.ToolOutcome::Success(
            content="Forked LayerFS branch '\{rec.branch}' from '\{rec.parent_branch}' mounted at \{rec.workspace_path} (caller=\{rec.caller}).",
            structured=Some(meta),
          )
        }
      }
    }
    "layerfs_branch_list" =>
      match self.backend.list_branches(self.config) {
        Err(err) => {
          self.record_call("branch list", self.config.caller, 1, "error", err)
          self.publish_all_resources()
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        }
        Ok(list) => {
          self.branches.clear()
          for b in list {
            self.branches[b.branch] = b
          }
          self.record_call(
            "branch list",
            self.config.caller,
            0,
            "ok",
            "\{list.length()} branch(es)",
          )
          self.publish_all_resources()
          let lines : Array[String] = []
          for b in list {
            lines.push(
              "- \{b.branch} [\{b.status.status_word()}] agent=\{b.agent_id} ws=\{b.workspace_path} (+\{b.insertions}/-\{b.deletions})",
            )
          }
          let body = if lines.is_empty() {
            "No LayerFS Swarm branches."
          } else {
            lines.join("\n")
          }
          @posoco.ToolOutcome::Success(content=body, structured=None)
        }
      }
    "layerfs_workspace_commit" => {
      let branch = opt_str(fields, "branch").unwrap_or(self.config.base_branch)
      let message = match opt_str(fields, "message") {
        Some(m) => m
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs_workspace_commit requires 'message'",
            structured=None,
          )
      }
      match
        self.backend.commit_workspace(
          self.config,
          branch,
          message,
          self.config.caller,
        ) {
        Err(err) => {
          self.record_call(
            "workspace commit " + branch,
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        }
        Ok(cp) => {
          self.checkpoints.push(cp)
          self.record_call(
            "workspace commit " + branch,
            self.config.caller,
            0,
            "checkpoint",
            cp.commit_id + ": " + cp.label,
          )
          self.publish_all_resources()
          let meta = Json::object(
            Map::from_array([
              ("branch", Json::string(cp.branch)),
              ("commit_id", Json::string(cp.commit_id)),
              ("turn_index", Json::number(cp.turn_index.to_double())),
              ("label", Json::string(cp.label)),
            ]),
          )
          @posoco.ToolOutcome::Success(
            content="Committed LayerFS checkpoint \{cp.commit_id} on '\{cp.branch}': \{cp.label}",
            structured=Some(meta),
          )
        }
      }
    }
    "layerfs_branch_diff" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs_branch_diff requires 'branch'",
            structured=None,
          )
      }
      let base = opt_str(fields, "base_branch").unwrap_or(self.config.base_branch)
      match self.backend.diff_branch(self.config, branch, base) {
        Err(err) => {
          self.record_call(
            "branch diff " + branch,
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        }
        Ok(diff) => {
          match self.branches.get(branch) {
            Some(rec) =>
              self.branches[branch] = {
                ..rec,
                files_changed: diff.files_changed,
                insertions: diff.insertions,
                deletions: diff.deletions,
                summary: diff.patch_summary,
              }
            None => ()
          }
          self.record_call(
            "branch diff " + branch,
            self.config.caller,
            0,
            "ok",
            "\{diff.files_changed} files (+\{diff.insertions}/-\{diff.deletions})",
          )
          self.publish_all_resources()
          let meta = Json::object(
            Map::from_array([
              ("branch", Json::string(diff.branch)),
              ("base_branch", Json::string(diff.base_branch)),
              ("files_changed", Json::number(diff.files_changed.to_double())),
              ("insertions", Json::number(diff.insertions.to_double())),
              ("deletions", Json::number(diff.deletions.to_double())),
              ("patch_summary", Json::string(diff.patch_summary)),
            ]),
          )
          @posoco.ToolOutcome::Success(
            content="Diff \{diff.branch} vs \{diff.base_branch}: \{diff.files_changed} file(s), +\{diff.insertions}/-\{diff.deletions}. \{diff.patch_summary}",
            structured=Some(meta),
          )
        }
      }
    }
    "layerfs_workspace_exec" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs_workspace_exec requires 'branch'",
            structured=None,
          )
      }
      let program = match opt_str(fields, "program") {
        Some(p) => p
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs_workspace_exec requires 'program'",
            structured=None,
          )
      }
      let args = str_array(fields, "args")
      if program == "layerfs" && is_force_flag_blocked(args) {
        return @posoco.ToolOutcome::ToolReportedError(
          content="Blocked '--force'/'-f' in layerfs_workspace_exec per LayerFS safety rules.",
          structured=None,
        )
      }
      let caller = self.effective_caller(opt_str(fields, "agent_id"))
      match
        self.backend.exec_in_workspace(self.config, branch, program, args, caller) {
        Err(err) => {
          self.record_call(
            "workspace exec " + branch + " " + program,
            caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        }
        Ok(out) => {
          let outcome_word = if out.exit_code == EXIT_CODE_OUTCOME_UNKNOWN {
            "outcome_unknown"
          } else if out.exit_code == 0 {
            "ok"
          } else {
            "failed"
          }
          if out.exit_code == EXIT_CODE_OUTCOME_UNKNOWN {
            match self.branches.get(branch) {
              Some(rec) =>
                self.branches[branch] = {
                  ..rec,
                  status: SwarmBranchStatus::Uncertain,
                }
              None => ()
            }
          }
          self.record_call(
            "workspace exec " + branch + " " + program,
            caller,
            out.exit_code,
            outcome_word,
            if out.stderr.is_empty() { out.stdout } else { out.stderr },
            duration_ms=out.duration_ms,
          )
          self.publish_all_resources()
          let meta = Json::object(
            Map::from_array([
              ("branch", Json::string(branch)),
              ("exit_code", Json::number(out.exit_code.to_double())),
              (
                "outcome_unknown",
                Json::boolean(out.exit_code == EXIT_CODE_OUTCOME_UNKNOWN),
              ),
              ("stdout", Json::string(out.stdout)),
              ("stderr", Json::string(out.stderr)),
            ]),
          )
          if out.exit_code == EXIT_CODE_OUTCOME_UNKNOWN {
            @posoco.ToolOutcome::ToolReportedError(
              content="Exit code 3 (outcome unknown) on branch '\{branch}'. Do NOT blindly retry — run `layerfs_status` or `layerfs_branch_list` to reconcile state first.\n\{out.stderr}",
              structured=Some(meta),
            )
          } else {
            @posoco.ToolOutcome::Success(
              content="exit_code=\{out.exit_code}\n\{out.stdout}",
              structured=Some(meta),
            )
          }
        }
      }
    }
    "layerfs_deliver" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs_deliver requires 'branch'",
            structured=None,
          )
      }
      let target = opt_str(fields, "target_branch").unwrap_or(
        self.config.base_branch,
      )
      match
        self.apply_ui_action(
          "branch.deliver",
          Some(
            Json::object(
              Map::from_array([
                ("branch", Json::string(branch)),
                ("target_branch", Json::string(target)),
              ]),
            ),
          ),
        ) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Delivered LayerFS branch '\{branch}' into '\{target}'.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "layerfs_discard" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs_discard requires 'branch'",
            structured=None,
          )
      }
      match
        self.apply_ui_action(
          "branch.discard",
          Some(Json::object(Map::from_array([("branch", Json::string(branch))]))),
        ) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Discarded LayerFS branch '\{branch}'.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "layerfs_rewind" => {
      let branch = opt_str(fields, "branch").unwrap_or(self.config.base_branch)
      let commit_id = match opt_str(fields, "commit_id") {
        Some(c) => c
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs_rewind requires 'commit_id'",
            structured=None,
          )
      }
      match
        self.apply_ui_action(
          "turn.rewind",
          Some(
            Json::object(
              Map::from_array([
                ("branch", Json::string(branch)),
                ("commit_id", Json::string(commit_id)),
              ]),
            ),
          ),
        ) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Rewound LayerFS branch '\{branch}' to checkpoint '\{commit_id}'.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    _ => raise @posoco.RuntimeError::UnknownTool(tool_name)
  }
}

///|
pub impl @posoco.CommandPort for LayerFsExtension with fn commands(
  _self : LayerFsExtension,
) -> Array[@posoco.CommandDef] {
  [
    @posoco.CommandDef::{
      id: "layerfs",
      label: "LayerFS Workspace VCS",
      description: "Inspect or control LayerFS workspace bindings, doctor checks, Swarm branches, checkpoints, and rewind.",
      category: "layerfs",
      ctype: @posoco.CommandType::Action,
      params: [
        @posoco.CommandParam::{
          name: "action",
          label: "Action",
          description: "Subcommand: status, bind, doctor, branch, checkpoint, rewind, deliver, or discard.",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: Some(Json::string("status")),
          choices: Some([
            "status", "bind", "doctor", "branch", "checkpoint", "rewind", "deliver",
            "discard",
          ]),
          positional: true,
        },
        @posoco.CommandParam::{
          name: "target",
          label: "Target",
          description: "Project name (bind), branch name (branch/deliver/discard), or commit id (rewind).",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: None,
          choices: None,
          positional: true,
        },
        @posoco.CommandParam::{
          name: "message",
          label: "Message",
          description: "Optional checkpoint message or target branch.",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: None,
          choices: None,
          positional: false,
        },
      ],
      aliases: ["lfs"],
      shortcut: None,
      icon: None,
      visible: true,
      metadata: None,
    },
  ]
}

///|
pub impl @posoco.CommandPort for LayerFsExtension with fn invoke(
  self : LayerFsExtension,
  id : String,
  args : Json,
) -> @posoco.CommandOutcome raise @posoco.CommandError {
  if id != "layerfs" && id != "lfs" {
    raise @posoco.CommandError::UnknownCommand(id)
  }
  let fields = match args {
    Json::Object(f) => f
    _ => Map::from_array([])
  }
  let action = opt_str(fields, "action").unwrap_or("status")
  let target = opt_str(fields, "target")
  let message = opt_str(fields, "message")
  match action {
    "status" =>
      match self.refresh_state() {
        Ok(snap) =>
          @posoco.CommandOutcome::Success(
            feedback="LayerFS project='\{snap.project}' machine='\{snap.machine}' store='\{snap.store}' workspaces=\{snap.workspaces.length()} branches=\{self.branches.length()}",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    "doctor" =>
      match self.apply_ui_action("doctor.run", None) {
        Ok(_) => {
          let doc = self.workspace_snapshot_cached().doctor
          @posoco.CommandOutcome::Success(
            feedback="LayerFS doctor: installed=\{doc.installed}, version=\{doc.version}, machine_ready=\{doc.machine_ready}, store_ready=\{doc.store_ready}",
            structured=None,
            ui_hint=None,
          )
        }
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    "bind" => {
      let project = match target {
        Some(p) => p
        None =>
          return @posoco.CommandOutcome::Failure(
            reason="/layerfs bind requires a project name",
          )
      }
      match
        self.apply_ui_action(
          "project.bind",
          Some(Json::object(Map::from_array([("project", Json::string(project))]))),
        ) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Bound LayerFS project to '\{project}'.",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "branch" => {
      let branch = match target {
        Some(b) => b
        None =>
          return @posoco.CommandOutcome::Failure(
            reason="/layerfs branch requires a branch name",
          )
      }
      match
        self.backend.fork_branch(
          self.config,
          branch,
          self.config.base_branch,
          "manual",
          "user",
          self.config.caller,
        ) {
        Ok(rec) => {
          self.branches[rec.branch] = rec
          self.track_lease(rec.branch, rec.workspace_path, rec.caller)
          self.publish_all_resources()
          @posoco.CommandOutcome::Success(
            feedback="Forked LayerFS branch '\{rec.branch}' at \{rec.workspace_path}.",
            structured=None,
            ui_hint=None,
          )
        }
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "checkpoint" => {
      let branch = target.unwrap_or(self.config.base_branch)
      let msg = message.unwrap_or("Slash command checkpoint")
      match
        self.apply_ui_action(
          "checkpoint.create",
          Some(
            Json::object(
              Map::from_array([
                ("branch", Json::string(branch)),
                ("message", Json::string(msg)),
              ]),
            ),
          ),
        ) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Created LayerFS checkpoint on '\{branch}': \{msg}",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "rewind" => {
      let commit_id = match target {
        Some(c) => c
        None =>
          return @posoco.CommandOutcome::Failure(
            reason="/layerfs rewind requires a checkpoint commit_id",
          )
      }
      match
        self.apply_ui_action(
          "turn.rewind",
          Some(
            Json::object(
              Map::from_array([
                ("branch", Json::string(self.config.base_branch)),
                ("commit_id", Json::string(commit_id)),
              ]),
            ),
          ),
        ) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Rewound '\{self.config.base_branch}' to checkpoint '\{commit_id}'.",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "deliver" => {
      let branch = match target {
        Some(b) => b
        None =>
          return @posoco.CommandOutcome::Failure(
            reason="/layerfs deliver requires a branch name",
          )
      }
      match
        self.apply_ui_action(
          "branch.deliver",
          Some(
            Json::object(
              Map::from_array([
                ("branch", Json::string(branch)),
                (
                  "target_branch",
                  Json::string(message.unwrap_or(self.config.base_branch)),
                ),
              ]),
            ),
          ),
        ) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Delivered LayerFS branch '\{branch}'.",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    "discard" => {
      let branch = match target {
        Some(b) => b
        None =>
          return @posoco.CommandOutcome::Failure(
            reason="/layerfs discard requires a branch name",
          )
      }
      match
        self.apply_ui_action(
          "branch.discard",
          Some(Json::object(Map::from_array([("branch", Json::string(branch))]))),
        ) {
        Ok(_) =>
          @posoco.CommandOutcome::Success(
            feedback="Discarded LayerFS branch '\{branch}'.",
            structured=None,
            ui_hint=None,
          )
        Err(err) => @posoco.CommandOutcome::Failure(reason=err)
      }
    }
    other =>
      @posoco.CommandOutcome::Failure(
        reason="unknown /layerfs action '\{other}'",
      )
  }
}

///|
pub impl @posoco.SystemPromptContributor for LayerFsExtension with fn system_prompt(
  self : LayerFsExtension,
) -> String {
  let proj = if self.config.project.trim().is_empty() {
    "(unbound)"
  } else {
    self.config.project
  }
  "LayerFS Workspace VCS is available (project=\{proj}, base=\{self.config.base_branch}, tracked_branches=\{self.branches.length()}). Use `layerfs_branch_fork` to isolate parallel Swarm workers on separate mounted workspaces, `layerfs_workspace_commit` to record Turn checkpoints, and `layerfs_branch_diff` before `layerfs_deliver` or `layerfs_discard`. Never pass `--force` or `-f`; if a command exits with code 3 (outcome unknown), call `layerfs_status` or `layerfs_branch_list` to reconcile state before retrying."
}

///|
pub impl @posoco.Lifecycle for LayerFsExtension with fn on_compose(
  self : LayerFsExtension,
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
  self.publish_all_resources()
}

///|
pub impl @posoco.Lifecycle for LayerFsExtension with fn on_start(
  self : LayerFsExtension,
) -> Unit {
  ignore(self.refresh_state())
}

///|
pub impl @posoco.Lifecycle for LayerFsExtension with fn on_shutdown(
  self : LayerFsExtension,
) -> Unit {
  let active = self.leases.copy()
  for lease in active {
    ignore(
      self.backend.unmount_workspace(self.config, lease.branch, lease.caller),
    )
  }
  self.leases.clear()
  self.ui_resources = None
  self.ui = None
}

///|
pub impl @posoco.Extension for LayerFsExtension with fn extension_id(
  _self : LayerFsExtension,
) -> String {
  EXTENSION_ID
}

///|
pub impl @posoco.Extension for LayerFsExtension with fn manifest(
  self : LayerFsExtension,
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
pub extend LayerFsExtension with @posoco.ToolProvider::{list_tools, execute}

///|
pub extend LayerFsExtension with @posoco.CommandPort::{commands, invoke}

///|
pub extend LayerFsExtension with @posoco.SystemPromptContributor::{system_prompt}

///|
pub extend LayerFsExtension with @posoco.Lifecycle::{on_compose, on_start, on_shutdown}

///|
pub extend LayerFsExtension with @posoco.Extension::{extension_id, manifest}
