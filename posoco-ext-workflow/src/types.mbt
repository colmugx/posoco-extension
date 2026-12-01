///|
pub const WORKFLOW_EXTENSION_ID : String = "posoco_ext_workflow"

///|
pub const WORKFLOW_RESOURCE_KEY : String = "workflows"

///|
pub const WORKFLOW_SURFACE : String = "workflow_page"

///|
pub const WORKFLOW_TOOL_NAME : String = "workflow_manage"

///|
pub const WORKFLOW_COMMAND_ID : String = "workflow"

///|
pub fn workflow_resource_kind() -> @posoco.UiResourceKind {
  @posoco.UiResourceKind::custom(
    namespace_=WORKFLOW_EXTENSION_ID,
    name="workflows",
    schema_version=1,
  )
}

///|
fn wf_opt_str(fields : Map[String, Json], key : String) -> String? {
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
fn wf_bool(fields : Map[String, Json], key : String, default_ : Bool) -> Bool {
  match fields.get(key) {
    Some(Json::True) => true
    Some(Json::False) => false
    _ => default_
  }
}

///|
fn wf_i64(fields : Map[String, Json], key : String, default_ : Int64) -> Int64 {
  match fields.get(key) {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => default_
  }
}

///|
/// Execution kind of a single stage inside a reusable Dynamic Workflow.
#derive(Eq, Debug)
pub(all) enum WorkflowStepKind {
  AgentStep(prompt~ : String, member_id~ : String?)
  ScriptStep(code~ : String)
  ToolStep(tool_name~ : String, arguments~ : Json)
  ApprovalGate(prompt~ : String)
}

///|
pub extend WorkflowStepKind with Eq::{equal, not_equal}

///|
pub extend WorkflowStepKind with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn WorkflowStepKind::to_json(self : WorkflowStepKind) -> Json {
  match self {
    AgentStep(prompt~, member_id~) => {
      let m : Map[String, Json] = Map::from_array([
        ("kind", Json::string("agent")),
        ("prompt", Json::string(prompt)),
      ])
      match member_id {
        Some(mid) if !mid.is_empty() => m["member_id"] = Json::string(mid)
        _ => ()
      }
      Json::object(m)
    }
    ScriptStep(code~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("script")),
          ("code", Json::string(code)),
        ]),
      )
    ToolStep(tool_name~, arguments~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("tool")),
          ("tool_name", Json::string(tool_name)),
          ("arguments", arguments),
        ]),
      )
    ApprovalGate(prompt~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("approval")),
          ("prompt", Json::string(prompt)),
        ]),
      )
  }
}

///|
pub fn WorkflowStepKind::from_json(
  raw : Json,
) -> Result[WorkflowStepKind, String] {
  guard raw is Json::Object(fields) else {
    return Err("workflow stage step must be a JSON object")
  }
  match wf_opt_str(fields, "kind").unwrap_or("agent").to_lower() {
    "agent" => {
      let prompt = wf_opt_str(fields, "prompt").unwrap_or("")
      if prompt.is_empty() {
        return Err("agent stage requires non-empty prompt")
      }
      Ok(AgentStep(prompt~, member_id=wf_opt_str(fields, "member_id")))
    }
    "script" | "bunraku" => {
      let code = wf_opt_str(fields, "code").unwrap_or("")
      if code.is_empty() {
        return Err("script stage requires non-empty code")
      }
      Ok(ScriptStep(code~))
    }
    "tool" => {
      let tool_name = wf_opt_str(fields, "tool_name").unwrap_or("")
      if tool_name.is_empty() {
        return Err("tool stage requires tool_name")
      }
      let arguments = match fields.get("arguments") {
        Some(v) => v
        None => Json::object(Map::from_array([]))
      }
      Ok(ToolStep(tool_name~, arguments~))
    }
    "approval" | "gate" => {
      let prompt = wf_opt_str(fields, "prompt").unwrap_or(
        "Approve to continue this workflow?",
      )
      Ok(ApprovalGate(prompt~))
    }
    other => Err("unsupported workflow stage kind: " + other)
  }
}

///|
/// One named stage in a reusable Dynamic Workflow pipeline.
#derive(Eq, Debug)
pub(all) struct WorkflowStageSpec {
  id : String
  title : String
  step : WorkflowStepKind
  continue_on_error : Bool
}

///|
pub extend WorkflowStageSpec with Eq::{equal, not_equal}

