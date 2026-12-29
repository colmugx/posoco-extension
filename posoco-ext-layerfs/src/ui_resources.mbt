///|
/// Pure semantic `UiResourceDraft` builders for `posoco-ext-layerfs`.
/// Publishes synchronized surfaces modeled after `dsh-layerfs`:
/// 1. `posoco_ext_layerfs:workspace@1` — Project, machine/store health, mounted workspaces.
/// 2. `posoco_ext_layerfs:graph@1`     — Swarm branch topology, diff stats, Turn checkpoints.
/// 3. `posoco_ext_layerfs:call_log@1`  — Live audit log of LayerFS CLI calls & Exit-3 alerts.
/// 4. `posoco_ext_layerfs:rail_page@1` — Top-level left-rail LayerFS view aggregating all three.

///|
fn layerfs_scope(session_id : String) -> @posoco.UiResourceScope {
  if session_id.trim().is_empty() {
    @posoco.UiResourceScope::AgentScope
  } else {
    @posoco.UiResourceScope::SessionScope(id=session_id.trim().to_owned())
  }
}

///|
/// Build `posoco_ext_layerfs:workspace@1` describing the bound LayerFS project,
/// machine/store readiness, mounted workspaces, and orphan lease count.
pub fn workspace_ui_resource_draft(
  snap : LayerFsWorkspaceSnapshot,
  session_id~ : String = "",
) -> @posoco.UiResourceDraft {
  let ws_rows = snap.workspaces.map(fn(w) {
    Json::object(
      Map::from_array([
        ("branch", Json::string(w.branch)),
        ("workspace_path", Json::string(w.workspace_path)),
        ("caller", Json::string(w.caller)),
        ("mounted", Json::boolean(w.mounted)),
        ("dirty_files", Json::number(w.dirty_files.to_double())),
        ("head_commit", Json::string(w.head_commit)),
      ]),
    )
  })
  let warning_rows = snap.doctor.warnings.map(fn(w) { Json::string(w) })
  let doctor_json = Json::object(
    Map::from_array([
      ("installed", Json::boolean(snap.doctor.installed)),
      ("version", Json::string(snap.doctor.version)),
      ("machine_ready", Json::boolean(snap.doctor.machine_ready)),
      ("store_ready", Json::boolean(snap.doctor.store_ready)),
      ("host_repo_clean", Json::boolean(snap.doctor.host_repo_clean)),
      ("warnings", Json::array(warning_rows)),
    ]),
  )
  let title = if snap.project.trim().is_empty() {
    "LayerFS Workspace (Unbound)"
  } else {
    "LayerFS Workspace — " + snap.project
  }
  let actions : Array[@posoco.UiActionSpec] = [
    @posoco.UiActionSpec::{
      id: "doctor.run",
      label: "Run Doctor",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
    @posoco.UiActionSpec::{
      id: "project.bind",
      label: "Bind Project",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "workspace.unmount",
      label: "Unmount Workspace",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "orphans.cleanup",
      label: "Clean Orphan Leases",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
  ]
  @posoco.UiResourceDraft::new(
    key=LAYERFS_WORKSPACE_KEY,
    kind=@posoco.UiResourceKind::custom(
      namespace_=EXTENSION_ID,
      name="workspace",
      schema_version=1,
    ),
    scope=layerfs_scope(session_id),
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title~,
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("layerfs_workspace")),
          ("project", Json::string(snap.project)),
          ("machine", Json::string(snap.machine)),
          ("store", Json::string(snap.store)),
          ("base_branch", Json::string(snap.base_branch)),
          ("orphan_count", Json::number(snap.orphan_count.to_double())),
          ("doctor", doctor_json),
          ("workspaces", Json::array(ws_rows)),
        ]),
      ),
    ),
    actions~,
  )
}

