///|
/// Pluggable persistence backend for `WorkflowService`.
pub(open) trait WorkflowStore {
  fn load(Self) -> Result[WorkflowSnapshot, String]
  fn save(Self, WorkflowSnapshot) -> Result[Unit, String]
}

///|
pub struct MemoryWorkflowStore {
  priv mut snapshot : WorkflowSnapshot
}

///|
pub fn MemoryWorkflowStore::MemoryWorkflowStore() -> MemoryWorkflowStore {
  { snapshot: WorkflowSnapshot::empty(), }
}

///|
pub impl WorkflowStore for MemoryWorkflowStore with fn load(
  self : MemoryWorkflowStore,
) -> Result[WorkflowSnapshot, String] {
  Ok(self.snapshot.copy_detached())
}

///|
pub impl WorkflowStore for MemoryWorkflowStore with fn save(
  self : MemoryWorkflowStore,
  snapshot : WorkflowSnapshot,
) -> Result[Unit, String] {
  self.snapshot = snapshot.copy_detached()
  Ok(())
}

///|
pub struct WorkflowService {
  priv store : &WorkflowStore
  priv now_ms : () -> Int64
  priv mut state : WorkflowSnapshot
  priv mut next_seq : Int64
  priv mut run_seq : Int64
  priv mut next_sub_id : Int32
  priv subscribers : Map[Int32, (WorkflowSnapshot) -> Unit]
  priv mut on_run : ((String, String?) -> Unit)?
}

///|
fn parse_wf_seq(id : String, prefix : String) -> Int64? {
  if !id.has_prefix(prefix) {
    return None
  }
  let tail = id[prefix.length():].to_owned()
  if tail.is_empty() {
    return None
  }
  let mut acc = 0L
  for ch in tail {
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
  }
  Some(acc)
}

///|
pub fn WorkflowService::new(
  store~ : &WorkflowStore = MemoryWorkflowStore(),
  now_ms~ : () -> Int64 = fn() { 0L },
) -> WorkflowService {
  let initial = match store.load() {
    Ok(snap) => snap
    Err(_) => WorkflowSnapshot::empty()
  }
  let mut max_seq = 0L
  for w in initial.workflows {
    match parse_wf_seq(w.id, "wf-") {
      Some(n) if n > max_seq => max_seq = n
      _ => ()
    }
  }
  let mut max_run = 0L
  for r in initial.runs {
    match parse_wf_seq(r.run_id, "wfrun-") {
      Some(n) if n > max_run => max_run = n
      _ => ()
    }
  }
  {
    store,
    now_ms,
    state: initial,
    next_seq: max_seq,
    run_seq: max_run,
    next_sub_id: 0,
    subscribers: Map::from_array([]),
    on_run: None,
  }
}

///|
pub fn WorkflowService::set_run_handler(
  self : WorkflowService,
  handler : (String, String?) -> Unit,
) -> Unit {
  self.on_run = Some(handler)
}

///|
pub fn WorkflowService::snapshot(self : WorkflowService) -> WorkflowSnapshot {
  self.state.copy_detached()
}

///|
pub fn WorkflowService::get_workflow(
  self : WorkflowService,
  id : String,
) -> WorkflowSpec? {
  for w in self.state.workflows {
    if w.id == id {
      return Some(w)
    }
  }
  None
}

///|
pub fn WorkflowService::subscribe(
  self : WorkflowService,
  listener : (WorkflowSnapshot) -> Unit,
) -> Int32 {
  self.next_sub_id += 1
  let id = self.next_sub_id
  self.subscribers[id] = listener
  id
}

///|
pub fn WorkflowService::unsubscribe(self : WorkflowService, id : Int32) -> Unit {
  self.subscribers.remove(id)
}

///|
fn WorkflowService::commit(
  self : WorkflowService,
  workflows : Array[WorkflowSpec],
  runs : Array[WorkflowRun],
) -> Result[WorkflowSnapshot, String] {
  let next : WorkflowSnapshot = {
    revision: self.state.revision + 1L,
    workflows,
    runs,
  }
  match self.store.save(next) {
    Ok(_) => {
      self.state = next
      let detached = self.state.copy_detached()
      for _, listener in self.subscribers {
        listener(detached)
      }
      Ok(detached)
    }
    Err(e) => Err(e)
  }
}

