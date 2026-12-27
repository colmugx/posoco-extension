///|
/// Core types, strategies, budget/critical-path metrics, and orthogonal host
/// traits (`SwarmWorkerRunner` and `SwarmWorkspaceLeaseProvider`) for
/// `posoco-ext-swarm`.

///|
pub const EXTENSION_ID : String = "posoco_ext_swarm"

///|
pub const SWARM_ACTIVE_KEY : String = "swarm_active"

///|
#derive(Debug, Eq)
pub(all) enum SwarmStrategy {
  MapReduce
  BestOfN
  ReviewPanel
}

///|
pub fn SwarmStrategy::as_word(self : SwarmStrategy) -> String {
  match self {
    MapReduce => "map_reduce"
    BestOfN => "best_of_n"
    ReviewPanel => "review_panel"
  }
}

///|
pub fn SwarmStrategy::parse(raw : String) -> SwarmStrategy? {
  match raw.trim().to_owned().to_lower() {
    "map_reduce" | "mapreduce" | "batch" => Some(MapReduce)
    "best_of_n" | "bestofn" | "best_of" | "compete" => Some(BestOfN)
    "review_panel" | "reviewpanel" | "review" => Some(ReviewPanel)
    _ => None
  }
}

///|
#derive(Debug, Eq)
pub(all) enum SwarmIsolationMode {
  SharedReadOnly
  IsolatedWorkspace
}

///|
pub fn SwarmIsolationMode::as_word(self : SwarmIsolationMode) -> String {
  match self {
    SharedReadOnly => "shared_read_only"
    IsolatedWorkspace => "isolated_workspace"
  }
}

///|
#derive(Debug, Eq)
pub(all) enum SwarmRunStatus {
  Planned
  Running
  AwaitingSelection
  Completed
  Cancelled
  Failed
}

///|
pub fn SwarmRunStatus::as_word(self : SwarmRunStatus) -> String {
  match self {
    Planned => "planned"
    Running => "running"
    AwaitingSelection => "awaiting_selection"
    Completed => "completed"
    Cancelled => "cancelled"
    Failed => "failed"
  }
}

///|
#derive(Debug, Eq)
pub(all) enum SwarmWorkerStatus {
  Queued
  Running
  Succeeded
  Failed
  Cancelled
  Selected
  Discarded
}

