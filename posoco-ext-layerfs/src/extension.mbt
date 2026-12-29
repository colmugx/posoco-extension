///|
/// `LayerFsExtension` — universal Posoco extension for LayerFS v2 CoW
/// workspace isolation, Swarm branch topology, and turn checkpoints.
/// Exposes a single aggregated `layerfs` tool (zero resident bloat when mounted
/// in `deferred`), zero-token `/layerfs` (`/lfs`) `CommandPort`, and three
/// live `UiResource`s (`workspace`, `graph`, `call_log`).

///|
pub struct LayerFsExtension {
  backend : &LayerFsBackend
  mut config : LayerFsConfig
  session_id : String
  mut ui_resources : @posoco.UiResources?
  mut ui : &@posoco.UiPort?
  mut confirm_override : (async (String) -> Result[Bool, String] noraise)?
  checkpoint_store : &LayerFsCheckpointStore?
  branch_ref : Ref[String]?
  mut rewind_seq : Int32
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
  checkpoint_store~ : &LayerFsCheckpointStore? = None,
  branch_ref~ : Ref[String]? = None,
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
    checkpoint_store,
    branch_ref,
    rewind_seq: 0,
    branches: Map::from_array([]),
    checkpoints: [],
    leases: [],
    call_log: [],
    call_seq: 0,
    last_workspace: None,
  }
}

///|
pub fn LayerFsExtension::active_branch(self : LayerFsExtension) -> String {
  match self.branch_ref {
    Some(r) if !r.val.is_empty() => r.val
    _ => self.config.base_branch
  }
}

///|
fn sanitize_branch_name(prefix : String, raw : String) -> String {
  let buf = StringBuilder()
  buf.write_string(prefix)
  let mut count = 0
  for ch in raw {
    if count >= 40 {
      break
    }
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '-' ||
      ch == '_'
    buf.write_char(if ok { ch } else { '-' })
    count += 1
  }
  buf.to_string()
}

///|
/// Ensure the session has a dedicated LayerFS branch persisted in
/// `checkpoint_store`, forked from `base_branch` on first use.
pub async fn LayerFsExtension::ensure_session_branch(
  self : LayerFsExtension,
  session_id : String,
) -> Result[String, String] noraise {
  let sid = if session_id.trim().is_empty() {
    self.session_id
  } else {
    session_id.trim().to_owned()
  }
  let proj_ref = layerfs_project_ref(self.config)
  if proj_ref.is_empty() {
    return Err("no LayerFS project bound for session '\{sid}'")
  }
  let mut stale_saved_branch = false
  match self.checkpoint_store {
    Some(store) =>
      match store.load_session_branch(sid) {
        Some((saved_proj, saved_branch)) if saved_proj == proj_ref &&
          !saved_branch.is_empty() =>
          match self.backend.branch_head(self.config, saved_branch) {
            Ok(_) => {
              match self.branch_ref {
                Some(r) => r.val = saved_branch
                None => ()
              }
              for cp in store.load_turn_commits(sid) {
                self.checkpoints.push(cp)
              }
              return Ok(saved_branch)
            }
            Err(_) => stale_saved_branch = true
          }
        _ => ()
      }
    None => ()
  }
  let branch_name = sanitize_branch_name("s-", sid)
  let head_commit = match self.backend.branch_head(self.config, branch_name) {
    Ok(c) => c
    Err(_) => {
      let base_head = match
        self.backend.branch_head(self.config, self.config.base_branch) {
        Ok(c) => c
        Err(err) => return Err(err)
      }
      match
        self.backend.fork_branch_at(
          self.config,
          branch_name,
          base_head,
          self.config.caller,
        ) {
        Ok(c) => c
        Err(err) => return Err(err)
      }
    }
  }
  match self.branch_ref {
    Some(r) => r.val = branch_name
    None => ()
  }
  match self.checkpoint_store {
    Some(store) => {
      store.save_session_branch(sid, proj_ref, branch_name)
      if stale_saved_branch {
        store.delete_turn_commits_after(sid, 0)
      }
      store.save_turn_commit(sid, 0, branch_name, head_commit, "baseline")
    }
    None => ()
  }
  self.checkpoints.push({
    turn_index: 0,
    branch: branch_name,
    commit_id: head_commit,
    label: "baseline",
    created_at_ms: @async.now(),
  })
  Ok(branch_name)
}