///|
pub fn WorkflowService::create_workflow(
  self : WorkflowService,
  name~ : String,
  description~ : String = "",
  workspace? : String,
  source_origin~ : String = "manual",
  stages~ : Array[WorkflowStageSpec],
) -> Result[WorkflowSpec, String] {
  let clean_name = name.trim().to_owned()
  if clean_name.is_empty() {
    return Err("workflow name cannot be empty")
  }
  if stages.is_empty() {
    return Err("workflow requires at least one stage")
  }
  self.next_seq += 1L
  let now = (self.now_ms)()
  let wf : WorkflowSpec = {
    id: "wf-" + self.next_seq.to_string(),
    name: clean_name,
    description: description.trim().to_owned(),
    workspace,
    source_origin,
    stages: stages.copy(),
    last_status: "idle",
    last_run_id: None,
    last_session_id: None,
    last_summary: "",
    created_at_ms: now,
    updated_at_ms: now,
  }
  let next_wfs = self.state.workflows.copy()
  next_wfs.push(wf)
  match self.commit(next_wfs, self.state.runs.copy()) {
    Ok(_) => Ok(wf)
    Err(e) => Err(e)
  }
}

///|
pub fn WorkflowService::update_workflow(
  self : WorkflowService,
  id~ : String,
  name? : String,
  description? : String,
  workspace? : String,
  stages? : Array[WorkflowStageSpec],
) -> Result[WorkflowSpec, String] {
  let next_wfs = self.state.workflows.copy()
  let mut updated : WorkflowSpec? = None
  let now = (self.now_ms)()
  for i, w in next_wfs {
    if w.id == id {
      let next_name = match name {
        Some(n) if !n.trim().is_empty() => n.trim().to_owned()
        _ => w.name
      }
      let next_stages = match stages {
        Some(s) if !s.is_empty() => s.copy()
        _ => w.stages
      }
      let nw : WorkflowSpec = {
        ..w,
        name: next_name,
        description: match description {
          Some(d) => d.trim().to_owned()
          None => w.description
        },
        workspace: match workspace {
          Some(ws) if !ws.trim().is_empty() => Some(ws.trim().to_owned())
          Some(_) => None
          None => w.workspace
        },
        stages: next_stages,
        updated_at_ms: now,
      }
      next_wfs[i] = nw
      updated = Some(nw)
      break
    }
  }
  match updated {
    Some(wf) =>
      match self.commit(next_wfs, self.state.runs.copy()) {
        Ok(_) => Ok(wf)
        Err(e) => Err(e)
      }
    None => Err("workflow not found: " + id)
  }
}

///|
pub fn WorkflowService::delete_workflow(
  self : WorkflowService,
  id : String,
) -> Result[Unit, String] {
  let next_wfs : Array[WorkflowSpec] = []
  let mut found = false
  for w in self.state.workflows {
    if w.id == id {
      found = true
    } else {
      next_wfs.push(w)
    }
  }
  if !found {
    return Err("workflow not found: " + id)
  }
  match self.commit(next_wfs, self.state.runs.copy()) {
    Ok(_) => Ok(())
    Err(e) => Err(e)
  }
}

