///|
/// `LayerFsControlPlane` — host-agnostic domain control plane for LayerFS v2.
/// Holds discovery state, explicit project selection (independent of any open
/// conversation), branch/workspace refresh, auto-unmount before merge/publish,
/// sync-back orchestration, and bounded CLI call audit logging.

///|
pub struct LayerFsControlPlane {
  backend : &LayerFsBackend
  mut installed : Bool
  mut resolved_binary : String
  mut version : String
  mut home_initialized : Bool
  mut connected : Bool
  mut machine_ready : Bool
  mut store_ready : Bool
  mut status_code : String
  mut status_detail : String
  mut machines : Array[LayerFsMachineInfo]
  mut stores : Array[LayerFsStoreInfo]
  mut sandboxes : Array[LayerFsSandboxInfo]
  mut projects : Array[LayerFsProjectInfo]
  mut workspaces : Array[LayerFsWorkspaceEntry]
  mut branches : Array[SwarmBranchRecord]
  mut orphan_count : Int32
  mut selected_project : String
  call_log : Array[LayerFsCallLogEntry]
  mut call_seq : Int32
  mut last_refreshed_ms : Int64
}

///|
pub fn LayerFsControlPlane::new(
  backend : &LayerFsBackend,
) -> LayerFsControlPlane {
  {
    backend,
    installed: false,
    resolved_binary: "",
    version: "",
    home_initialized: false,
    connected: false,
    machine_ready: false,
    store_ready: false,
    status_code: "not_checked",
    status_detail: "",
    machines: [],
    stores: [],
    sandboxes: [],
    projects: [],
    workspaces: [],
    branches: [],
    orphan_count: 0,
    selected_project: "",
    call_log: [],
    call_seq: 0,
    last_refreshed_ms: 0L,
  }
}

///|
pub fn LayerFsControlPlane::record_call(
  self : LayerFsControlPlane,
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
  while self.call_log.length() > 50 {
    ignore(self.call_log.remove(0))
  }
}

///|
pub fn LayerFsControlPlane::clear_call_log(self : LayerFsControlPlane) -> Unit {
  self.call_log.clear()
}

///|
pub fn LayerFsControlPlane::reset_disabled(self : LayerFsControlPlane) -> Unit {
  self.connected = false
  self.machine_ready = false
  self.store_ready = false
  self.workspaces = []
  self.branches = []
  self.orphan_count = 0
  self.status_code = "disabled"
  self.status_detail = ""
}

///|
pub fn LayerFsControlPlane::apply_discovery(
  self : LayerFsControlPlane,
  report : LayerFsDiscoveryReport,
) -> Unit {
  self.installed = report.installed
  self.resolved_binary = report.resolved_binary
  self.version = report.version
  self.home_initialized = report.home_initialized
  self.machines = report.machines
  self.stores = report.stores
  self.sandboxes = report.sandboxes
  self.projects = report.projects
}

///|
pub fn LayerFsControlPlane::select_project(
  self : LayerFsControlPlane,
  project_ref : String,
) -> Unit {
  self.selected_project = project_ref.trim().to_owned()
}

///|
pub fn LayerFsControlPlane::set_status_code(
  self : LayerFsControlPlane,
  code : String,
) -> Unit {
  self.status_code = code
}

///|
pub fn LayerFsControlPlane::set_status_detail(
  self : LayerFsControlPlane,
  detail : String,
) -> Unit {
  self.status_detail = detail
}

///|
/// Resolve the project the Level-1 Surface should inspect:
/// 1. Explicit `selected_project` (if still present or before first discovery).
/// 2. `fallback_bound` (current workspace's bound project).
/// 3. First discovered project inside `preferred_store`.
/// 4. First discovered project overall.
pub fn LayerFsControlPlane::effective_project(
  self : LayerFsControlPlane,
  fallback_bound : String,
  preferred_store : String,
) -> String {
  let sel = self.selected_project.trim().to_owned()
  if !sel.is_empty() {
    if self.projects.is_empty() {
      return sel
    }
    for p in self.projects {
      if p.name == sel {
        return sel
      }
    }
  }
  let bound = fallback_bound.trim().to_owned()
  if !bound.is_empty() {
    return bound
  }
  let pref = preferred_store.trim().to_owned()
  if !pref.is_empty() {
    for p in self.projects {
      if p.store == pref {
        return p.name
      }
    }
  }
  if !self.projects.is_empty() {
    return self.projects[0].name
  }
  ""
}