///|
pub extend WorkflowStageSpec with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn WorkflowStageSpec::to_json(self : WorkflowStageSpec) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("id", Json::string(self.id)),
    ("title", Json::string(self.title)),
    ("step", self.step.to_json()),
    ("continue_on_error", Json::boolean(self.continue_on_error)),
  ])
  Json::object(m)
}

///|
pub fn WorkflowStageSpec::from_json(
  raw : Json,
  index : Int32,
) -> Result[WorkflowStageSpec, String] {
  guard raw is Json::Object(fields) else {
    return Err("workflow stage must be a JSON object")
  }
  let id = wf_opt_str(fields, "id").unwrap_or(
    "stage-" + (index + 1).to_string(),
  )
  let title = wf_opt_str(fields, "title").unwrap_or(id)
  let step_raw = match fields.get("step") {
    Some(v) => v
    None => raw
  }
  let step = match WorkflowStepKind::from_json(step_raw) {
    Ok(s) => s
    Err(e) => return Err(e)
  }
  Ok({
    id,
    title,
    step,
    continue_on_error: wf_bool(fields, "continue_on_error", false),
  })
}

///|
/// One saved reusable Dynamic Workflow pipeline.
#derive(Eq, Debug)
pub(all) struct WorkflowSpec {
  id : String
  name : String
  description : String
  workspace : String?
  source_origin : String
  stages : Array[WorkflowStageSpec]
  last_status : String
  last_run_id : String?
  last_session_id : String?
  last_summary : String
  created_at_ms : Int64
  updated_at_ms : Int64
}

///|
pub extend WorkflowSpec with Eq::{equal, not_equal}

///|
pub extend WorkflowSpec with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn WorkflowSpec::to_json(self : WorkflowSpec) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("id", Json::string(self.id)),
    ("name", Json::string(self.name)),
    ("description", Json::string(self.description)),
    ("source_origin", Json::string(self.source_origin)),
    ("stages", Json::array(self.stages.map(fn(s) { s.to_json() }))),
    ("last_status", Json::string(self.last_status)),
    ("last_summary", Json::string(self.last_summary)),
    ("created_at_ms", Json::number(self.created_at_ms.to_double())),
    ("updated_at_ms", Json::number(self.updated_at_ms.to_double())),
  ])
  match self.workspace {
    Some(w) if !w.is_empty() => m["workspace"] = Json::string(w)
    _ => ()
  }
  match self.last_run_id {
    Some(v) if !v.is_empty() => m["last_run_id"] = Json::string(v)
    _ => ()
  }
  match self.last_session_id {
    Some(v) if !v.is_empty() => m["last_session_id"] = Json::string(v)
    _ => ()
  }
  Json::object(m)
}

///|
pub fn WorkflowSpec::from_json(raw : Json) -> Result[WorkflowSpec, String] {
  guard raw is Json::Object(fields) else {
    return Err("workflow must be a JSON object")
  }
  let id = match wf_opt_str(fields, "id") {
    Some(v) => v
    None => return Err("workflow missing 'id'")
  }
  let name = match wf_opt_str(fields, "name") {
    Some(v) => v
    None => return Err("workflow missing 'name'")
  }
  let stages : Array[WorkflowStageSpec] = []
  match fields.get("stages") {
    Some(Json::Array(items)) =>
      for i, item in items {
        match WorkflowStageSpec::from_json(item, i) {
          Ok(st) => stages.push(st)
          Err(e) => return Err(e)
        }
      }
    _ => ()
  }
  if stages.is_empty() {
    return Err("workflow requires at least one stage")
  }
  let created_at_ms = wf_i64(fields, "created_at_ms", 0L)
  Ok({
    id,
    name,
    description: wf_opt_str(fields, "description").unwrap_or(""),
    workspace: wf_opt_str(fields, "workspace"),
    source_origin: wf_opt_str(fields, "source_origin").unwrap_or("manual"),
    stages,
    last_status: wf_opt_str(fields, "last_status").unwrap_or("idle"),
    last_run_id: wf_opt_str(fields, "last_run_id"),
    last_session_id: wf_opt_str(fields, "last_session_id"),
    last_summary: wf_opt_str(fields, "last_summary").unwrap_or(""),
    created_at_ms,
    updated_at_ms: wf_i64(fields, "updated_at_ms", created_at_ms),
  })
}

///|
#derive(Eq, Debug)
pub(all) struct WorkflowStageRun {
  stage_id : String
  title : String
  status : String
  detail : String
  elapsed_ms : Int64
}

///|
pub extend WorkflowStageRun with Eq::{equal, not_equal}