///|
pub fn WorkflowService::begin_run(
  self : WorkflowService,
  workflow_id : String,
  session_id : String,
) -> Result[WorkflowRun, String] {
  let wf = match self.get_workflow(workflow_id) {
    Some(w) => w
    None => return Err("workflow not found: " + workflow_id)
  }
  self.run_seq += 1L
  let now = (self.now_ms)()
  let stage_runs : Array[WorkflowStageRun] = wf.stages.map(fn(st) {
    {
      stage_id: st.id,
      title: st.title,
      status: "pending",
      detail: "",
      elapsed_ms: 0L,
    }
  })
  let run : WorkflowRun = {
    run_id: "wfrun-" + self.run_seq.to_string(),
    workflow_id: wf.id,
    workflow_name: wf.name,
    session_id,
    status: "running",
    started_at_ms: now,
    finished_at_ms: None,
    summary: "",
    stages: stage_runs,
  }
  let next_runs = self.state.runs.copy()
  next_runs.push(run)
  while next_runs.length() > 40 {
    ignore(next_runs.remove(0))
  }
  let next_wfs = self.state.workflows.copy()
  for i, w in next_wfs {
    if w.id == wf.id {
      next_wfs[i] = {
        ..w,
        last_status: "running",
        last_run_id: Some(run.run_id),
        last_session_id: Some(session_id),
        updated_at_ms: now,
      }
      break
    }
  }
  match self.commit(next_wfs, next_runs) {
    Ok(_) => Ok(run)
    Err(e) => Err(e)
  }
}

///|
pub fn WorkflowService::update_stage_run(
  self : WorkflowService,
  run_id : String,
  stage_id : String,
  status : String,
  detail : String,
  elapsed_ms : Int64,
) -> Result[WorkflowRun, String] {
  let next_runs = self.state.runs.copy()
  let mut updated : WorkflowRun? = None
  for i, r in next_runs {
    if r.run_id == run_id {
      let stages = r.stages.copy()
      for j, s in stages {
        if s.stage_id == stage_id {
          stages[j] = { ..s, status, detail, elapsed_ms, }
          break
        }
      }
      let nr : WorkflowRun = { ..r, stages, }
      next_runs[i] = nr
      updated = Some(nr)
      break
    }
  }
  match updated {
    Some(r) =>
      match self.commit(self.state.workflows.copy(), next_runs) {
        Ok(_) => Ok(r)
        Err(e) => Err(e)
      }
    None => Err("workflow run not found: " + run_id)
  }
}

///|
pub fn WorkflowService::finish_run(
  self : WorkflowService,
  run_id : String,
  status : String,
  summary : String,
) -> Result[WorkflowRun, String] {
  let now = (self.now_ms)()
  let next_runs = self.state.runs.copy()
  let mut finished : WorkflowRun? = None
  for i, r in next_runs {
    if r.run_id == run_id {
      let nr : WorkflowRun = {
        ..r,
        status,
        finished_at_ms: Some(now),
        summary,
      }
      next_runs[i] = nr
      finished = Some(nr)
      break
    }
  }
  match finished {
    Some(r) => {
      let next_wfs = self.state.workflows.copy()
      for i, w in next_wfs {
        if w.id == r.workflow_id {
          next_wfs[i] = {
            ..w,
            last_status: status,
            last_summary: summary,
            updated_at_ms: now,
          }
          break
        }
      }
      match self.commit(next_wfs, next_runs) {
        Ok(_) => Ok(r)
        Err(e) => Err(e)
      }
    }
    None => Err("workflow run not found: " + run_id)
  }
}

///|
fn parse_stages_from_payload(
  fields : Map[String, Json],
) -> Result[Array[WorkflowStageSpec], String] {
  match fields.get("stages") {
    Some(Json::Array(items)) => {
      let out : Array[WorkflowStageSpec] = []
      for i, item in items {
        match WorkflowStageSpec::from_json(item, i) {
          Ok(st) => out.push(st)
          Err(e) => return Err(e)
        }
      }
      if out.is_empty() {
        Err("workflow requires at least one stage")
      } else {
        Ok(out)
      }
    }
    _ => Err("workflow requires a stages array")
  }
}

