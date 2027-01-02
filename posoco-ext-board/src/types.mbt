///|
pub const BOARD_EXTENSION_ID : String = "posoco_ext_board"

///|
pub const BOARD_RESOURCE_KEY : String = "board"

///|
pub const BOARD_SURFACE : String = "rail_page"

///|
pub fn board_resource_kind() -> @posoco.UiResourceKind {
  @posoco.UiResourceKind::custom(
    namespace_=BOARD_EXTENSION_ID,
    name="board",
    schema_version=1,
  )
}

///|
/// Lean / Agile Kanban lifecycle for durable work items.
/// Collected demands default to `Backlog`; planned work moves to `Todo`;
/// active execution moves to `InProgress`; completed agent work settles into
/// `Review` (awaiting human acceptance); only explicit human action marks a
/// task `Done`. Stalled or invalidated work moves to `Paused`.
#derive(Eq, Debug)
pub(all) enum TaskStatus {
  Backlog
  Todo
  InProgress
  Review
  Done
  Paused
  Cancelled
}

///|
pub extend TaskStatus with Eq::{equal, not_equal}

///|
pub extend TaskStatus with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub impl Show for TaskStatus with fn to_string(self : TaskStatus) -> String {
  match self {
    Backlog => "backlog"
    Todo => "todo"
    InProgress => "in_progress"
    Review => "review"
    Done => "done"
    Paused => "paused"
    Cancelled => "cancelled"
  }
}

///|
pub extend TaskStatus with Show::{output, to_string}

///|
pub fn TaskStatus::parse(raw : String) -> TaskStatus? {
  match raw.trim().to_lower() {
    "backlog" | "inbox" | "triage" => Some(Backlog)
    "todo" | "to_do" | "queued" | "pending" | "ready" => Some(Todo)
    "in_progress" | "in-progress" | "running" | "active" | "doing" =>
      Some(InProgress)
    "review" | "qa" | "needs_review" | "needs_you" | "awaiting_review" =>
      Some(Review)
    "done" | "completed" | "closed" => Some(Done)
    "paused" | "on_hold" | "hold" | "blocked" | "waiting" | "suspended" =>
      Some(Paused)
    "cancelled" | "canceled" => Some(Cancelled)
    _ => None
  }
}

///|
#derive(Eq, Debug)
pub(all) enum TaskPriority {
  Low
  Normal
  High
  Critical
}

///|
pub extend TaskPriority with Eq::{equal, not_equal}

///|
pub extend TaskPriority with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub impl Show for TaskPriority with fn to_string(self : TaskPriority) -> String {
  match self {
    Low => "low"
    Normal => "normal"
    High => "high"
    Critical => "critical"
  }
}

///|
pub extend TaskPriority with Show::{output, to_string}

///|
pub fn TaskPriority::rank(self : TaskPriority) -> Int32 {
  match self {
    Low => 0
    Normal => 1
    High => 2
    Critical => 3
  }
}

///|
pub fn TaskPriority::parse(raw : String) -> TaskPriority? {
  match raw.trim().to_lower() {
    "low" => Some(Low)
    "normal" | "medium" => Some(Normal)
    "high" => Some(High)
    "critical" | "urgent" => Some(Critical)
    _ => None
  }
}

///|
/// Scheduling mode for a task; lays a clean seam for future cron/event triggers
/// without complicating immediate work items.
#derive(Eq, Debug)
pub(all) enum TaskSchedule {
  Immediate
  Deferred(run_at_ms~ : Int64)
  Recurring(cron~ : String, next_run_ms~ : Int64?)
}

///|
pub extend TaskSchedule with Eq::{equal, not_equal}