///|
pub extend WorkflowStageRun with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn WorkflowStageRun::to_json(self : WorkflowStageRun) -> Json {
  Json::object(
    Map::from_array([
      ("stage_id", Json::string(self.stage_id)),
      ("title", Json::string(self.title)),
      ("status", Json::string(self.status)),
      ("detail", Json::string(self.detail)),
      ("elapsed_ms", Json::number(self.elapsed_ms.to_double())),
    ]),
  )
}

///|
pub fn WorkflowStageRun::from_json(
  raw : Json,
) -> Result[WorkflowStageRun, String] {
  guard raw is Json::Object(fields) else {
    return Err("workflow stage run must be a JSON object")
  }
  Ok({
    stage_id: wf_opt_str(fields, "stage_id").unwrap_or(""),
    title: wf_opt_str(fields, "title").unwrap_or(""),
    status: wf_opt_str(fields, "status").unwrap_or("pending"),
    detail: wf_opt_str(fields, "detail").unwrap_or(""),
    elapsed_ms: wf_i64(fields, "elapsed_ms", 0L),
  })
}

///|
#derive(Eq, Debug)
pub(all) struct WorkflowRun {
  run_id : String
  workflow_id : String
  workflow_name : String
  session_id : String
  status : String
  started_at_ms : Int64
  finished_at_ms : Int64?
  summary : String
  stages : Array[WorkflowStageRun]
}

///|
pub extend WorkflowRun with Eq::{equal, not_equal}

///|
pub extend WorkflowRun with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn WorkflowRun::to_json(self : WorkflowRun) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("run_id", Json::string(self.run_id)),
    ("workflow_id", Json::string(self.workflow_id)),
    ("workflow_name", Json::string(self.workflow_name)),
    ("session_id", Json::string(self.session_id)),
    ("status", Json::string(self.status)),
    ("started_at_ms", Json::number(self.started_at_ms.to_double())),
    ("summary", Json::string(self.summary)),
    ("stages", Json::array(self.stages.map(fn(s) { s.to_json() }))),
  ])
  match self.finished_at_ms {
    Some(ts) => m["finished_at_ms"] = Json::number(ts.to_double())
    None => ()
  }
  Json::object(m)
}

///|
pub fn WorkflowRun::from_json(raw : Json) -> Result[WorkflowRun, String] {
  guard raw is Json::Object(fields) else {
    return Err("workflow run must be a JSON object")
  }
  let stages : Array[WorkflowStageRun] = []
  match fields.get("stages") {
    Some(Json::Array(items)) =>
      for item in items {
        match WorkflowStageRun::from_json(item) {
          Ok(st) => stages.push(st)
          Err(_) => ()
        }
      }
    _ => ()
  }
  let finished_at_ms = match fields.get("finished_at_ms") {
    Some(Json::Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
  Ok({
    run_id: wf_opt_str(fields, "run_id").unwrap_or(""),
    workflow_id: wf_opt_str(fields, "workflow_id").unwrap_or(""),
    workflow_name: wf_opt_str(fields, "workflow_name").unwrap_or(""),
    session_id: wf_opt_str(fields, "session_id").unwrap_or(""),
    status: wf_opt_str(fields, "status").unwrap_or("done"),
    started_at_ms: wf_i64(fields, "started_at_ms", 0L),
    finished_at_ms,
    summary: wf_opt_str(fields, "summary").unwrap_or(""),
    stages,
  })
}

///|
#derive(Eq, Debug)
pub(all) struct WorkflowSnapshot {
  revision : Int64
  workflows : Array[WorkflowSpec]
  runs : Array[WorkflowRun]
}

///|
pub extend WorkflowSnapshot with Eq::{equal, not_equal}

///|
pub extend WorkflowSnapshot with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn WorkflowSnapshot::empty() -> WorkflowSnapshot {
  { revision: 0L, workflows: [], runs: [], }
}

///|
pub fn WorkflowSnapshot::copy_detached(
  self : WorkflowSnapshot,
) -> WorkflowSnapshot {
  {
    revision: self.revision,
    workflows: self.workflows.copy(),
    runs: self.runs.copy(),
  }
}

///|
pub fn WorkflowSnapshot::to_resource_body_json(self : WorkflowSnapshot) -> Json {
  Json::object(
    Map::from_array([
      ("surface", Json::string(WORKFLOW_SURFACE)),
      ("revision", Json::number(self.revision.to_double())),
      ("workflows", Json::array(self.workflows.map(fn(w) { w.to_json() }))),
      ("runs", Json::array(self.runs.map(fn(r) { r.to_json() }))),
    ]),
  )
}