///|
/// Record the current branch HEAD commit after a Posoco turn completes.
pub async fn LayerFsExtension::record_turn_checkpoint(
  self : LayerFsExtension,
  session_id : String,
  turn_index : Int32,
  label~ : String = "",
) -> Result[TurnCheckpoint, String] noraise {
  let branch = self.active_branch()
  let commit_id = match self.backend.branch_head(self.config, branch) {
    Ok(c) => c
    Err(err) => return Err(err)
  }
  let effective_label = if label.is_empty() {
    "turn \{turn_index}"
  } else {
    label
  }
  let cp : TurnCheckpoint = {
    turn_index,
    branch,
    commit_id,
    label: effective_label,
    created_at_ms: @async.now(),
  }
  match self.checkpoint_store {
    Some(store) =>
      store.save_turn_commit(
        session_id, turn_index, branch, commit_id, effective_label,
      )
    None => ()
  }
  self.checkpoints.push(cp)
  self.publish_all_resources()
  Ok(cp)
}

///|
/// Fork a LayerFS branch for a newly forked Posoco session (called strictly
/// AFTER `Agent::fork_session` succeeds).
pub async fn LayerFsExtension::fork_for_session(
  self : LayerFsExtension,
  parent_session_id : String,
  new_session_id : String,
  up_to_turn_index : Int32,
) -> Result[String, String] noraise {
  let proj_ref = layerfs_project_ref(self.config)
  if proj_ref.is_empty() {
    return Err("no LayerFS project bound for fork")
  }
  let mut target_commit = ""
  match self.checkpoint_store {
    Some(store) => {
      let commits = store.load_turn_commits(parent_session_id)
      for cp in commits {
        if (up_to_turn_index <= 0 || cp.turn_index <= up_to_turn_index) &&
          !cp.commit_id.is_empty() {
          target_commit = cp.commit_id
        }
      }
    }
    None => ()
  }
  if target_commit.is_empty() {
    target_commit = match
      self.backend.branch_head(self.config, self.active_branch()) {
      Ok(c) => c
      Err(err) => return Err(err)
    }
  }
  let new_branch = sanitize_branch_name("s-", new_session_id)
  match
    self.backend.fork_branch_at(
      self.config,
      new_branch,
      target_commit,
      self.config.caller + ":fork",
    ) {
    Ok(_) => {
      match self.checkpoint_store {
        Some(store) => {
          store.save_session_branch(new_session_id, proj_ref, new_branch)
          store.copy_turn_commits_for_fork(
            parent_session_id, new_session_id, up_to_turn_index,
          )
        }
        None => ()
      }
      self.record_call("branch fork", self.config.caller, 0, "ok", new_branch)
      self.publish_all_resources()
      Ok(new_branch)
    }
    Err(err) => Err(err)
  }
}