///|
pub fn LayerFsControlPlane::effective_status_code(
  self : LayerFsControlPlane,
  enabled : Bool,
) -> String {
  if !enabled {
    "disabled"
  } else if self.status_code.is_empty() || self.status_code == "not_checked" {
    "checking"
  } else {
    self.status_code
  }
}

///|
pub async fn LayerFsControlPlane::discover(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
) -> LayerFsDiscoveryReport noraise {
  let started = @async.now()
  match self.backend.discover(config) {
    Ok(report) => {
      self.apply_discovery(report)
      self.record_call(
        "discover",
        config.caller,
        if report.installed {
          0
        } else {
          1
        },
        if report.installed {
          "ok"
        } else {
          "error"
        },
        "machines=\{report.machines.length()} stores=\{report.stores.length()} sandboxes=\{report.sandboxes.length()} projects=\{report.projects.length()}",
        duration_ms=@async.now() - started,
      )
      report
    }
    Err(err) => {
      let empty = LayerFsDiscoveryReport::empty()
      self.apply_discovery(empty)
      self.record_call(
        "discover",
        config.caller,
        1,
        "error",
        err,
        duration_ms=@async.now() - started,
      )
      { ..empty, warnings: [err], }
    }
  }
}

///|
/// Refresh workspaces and branches for the active/selected project without
/// re-running the full `home doctor` when switching projects in the UI picker.
pub async fn LayerFsControlPlane::refresh_project(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  project_ref : String,
) -> Unit noraise {
  let clean_proj = project_ref.trim().to_owned()
  let ws_started = @async.now()
  let ws_cfg = { ..config, project: "", }
  match self.backend.workspace_snapshot(ws_cfg) {
    Ok(ws) => {
      self.workspaces = ws.workspaces
      self.orphan_count = ws.orphan_count
      self.record_call(
        "workspace list",
        config.caller,
        0,
        "ok",
        "count=\{ws.workspaces.length()}",
        duration_ms=@async.now() - ws_started,
      )
    }
    Err(err) =>
      self.record_call(
        "workspace list",
        config.caller,
        1,
        "error",
        err,
        duration_ms=@async.now() - ws_started,
      )
  }
  if !clean_proj.is_empty() {
    let br_started = @async.now()
    let br_cfg = { ..config, project: clean_proj, }
    match self.backend.list_branches(br_cfg) {
      Ok(list) => {
        self.branches = list
        self.record_call(
          "branch list",
          config.caller,
          0,
          "ok",
          "\{clean_proj}: \{list.length()}",
          duration_ms=@async.now() - br_started,
        )
      }
      Err(err) =>
        self.record_call(
          "branch list",
          config.caller,
          1,
          "error",
          err,
          duration_ms=@async.now() - br_started,
        )
    }
  } else {
    self.branches = []
  }
  self.last_refreshed_ms = @async.now()
}

///|
/// Run a complete discovery + doctor + workspace + branch probe and always
/// settle `status_code` to a terminal state (`connected`, `missing_cli`, or
/// `unreachable`) so the UI never stays stuck on `checking`.
pub async fn LayerFsControlPlane::probe(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  fallback_bound : String,
) -> Unit noraise {
  let disc = self.discover(config)
  if !disc.installed {
    self.connected = false
    self.machine_ready = false
    self.store_ready = false
    self.workspaces = []
    self.branches = []
    self.orphan_count = 0
    self.status_code = "missing_cli"
    self.status_detail = disc.warnings.join("; ")
    self.last_refreshed_ms = @async.now()
    return
  }
  let doc_started = @async.now()
  let report = match self.backend.doctor(config) {
    Ok(r) => r
    Err(err) =>
      LayerFsDoctorReport::{
        installed: true,
        version: disc.version,
        machine_ready: false,
        store_ready: false,
        host_repo_clean: false,
        warnings: [err],
      }
  }
  let doc_ok = report.installed && report.machine_ready && report.store_ready
  self.record_call(
    "home doctor",
    config.caller,
    if doc_ok {
      0
    } else {
      1
    },
    if doc_ok {
      "ok"
    } else {
      "notice"
    },
    if report.warnings.is_empty() {
      "machine_ready=\{report.machine_ready} store_ready=\{report.store_ready}"
    } else {
      report.warnings.join("; ")
    },
    duration_ms=@async.now() - doc_started,
  )
  self.installed = report.installed
  if !report.version.is_empty() {
    self.version = report.version
  }
  self.machine_ready = report.machine_ready
  self.store_ready = report.store_ready
  if report.installed && self.home_initialized {
    let target_proj = self.effective_project(fallback_bound, config.store)
    self.refresh_project(config, target_proj)
  } else {
    self.workspaces = []
    self.branches = []
    self.orphan_count = 0
  }
  if !report.installed {
    self.connected = false
    self.status_code = "missing_cli"
    self.status_detail = report.warnings.join("; ")
  } else if report.machine_ready && report.store_ready {
    self.connected = true
    self.status_code = "connected"
    self.status_detail = ""
  } else {
    self.connected = false
    self.status_code = "unreachable"
    self.status_detail = report.warnings.join("; ")
  }
  self.last_refreshed_ms = @async.now()
}