///|
pub fn SwarmWorkerStatus::as_word(self : SwarmWorkerStatus) -> String {
  match self {
    Queued => "queued"
    Running => "running"
    Succeeded => "succeeded"
    Failed => "failed"
    Cancelled => "cancelled"
    Selected => "selected"
    Discarded => "discarded"
  }
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmBudget {
  max_workers : Int
  max_concurrency : Int
  max_wall_ms : Int64
  max_total_tokens : Int32
  require_ui_confirmation : Bool
}

///|
pub fn SwarmBudget::default(
  max_workers~ : Int = 8,
  max_concurrency~ : Int = 4,
  max_wall_ms~ : Int64 = 300000L,
  max_total_tokens~ : Int32 = 200000,
  require_ui_confirmation~ : Bool = true,
) -> SwarmBudget {
  {
    max_workers,
    max_concurrency,
    max_wall_ms,
    max_total_tokens,
    require_ui_confirmation,
  }
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmShardSpec {
  shard_key : String
  label : String
  prompt : String
  model_hint : String?
  dimension : String?
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmWorkspaceLease {
  lease_id : String
  provider : String
  workspace_path : String
  branch : String?
  read_only : Bool
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmWorkerDiff {
  files_changed : Int32
  insertions : Int32
  deletions : Int32
  summary : String
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmWorkerRequest {
  run_id : String
  worker_id : String
  shard_key : String
  label : String
  prompt : String
  model_hint : String?
  read_only : Bool
  workspace : SwarmWorkspaceLease?
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmWorkerOutput {
  summary : String
  structured : Json?
  tokens_used : Int32
  duration_ms : Int64
  passed_checks : Bool?
  diff : SwarmWorkerDiff?
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmWorkerRecord {
  worker_id : String
  shard_key : String
  label : String
  model_hint : String?
  status : SwarmWorkerStatus
  workspace : SwarmWorkspaceLease?
  summary : String
  tokens_used : Int32
  duration_ms : Int64
  passed_checks : Bool?
  diff : SwarmWorkerDiff?
  error : String?
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmRunSnapshot {
  run_id : String
  goal : String
  strategy : SwarmStrategy
  isolation : SwarmIsolationMode
  status : SwarmRunStatus
  budget : SwarmBudget
  workers : Array[SwarmWorkerRecord]
  critical_path_ms : Int64
  total_tokens : Int32
  selected_worker_id : String?
  reduced_summary : String
  error : String?
}

///|
/// Orthogonal host contract for executing one ephemeral Swarm worker.
/// Hosts (`cetas`, `scena`) implement this by delegating to `posoco-ext-subagent`
/// (`ChildComposer`), ACP, or an external CLI worker.
pub(open) trait SwarmWorkerRunner {
  async fn run_worker(
    Self,
    req : SwarmWorkerRequest,
  ) -> Result[SwarmWorkerOutput, String] noraise
  async fn cancel_worker(
    Self,
    run_id : String,
    worker_id : String,
  ) -> Unit noraise
}

///|
/// Orthogonal host contract for allocating, delivering, and releasing per-worker
/// workspaces. Keeps `posoco-ext-swarm` decoupled from `git worktree`,
/// `posoco-ext-layerfs`, or `posoco-ext-fuwapod`.
pub(open) trait SwarmWorkspaceLeaseProvider {
  fn provider_name(Self) -> String
  async fn acquire(
    Self,
    run_id : String,
    worker_id : String,
    read_only : Bool,
  ) -> Result[SwarmWorkspaceLease, String] noraise
  async fn deliver(
    Self,
    lease : SwarmWorkspaceLease,
  ) -> Result[String, String] noraise
  async fn release(
    Self,
    lease : SwarmWorkspaceLease,
  ) -> Result[Unit, String] noraise
}

///|
/// Default zero-overhead workspace provider for read-only Swarms (`ReviewPanel`
/// and read-only `MapReduce`). Refuses `deliver` and `read_only = false`.
pub struct SharedReadOnlyWorkspaceProvider {
  base_cwd : String
}

///|
pub fn SharedReadOnlyWorkspaceProvider::new(
  base_cwd~ : String = ".",
) -> SharedReadOnlyWorkspaceProvider {
  { base_cwd }
}

///|
pub impl SwarmWorkspaceLeaseProvider for SharedReadOnlyWorkspaceProvider with fn provider_name(
  _self : SharedReadOnlyWorkspaceProvider,
) -> String {
  "shared_read_only"
}

///|
pub impl SwarmWorkspaceLeaseProvider for SharedReadOnlyWorkspaceProvider with fn acquire(
  self : SharedReadOnlyWorkspaceProvider,
  run_id : String,
  worker_id : String,
  read_only : Bool,
) -> Result[SwarmWorkspaceLease, String] {
  if !read_only {
    return Err(
      "write-mode Swarm requires an isolated SwarmWorkspaceLeaseProvider (e.g. git worktree or LayerFS), not shared_read_only",
    )
  }
  Ok({
    lease_id: run_id + ":" + worker_id,
    provider: "shared_read_only",
    workspace_path: self.base_cwd,
    branch: None,
    read_only: true,
  })
}

///|
pub impl SwarmWorkspaceLeaseProvider for SharedReadOnlyWorkspaceProvider with fn deliver(
  _self : SharedReadOnlyWorkspaceProvider,
  _lease : SwarmWorkspaceLease,
) -> Result[String, String] {
  Err("shared_read_only leases cannot be delivered")
}

///|
pub impl SwarmWorkspaceLeaseProvider for SharedReadOnlyWorkspaceProvider with fn release(
  _self : SharedReadOnlyWorkspaceProvider,
  _lease : SwarmWorkspaceLease,
) -> Result[Unit, String] {
  Ok(())
}

///|
/// Pure Context-Sharding reducer that distills worker outputs into a compact
/// summary for the parent conversation without leaking raw worker transcripts.
pub fn reduce_swarm_outputs(
  strategy : SwarmStrategy,
  goal : String,
  workers : Array[SwarmWorkerRecord],
) -> String {
  let mut ok_count = 0
  let mut err_count = 0
  let lines : Array[String] = []
  for w in workers {
    match w.status {
      Succeeded | Selected => {
        ok_count += 1
        let diff_tag = match w.diff {
          Some(d) => " [\{d.files_changed}f +\{d.insertions}/-\{d.deletions}]"
          None => ""
        }
        let check_tag = match w.passed_checks {
          Some(true) => " [checks:pass]"
          Some(false) => " [checks:fail]"
          None => ""
        }
        lines.push("- \{w.worker_id} (\{w.label})\{diff_tag}\{check_tag}: \{w.summary}")
      }
      Failed => {
        err_count += 1
        let reason = w.error.unwrap_or("unknown error")
        lines.push("- \{w.worker_id} (\{w.label}) [failed]: \{reason}")
      }
      Cancelled => lines.push("- \{w.worker_id} (\{w.label}) [cancelled]")
      Discarded => lines.push("- \{w.worker_id} (\{w.label}) [discarded]")
      Queued | Running => lines.push("- \{w.worker_id} (\{w.label}) [\{w.status.as_word()}]")
    }
  }
  let header = "Swarm [\{strategy.as_word()}] '\{goal}' — \{ok_count}/\{workers.length()} succeeded (\{err_count} failed)"
  if lines.is_empty() {
    header
  } else {
    header + "\n" + lines.join("\n")
  }
}
