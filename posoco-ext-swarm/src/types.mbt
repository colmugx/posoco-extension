///|
/// Core types, strategies, persistence contract, and orthogonal host traits
/// (`SwarmWorkerRunner`, `SwarmWorkspaceLeaseProvider`, `SwarmStore`) for
/// `posoco-ext-swarm`.

///|
pub const EXTENSION_ID : String = "posoco_ext_swarm"

///|
pub const SWARM_ACTIVE_KEY : String = "swarm_active"

///|
pub const SWARM_RESOURCE_KIND_NAME : String = "run"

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
    "map_reduce" | "mapreduce" | "map" | "batch" => Some(MapReduce)
    "best_of_n" | "bestofn" | "best_of" | "bestof" | "compete" => Some(BestOfN)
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
fn SwarmIsolationMode::parse(raw : String) -> SwarmIsolationMode {
  match raw.trim().to_owned().to_lower() {
    "isolated_workspace" => IsolatedWorkspace
    _ => SharedReadOnly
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
fn SwarmRunStatus::parse(raw : String) -> SwarmRunStatus {
  match raw.trim().to_owned().to_lower() {
    "planned" => Planned
    "running" => Running
    "awaiting_selection" => AwaitingSelection
    "completed" => Completed
    "cancelled" => Cancelled
    _ => Failed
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
fn SwarmWorkerStatus::parse(raw : String) -> SwarmWorkerStatus {
  match raw.trim().to_owned().to_lower() {
    "queued" => Queued
    "running" => Running
    "succeeded" => Succeeded
    "failed" => Failed
    "selected" => Selected
    "discarded" => Discarded
    _ => Cancelled
  }
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmBudget {
  max_workers : Int32
  max_concurrency : Int32
  max_wall_ms : Int64
  max_total_tokens : Int32
  require_ui_confirmation : Bool
}

///|
pub fn SwarmBudget::default(
  max_workers~ : Int32 = 8,
  max_concurrency~ : Int32 = 4,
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
  changed_files : Array[String]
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
  session_id : String?
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmWorkerRecord {
  worker_id : String
  shard_key : String
  label : String
  model_hint : String?
  session_id : String?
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
pub(open) trait SwarmWorkerRunner {
  async fn run_worker(Self, req : SwarmWorkerRequest) -> Result[
    SwarmWorkerOutput,
    String,
  ] noraise
  async fn cancel_worker(Self, run_id : String, worker_id : String) -> Unit noraise
}

///|
/// Orthogonal host contract for allocating, delivering, and releasing per-worker
/// workspaces without coupling `posoco-ext-swarm` to a VCS backend.
pub(open) trait SwarmWorkspaceLeaseProvider {
  fn provider_name(Self) -> String
  async fn acquire(Self, run_id : String, worker_id : String, read_only : Bool) -> Result[
    SwarmWorkspaceLease,
    String,
  ] noraise
  async fn deliver(Self, lease : SwarmWorkspaceLease) -> Result[String, String] noraise
  async fn release(Self, lease : SwarmWorkspaceLease) -> Result[Unit, String] noraise
}

///|
/// Persistence seam for Swarm run snapshots (defaults to `MemorySwarmStore`).
pub(open) trait SwarmStore {
  fn save(Self, session_id : String, snapshot : Json) -> Result[Unit, String]
  fn load(Self, session_id : String) -> Result[Json?, String]
  fn delete(Self, session_id : String) -> Result[Unit, String]
}

///|
/// Zero-overhead read-only workspace provider. Refuses write-mode and delivery.
pub struct SharedReadOnlyWorkspaceProvider {
  base_cwd : String
}

///|
pub fn SharedReadOnlyWorkspaceProvider::new(
  base_cwd~ : String = ".",
) -> SharedReadOnlyWorkspaceProvider {
  { base_cwd, }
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
      "write-mode Swarm requires an isolated SwarmWorkspaceLeaseProvider, not shared_read_only",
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
/// Default in-memory `SwarmStore` for tests and ephemeral hosts.
pub struct MemorySwarmStore {
  entries : Map[String, Json]
}

///|
pub fn MemorySwarmStore::new() -> MemorySwarmStore {
  { entries: Map::from_array([]), }
}

///|
pub impl SwarmStore for MemorySwarmStore with fn save(
  self : MemorySwarmStore,
  session_id : String,
  snapshot : Json,
) -> Result[Unit, String] {
  self.entries[session_id] = snapshot
  Ok(())
}

///|
pub impl SwarmStore for MemorySwarmStore with fn load(
  self : MemorySwarmStore,
  session_id : String,
) -> Result[Json?, String] {
  Ok(self.entries.get(session_id))
}

///|
pub impl SwarmStore for MemorySwarmStore with fn delete(
  self : MemorySwarmStore,
  session_id : String,
) -> Result[Unit, String] {
  self.entries.remove(session_id)
  Ok(())
}

///|
pub extend MemorySwarmStore with SwarmStore::{save, load, delete}

///|
/// Rank `Succeeded` workers for default BestOfN winner selection:
/// `passed_checks == Some(true)` > `None` > `Some(false)`, ties broken by order.
pub fn select_default_winner(workers : Array[SwarmWorkerRecord]) -> String? {
  let mut best_id : String? = None
  let mut best_rank = -1
  for w in workers {
    if w.status != SwarmWorkerStatus::Succeeded {
      continue
    }
    let rank = match w.passed_checks {
      Some(true) => 2
      None => 1
      Some(false) => 0
    }
    if rank > best_rank {
      best_rank = rank
      best_id = Some(w.worker_id)
    }
  }
  best_id
}

///|
/// Return sorted unique file paths touched by 2 or more non-discarded,
/// non-cancelled workers (used to warn before batch delivery in write mode).
pub fn compute_overlapping_files(
  workers : Array[SwarmWorkerRecord],
) -> Array[String] {
  let counts : Map[String, Int32] = Map::from_array([])
  for w in workers {
    if w.status == SwarmWorkerStatus::Discarded ||
      w.status == SwarmWorkerStatus::Cancelled {
      continue
    }
    match w.diff {
      Some(d) => {
        let seen : Map[String, Bool] = Map::from_array([])
        for f in d.changed_files {
          let clean = f.trim().to_owned()
          if clean.is_empty() || seen.contains(clean) {
            continue
          }
          seen[clean] = true
          counts[clean] = counts.get(clean).unwrap_or(0) + 1
        }
      }
      None => ()
    }
  }
  let overlaps : Array[String] = []
  for path, count in counts {
    if count >= 2 {
      overlaps.push(path)
    }
  }
  overlaps.sort()
  overlaps
}

///|
/// Pure Context-Sharding reducer that distills worker outputs into a compact
/// summary without leaking raw worker transcripts into the parent context.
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
        lines.push(
          "- \{w.worker_id} (\{w.label})\{diff_tag}\{check_tag}: \{w.summary}",
        )
      }
      Failed => {
        err_count += 1
        let reason = w.error.unwrap_or("unknown error")
        lines.push("- \{w.worker_id} (\{w.label}) [failed]: \{reason}")
      }
      Cancelled => lines.push("- \{w.worker_id} (\{w.label}) [cancelled]")
      Discarded => lines.push("- \{w.worker_id} (\{w.label}) [discarded]")
      Queued | Running =>
        lines.push("- \{w.worker_id} (\{w.label}) [\{w.status.as_word()}]")
    }
  }
  let header = "Swarm [\{strategy.as_word()}] '\{goal}' — \{ok_count}/\{workers.length()} succeeded (\{err_count} failed)"
  if lines.is_empty() {
    header
  } else {
    header + "\n" + lines.join("\n")
  }
}

///|
fn opt_str_field(fields : Map[String, Json], key : String) -> String? {
  match fields.get(key) {
    Some(Json::String(s)) if !s.is_empty() => Some(s)
    _ => None
  }
}

///|
fn int_field(
  fields : Map[String, Json],
  key : String,
  fallback : Int32,
) -> Int32 {
  match fields.get(key) {
    Some(Json::Number(n, ..)) => n.to_int()
    _ => fallback
  }
}

///|
fn int64_field(
  fields : Map[String, Json],
  key : String,
  fallback : Int64,
) -> Int64 {
  match fields.get(key) {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => fallback
  }
}

///|
pub fn SwarmRunSnapshot::to_json(self : SwarmRunSnapshot) -> Json {
  Json::object({
    "run_id": Json::string(self.run_id),
    "goal": Json::string(self.goal),
    "strategy": Json::string(self.strategy.as_word()),
    "isolation": Json::string(self.isolation.as_word()),
    "status": Json::string(self.status.as_word()),
    "budget": Json::object({
      "max_workers": Json::number(self.budget.max_workers.to_double()),
      "max_concurrency": Json::number(self.budget.max_concurrency.to_double()),
      "max_wall_ms": Json::number(self.budget.max_wall_ms.to_double()),
      "max_total_tokens": Json::number(self.budget.max_total_tokens.to_double()),
      "require_ui_confirmation": Json::boolean(
        self.budget.require_ui_confirmation,
      ),
    }),
    "workers": Json::array(self.workers.map(worker_record_to_json)),
    "critical_path_ms": Json::number(self.critical_path_ms.to_double()),
    "total_tokens": Json::number(self.total_tokens.to_double()),
    "selected_worker_id": opt_str_json(self.selected_worker_id),
    "reduced_summary": Json::string(self.reduced_summary),
    "error": opt_str_json(self.error),
  })
}

///|
pub fn SwarmRunSnapshot::from_json(
  raw : Json,
) -> Result[SwarmRunSnapshot, String] {
  let fields = match raw {
    Json::Object(f) => f
    _ => return Err("swarm snapshot must be a JSON object")
  }
  let run_id = match opt_str_field(fields, "run_id") {
    Some(v) => v
    None => return Err("swarm snapshot missing run_id")
  }
  let goal = opt_str_field(fields, "goal").unwrap_or("")
  let strategy = opt_str_field(fields, "strategy")
    .bind(SwarmStrategy::parse)
    .unwrap_or(SwarmStrategy::ReviewPanel)
  let isolation = opt_str_field(fields, "isolation")
    .map(SwarmIsolationMode::parse)
    .unwrap_or(SwarmIsolationMode::SharedReadOnly)
  let status = opt_str_field(fields, "status")
    .map(SwarmRunStatus::parse)
    .unwrap_or(SwarmRunStatus::Failed)
  let budget = match fields.get("budget") {
    Some(Json::Object(bf)) => {
      let def = SwarmBudget::default()
      {
        max_workers: int_field(bf, "max_workers", def.max_workers),
        max_concurrency: int_field(bf, "max_concurrency", def.max_concurrency),
        max_wall_ms: int64_field(bf, "max_wall_ms", def.max_wall_ms),
        max_total_tokens: int_field(
          bf,
          "max_total_tokens",
          def.max_total_tokens,
        ),
        require_ui_confirmation: opt_bool(
          bf,
          "require_ui_confirmation",
          def.require_ui_confirmation,
        ),
      }
    }
    _ => SwarmBudget::default()
  }
  let workers : Array[SwarmWorkerRecord] = []
  match fields.get("workers") {
    Some(Json::Array(arr)) =>
      for item in arr {
        match item {
          Json::Object(wf) => {
            let workspace : SwarmWorkspaceLease? = match wf.get("workspace") {
              Some(Json::Object(lf)) =>
                Some({
                  lease_id: opt_str_field(lf, "lease_id").unwrap_or(""),
                  provider: opt_str_field(lf, "provider").unwrap_or(""),
                  workspace_path: opt_str_field(lf, "workspace_path").unwrap_or(
                    "",
                  ),
                  branch: opt_str_field(lf, "branch"),
                  read_only: opt_bool(lf, "read_only", true),
                })
              _ => None
            }
            let diff : SwarmWorkerDiff? = match wf.get("diff") {
              Some(Json::Object(df)) => {
                let changed_files : Array[String] = []
                match df.get("changed_files") {
                  Some(Json::Array(cf_arr)) =>
                    for cf in cf_arr {
                      match cf {
                        Json::String(s) if !s.trim().is_empty() =>
                          changed_files.push(s.trim().to_owned())
                        _ => ()
                      }
                    }
                  _ => ()
                }
                Some({
                  files_changed: int_field(df, "files_changed", 0),
                  insertions: int_field(df, "insertions", 0),
                  deletions: int_field(df, "deletions", 0),
                  summary: opt_str_field(df, "summary").unwrap_or(""),
                  changed_files,
                })
              }
              _ => None
            }
            let passed_checks : Bool? = match wf.get("passed_checks") {
              Some(Json::True) => Some(true)
              Some(Json::False) => Some(false)
              _ => None
            }
            workers.push({
              worker_id: opt_str_field(wf, "worker_id").unwrap_or(""),
              shard_key: opt_str_field(wf, "shard_key").unwrap_or(""),
              label: opt_str_field(wf, "label").unwrap_or(""),
              model_hint: opt_str_field(wf, "model_hint"),
              session_id: opt_str_field(wf, "session_id"),
              status: opt_str_field(wf, "status")
              .map(SwarmWorkerStatus::parse)
              .unwrap_or(SwarmWorkerStatus::Cancelled),
              workspace,
              summary: opt_str_field(wf, "summary").unwrap_or(""),
              tokens_used: int_field(wf, "tokens_used", 0),
              duration_ms: int64_field(wf, "duration_ms", 0L),
              passed_checks,
              diff,
              error: opt_str_field(wf, "error"),
            })
          }
          _ => ()
        }
      }
    _ => ()
  }
  Ok({
    run_id,
    goal,
    strategy,
    isolation,
    status,
    budget,
    workers,
    critical_path_ms: int64_field(fields, "critical_path_ms", 0L),
    total_tokens: int_field(fields, "total_tokens", 0),
    selected_worker_id: opt_str_field(fields, "selected_worker_id"),
    reduced_summary: opt_str_field(fields, "reduced_summary").unwrap_or(""),
    error: opt_str_field(fields, "error"),
  })
}
