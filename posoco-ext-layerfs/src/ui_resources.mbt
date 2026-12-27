///|
/// Pure semantic `UiResourceDraft` builders for `posoco-ext-layerfs`.
/// Publishes three synchronized surfaces modeled after `dsh-layerfs`:
/// 1. `posoco_ext_layerfs:workspace@1` — Project, machine/store health, mounted workspaces.
/// 2. `posoco_ext_layerfs:graph@1`     — Swarm branch topology, diff stats, Turn checkpoints.
/// 3. `posoco_ext_layerfs:call_log@1`  — Live audit log of LayerFS CLI calls & Exit-3 alerts.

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