///|
/// Rewind the session's active LayerFS branch non-destructively to the latest
/// commit strictly BEFORE `to_turn_index` (called strictly AFTER
/// `Agent::rewind_session` succeeds).
pub async fn LayerFsExtension::rewind_for_session(
  self : LayerFsExtension,
  session_id : String,
  to_turn_index : Int32,
) -> Result[String, String] noraise {
  let proj_ref = layerfs_project_ref(self.config)
  if proj_ref.is_empty() {
    return Err("no LayerFS project bound for rewind")
  }
  let mut target_commit = ""
  match self.checkpoint_store {
    Some(store) =>
      for cp in store.load_turn_commits(session_id) {
        if cp.turn_index < to_turn_index && !cp.commit_id.is_empty() {
          target_commit = cp.commit_id
        }
      }
    None =>
      for cp in self.checkpoints {
        if cp.turn_index < to_turn_index && !cp.commit_id.is_empty() {
          target_commit = cp.commit_id
        }
      }
  }
  if target_commit.is_empty() {
    return Err("no LayerFS commit found before turn \{to_turn_index}")
  }
  let old_branch = self.active_branch()
  self.rewind_seq += 1
  let new_branch = sanitize_branch_name("r-\{self.rewind_seq}-", session_id)
  match
    self.backend.fork_branch_at(
      self.config,
      new_branch,
      target_commit,
      self.config.caller + ":rewind",
    ) {
    Ok(_) => {
      if !old_branch.is_empty() && old_branch != self.config.base_branch {
        ignore(
          self.backend.unmount_workspace(
            self.config,
            old_branch,
            self.config.caller + ":rewind",
          ),
        )
      }
      match self.branch_ref {
        Some(r) => r.val = new_branch
        None => ()
      }
      match self.checkpoint_store {
        Some(store) => {
          store.save_session_branch(session_id, proj_ref, new_branch)
          store.delete_turn_commits_after(session_id, to_turn_index)
        }
        None => ()
      }
      let kept : Array[TurnCheckpoint] = []
      for cp in self.checkpoints {
        if cp.turn_index < to_turn_index {
          kept.push(cp)
        }
      }
      self.checkpoints.clear()
      for cp in kept {
        self.checkpoints.push(cp)
      }
      self.record_call(
        "branch fork --at",
        self.config.caller,
        0,
        "ok",
        new_branch,
      )
      self.publish_all_resources()
      Ok(new_branch)
    }
    Err(err) => Err(err)
  }
}