///|
pub extend TaskSchedule with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn TaskSchedule::to_json(self : TaskSchedule) -> Json {
  match self {
    Immediate =>
      Json::object(Map::from_array([("kind", Json::string("immediate"))]))
    Deferred(run_at_ms~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("deferred")),
          ("run_at_ms", Json::number(run_at_ms.to_double())),
        ]),
      )
    Recurring(cron~, next_run_ms~) => {
      let fields : Array[(String, Json)] = [
        ("kind", Json::string("recurring")),
        ("cron", Json::string(cron)),
      ]
      match next_run_ms {
        Some(ts) => fields.push(("next_run_ms", Json::number(ts.to_double())))
        None => ()
      }
      Json::object(Map::from_array(fields))
    }
  }
}

///|
pub fn TaskSchedule::from_json(raw : Json?) -> TaskSchedule {
  match raw {
    Some(Json::Object(fields)) =>
      match fields.get("kind") {
        Some(Json::String("deferred")) => {
          let run_at_ms = match fields.get("run_at_ms") {
            Some(Json::Number(n, ..)) => n.to_int64()
            _ => 0L
          }
          Deferred(run_at_ms~)
        }
        Some(Json::String("recurring")) => {
          let cron = match fields.get("cron") {
            Some(Json::String(s)) => s
            _ => ""
          }
          let next_run_ms = match fields.get("next_run_ms") {
            Some(Json::Number(n, ..)) => Some(n.to_int64())
            _ => None
          }
          if cron.is_empty() {
            Immediate
          } else {
            Recurring(cron~, next_run_ms~)
          }
        }
        _ => Immediate
      }
    _ => Immediate
  }
}

///|
/// One domain-agnostic task managed and scheduled on the Board.
#derive(Eq, Debug)
pub(all) struct BoardTask {
  id : String
  title : String
  description : String
  status : TaskStatus
  priority : TaskPriority
  workspace : String?
  session_id : String?
  origin_session_id : String?
  assignee_id : String?
  parent_id : String?
  dependencies : Array[String]
  model : String?
  schedule : TaskSchedule
  result_summary : String?
  metadata : Json?
  created_at_ms : Int64
  updated_at_ms : Int64
}

///|
pub extend BoardTask with Eq::{equal, not_equal}

///|
pub extend BoardTask with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn BoardTask::copy_detached(self : BoardTask) -> BoardTask {
  { ..self, dependencies: self.dependencies.copy(), }
}

///|
pub fn BoardTask::to_json(self : BoardTask) -> Json {
  let fields : Array[(String, Json)] = [
    ("id", Json::string(self.id)),
    ("title", Json::string(self.title)),
    ("description", Json::string(self.description)),
    ("status", Json::string(self.status.to_string())),
    ("priority", Json::string(self.priority.to_string())),
    (
      "dependencies",
      Json::array(self.dependencies.map(fn(dep) { Json::string(dep) })),
    ),
    ("schedule", self.schedule.to_json()),
    ("created_at_ms", Json::number(self.created_at_ms.to_double())),
    ("updated_at_ms", Json::number(self.updated_at_ms.to_double())),
  ]
  match self.workspace {
    Some(v) if !v.is_empty() => fields.push(("workspace", Json::string(v)))
    _ => ()
  }
  match self.session_id {
    Some(v) if !v.is_empty() => fields.push(("session_id", Json::string(v)))
    _ => ()
  }
  match self.origin_session_id {
    Some(v) if !v.is_empty() =>
      fields.push(("origin_session_id", Json::string(v)))
    _ => ()
  }
  match self.assignee_id {
    Some(v) if !v.is_empty() => fields.push(("assignee_id", Json::string(v)))
    _ => ()
  }
  match self.parent_id {
    Some(v) if !v.is_empty() => fields.push(("parent_id", Json::string(v)))
    _ => ()
  }
  match self.model {
    Some(v) if !v.is_empty() => fields.push(("model", Json::string(v)))
    _ => ()
  }
  match self.result_summary {
    Some(v) if !v.is_empty() => fields.push(("result_summary", Json::string(v)))
    _ => ()
  }
  match self.metadata {
    Some(v) => fields.push(("metadata", v))
    None => ()
  }
  Json::object(Map::from_array(fields))
}