///|
/// If `branch` currently has an active mounted workspace matching
/// `caller_prefix` (or empty prefix), commit dirty changes first and unmount
/// cleanly so subsequent `branch merge` / `branch publish` avoids `InUse`.
pub async fn LayerFsControlPlane::unmount_branch_if_mounted(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  branch : String,
  caller : String,
) -> Unit noraise {
  let clean_branch = branch.trim().to_owned()
  if clean_branch.is_empty() {
    return
  }
  for ws in self.workspaces {
    if ws.branch != clean_branch || !ws.mounted {
      continue
    }
    let owner_caller = if ws.caller.trim().is_empty() {
      caller
    } else {
      ws.caller
    }
    if ws.dirty_files > 0 {
      ignore(
        self.backend.commit_workspace(
          config, clean_branch, "auto-commit before branch op", owner_caller,
        ),
      )
    }
    match self.backend.unmount_workspace(config, clean_branch, owner_caller) {
      Ok(_) =>
        self.record_call(
          "workspace unmount", owner_caller, 0, "ok", clean_branch,
        )
      Err(err) =>
        self.record_call("workspace unmount", owner_caller, 1, "notice", err)
    }
  }
}

///|
pub async fn LayerFsControlPlane::merge_branch(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  branch : String,
  from_branch : String,
  message : String,
  caller : String,
) -> Result[LayerFsMergeResult, String] noraise {
  self.unmount_branch_if_mounted(config, branch, caller)
  let started = @async.now()
  let res = self.backend.merge_branch(
    config, branch, from_branch, message, caller,
  )
  let dur = @async.now() - started
  match res {
    Ok(r) if r.ok =>
      self.record_call(
        "branch merge",
        caller,
        0,
        "ok",
        "\{from_branch} -> \{branch} (\{r.commit_id})",
        duration_ms=dur,
      )
    Ok(r) =>
      self.record_call(
        "branch merge",
        caller,
        1,
        "conflict",
        "\{r.conflicts.length()} conflict(s): " + r.message,
        duration_ms=dur,
      )
    Err(err) => {
      let is_unknown = err.contains("exit code 3")
      self.record_call(
        "branch merge",
        caller,
        if is_unknown {
          3
        } else {
          1
        },
        if is_unknown {
          "outcome_unknown"
        } else {
          "error"
        },
        err,
        duration_ms=dur,
      )
    }
  }
  res
}

///|
pub async fn LayerFsControlPlane::deliver_branch(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  branch : String,
  target_branch : String,
  caller : String,
) -> Result[String, String] noraise {
  self.unmount_branch_if_mounted(config, branch, caller)
  let started = @async.now()
  let res = self.backend.deliver_branch(config, branch, target_branch, caller)
  let dur = @async.now() - started
  match res {
    Ok(detail) =>
      self.record_call(
        "branch publish",
        caller,
        0,
        "ok",
        detail,
        duration_ms=dur,
      )
    Err(err) => {
      let is_unknown = err.contains("exit code 3")
      let is_conflict = err.has_prefix("Conflict:")
      self.record_call(
        "branch publish",
        caller,
        if is_unknown {
          3
        } else {
          1
        },
        if is_unknown {
          "outcome_unknown"
        } else if is_conflict {
          "conflict"
        } else {
          "error"
        },
        err,
        duration_ms=dur,
      )
    }
  }
  res
}

///|
pub async fn LayerFsControlPlane::discard_branch(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  branch : String,
  caller : String,
) -> Result[Unit, String] noraise {
  let started = @async.now()
  let res = self.backend.discard_branch(config, branch, caller)
  let dur = @async.now() - started
  match res {
    Ok(_) =>
      self.record_call(
        "branch remove",
        caller,
        0,
        "ok",
        branch,
        duration_ms=dur,
      )
    Err(err) => {
      let is_unknown = err.contains("exit code 3")
      self.record_call(
        "branch remove",
        caller,
        if is_unknown {
          3
        } else {
          1
        },
        if is_unknown {
          "outcome_unknown"
        } else {
          "error"
        },
        err,
        duration_ms=dur,
      )
    }
  }
  res
}

