///|
/// Pluggable persistence backend for `RoutineService`.
pub(open) trait RoutineStore {
  fn load(Self) -> Result[RoutineSnapshot, String]
  fn save(Self, RoutineSnapshot) -> Result[Unit, String]
}

///|
pub struct MemoryRoutineStore {
  priv mut snapshot : RoutineSnapshot
}

///|
pub fn MemoryRoutineStore::MemoryRoutineStore() -> MemoryRoutineStore {
  { snapshot: RoutineSnapshot::empty(), }
}

///|
pub impl RoutineStore for MemoryRoutineStore with fn load(
  self : MemoryRoutineStore,
) -> Result[RoutineSnapshot, String] {
  Ok(self.snapshot.copy_detached())
}

///|
pub impl RoutineStore for MemoryRoutineStore with fn save(
  self : MemoryRoutineStore,
  snapshot : RoutineSnapshot,
) -> Result[Unit, String] {
  self.snapshot = snapshot.copy_detached()
  Ok(())
}

///|
pub(all) struct CreateRoutineInput {
  id : String?
  name : String
  description : String
  enabled : Bool
  trigger : RoutineTrigger
  target_member_id : String?
  workspace : String?
  workflow_id : String?
  instruction : String
  report_policy : ReportPolicy
  run_via_guide : Bool
}

///|
pub fn CreateRoutineInput::new(
  name~ : String,
  instruction~ : String,
  description~ : String = "",
  enabled~ : Bool = true,
  trigger~ : RoutineTrigger = Daily(hour=9, minute=0),
  id? : String,
  target_member_id? : String,
  workspace? : String,
  workflow_id? : String,
  report_policy~ : ReportPolicy = AlwaysReport,
  run_via_guide~ : Bool = false,
) -> CreateRoutineInput {
  {
    id,
    name,
    description,
    enabled,
    trigger,
    target_member_id,
    workspace,
    workflow_id,
    instruction,
    report_policy,
    run_via_guide,
  }
}

///|
pub(all) struct UpdateRoutineInput {
  id : String
  name : String?
  description : String?
  enabled : Bool?
  trigger : RoutineTrigger?
  target_member_id : String?
  clear_target : Bool
  workspace : String?
  clear_workspace : Bool
  workflow_id : String?
  clear_workflow : Bool
  instruction : String?
  report_policy : ReportPolicy?
  run_via_guide : Bool?
}

///|
pub fn UpdateRoutineInput::new(
  id~ : String,
  name? : String,
  description? : String,
  enabled? : Bool,
  trigger? : RoutineTrigger,
  target_member_id? : String,
  clear_target~ : Bool = false,
  workspace? : String,
  clear_workspace~ : Bool = false,
  workflow_id? : String,
  clear_workflow~ : Bool = false,
  instruction? : String,
  report_policy? : ReportPolicy,
  run_via_guide? : Bool,
) -> UpdateRoutineInput {
  {
    id,
    name,
    description,
    enabled,
    trigger,
    target_member_id,
    clear_target,
    workspace,
    clear_workspace,
    workflow_id,
    clear_workflow,
    instruction,
    report_policy,
    run_via_guide,
  }
}

///|
pub struct RoutineService {
  priv store : &RoutineStore
  priv now_ms : () -> Int64
  priv mut state : RoutineSnapshot
  priv mut next_seq : Int64
  priv mut run_seq : Int64
  priv mut next_sub_id : Int32
  priv subscribers : Map[Int32, (RoutineSnapshot) -> Unit]
  priv mut on_run_now : ((String) -> Unit)?
}