///|
/// Governed Posoco UiAction / Tool entrypoint for Dynamic Workflows.
pub fn WorkflowService::apply_ui_action(
  self : WorkflowService,
  action_id : String,
  payload : Json?,
) -> Result[Json, String] {
  let fields = match payload {
    Some(Json::Object(m)) => m
    _ => Map::from_array([])
  }
  match action_id {
    "workflow.create" => {
      let name = wf_opt_str(fields, "name").unwrap_or("")
      let stages = match parse_stages_from_payload(fields) {
        Ok(s) => s
        Err(e) => return Err(e)
      }
      match
        self.create_workflow(
          name~,
          description=wf_opt_str(fields, "description").unwrap_or(""),
          workspace?=wf_opt_str(fields, "workspace"),
          source_origin=wf_opt_str(fields, "source_origin").unwrap_or("manual"),
          stages~,
        ) {
        Ok(wf) => Ok(wf.to_json())
        Err(e) => Err(e)
      }
    }
    "workflow.save_from_script" => {
      let name = wf_opt_str(fields, "name").unwrap_or("Saved Script Workflow")
      let code = wf_opt_str(fields, "code").unwrap_or("")
      if code.is_empty() {
        return Err("workflow.save_from_script requires non-empty code")
      }
      let stages : Array[WorkflowStageSpec] = [
        {
          id: "script",
          title: name,
          step: ScriptStep(code~),
          continue_on_error: false,
        },
      ]
      match
        self.create_workflow(
          name~,
          description=wf_opt_str(fields, "description").unwrap_or(
            "Promoted from Bunraku code-mode run",
          ),
          workspace?=wf_opt_str(fields, "workspace"),
          source_origin="bunraku",
          stages~,
        ) {
        Ok(wf) => Ok(wf.to_json())
        Err(e) => Err(e)
      }
    }
    "workflow.update" => {
      let id = match wf_opt_str(fields, "id") {
        Some(v) => v
        None => return Err("workflow.update requires id")
      }
      let stages : Array[WorkflowStageSpec]? = match fields.get("stages") {
        Some(_) =>
          match parse_stages_from_payload(fields) {
            Ok(s) => Some(s)
            Err(e) => return Err(e)
          }
        None => None
      }
      match
        self.update_workflow(
          id~,
          name?=wf_opt_str(fields, "name"),
          description?=wf_opt_str(fields, "description"),
          workspace?=wf_opt_str(fields, "workspace"),
          stages?,
        ) {
        Ok(wf) => Ok(wf.to_json())
        Err(e) => Err(e)
      }
    }
    "workflow.delete" => {
      let id = match wf_opt_str(fields, "id") {
        Some(v) => v
        None => return Err("workflow.delete requires id")
      }
      match self.delete_workflow(id) {
        Ok(_) =>
          Ok(Json::object(Map::from_array([("deleted", Json::string(id))])))
        Err(e) => Err(e)
      }
    }
    "workflow.run" => {
      let id = match wf_opt_str(fields, "id") {
        Some(v) => v
        None => return Err("workflow.run requires id")
      }
      match self.get_workflow(id) {
        None => Err("workflow not found: " + id)
        Some(_) => {
          let sid = wf_opt_str(fields, "session_id")
          match self.on_run {
            Some(cb) => cb(id, sid)
            None => ()
          }
          Ok(
            Json::object(
              Map::from_array([
                ("status", Json::string("triggered")),
                ("id", Json::string(id)),
              ]),
            ),
          )
        }
      }
    }
    other => Err("unknown workflow action: " + other)
  }
}

///|
pub fn WorkflowService::ui_resource_draft(
  self : WorkflowService,
) -> @posoco.UiResourceDraft {
  @posoco.UiResourceDraft::new(
    key=WORKFLOW_RESOURCE_KEY,
    kind=workflow_resource_kind(),
    scope=@posoco.UiResourceScope::AgentScope,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="Workflows",
    body=@posoco.UiResourceBody::Custom(self.state.to_resource_body_json()),
    actions=[
      { id: "workflow.create", label: "New Workflow", payload: JsonPayload, },
      { id: "workflow.update", label: "Edit Workflow", payload: JsonPayload, },
      { id: "workflow.delete", label: "Delete Workflow", payload: JsonPayload, },
      { id: "workflow.run", label: "Run Workflow", payload: JsonPayload, },
      {
        id: "workflow.save_from_script",
        label: "Save as Workflow",
        payload: JsonPayload,
      },
    ],
  )
}