///|
pub async fn LayerFsControlPlane::rewind_branch(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  branch : String,
  commit_id : String,
  caller : String,
) -> Result[String, String] noraise {
  let started = @async.now()
  let res = self.backend.rewind_to_checkpoint(config, branch, commit_id, caller)
  let dur = @async.now() - started
  match res {
    Ok(new_branch) =>
      self.record_call(
        "turn rewind",
        caller,
        0,
        "ok",
        "\{new_branch}@\{commit_id}",
        duration_ms=dur,
      )
    Err(err) =>
      self.record_call("turn rewind", caller, 1, "error", err, duration_ms=dur)
  }
  res
}

///|
pub async fn LayerFsControlPlane::preview_sync_back(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  branch : String,
  from_ref : String,
  destination : String,
) -> Result[LayerFsSyncBackPreview, String] noraise {
  let started = @async.now()
  let res = preview_sync_back(
    self.backend,
    config,
    branch,
    from_ref,
    destination,
  )
  let dur = @async.now() - started
  match res {
    Ok(p) =>
      self.record_call(
        "sync_back preview",
        config.caller,
        0,
        "ok",
        "\{p.branch} (\{p.items.length()} items)",
        duration_ms=dur,
      )
    Err(err) =>
      self.record_call(
        "sync_back preview",
        config.caller,
        1,
        "error",
        err,
        duration_ms=dur,
      )
  }
  res
}

///|
pub async fn LayerFsControlPlane::apply_sync_back(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  branch : String,
  from_ref : String,
  destination : String,
  selected_paths : Array[String],
  include_ignored~ : Bool = false,
) -> Result[LayerFsSyncBackResult, String] noraise {
  let started = @async.now()
  let res = apply_sync_back(
    self.backend,
    config,
    branch,
    from_ref,
    destination,
    selected_paths,
    include_ignored~,
  )
  let dur = @async.now() - started
  match res {
    Ok(r) =>
      self.record_call(
        "sync_back apply",
        config.caller,
        0,
        "ok",
        "synced=\{r.synced_files.length()} removed=\{r.removed_files.length()} -> \{r.destination}",
        duration_ms=dur,
      )
    Err(err) =>
      self.record_call(
        "sync_back apply",
        config.caller,
        1,
        "error",
        err,
        duration_ms=dur,
      )
  }
  res
}

///|
pub async fn LayerFsControlPlane::export_project_at(
  self : LayerFsControlPlane,
  config : LayerFsConfig,
  project_ref : String,
  branch : String,
  commit_id : String,
  vpath : String,
  destination : String,
) -> Result[String, String] noraise {
  let started = @async.now()
  let res = self.backend.export_project_at(
    config, project_ref, branch, commit_id, vpath, destination,
  )
  let dur = @async.now() - started
  match res {
    Ok(dest) =>
      self.record_call(
        "project export",
        config.caller,
        0,
        "ok",
        "\{project_ref}@\{branch} -> \{dest}",
        duration_ms=dur,
      )
    Err(err) =>
      self.record_call(
        "project export",
        config.caller,
        1,
        "error",
        err,
        duration_ms=dur,
      )
  }
  res
}

///|
pub fn LayerFsControlPlane::build_rail_snapshot(
  self : LayerFsControlPlane,
  enabled~ : Bool,
  run_in_layerfs~ : Bool,
  config~ : LayerFsConfig,
  active_project~ : String,
  selected_project~ : String,
  source_folder~ : String,
  active_branch~ : String,
  checkpoints~ : Array[TurnCheckpoint],
  project_bindings~ : Map[String, String],
) -> LayerFsRailSnapshot {
  {
    enabled,
    run_in_layerfs,
    installed: self.installed,
    version: self.version,
    resolved_binary: self.resolved_binary,
    home_initialized: self.home_initialized,
    machine: config.machine,
    store: config.store,
    sandbox: config.sandbox,
    base_branch: config.base_branch,
    active_project,
    selected_project,
    source_folder,
    active_branch,
    machine_ready: enabled && self.machine_ready,
    store_ready: enabled && self.store_ready,
    status_code: self.effective_status_code(enabled),
    status_detail: if enabled {
      self.status_detail
    } else {
      ""
    },
    last_refreshed_ms: self.last_refreshed_ms,
    project_bindings,
    machines: self.machines,
    stores: self.stores,
    sandboxes: self.sandboxes,
    projects: self.projects,
    workspaces: self.workspaces,
    branches: self.branches,
    checkpoints,
    call_log: self.call_log,
    orphan_count: if enabled {
      self.orphan_count
    } else {
      0
    },
  }
}
