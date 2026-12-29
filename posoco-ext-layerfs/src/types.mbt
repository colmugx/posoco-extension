///|
/// Core types, LayerFS v2 CLI safety helpers, and host backend contract for
/// `posoco-ext-layerfs`.

///|
pub const EXTENSION_ID : String = "posoco_ext_layerfs"

///|
pub const LAYERFS_WORKSPACE_KEY : String = "layerfs_workspace"

///|
pub const LAYERFS_GRAPH_KEY : String = "layerfs_graph"

///|
pub const LAYERFS_CALL_LOG_KEY : String = "layerfs_call_log"

///|
pub const LAYERFS_RAIL_KEY : String = "layerfs"

///|
/// LayerFS v2 CLI exit code indicating the mutation outcome is unknown and
/// state must be re-read (`branch get` / `workspace status`) before retrying.
pub const EXIT_CODE_OUTCOME_UNKNOWN : Int32 = 3

///|
#derive(Debug, Eq)
pub(all) struct LayerFsConfig {
  binary : String
  caller : String
  project : String
  machine : String
  store : String
  sandbox : String
  base_branch : String
  auto_checkpoint : Bool
  require_ui_confirmation : Bool
  max_call_log : Int32
}

///|
pub fn LayerFsConfig::default(
  caller~ : String = "scena:default",
  project~ : String = "",
  machine~ : String = "",
  store~ : String = "",
  sandbox~ : String = "",
  base_branch~ : String = "main",
) -> LayerFsConfig {
  {
    binary: "",
    caller,
    project,
    machine,
    store,
    sandbox,
    base_branch,
    auto_checkpoint: true,
    require_ui_confirmation: true,
    max_call_log: 50,
  }
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsMachineInfo {
  name : String
  platform : String
  state : String
  status : String
  message : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsStoreInfo {
  name : String
  engine : String
  machine : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsSandboxInfo {
  name : String
  machine : String
  state : String
  platform : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsProjectInfo {
  name : String
  store : String
  head_commit : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsDiscoveryReport {
  installed : Bool
  resolved_binary : String
  version : String
  home_initialized : Bool
  machines : Array[LayerFsMachineInfo]
  stores : Array[LayerFsStoreInfo]
  sandboxes : Array[LayerFsSandboxInfo]
  projects : Array[LayerFsProjectInfo]
  warnings : Array[String]
}

///|
pub fn LayerFsDiscoveryReport::empty() -> LayerFsDiscoveryReport {
  {
    installed: false,
    resolved_binary: "",
    version: "",
    home_initialized: false,
    machines: [],
    stores: [],
    sandboxes: [],
    projects: [],
    warnings: [],
  }
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsRailSnapshot {
  enabled : Bool
  run_in_layerfs : Bool
  installed : Bool
  version : String
  resolved_binary : String
  home_initialized : Bool
  machine : String
  store : String
  sandbox : String
  base_branch : String
  active_project : String
  selected_project : String
  source_folder : String
  active_branch : String
  machine_ready : Bool
  store_ready : Bool
  status_code : String
  status_detail : String
  last_refreshed_ms : Int64
  project_bindings : Map[String, String]
  machines : Array[LayerFsMachineInfo]
  stores : Array[LayerFsStoreInfo]
  sandboxes : Array[LayerFsSandboxInfo]
  projects : Array[LayerFsProjectInfo]
  workspaces : Array[LayerFsWorkspaceEntry]
  branches : Array[SwarmBranchRecord]
  checkpoints : Array[TurnCheckpoint]
  call_log : Array[LayerFsCallLogEntry]
  orphan_count : Int32
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsCliOutput {
  exit_code : Int32
  stdout : String
  stderr : String
  duration_ms : Int64
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsDoctorReport {
  installed : Bool
  version : String
  machine_ready : Bool
  store_ready : Bool
  host_repo_clean : Bool
  warnings : Array[String]
}

///|
pub fn LayerFsDoctorReport::unknown() -> LayerFsDoctorReport {
  {
    installed: false,
    version: "",
    machine_ready: false,
    store_ready: false,
    host_repo_clean: false,
    warnings: ["LayerFS doctor has not been run yet."],
  }
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsWorkspaceEntry {
  branch : String
  workspace_path : String
  caller : String
  mounted : Bool
  dirty_files : Int32
  head_commit : String
}

///|
#derive(Debug, Eq)
pub(all) enum SwarmBranchStatus {
  Active
  AwaitingReview
  Delivered
  Discarded
  Uncertain
}

///|
pub fn SwarmBranchStatus::status_word(self : SwarmBranchStatus) -> String {
  match self {
    Active => "active"
    AwaitingReview => "awaiting_review"
    Delivered => "delivered"
    Discarded => "discarded"
    Uncertain => "uncertain"
  }
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmBranchRecord {
  branch : String
  parent_branch : String
  agent_id : String
  role : String
  workspace_path : String
  caller : String
  status : SwarmBranchStatus
  files_changed : Int32
  insertions : Int32
  deletions : Int32
  head_commit : String
  summary : String
}

///|
#derive(Debug, Eq)
pub(all) struct TurnCheckpoint {
  turn_index : Int32
  branch : String
  commit_id : String
  label : String
  created_at_ms : Int64
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsCallLogEntry {
  seq : Int32
  command : String
  caller : String
  exit_code : Int32
  outcome : String
  duration_ms : Int64
  detail : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsWorkspaceSnapshot {
  project : String
  machine : String
  store : String
  base_branch : String
  doctor : LayerFsDoctorReport
  workspaces : Array[LayerFsWorkspaceEntry]
  orphan_count : Int32
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsGraphSnapshot {
  project : String
  base_branch : String
  branches : Array[SwarmBranchRecord]
  checkpoints : Array[TurnCheckpoint]
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsBranchDiff {
  branch : String
  base_branch : String
  files_changed : Int32
  insertions : Int32
  deletions : Int32
  patch_summary : String
  files : Array[String]
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsCommitEntry {
  commit_id : String
  message : String
  caller : String
  created_at : String
  parent : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsWorkspaceChange {
  path : String
  kind : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsDiffItem {
  path : String
  kind : String
  insertions : Int32
  deletions : Int32
  patch : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsDetailedDiff {
  ref_name : String
  from_ref : String
  files_changed : Int32
  insertions : Int32
  deletions : Int32
  items : Array[LayerFsDiffItem]
  unified_patch : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsMergeResult {
  ok : Bool
  commit_id : String
  fast_forward : Bool
  unchanged : Bool
  conflicts : Array[String]
  message : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsSyncBackFile {
  path : String
  kind : String
  insertions : Int32
  deletions : Int32
  ignored : Bool
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsSyncBackPreview {
  project : String
  branch : String
  from_ref : String
  destination : String
  destination_exists : Bool
  items : Array[LayerFsSyncBackFile]
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsSyncBackResult {
  project : String
  branch : String
  from_ref : String
  destination : String
  synced_files : Array[String]
  removed_files : Array[String]
  skipped_files : Array[String]
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsLease {
  branch : String
  workspace_path : String
  caller : String
}

///|
/// Format the LayerFS 2.0.1 project reference `<store>/<project>` when `store`
/// is configured and `project` does not already contain `/`.
pub fn layerfs_project_ref(config : LayerFsConfig) -> String {
  let proj = config.project.trim().to_owned()
  let store = config.store.trim().to_owned()
  if proj.is_empty() {
    ""
  } else if proj.contains("/") || store.is_empty() {
    proj
  } else {
    store + "/" + proj
  }
}

///|
/// Format the LayerFS 2.0.1 workspace handle `<sandbox>:<branch>` when a
/// sandbox is selected, or `host:<branch>` when running in Host (`--host`) mode.
pub fn layerfs_workspace_ref(config : LayerFsConfig, branch : String) -> String {
  let clean_branch = branch.trim().to_owned()
  let clean_sandbox = config.sandbox.trim().to_owned()
  if clean_sandbox.is_empty() {
    "host:" + clean_branch
  } else {
    clean_sandbox + ":" + clean_branch
  }
}

///|
/// Validate a LayerFS identifier (machine, store, or sandbox name).
/// Rejects empty strings, leading `-` or `.`, whitespace, `/`, `:`, quotes,
/// and shell metacharacters.
pub fn validate_layerfs_identifier(name : String) -> Result[String, String] {
  let clean = name.trim().to_owned()
  if clean.is_empty() {
    return Err("LayerFS name cannot be empty")
  }
  if clean.has_prefix("-") || clean.has_prefix(".") {
    return Err("LayerFS name '\{clean}' cannot start with '-' or '.'")
  }
  if clean.length() > 64 {
    return Err("LayerFS name '\{clean}' is too long (max 64 characters)")
  }
  for ch in clean {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '-' ||
      ch == '_' ||
      ch == '.'
    if !ok {
      return Err(
        "LayerFS name '\{clean}' contains invalid character '\{ch}'; use letters, digits, '-', '_', or '.'",
      )
    }
  }
  Ok(clean)
}

///|
/// Returns true if any argument attempts to pass `--force` or `-f`, which is
/// forbidden by LayerFS safety rules on shared/published branches and mounts.
pub fn is_force_flag_blocked(args : Array[String]) -> Bool {
  for arg in args {
    let trimmed = arg.trim().to_owned()
    if trimmed == "--force" || trimmed == "-f" || trimmed.has_prefix("--force=") {
      return true
    }
  }
  false
}

///|
/// Returns true if any argument attempts to pass a plaintext password on the
/// command line (`--password` / `--password=...`), which must use stdin instead.
pub fn is_cli_password_blocked(args : Array[String]) -> Bool {
  for arg in args {
    let trimmed = arg.trim().to_owned()
    if trimmed == "--password" || trimmed.has_prefix("--password=") {
      return true
    }
  }
  false
}

///|
/// Build a safe, deterministic LayerFS v2 CLI argument vector:
/// `<family> <call> <args...> --caller <caller> --json`
/// Enforces safety rules by rejecting `--force`, `-f`, and `--password`.
pub fn build_layerfs_argv(
  config : LayerFsConfig,
  family : String,
  call : String,
  args : Array[String],
  caller_override? : String,
) -> Result[Array[String], String] {
  let fam = family.trim().to_owned()
  let op = call.trim().to_owned()
  if fam.is_empty() || op.is_empty() {
    return Err("layerfs command requires non-empty family and call")
  }
  if is_force_flag_blocked(args) {
    return Err(
      "refusing '--force' / '-f' on layerfs command '\{fam} \{op}': LayerFS safety policy forbids forced mutations",
    )
  }
  if is_cli_password_blocked(args) {
    return Err(
      "refusing '--password' CLI flag on layerfs command '\{fam} \{op}': pass credentials via --password-stdin",
    )
  }
  let caller = match caller_override {
    Some(c) if !c.trim().is_empty() => c.trim().to_owned()
    _ => config.caller.trim().to_owned()
  }
  if caller.is_empty() {
    return Err("layerfs command requires a non-empty caller identifier")
  }
  let argv : Array[String] = [fam, op]
  for a in args {
    argv.push(a)
  }
  argv.push("--caller")
  argv.push(caller)
  argv.push("--json")
  Ok(argv)
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsFileStat {
  kind : String
  size : Int64
  mode : String
}

///|
#derive(Debug, Eq)
pub(all) struct LayerFsDirEntry {
  name : String
  kind : String
}

///|
/// Host-supplied persistence port for LayerFS session-to-branch bindings and
/// per-turn commit checkpoints (mirrors `BoardStore` / `SwarmStore`).
pub(open) trait LayerFsCheckpointStore {
  fn save_session_branch(
    Self,
    session_id : String,
    project : String,
    branch : String,
  ) -> Unit
  fn load_session_branch(Self, session_id : String) -> (String, String)?
  fn save_turn_commit(
    Self,
    session_id : String,
    turn_index : Int32,
    branch : String,
    commit_id : String,
    label : String,
  ) -> Unit
  fn load_turn_commits(Self, session_id : String) -> Array[TurnCheckpoint]
  fn delete_turn_commits_after(
    Self,
    session_id : String,
    max_turn_index : Int32,
  ) -> Unit
  fn copy_turn_commits_for_fork(
    Self,
    parent_session_id : String,
    new_session_id : String,
    up_to_turn_index : Int32,
  ) -> Unit
}

///|
/// In-memory `LayerFsCheckpointStore` for tests and standalone hosts.
pub struct MemoryLayerFsCheckpointStore {
  branches : Map[String, (String, String)]
  commits : Map[String, Array[TurnCheckpoint]]
}

///|
pub fn MemoryLayerFsCheckpointStore::new() -> MemoryLayerFsCheckpointStore {
  { branches: Map::from_array([]), commits: Map::from_array([]), }
}

///|
pub impl LayerFsCheckpointStore for MemoryLayerFsCheckpointStore with fn save_session_branch(
  self : MemoryLayerFsCheckpointStore,
  session_id : String,
  project : String,
  branch : String,
) -> Unit {
  self.branches[session_id] = (project, branch)
}

///|
pub impl LayerFsCheckpointStore for MemoryLayerFsCheckpointStore with fn load_session_branch(
  self : MemoryLayerFsCheckpointStore,
  session_id : String,
) -> (String, String)? {
  self.branches.get(session_id)
}

///|
pub impl LayerFsCheckpointStore for MemoryLayerFsCheckpointStore with fn save_turn_commit(
  self : MemoryLayerFsCheckpointStore,
  session_id : String,
  turn_index : Int32,
  branch : String,
  commit_id : String,
  label : String,
) -> Unit {
  let list = self.commits.get(session_id).unwrap_or([])
  let next : Array[TurnCheckpoint] = []
  for cp in list {
    if cp.turn_index != turn_index {
      next.push(cp)
    }
  }
  next.push({ turn_index, branch, commit_id, label, created_at_ms: 0L, })
  next.sort_by(fn(a, b) { a.turn_index - b.turn_index })
  self.commits[session_id] = next
}

///|
pub impl LayerFsCheckpointStore for MemoryLayerFsCheckpointStore with fn load_turn_commits(
  self : MemoryLayerFsCheckpointStore,
  session_id : String,
) -> Array[TurnCheckpoint] {
  self.commits.get(session_id).unwrap_or([]).copy()
}

///|
pub impl LayerFsCheckpointStore for MemoryLayerFsCheckpointStore with fn delete_turn_commits_after(
  self : MemoryLayerFsCheckpointStore,
  session_id : String,
  max_turn_index : Int32,
) -> Unit {
  let list = self.commits.get(session_id).unwrap_or([])
  let kept : Array[TurnCheckpoint] = []
  for cp in list {
    if cp.turn_index < max_turn_index {
      kept.push(cp)
    }
  }
  self.commits[session_id] = kept
}

///|
pub impl LayerFsCheckpointStore for MemoryLayerFsCheckpointStore with fn copy_turn_commits_for_fork(
  self : MemoryLayerFsCheckpointStore,
  parent_session_id : String,
  new_session_id : String,
  up_to_turn_index : Int32,
) -> Unit {
  let list = self.commits.get(parent_session_id).unwrap_or([])
  let copied : Array[TurnCheckpoint] = []
  for cp in list {
    if up_to_turn_index <= 0 || cp.turn_index <= up_to_turn_index {
      copied.push(cp)
    }
  }
  self.commits[new_session_id] = copied
}

///|
/// Host-supplied backend contract implemented on top of the `layerfs` v2 CLI
/// (`layerfs <family> <call> ... --caller <name> --json`).
pub(open) trait LayerFsBackend {
  async fn branch_head(Self, config : LayerFsConfig, branch : String) -> Result[
    String,
    String,
  ] noraise
  async fn fork_branch_at(
    Self,
    config : LayerFsConfig,
    branch : String,
    commit_id : String,
    caller : String,
  ) -> Result[String, String] noraise
  async fn init_project(
    Self,
    config : LayerFsConfig,
    project_ref : String,
    folder : String,
  ) -> Result[String, String] noraise
  async fn export_project(
    Self,
    config : LayerFsConfig,
    project_ref : String,
    branch : String,
    destination : String,
  ) -> Result[String, String] noraise
  async fn export_project_at(
    Self,
    config : LayerFsConfig,
    project_ref : String,
    branch : String,
    commit_id : String,
    vpath : String,
    destination : String,
  ) -> Result[String, String] noraise
  async fn file_stat(
    Self,
    config : LayerFsConfig,
    branch : String,
    vpath : String,
  ) -> Result[LayerFsFileStat?, String] noraise
  async fn file_read(
    Self,
    config : LayerFsConfig,
    branch : String,
    vpath : String,
  ) -> Result[String, String] noraise
  async fn file_write(
    Self,
    config : LayerFsConfig,
    branch : String,
    vpath : String,
    content : String,
    message : String,
  ) -> Result[String, String] noraise
  async fn file_list(
    Self,
    config : LayerFsConfig,
    branch : String,
    vpath : String,
  ) -> Result[Array[LayerFsDirEntry], String] noraise
  async fn file_rm(
    Self,
    config : LayerFsConfig,
    branch : String,
    vpath : String,
  ) -> Result[Unit, String] noraise
  async fn file_mv(
    Self,
    config : LayerFsConfig,
    branch : String,
    from_vpath : String,
    to_vpath : String,
  ) -> Result[Unit, String] noraise
  async fn file_mkdir(
    Self,
    config : LayerFsConfig,
    branch : String,
    vpath : String,
  ) -> Result[Unit, String] noraise
  async fn discover(Self, config : LayerFsConfig) -> Result[
    LayerFsDiscoveryReport,
    String,
  ] noraise
  async fn create_store(
    Self,
    config : LayerFsConfig,
    name : String,
    machine : String,
  ) -> Result[String, String] noraise
  async fn create_sandbox(
    Self,
    config : LayerFsConfig,
    name : String,
    machine : String,
  ) -> Result[String, String] noraise
  async fn start_machine(Self, config : LayerFsConfig, machine : String) -> Result[
    String,
    String,
  ] noraise
  async fn init_home(Self, config : LayerFsConfig) -> Result[String, String] noraise
  async fn doctor(Self, config : LayerFsConfig) -> Result[
    LayerFsDoctorReport,
    String,
  ] noraise
  async fn workspace_snapshot(Self, config : LayerFsConfig) -> Result[
    LayerFsWorkspaceSnapshot,
    String,
  ] noraise
  async fn fork_branch(
    Self,
    config : LayerFsConfig,
    branch : String,
    parent_branch : String,
    agent_id : String,
    role : String,
    caller : String,
  ) -> Result[SwarmBranchRecord, String] noraise
  async fn list_branches(Self, config : LayerFsConfig) -> Result[
    Array[SwarmBranchRecord],
    String,
  ] noraise
  async fn commit_workspace(
    Self,
    config : LayerFsConfig,
    branch : String,
    message : String,
    caller : String,
  ) -> Result[TurnCheckpoint, String] noraise
  async fn diff_branch(
    Self,
    config : LayerFsConfig,
    branch : String,
    base_branch : String,
  ) -> Result[LayerFsBranchDiff, String] noraise
  async fn exec_in_workspace(
    Self,
    config : LayerFsConfig,
    branch : String,
    program : String,
    args : Array[String],
    caller : String,
  ) -> Result[LayerFsCliOutput, String] noraise
  async fn merge_branch(
    Self,
    config : LayerFsConfig,
    branch : String,
    from_branch : String,
    message : String,
    caller : String,
  ) -> Result[LayerFsMergeResult, String] noraise
  async fn deliver_branch(
    Self,
    config : LayerFsConfig,
    branch : String,
    target_branch : String,
    caller : String,
  ) -> Result[String, String] noraise
  async fn discard_branch(
    Self,
    config : LayerFsConfig,
    branch : String,
    caller : String,
  ) -> Result[Unit, String] noraise
  async fn rewind_to_checkpoint(
    Self,
    config : LayerFsConfig,
    branch : String,
    commit_id : String,
    caller : String,
  ) -> Result[String, String] noraise
  async fn unmount_workspace(
    Self,
    config : LayerFsConfig,
    branch : String,
    caller : String,
  ) -> Result[Unit, String] noraise
  async fn cleanup_orphans(Self, config : LayerFsConfig, caller_prefix : String) -> Result[
    Int32,
    String,
  ] noraise
  async fn list_commits(
    Self,
    config : LayerFsConfig,
    branch : String,
    limit : Int32,
  ) -> Result[(Array[LayerFsCommitEntry], String), String] noraise
  async fn detailed_diff(
    Self,
    config : LayerFsConfig,
    target_ref : String,
    from_ref : String,
    path : String,
  ) -> Result[LayerFsDetailedDiff, String] noraise
  async fn workspace_changes(Self, config : LayerFsConfig, branch : String) -> Result[
    Array[LayerFsWorkspaceChange],
    String,
  ] noraise
}