///|
/// Build `posoco_ext_layerfs:graph@1` projecting the parallel Swarm branch tree,
/// per-branch diff stats, and Turn checkpoints with interactive diff/deliver/discard/rewind actions.
pub fn graph_ui_resource_draft(
  graph : LayerFsGraphSnapshot,
  session_id~ : String = "",
) -> @posoco.UiResourceDraft {
  let branch_rows = graph.branches.map(fn(b) {
    Json::object(
      Map::from_array([
        ("branch", Json::string(b.branch)),
        ("parent_branch", Json::string(b.parent_branch)),
        ("agent_id", Json::string(b.agent_id)),
        ("role", Json::string(b.role)),
        ("workspace_path", Json::string(b.workspace_path)),
        ("caller", Json::string(b.caller)),
        ("status", Json::string(b.status.status_word())),
        ("files_changed", Json::number(b.files_changed.to_double())),
        ("insertions", Json::number(b.insertions.to_double())),
        ("deletions", Json::number(b.deletions.to_double())),
        ("head_commit", Json::string(b.head_commit)),
        ("summary", Json::string(b.summary)),
      ]),
    )
  })
  let checkpoint_rows = graph.checkpoints.map(fn(c) {
    Json::object(
      Map::from_array([
        ("turn_index", Json::number(c.turn_index.to_double())),
        ("branch", Json::string(c.branch)),
        ("commit_id", Json::string(c.commit_id)),
        ("label", Json::string(c.label)),
        ("created_at_ms", Json::number(c.created_at_ms.to_double())),
      ]),
    )
  })
  let title = "LayerFS Swarm Graph (\{graph.branches.length()} branches, \{graph.checkpoints.length()} checkpoints)"
  let actions : Array[@posoco.UiActionSpec] = [
    @posoco.UiActionSpec::{
      id: "branch.diff",
      label: "Inspect Diff",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "branch.deliver",
      label: "Deliver Branch",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "branch.discard",
      label: "Discard Branch",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "checkpoint.create",
      label: "Create Checkpoint",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "turn.rewind",
      label: "Rewind to Checkpoint",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
  ]
  @posoco.UiResourceDraft::new(
    key=LAYERFS_GRAPH_KEY,
    kind=@posoco.UiResourceKind::custom(
      namespace_=EXTENSION_ID,
      name="graph",
      schema_version=1,
    ),
    scope=layerfs_scope(session_id),
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title~,
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("layerfs_graph")),
          ("project", Json::string(graph.project)),
          ("base_branch", Json::string(graph.base_branch)),
          ("branches", Json::array(branch_rows)),
          ("checkpoints", Json::array(checkpoint_rows)),
        ]),
      ),
    ),
    actions~,
  )
}

///|
/// Build `posoco_ext_layerfs:call_log@1` exposing a live audit trail of LayerFS
/// operations, callers, exit codes (highlighting Exit Code 3), and latencies.
pub fn call_log_ui_resource_draft(
  entries : Array[LayerFsCallLogEntry],
  session_id~ : String = "",
) -> @posoco.UiResourceDraft {
  let rows = entries.map(fn(e) {
    Json::object(
      Map::from_array([
        ("seq", Json::number(e.seq.to_double())),
        ("command", Json::string(e.command)),
        ("caller", Json::string(e.caller)),
        ("exit_code", Json::number(e.exit_code.to_double())),
        ("outcome", Json::string(e.outcome)),
        ("duration_ms", Json::number(e.duration_ms.to_double())),
        ("detail", Json::string(e.detail)),
      ]),
    )
  })
  let title = "LayerFS Call Log (\{entries.length()} entries)"
  let actions : Array[@posoco.UiActionSpec] = [
    @posoco.UiActionSpec::{
      id: "log.clear",
      label: "Clear Call Log",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
  ]
  @posoco.UiResourceDraft::new(
    key=LAYERFS_CALL_LOG_KEY,
    kind=@posoco.UiResourceKind::custom(
      namespace_=EXTENSION_ID,
      name="call_log",
      schema_version=1,
    ),
    scope=layerfs_scope(session_id),
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title~,
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("layerfs_call_log")),
          ("entries", Json::array(rows)),
        ]),
      ),
    ),
    actions~,
  )
}