///|
fn json_opt_string(fields : Map[String, Json], key : String) -> String? {
  match fields.get(key) {
    Some(Json::String(s)) => {
      let trimmed = s.trim().to_owned()
      if trimmed.is_empty() {
        None
      } else {
        Some(trimmed)
      }
    }
    _ => None
  }
}

///|
fn json_string_array(fields : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match fields.get(key) {
    Some(Json::Array(items)) =>
      for item in items {
        if item is Json::String(s) {
          let trimmed = s.trim().to_owned()
          if !trimmed.is_empty() && !out.contains(trimmed) {
            out.push(trimmed)
          }
        }
      }
    _ => ()
  }
  out
}

///|
pub fn BoardTask::from_json(raw : Json) -> Result[BoardTask, String] {
  guard raw is Json::Object(fields) else {
    return Err("board task must be a JSON object")
  }
  let id = match json_opt_string(fields, "id") {
    Some(v) => v
    None => return Err("board task missing 'id'")
  }
  let title = match json_opt_string(fields, "title") {
    Some(v) => v
    None => return Err("board task missing 'title'")
  }
  let description = match fields.get("description") {
    Some(Json::String(s)) => s
    _ => ""
  }
  let status = match json_opt_string(fields, "status") {
    Some(s) => TaskStatus::parse(s).unwrap_or(Backlog)
    None => Backlog
  }
  let priority = match json_opt_string(fields, "priority") {
    Some(s) => TaskPriority::parse(s).unwrap_or(Normal)
    None => Normal
  }
  let created_at_ms = match fields.get("created_at_ms") {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => 0L
  }
  let updated_at_ms = match fields.get("updated_at_ms") {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => created_at_ms
  }
  Ok({
    id,
    title,
    description,
    status,
    priority,
    workspace: json_opt_string(fields, "workspace"),
    session_id: json_opt_string(fields, "session_id"),
    origin_session_id: json_opt_string(fields, "origin_session_id"),
    assignee_id: json_opt_string(fields, "assignee_id"),
    parent_id: json_opt_string(fields, "parent_id"),
    dependencies: json_string_array(fields, "dependencies"),
    model: json_opt_string(fields, "model"),
    schedule: TaskSchedule::from_json(fields.get("schedule")),
    result_summary: json_opt_string(fields, "result_summary"),
    metadata: fields.get("metadata"),
    created_at_ms,
    updated_at_ms,
  })
}

///|
/// Authoritative board state snapshot with a monotonic revision counter.
#derive(Eq, Debug)
pub(all) struct BoardSnapshot {
  revision : Int64
  tasks : Array[BoardTask]
}

///|
pub extend BoardSnapshot with Eq::{equal, not_equal}

///|
pub extend BoardSnapshot with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn BoardSnapshot::empty() -> BoardSnapshot {
  { revision: 0L, tasks: [], }
}

///|
pub fn BoardSnapshot::copy_detached(self : BoardSnapshot) -> BoardSnapshot {
  {
    revision: self.revision,
    tasks: self.tasks.map(fn(task) { task.copy_detached() }),
  }
}

///|
pub fn BoardSnapshot::active_count(self : BoardSnapshot) -> Int32 {
  let mut count = 0
  for task in self.tasks {
    match task.status {
      Backlog | Todo | InProgress | Review | Paused => count += 1
      Done | Cancelled => ()
    }
  }
  count
}

///|
pub fn BoardSnapshot::to_resource_body_json(self : BoardSnapshot) -> Json {
  Json::object(
    Map::from_array([
      ("surface", Json::string(BOARD_SURFACE)),
      ("icon", Json::string("board")),
      ("badge_count", Json::number(self.active_count().to_double())),
      ("revision", Json::number(self.revision.to_double())),
      ("tasks", Json::array(self.tasks.map(fn(task) { task.to_json() }))),
    ]),
  )
}