///|
pub fn LayerFsExtension::set_confirm_override(
  self : LayerFsExtension,
  handler : (async (String) -> Result[Bool, String] noraise)?,
) -> Unit {
  self.confirm_override = handler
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
  for _, v in self.branches {
    items.push(v)
  }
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
  self.leases.push({ branch, workspace_path, caller, })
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
      self.record_call("workspace status", self.config.caller, 1, "error", err)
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
/// Handle bidirectional `UiHost` `ui_resource_action` invocations.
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
          self.last_workspace = Some({ ..prev, doctor: doc, })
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
      self.config = { ..self.config, project, machine, store, base_branch, }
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
      let caller = self.effective_caller(opt_str(fields, "agent_id"))
      match self.backend.unmount_workspace(self.config, branch, caller) {
        Ok(_) => {
          self.drop_lease(branch)
          self.record_call("workspace unmount", caller, 0, "ok", branch)
          self.publish_all_resources()
          Ok(())
        }
        Err(err) => {
          self.record_call("workspace unmount", caller, 1, "error", err)
          self.publish_all_resources()
          Err(err)
        }
      }
    }
    "orphans.cleanup" => {
      match
        self.confirm_destructive(
          "Unmount orphaned LayerFS workspaces owned by caller prefix '\{self.config.caller}'?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      match self.backend.cleanup_orphans(self.config, self.config.caller) {
        Ok(n) => {
          self.record_call(
            "orphans cleanup",
            self.config.caller,
            0,
            "ok",
            "cleaned=\{n}",
          )
          self.publish_all_resources()
          Ok(())
        }
        Err(err) => {
          self.record_call(
            "orphans cleanup",
            self.config.caller,
            1,
            "error",
            err,
          )
          self.publish_all_resources()
          Err(err)
        }
      }
    }
    "branch.diff" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None => return Err("branch.diff requires 'branch'")
      }
      let base = opt_str(fields, "base_branch").unwrap_or(
        self.config.base_branch,
      )
      match self.backend.diff_branch(self.config, branch, base) {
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
            "branch diff",
            self.config.caller,
            0,
            "ok",
            "\{branch}: \{diff.files_changed}f +\{diff.insertions}/-\{diff.deletions}",
          )
          self.publish_all_resources()
          Ok(())
        }
        Err(err) => {
          self.record_call("branch diff", self.config.caller, 1, "error", err)
          self.publish_all_resources()
          Err(err)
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
          "Deliver LayerFS branch '\{branch}' into '\{target}'?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      let caller = self.effective_caller(opt_str(fields, "agent_id"))
      match self.backend.deliver_branch(self.config, branch, target, caller) {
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
          self.record_call("branch publish", caller, 0, "ok", detail)
          self.publish_all_resources()
          Ok(())
        }
        Err(err) => {
          self.record_call("branch publish", caller, 1, "error", err)
          self.publish_all_resources()
          Err(err)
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
          "Discard LayerFS branch '\{branch}' and unmount its workspace?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      let caller = self.effective_caller(opt_str(fields, "agent_id"))
      match self.backend.discard_branch(self.config, branch, caller) {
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
          self.record_call("branch delete", caller, 0, "ok", branch)
          self.publish_all_resources()
          Ok(())
        }
        Err(err) => {
          self.record_call("branch delete", caller, 1, "error", err)
          self.publish_all_resources()
          Err(err)
        }
      }
    }
    "checkpoint.create" => {
      let branch = opt_str(fields, "branch").unwrap_or(self.config.base_branch)
      let message = opt_str(fields, "message").unwrap_or("checkpoint")
      let caller = self.effective_caller(opt_str(fields, "agent_id"))
      match
        self.backend.commit_workspace(self.config, branch, message, caller) {
        Ok(cp) => {
          self.checkpoints.push(cp)
          self.record_call("workspace commit", caller, 0, "ok", cp.commit_id)
          self.publish_all_resources()
          Ok(())
        }
        Err(err) => {
          self.record_call("workspace commit", caller, 1, "error", err)
          self.publish_all_resources()
          Err(err)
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
          "Rewind LayerFS branch '\{branch}' to checkpoint '\{commit_id}'?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      let caller = self.effective_caller(opt_str(fields, "agent_id"))
      match
        self.backend.rewind_to_checkpoint(
          self.config,
          branch,
          commit_id,
          caller,
        ) {
        Ok(new_branch) => {
          self.record_call("branch rewind", caller, 0, "ok", new_branch)
          self.publish_all_resources()
          Ok(())
        }
        Err(err) => {
          self.record_call("branch rewind", caller, 1, "error", err)
          self.publish_all_resources()
          Err(err)
        }
      }
    }
    "branch.merge" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None => return Err("branch.merge requires 'branch'")
      }
      let from_branch = opt_str(fields, "from_branch").unwrap_or(
        self.config.base_branch,
      )
      let message = opt_str(fields, "message").unwrap_or(
        "merge " + from_branch + " into " + branch,
      )
      match
        self.confirm_destructive(
          "Merge LayerFS branch '\{from_branch}' into '\{branch}'?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      let caller = self.effective_caller(opt_str(fields, "agent_id"))
      match
        self.backend.merge_branch(
          self.config,
          branch,
          from_branch,
          message,
          caller,
        ) {
        Ok(res) if res.ok => {
          self.record_call("branch merge", caller, 0, "ok", res.commit_id)
          self.publish_all_resources()
          Ok(())
        }
        Ok(res) => {
          self.record_call("branch merge", caller, 1, "conflict", res.message)
          self.publish_all_resources()
          Err(res.message)
        }
        Err(err) => {
          self.record_call("branch merge", caller, 1, "error", err)
          self.publish_all_resources()
          Err(err)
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
fn layerfs_tool_schema() -> Json {
  Json::object({
    "type": Json::string("object"),
    "properties": Json::object({
      "action": Json::object({
        "type": Json::string("string"),
        "enum": Json::array([
          Json::string("status"),
          Json::string("doctor"),
          Json::string("fork"),
          Json::string("list"),
          Json::string("commit"),
          Json::string("diff"),
          Json::string("exec"),
          Json::string("merge"),
          Json::string("deliver"),
          Json::string("discard"),
          Json::string("rewind"),
          Json::string("sync_back"),
        ]),
        "description": Json::string("LayerFS operation to invoke."),
      }),
      "branch": Json::object({ "type": Json::string("string") }),
      "parent_branch": Json::object({ "type": Json::string("string") }),
      "from_branch": Json::object({ "type": Json::string("string") }),
      "base_branch": Json::object({ "type": Json::string("string") }),
      "target_branch": Json::object({ "type": Json::string("string") }),
      "destination": Json::object({ "type": Json::string("string") }),
      "agent_id": Json::object({ "type": Json::string("string") }),
      "role": Json::object({ "type": Json::string("string") }),
      "message": Json::object({ "type": Json::string("string") }),
      "commit_id": Json::object({ "type": Json::string("string") }),
      "program": Json::object({ "type": Json::string("string") }),
      "args": Json::object({
        "type": Json::string("array"),
        "items": Json::object({ "type": Json::string("string") }),
      }),
    }),
    "required": Json::array([Json::string("action")]),
  })
}

///|
pub impl @posoco.ToolProvider for LayerFsExtension with fn list_tools(
  _self : LayerFsExtension,
) -> Array[@posoco.ToolDef] {
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("layerfs"),
      description="Operate LayerFS v2 copy-on-write branches, workspaces, checkpoints, diffs, and safe delivery without duplicating the repository on disk.",
      input_schema=layerfs_tool_schema(),
      owner=@posoco.OwnerId::unchecked(EXTENSION_ID),
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some(EXTENSION_ID),
    ),
  ]
}

///|
pub impl @posoco.ToolProvider for LayerFsExtension with fn execute(
  self : LayerFsExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let tool_name = ctx.name.to_string()
  if tool_name != "layerfs" {
    raise @posoco.RuntimeError::UnknownTool(tool_name)
  }
  let fields = match ctx.arguments {
    Json::Object(f) => f
    _ => Map::from_array([])
  }
  let action = opt_str(fields, "action").unwrap_or("status").to_lower()
  match action {
    "status" =>
      match self.refresh_state() {
        Ok(snap) =>
          @posoco.ToolOutcome::Success(
            content="LayerFS project='\{snap.project}' store='\{snap.store}' workspaces=\{snap.workspaces.length()} orphans=\{snap.orphan_count}",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    "doctor" =>
      match self.apply_ui_action("doctor.run", Some(ctx.arguments)) {
        Ok(_) => {
          let doc = self.workspace_snapshot_cached().doctor
          @posoco.ToolOutcome::Success(
            content="LayerFS installed=\{doc.installed} version='\{doc.version}' machine_ready=\{doc.machine_ready} store_ready=\{doc.store_ready}",
            structured=None,
          )
        }
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    "fork" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs action='fork' requires 'branch'",
            structured=None,
          )
      }
      let parent = opt_str(fields, "parent_branch").unwrap_or(
        self.config.base_branch,
      )
      let agent_id = opt_str(fields, "agent_id")
      let role = opt_str(fields, "role").unwrap_or("worker")
      let caller = self.effective_caller(agent_id)
      match
        self.backend.fork_branch(
          self.config,
          branch,
          parent,
          agent_id.unwrap_or(""),
          role,
          caller,
        ) {
        Ok(rec) => {
          self.branches[rec.branch] = rec
          self.track_lease(rec.branch, rec.workspace_path, caller)
          self.record_call("branch fork", caller, 0, "ok", rec.branch)
          self.publish_all_resources()
          @posoco.ToolOutcome::Success(
            content="Forked '\{rec.branch}' from '\{parent}' at \{rec.workspace_path}",
            structured=None,
          )
        }
        Err(err) => {
          self.record_call("branch fork", caller, 1, "error", err)
          self.publish_all_resources()
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        }
      }
    }
    "list" =>
      match self.backend.list_branches(self.config) {
        Ok(list) => {
          self.branches.clear()
          let lines : Array[String] = []
          for b in list {
            self.branches[b.branch] = b
            lines.push(
              "- \{b.branch} [\{b.status.status_word()}] \{b.workspace_path}",
            )
          }
          self.publish_all_resources()
          let body = if lines.is_empty() {
            "No LayerFS branches."
          } else {
            lines.join("\n")
          }
          @posoco.ToolOutcome::Success(content=body, structured=None)
        }
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    "commit" =>
      match self.apply_ui_action("checkpoint.create", Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="LayerFS checkpoint created.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    "diff" => {
      let branch = match opt_str(fields, "branch") {
        Some(b) => b
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs action='diff' requires 'branch'",
            structured=None,
          )
      }
      let base = opt_str(fields, "base_branch").unwrap_or(
        self.config.base_branch,
      )
      match self.backend.diff_branch(self.config, branch, base) {
        Ok(diff) =>
          @posoco.ToolOutcome::Success(
            content="\{diff.branch} vs \{diff.base_branch}: \{diff.files_changed}f +\{diff.insertions}/-\{diff.deletions}\n\{diff.patch_summary}",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "exec" => {
      let branch = opt_str(fields, "branch").unwrap_or(self.config.base_branch)
      let program = match opt_str(fields, "program") {
        Some(p) => p
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="layerfs action='exec' requires 'program'",
            structured=None,
          )
      }
      let args = str_array(fields, "args")
      let caller = self.effective_caller(opt_str(fields, "agent_id"))
      match
        self.backend.exec_in_workspace(
          self.config,
          branch,
          program,
          args,
          caller,
        ) {
        Ok(out) => {
          self.record_call(
            "workspace exec",
            caller,
            out.exit_code,
            if out.exit_code == 0 {
              "ok"
            } else {
              "error"
            },
            program,
            duration_ms=out.duration_ms,
          )
          self.publish_all_resources()
          if out.exit_code == 0 {
            @posoco.ToolOutcome::Success(content=out.stdout, structured=None)
          } else {
            @posoco.ToolOutcome::ToolReportedError(
              content=cli_error_detail(out, "exit=\{out.exit_code}"),
              structured=None,
            )
          }
        }
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "merge" | "deliver" | "discard" | "rewind" => {
      let ui_action = match action {
        "merge" => "branch.merge"
        "deliver" => "branch.deliver"
        "discard" => "branch.discard"
        _ => "turn.rewind"
      }
      match self.apply_ui_action(ui_action, Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="LayerFS action '\{action}' completed.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    "sync_back" => {
      let branch = opt_str(fields, "branch").unwrap_or(self.config.base_branch)
      let from_ref = opt_str(fields, "from_branch").unwrap_or(
        self.config.base_branch,
      )
      let destination = opt_str(fields, "destination").unwrap_or("")
      match
        preview_sync_back(
          self.backend,
          self.config,
          branch,
          from_ref,
          destination,
        ) {
        Ok(p) => {
          let lines : Array[String] = []
          for it in p.items {
            let tag = if it.ignored { " [ignored]" } else { "" }
            lines.push(
              "- \{it.kind} \{it.path} (+\{it.insertions}/-\{it.deletions})\{tag}",
            )
          }
          let summary = if lines.is_empty() {
            "No diff items to sync back for '\{branch}'."
          } else {
            "Sync-back preview for '\{branch}' (from '\{p.from_ref}'):\n" +
            lines.join("\n") +
            "\nApply changes from the LayerFS Surface or right-pane LayerFS tab."
          }
          @posoco.ToolOutcome::Success(content=summary, structured=None)
        }
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
      }
    }
    other =>
      @posoco.ToolOutcome::ToolReportedError(
        content="unknown layerfs action '\{other}'",
        structured=None,
      )
  }
}

///|
pub impl @posoco.CommandPort for LayerFsExtension with fn commands(
  _self : LayerFsExtension,
) -> Array[@posoco.CommandDef] {
  [
    @posoco.CommandDef::{
      id: "layerfs",
      label: "LayerFS",
      description: "Manage LayerFS v2 CoW workspaces, branches, and checkpoints (status, bind, doctor, branch, checkpoint, rewind, deliver, discard).",
      category: "layerfs",
      ctype: @posoco.CommandType::Action,
      params: [
        @posoco.CommandParam::{
          name: "action",
          label: "Action",
          description: "status, bind, doctor, branch, checkpoint, rewind, deliver, or discard.",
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
          description: "Optional branch, project, or commit argument.",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: None,
          choices: None,
          positional: true,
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
  let res = match action {
    "status" =>
      match self.refresh_state() {
        Ok(snap) =>
          return @posoco.CommandOutcome::Success(
            feedback="LayerFS project='\{snap.project}' store='\{snap.store}' workspaces=\{snap.workspaces.length()}",
            structured=None,
            ui_hint=None,
          )
        Err(err) => Err(err)
      }
    "doctor" => self.apply_ui_action("doctor.run", None)
    "bind" =>
      self.apply_ui_action(
        "project.bind",
        Some(Json::object({ "project": Json::string(target.unwrap_or("")) })),
      )
    "checkpoint" =>
      self.apply_ui_action(
        "checkpoint.create",
        Some(
          Json::object({
            "message": Json::string(target.unwrap_or("checkpoint")),
          }),
        ),
      )
    "deliver" =>
      self.apply_ui_action(
        "branch.deliver",
        Some(Json::object({ "branch": Json::string(target.unwrap_or("")) })),
      )
    "discard" =>
      self.apply_ui_action(
        "branch.discard",
        Some(Json::object({ "branch": Json::string(target.unwrap_or("")) })),
      )
    "rewind" =>
      self.apply_ui_action(
        "turn.rewind",
        Some(Json::object({ "commit_id": Json::string(target.unwrap_or("")) })),
      )
    "branch" =>
      match self.backend.list_branches(self.config) {
        Ok(list) => {
          self.branches.clear()
          for b in list {
            self.branches[b.branch] = b
          }
          self.publish_all_resources()
          return @posoco.CommandOutcome::Success(
            feedback="LayerFS branches: \{list.length()}",
            structured=None,
            ui_hint=None,
          )
        }
        Err(err) => Err(err)
      }
    other => Err("unknown /layerfs action '\{other}'")
  }
  match res {
    Ok(_) =>
      @posoco.CommandOutcome::Success(
        feedback="LayerFS action '\{action}' completed.",
        structured=None,
        ui_hint=None,
      )
    Err(err) => @posoco.CommandOutcome::Failure(reason=err)
  }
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
}

///|
pub impl @posoco.Lifecycle for LayerFsExtension with fn on_start(
  self : LayerFsExtension,
) -> Unit {
  self.publish_all_resources()
}

///|
pub impl @posoco.Lifecycle for LayerFsExtension with fn on_shutdown(
  self : LayerFsExtension,
) -> Unit {
  let owned : Array[LayerFsLease] = self.leases.copy()
  for lease in owned {
    if lease.caller.has_prefix(self.config.caller) {
      ignore(
        self.backend.unmount_workspace(self.config, lease.branch, lease.caller),
      )
    }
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
  )
}

///|
pub extend LayerFsExtension with @posoco.ToolProvider::{list_tools, execute}

///|
pub extend LayerFsExtension with @posoco.CommandPort::{commands, invoke}

///|
pub extend LayerFsExtension with @posoco.Lifecycle::{
  on_compose,
  on_start,
  on_shutdown,
}

///|
pub extend LayerFsExtension with @posoco.Extension::{extension_id, manifest}