///|
/// Build `posoco_ext_layerfs:rail_page@1` projecting the top-level left-rail
/// LayerFS view modeled after DeepSeek Harness's `dsh-layerfs` plugin.
pub fn rail_page_ui_resource_draft(
  snap : LayerFsRailSnapshot,
) -> @posoco.UiResourceDraft {
  let machine_rows = snap.machines.map(fn(m) {
    Json::object({
      "name": Json::string(m.name),
      "platform": Json::string(m.platform),
      "state": Json::string(m.state),
      "status": Json::string(m.status),
      "message": Json::string(m.message),
    })
  })
  let store_rows = snap.stores.map(fn(st) {
    Json::object({
      "name": Json::string(st.name),
      "engine": Json::string(st.engine),
      "machine": Json::string(st.machine),
    })
  })
  let sandbox_rows = snap.sandboxes.map(fn(sb) {
    Json::object({
      "name": Json::string(sb.name),
      "machine": Json::string(sb.machine),
      "state": Json::string(sb.state),
      "platform": Json::string(sb.platform),
    })
  })
  let project_rows = snap.projects.map(fn(p) {
    Json::object({
      "name": Json::string(p.name),
      "store": Json::string(p.store),
      "head_commit": Json::string(p.head_commit),
    })
  })
  let ws_rows = snap.workspaces.map(fn(w) {
    Json::object({
      "branch": Json::string(w.branch),
      "workspace_path": Json::string(w.workspace_path),
      "caller": Json::string(w.caller),
      "mounted": Json::boolean(w.mounted),
      "dirty_files": Json::number(w.dirty_files.to_double()),
      "head_commit": Json::string(w.head_commit),
    })
  })
  let branch_rows = snap.branches.map(fn(b) {
    Json::object({
      "branch": Json::string(b.branch),
      "parent_branch": Json::string(b.parent_branch),
      "agent_id": Json::string(b.agent_id),
      "role": Json::string(b.role),
      "workspace_path": Json::string(b.workspace_path),
      "caller": Json::string(b.caller),
      "status": Json::string(b.status.status_word()),
      "files_changed": Json::number(b.files_changed.to_double()),
      "insertions": Json::number(b.insertions.to_double()),
      "deletions": Json::number(b.deletions.to_double()),
      "head_commit": Json::string(b.head_commit),
      "summary": Json::string(b.summary),
      "is_swarm_worker": Json::boolean(b.branch.has_prefix("swarm-")),
    })
  })
  let checkpoint_rows = snap.checkpoints.map(fn(c) {
    Json::object({
      "turn_index": Json::number(c.turn_index.to_double()),
      "branch": Json::string(c.branch),
      "commit_id": Json::string(c.commit_id),
      "label": Json::string(c.label),
      "created_at_ms": Json::number(c.created_at_ms.to_double()),
    })
  })
  let call_log_rows = snap.call_log.map(fn(e) {
    Json::object({
      "seq": Json::number(e.seq.to_double()),
      "command": Json::string(e.command),
      "caller": Json::string(e.caller),
      "exit_code": Json::number(e.exit_code.to_double()),
      "outcome": Json::string(e.outcome),
      "duration_ms": Json::number(e.duration_ms.to_double()),
      "detail": Json::string(e.detail),
    })
  })
  let badge_count = if snap.orphan_count > 0 {
    snap.orphan_count
  } else {
    snap.workspaces.length()
  }
  let actions : Array[@posoco.UiActionSpec] = [
    @posoco.UiActionSpec::{
      id: "refresh",
      label: "Refresh",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
    @posoco.UiActionSpec::{
      id: "doctor.run",
      label: "Run Doctor",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
    @posoco.UiActionSpec::{
      id: "orphans.cleanup",
      label: "Clean Orphan Leases",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "workspace.unmount",
      label: "Unmount Workspace",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "workspace.changes",
      label: "Workspace Changes",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "workspace.commit",
      label: "Commit Workspace",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "branch.commits",
      label: "List Commits",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "branch.diff",
      label: "Inspect Branch Diff",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "commit.diff",
      label: "Inspect Commit Diff",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "branch.deliver",
      label: "Deliver Branch",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "branch.discard",
      label: "Discard Branch",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "turn.rewind",
      label: "Rewind to Checkpoint",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "file.list",
      label: "List Files",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "file.read",
      label: "Read File",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "project.select",
      label: "Select Project",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "settings.run_in_layerfs",
      label: "Toggle Run in LayerFS",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "branch.merge",
      label: "Merge Branch",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "sync_back.preview",
      label: "Preview Sync Back",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "sync_back.apply",
      label: "Apply Sync Back",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "project.export",
      label: "Export Snapshot",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    },
    @posoco.UiActionSpec::{
      id: "log.clear",
      label: "Clear Call Log",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
  ]
  let bindings_obj : Map[String, Json] = Map::from_array([])
  for k, v in snap.project_bindings {
    bindings_obj[k] = Json::string(v)
  }
  @posoco.UiResourceDraft::new(
    key=LAYERFS_RAIL_KEY,
    kind=@posoco.UiResourceKind::custom(
      namespace_=EXTENSION_ID,
      name="rail_page",
      schema_version=1,
    ),
    scope=@posoco.UiResourceScope::AgentScope,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="LayerFS",
    body=@posoco.UiResourceBody::Custom(
      Json::object({
        "surface": Json::string("rail_page"),
        "icon": Json::string("layers"),
        "badge_count": Json::number(badge_count.to_double()),
        "enabled": Json::boolean(snap.enabled),
        "run_in_layerfs": Json::boolean(snap.run_in_layerfs),
        "installed": Json::boolean(snap.installed),
        "version": Json::string(snap.version),
        "resolved_binary": Json::string(snap.resolved_binary),
        "home_initialized": Json::boolean(snap.home_initialized),
        "machine": Json::string(snap.machine),
        "store": Json::string(snap.store),
        "sandbox": Json::string(snap.sandbox),
        "base_branch": Json::string(snap.base_branch),
        "active_project": Json::string(snap.active_project),
        "selected_project": Json::string(snap.selected_project),
        "source_folder": Json::string(snap.source_folder),
        "active_branch": Json::string(snap.active_branch),
        "machine_ready": Json::boolean(snap.machine_ready),
        "store_ready": Json::boolean(snap.store_ready),
        "status_code": Json::string(snap.status_code),
        "status_detail": Json::string(snap.status_detail),
        "last_refreshed_ms": Json::number(snap.last_refreshed_ms.to_double()),
        "project_bindings": Json::object(bindings_obj),
        "orphan_count": Json::number(snap.orphan_count.to_double()),
        "machines": Json::array(machine_rows),
        "stores": Json::array(store_rows),
        "sandboxes": Json::array(sandbox_rows),
        "projects": Json::array(project_rows),
        "workspaces": Json::array(ws_rows),
        "branches": Json::array(branch_rows),
        "checkpoints": Json::array(checkpoint_rows),
        "call_log": Json::array(call_log_rows),
      }),
    ),
    actions~,
  )
}
