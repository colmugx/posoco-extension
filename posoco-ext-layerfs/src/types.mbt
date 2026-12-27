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
  base_branch : String
  auto_checkpoint : Bool
  require_ui_confirmation : Bool
  max_call_log : Int
}

///|
pub fn LayerFsConfig::default(
  caller~ : String = "scena:default",
  project~ : String = "",
  machine~ : String = "macos-host",
  store~ : String = "default",
  base_branch~ : String = "main",
) -> LayerFsConfig {
  {
    binary: "layerfs",
    caller,
    project,
    machine,
    store,
    base_branch,
    auto_checkpoint: true,
    require_ui_confirmation: true,
    max_call_log: 50,
  }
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
pub(all) struct LayerFsLease {
  branch : String
  workspace_path : String
  caller : String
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
/// Host-supplied backend contract implemented on top of the `layerfs` v2 CLI
/// (`layerfs <family> <call> ... --caller <name> --json`).
pub(open) trait LayerFsBackend {
  async fn doctor(
    Self,
    config : LayerFsConfig,
  ) -> Result[LayerFsDoctorReport, String] noraise
  async fn workspace_snapshot(
    Self,
    config : LayerFsConfig,
  ) -> Result[LayerFsWorkspaceSnapshot, String] noraise
  async fn fork_branch(
    Self,
    config : LayerFsConfig,
    branch : String,
    parent_branch : String,
    agent_id : String,
    role : String,
    caller : String,
  ) -> Result[SwarmBranchRecord, String] noraise
  async fn list_branches(
    Self,
    config : LayerFsConfig,
  ) -> Result[Array[SwarmBranchRecord], String] noraise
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
  ) -> Result[Unit, String] noraise
  async fn unmount_workspace(
    Self,
    config : LayerFsConfig,
    branch : String,
    caller : String,
  ) -> Result[Unit, String] noraise
  async fn cleanup_orphans(
    Self,
    config : LayerFsConfig,
    caller_prefix : String,
  ) -> Result[Int32, String] noraise
}