///|
fn parse_routine_seq(id : String, prefix : String) -> Int64? {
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
pub fn RoutineService::new(
  store~ : &RoutineStore = MemoryRoutineStore(),
  now_ms~ : () -> Int64 = fn() { 0L },
) -> RoutineService {
  let initial = match store.load() {
    Ok(snap) => snap
    Err(_) => RoutineSnapshot::empty()
  }
  let mut max_seq = 0L
  for r in initial.routines {
    match parse_routine_seq(r.id, "routine-") {
      Some(n) if n > max_seq => max_seq = n
      _ => ()
    }
  }
  let mut max_run = 0L
  for run in initial.runs {
    match parse_routine_seq(run.run_id, "run-") {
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
    on_run_now: None,
  }
}

///|
pub fn RoutineService::set_run_handler(
  self : RoutineService,
  handler : (String) -> Unit,
) -> Unit {
  self.on_run_now = Some(handler)
}

///|
pub fn RoutineService::snapshot(self : RoutineService) -> RoutineSnapshot {
  self.state.copy_detached()
}

///|
pub fn RoutineService::subscribe(
  self : RoutineService,
  listener : (RoutineSnapshot) -> Unit,
) -> Int32 {
  let id = self.next_sub_id
  self.next_sub_id += 1
  self.subscribers[id] = listener
  id
}

///|
pub fn RoutineService::unsubscribe(self : RoutineService, id : Int32) -> Unit {
  self.subscribers.remove(id)
}

///|
fn RoutineService::notify(self : RoutineService) -> Unit {
  let snap = self.snapshot()
  let list = self.subscribers.values().collect()
  for f in list {
    f(snap)
  }
}

///|
fn RoutineService::commit(
  self : RoutineService,
  routines : Array[Routine],
  runs : Array[RoutineRun],
) -> Result[RoutineSnapshot, String] {
  let capped_runs = if runs.length() > 40 {
    runs[runs.length() - 40:].to_owned()
  } else {
    runs
  }
  let next : RoutineSnapshot = {
    revision: self.state.revision + 1L,
    routines,
    runs: capped_runs,
  }
  match self.store.save(next) {
    Ok(_) => {
      self.state = next
      self.notify()
      Ok(next.copy_detached())
    }
    Err(err) => Err(err)
  }
}

///|
fn find_routine_idx(routines : Array[Routine], id : String) -> Int32 {
  for i, r in routines {
    if r.id == id {
      return i
    }
  }
  -1
}

///|
pub fn RoutineService::get_routine(
  self : RoutineService,
  id : String,
) -> Routine? {
  let idx = find_routine_idx(self.state.routines, id)
  if idx < 0 {
    None
  } else {
    Some(self.state.routines[idx])
  }
}

///|
pub fn RoutineService::create_routine(
  self : RoutineService,
  input : CreateRoutineInput,
) -> Result[Routine, String] {
  let name = input.name.trim().to_owned()
  if name.is_empty() {
    return Err("routine name must not be empty")
  }
  let instruction = input.instruction.trim().to_owned()
  let workflow_id = match input.workflow_id {
    Some(v) if !v.trim().is_empty() => Some(v.trim().to_owned())
    _ => None
  }
  if instruction.is_empty() && workflow_id is None {
    return Err("routine requires an instruction or workflow_id")
  }
  let id = match input.id {
    Some(custom) if !custom.trim().is_empty() => custom.trim().to_owned()
    _ => {
      self.next_seq += 1L
      "routine-" + self.next_seq.to_string()
    }
  }
  if find_routine_idx(self.state.routines, id) >= 0 {
    return Err("routine '\{id}' already exists")
  }
  let now = (self.now_ms)()
  let next_run = if input.enabled {
    compute_next_run_ms(input.trigger, now)
  } else {
    None
  }
  let routine : Routine = {
    id,
    name,
    description: input.description.trim().to_owned(),
    enabled: input.enabled,
    trigger: input.trigger,
    target_member_id: input.target_member_id,
    workspace: input.workspace,
    workflow_id,
    instruction,
    report_policy: input.report_policy,
    run_via_guide: input.run_via_guide,
    next_run_at_ms: next_run,
    last_run_at_ms: None,
    last_status: "idle",
    last_session_id: None,
    last_summary: "",
    created_at_ms: now,
    updated_at_ms: now,
  }
  let next_list = self.state.routines.copy()
  next_list.push(routine)
  match self.commit(next_list, self.state.runs.copy()) {
    Ok(_) => Ok(routine)
    Err(err) => Err(err)
  }
}

///|
pub fn RoutineService::update_routine(
  self : RoutineService,
  input : UpdateRoutineInput,
) -> Result[Routine, String] {
  let idx = find_routine_idx(self.state.routines, input.id)
  if idx < 0 {
    return Err("routine '\{input.id}' not found")
  }
  let cur = self.state.routines[idx]
  let name = match input.name {
    Some(v) if !v.trim().is_empty() => v.trim().to_owned()
    Some(_) => return Err("routine name must not be empty")
    None => cur.name
  }
  let workflow_id = if input.clear_workflow {
    None
  } else {
    match input.workflow_id {
      Some(v) if !v.trim().is_empty() => Some(v.trim().to_owned())
      Some(_) => None
      None => cur.workflow_id
    }
  }
  let instruction = match input.instruction {
    Some(v) if !v.trim().is_empty() => v.trim().to_owned()
    Some(_) if workflow_id is Some(_) => ""
    Some(_) => return Err("routine instruction must not be empty")
    None => cur.instruction
  }
  let enabled = input.enabled.unwrap_or(cur.enabled)
  let trigger = input.trigger.unwrap_or(cur.trigger)
  let now = (self.now_ms)()
  let next_run = if enabled { compute_next_run_ms(trigger, now) } else { None }
  let target_member_id = if input.clear_target {
    None
  } else {
    match input.target_member_id {
      Some(v) if !v.trim().is_empty() => Some(v.trim().to_owned())
      Some(_) => None
      None => cur.target_member_id
    }
  }
  let workspace = if input.clear_workspace {
    None
  } else {
    match input.workspace {
      Some(v) if !v.trim().is_empty() => Some(v.trim().to_owned())
      Some(_) => None
      None => cur.workspace
    }
  }
  let updated : Routine = {
    ..cur,
    name,
    description: input.description.unwrap_or(cur.description),
    enabled,
    trigger,
    target_member_id,
    workspace,
    workflow_id,
    instruction,
    report_policy: input.report_policy.unwrap_or(cur.report_policy),
    run_via_guide: input.run_via_guide.unwrap_or(cur.run_via_guide),
    next_run_at_ms: next_run,
    updated_at_ms: now,
  }
  let next_list = self.state.routines.copy()
  next_list[idx] = updated
  match self.commit(next_list, self.state.runs.copy()) {
    Ok(_) => Ok(updated)
    Err(err) => Err(err)
  }
}

///|
pub fn RoutineService::toggle_routine(
  self : RoutineService,
  id : String,
  enabled : Bool,
) -> Result[Routine, String] {
  self.update_routine(UpdateRoutineInput::new(id~, enabled~))
}

///|
pub fn RoutineService::delete_routine(
  self : RoutineService,
  id : String,
) -> Result[Unit, String] {
  let idx = find_routine_idx(self.state.routines, id)
  if idx < 0 {
    return Err("routine '\{id}' not found")
  }
  let next_list : Array[Routine] = []
  for r in self.state.routines {
    if r.id != id {
      next_list.push(r)
    }
  }
  match self.commit(next_list, self.state.runs.copy()) {
    Ok(_) => Ok(())
    Err(err) => Err(err)
  }
}

///|
/// Return all enabled scheduled routines whose `next_run_at_ms <= now_ms` and
/// are not currently running, advancing `next_run_at_ms` strictly past `now_ms`
/// (sleep/wake coalesce).
pub fn RoutineService::claim_due_routines(
  self : RoutineService,
  now_ms : Int64,
) -> Array[Routine] {
  let due : Array[Routine] = []
  let next_list = self.state.routines.copy()
  let mut changed = false
  for i, r in next_list {
    if !r.enabled || r.last_status == "running" {
      continue
    }
    match r.next_run_at_ms {
      Some(due_at) if due_at <= now_ms => {
        let updated : Routine = {
          ..r,
          next_run_at_ms: compute_next_run_ms(r.trigger, now_ms),
          updated_at_ms: now_ms,
        }
        next_list[i] = updated
        due.push(updated)
        changed = true
      }
      _ => ()
    }
  }
  if changed {
    ignore(self.commit(next_list, self.state.runs.copy()))
  }
  due
}

///|
pub fn RoutineService::matching_event_routines(
  self : RoutineService,
  event_kind : String,
) -> Array[Routine] {
  let out : Array[Routine] = []
  let target = event_kind.trim().to_lower()
  for r in self.state.routines {
    if !r.enabled || r.last_status == "running" {
      continue
    }
    match r.trigger {
      Event(event_kind=ek) if ek.trim().to_lower() == target => out.push(r)
      _ => ()
    }
  }
  out
}

///|
pub fn RoutineService::begin_run(
  self : RoutineService,
  routine_id : String,
  session_id : String,
) -> Result[RoutineRun, String] {
  let idx = find_routine_idx(self.state.routines, routine_id)
  if idx < 0 {
    return Err("routine '\{routine_id}' not found")
  }
  let cur = self.state.routines[idx]
  let now = (self.now_ms)()
  self.run_seq += 1L
  let run : RoutineRun = {
    run_id: "run-" + self.run_seq.to_string(),
    routine_id,
    routine_name: cur.name,
    session_id,
    status: "running",
    summary: "",
    started_at_ms: now,
    finished_at_ms: None,
  }
  let next_list = self.state.routines.copy()
  next_list[idx] = {
    ..cur,
    last_status: "running",
    last_run_at_ms: Some(now),
    last_session_id: Some(session_id),
    next_run_at_ms: if cur.enabled {
      compute_next_run_ms(cur.trigger, now)
    } else {
      None
    },
    updated_at_ms: now,
  }
  let next_runs = self.state.runs.copy()
  next_runs.push(run)
  match self.commit(next_list, next_runs) {
    Ok(_) => Ok(run)
    Err(err) => Err(err)
  }
}

///|
pub fn RoutineService::finish_run(
  self : RoutineService,
  run_id : String,
  status : String,
  summary : String,
) -> Result[Unit, String] {
  let now = (self.now_ms)()
  let next_runs = self.state.runs.copy()
  let mut routine_id = ""
  for i, run in next_runs {
    if run.run_id == run_id {
      routine_id = run.routine_id
      next_runs[i] = { ..run, status, summary, finished_at_ms: Some(now), }
      break
    }
  }
  let next_list = self.state.routines.copy()
  if !routine_id.is_empty() {
    let idx = find_routine_idx(next_list, routine_id)
    if idx >= 0 {
      let cur = next_list[idx]
      next_list[idx] = {
        ..cur,
        last_status: status,
        last_summary: summary,
        updated_at_ms: now,
      }
    }
  }
  match self.commit(next_list, next_runs) {
    Ok(_) => Ok(())
    Err(err) => Err(err)
  }
}

///|
pub fn RoutineService::ui_resource_draft(
  self : RoutineService,
) -> @posoco.UiResourceDraft {
  @posoco.UiResourceDraft::new(
    key=ROUTINE_RESOURCE_KEY,
    kind=routine_resource_kind(),
    scope=@posoco.UiResourceScope::AgentScope,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="Routines",
    body=@posoco.UiResourceBody::Custom(self.state.to_resource_body_json()),
    actions=[
      { id: "routine.create", label: "Create Routine", payload: JsonPayload, },
      { id: "routine.update", label: "Update Routine", payload: JsonPayload, },
      { id: "routine.toggle", label: "Toggle Routine", payload: JsonPayload, },
      { id: "routine.delete", label: "Delete Routine", payload: JsonPayload, },
      { id: "routine.run_now", label: "Run Now", payload: JsonPayload, },
    ],
  )
}

///|
pub fn RoutineService::apply_ui_action(
  self : RoutineService,
  action : String,
  payload : Json?,
) -> Result[Unit, String] {
  let fields = match payload {
    Some(Json::Object(f)) => f
    _ => Map::from_array([])
  }
  match action {
    "routine.create" => {
      let name = json_opt_str(fields, "name").unwrap_or("")
      let instruction = json_opt_str(fields, "instruction").unwrap_or("")
      let enabled = match fields.get("enabled") {
        Some(Json::False) => false
        _ => true
      }
      let trigger = RoutineTrigger::from_json(fields.get("trigger"))
      let report_policy = ReportPolicy::parse(
        json_opt_str(fields, "report_policy").unwrap_or("always_report"),
      )
      let run_via_guide = match fields.get("run_via_guide") {
        Some(Json::True) => true
        _ => false
      }
      match
        self.create_routine(
          CreateRoutineInput::new(
            name~,
            instruction~,
            description=json_opt_str(fields, "description").unwrap_or(""),
            enabled~,
            trigger~,
            target_member_id?=json_opt_str(fields, "target_member_id"),
            workspace?=json_opt_str(fields, "workspace"),
            workflow_id?=json_opt_str(fields, "workflow_id"),
            report_policy~,
            run_via_guide~,
          ),
        ) {
        Ok(_) => Ok(())
        Err(err) => Err(err)
      }
    }
    "routine.update" => {
      let id = match json_opt_str(fields, "id") {
        Some(v) => v
        None => return Err("routine.update requires 'id'")
      }
      let enabled = match fields.get("enabled") {
        Some(Json::True) => Some(true)
        Some(Json::False) => Some(false)
        _ => None
      }
      let trigger = match fields.get("trigger") {
        Some(v) => Some(RoutineTrigger::from_json(Some(v)))
        None => None
      }
      let report_policy = match json_opt_str(fields, "report_policy") {
        Some(v) => Some(ReportPolicy::parse(v))
        None => None
      }
      let run_via_guide = match fields.get("run_via_guide") {
        Some(Json::True) => Some(true)
        Some(Json::False) => Some(false)
        _ => None
      }
      match
        self.update_routine(
          UpdateRoutineInput::new(
            id~,
            name?=json_opt_str(fields, "name"),
            description?=json_opt_str(fields, "description"),
            enabled?,
            trigger?,
            target_member_id?=json_opt_str(fields, "target_member_id"),
            clear_target=match fields.get("clear_target") {
              Some(Json::True) => true
              _ => false
            },
            workspace?=json_opt_str(fields, "workspace"),
            clear_workspace=match fields.get("clear_workspace") {
              Some(Json::True) => true
              _ => false
            },
            workflow_id?=json_opt_str(fields, "workflow_id"),
            clear_workflow=match fields.get("clear_workflow") {
              Some(Json::True) => true
              _ => false
            },
            instruction?=json_opt_str(fields, "instruction"),
            report_policy?,
            run_via_guide?,
          ),
        ) {
        Ok(_) => Ok(())
        Err(err) => Err(err)
      }
    }
    "routine.toggle" => {
      let id = match json_opt_str(fields, "id") {
        Some(v) => v
        None => return Err("routine.toggle requires 'id'")
      }
      let enabled = match fields.get("enabled") {
        Some(Json::True) => true
        Some(Json::False) => false
        _ =>
          match self.get_routine(id) {
            Some(r) => !r.enabled
            None => return Err("routine '\{id}' not found")
          }
      }
      match self.toggle_routine(id, enabled) {
        Ok(_) => Ok(())
        Err(err) => Err(err)
      }
    }
    "routine.delete" => {
      let id = match json_opt_str(fields, "id") {
        Some(v) => v
        None => return Err("routine.delete requires 'id'")
      }
      self.delete_routine(id)
    }
    "routine.run_now" => {
      let id = match json_opt_str(fields, "id") {
        Some(v) => v
        None => return Err("routine.run_now requires 'id'")
      }
      if self.get_routine(id) is None {
        return Err("routine '\{id}' not found")
      }
      match self.on_run_now {
        Some(cb) => {
          cb(id)
          Ok(())
        }
        None => Ok(())
      }
    }
    _ => Err("posoco_ext_routine: unknown action '\{action}'")
  }
}
