///|
/// Pluggable persistence backend for `BoardService`.
/// Scena plugs in a HawDB-backed store; tests default to `MemoryBoardStore`.
pub(open) trait BoardStore {
  fn load(Self) -> Result[BoardSnapshot, String]
  fn save(Self, BoardSnapshot) -> Result[Unit, String]
}

///|
struct MemoryBoardStore {
  mut snapshot : BoardSnapshot
}

///|
pub fn MemoryBoardStore::MemoryBoardStore() -> MemoryBoardStore {
  { snapshot: BoardSnapshot::empty(), }
}

///|
pub impl BoardStore for MemoryBoardStore with fn load(self : MemoryBoardStore) -> Result[
  BoardSnapshot,
  String,
] {
  Ok(self.snapshot.copy_detached())
}

///|
pub impl BoardStore for MemoryBoardStore with fn save(
  self : MemoryBoardStore,
  snapshot : BoardSnapshot,
) -> Result[Unit, String] {
  self.snapshot = snapshot.copy_detached()
  Ok(())
}

///|
/// Mutation inputs for creating a new task.
pub(all) struct CreateTaskInput {
  id : String?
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
}

///|
pub fn CreateTaskInput::new(
  title~ : String,
  description~ : String = "",
  status~ : TaskStatus = Backlog,
  priority~ : TaskPriority = Normal,
  id? : String,
  workspace? : String,
  session_id? : String,
  origin_session_id? : String,
  assignee_id? : String,
  parent_id? : String,
  dependencies~ : Array[String] = [],
  model? : String,
  schedule~ : TaskSchedule = Immediate,
  result_summary? : String,
  metadata? : Json,
) -> CreateTaskInput {
  {
    id,
    title,
    description,
    status,
    priority,
    workspace,
    session_id,
    origin_session_id,
    assignee_id,
    parent_id,
    dependencies,
    model,
    schedule,
    result_summary,
    metadata,
  }
}

///|
/// Partial update input for an existing task.
pub(all) struct UpdateTaskInput {
  id : String
  title : String?
  description : String?
  status : TaskStatus?
  priority : TaskPriority?
  workspace : String?
  clear_workspace : Bool
  session_id : String?
  origin_session_id : String?
  assignee_id : String?
  clear_assignee : Bool
  dependencies : Array[String]?
  model : String?
  schedule : TaskSchedule?
  result_summary : String?
  metadata : Json?
}

///|
pub fn UpdateTaskInput::new(
  id~ : String,
  title? : String,
  description? : String,
  status? : TaskStatus,
  priority? : TaskPriority,
  workspace? : String,
  clear_workspace~ : Bool = false,
  session_id? : String,
  origin_session_id? : String,
  assignee_id? : String,
  clear_assignee~ : Bool = false,
  dependencies? : Array[String],
  model? : String,
  schedule? : TaskSchedule,
  result_summary? : String,
  metadata? : Json,
) -> UpdateTaskInput {
  {
    id,
    title,
    description,
    status,
    priority,
    workspace,
    clear_workspace,
    session_id,
    origin_session_id,
    assignee_id,
    clear_assignee,
    dependencies,
    model,
    schedule,
    result_summary,
    metadata,
  }
}

///|
/// Shared, authoritative board service that multiple `BoardExtension` handles
/// (across sessions/agents) and desktop hosts observe and mutate together.
struct BoardService {
  store : &BoardStore
  now_ms : () -> Int64
  mut state : BoardSnapshot
  mut next_seq : Int64
  listeners : Array[(Int32, (BoardSnapshot) -> Unit)]
  mut next_listener_id : Int32
}

///|
fn parse_seq_suffix(s : String) -> Int64 {
  let mut acc = 0L
  for ch in s {
    let code = ch.to_int()
    if code < 48 || code > 57 {
      return 0L
    }
    acc = acc * 10L + (code - 48).to_int64()
  }
  acc
}

///|
pub fn BoardService::new(
  store~ : &BoardStore = MemoryBoardStore::MemoryBoardStore(),
  now_ms~ : () -> Int64 = fn() { 0L },
) -> BoardService {
  let initial = match store.load() {
    Ok(snap) => snap
    Err(_) => BoardSnapshot::empty()
  }
  let mut seq = initial.tasks.length().to_int64()
  for task in initial.tasks {
    if task.id.has_prefix("task-") {
      let suffix = task.id[5:].to_owned()
      let parsed = parse_seq_suffix(suffix)
      if parsed > seq {
        seq = parsed
      }
    }
  }
  {
    store,
    now_ms,
    state: initial,
    next_seq: seq,
    listeners: [],
    next_listener_id: 1,
  }
}

///|
pub fn BoardService::snapshot(self : BoardService) -> BoardSnapshot {
  self.state.copy_detached()
}

///|
pub fn BoardService::subscribe(
  self : BoardService,
  listener : (BoardSnapshot) -> Unit,
) -> Int32 {
  let id = self.next_listener_id
  self.next_listener_id += 1
  self.listeners.push((id, listener))
  id
}

///|
pub fn BoardService::unsubscribe(self : BoardService, id : Int32) -> Unit {
  let kept : Array[(Int32, (BoardSnapshot) -> Unit)] = []
  for pair in self.listeners {
    if pair.0 != id {
      kept.push(pair)
    }
  }
  self.listeners.clear()
  for pair in kept {
    self.listeners.push(pair)
  }
}

///|
fn BoardService::notify(self : BoardService) -> Unit {
  let snap = self.snapshot()
  for pair in self.listeners {
    (pair.1)(snap)
  }
}

///|
fn BoardService::commit(
  self : BoardService,
  next_tasks : Array[BoardTask],
) -> Result[BoardSnapshot, String] {
  let next_snap : BoardSnapshot = {
    revision: self.state.revision + 1L,
    tasks: next_tasks,
  }
  match self.store.save(next_snap) {
    Ok(_) => {
      self.state = next_snap
      self.notify()
      Ok(self.snapshot())
    }
    Err(err) => Err(err)
  }
}

///|
fn find_task_index(tasks : Array[BoardTask], id : String) -> Int32 {
  for i, task in tasks {
    if task.id == id {
      return i
    }
  }
  -1
}

///|
fn has_dependency_cycle(
  tasks : Array[BoardTask],
  start_id : String,
  deps : Array[String],
) -> Bool {
  let dep_map : Map[String, Array[String]] = Map::from_array([])
  for task in tasks {
    dep_map[task.id] = task.dependencies
  }
  dep_map[start_id] = deps
  let visited : Map[String, Bool] = Map::from_array([])
  let stack : Array[String] = deps.copy()
  while !stack.is_empty() {
    match stack.pop() {
      Some(cur) => {
        if cur == start_id {
          return true
        }
        if visited.get(cur) == Some(true) {
          continue
        }
        visited[cur] = true
        match dep_map.get(cur) {
          Some(next_deps) =>
            for d in next_deps {
              stack.push(d)
            }
          None => ()
        }
      }
      None => ()
    }
  }
  false
}

///|
fn validate_dependencies(
  tasks : Array[BoardTask],
  task_id : String,
  deps : Array[String],
) -> Result[Array[String], String] {
  let clean : Array[String] = []
  for raw in deps {
    let dep = raw.trim().to_owned()
    if dep.is_empty() {
      continue
    }
    if dep == task_id {
      return Err("task '\{task_id}' cannot depend on itself")
    }
    if find_task_index(tasks, dep) < 0 {
      return Err("dependency '\{dep}' does not exist")
    }
    if !clean.contains(dep) {
      clean.push(dep)
    }
  }
  if has_dependency_cycle(tasks, task_id, clean) {
    return Err("dependency cycle detected involving '\{task_id}'")
  }
  Ok(clean)
}

///|
pub fn BoardService::create_task(
  self : BoardService,
  input : CreateTaskInput,
) -> Result[BoardTask, String] {
  let title = input.title.trim().to_owned()
  if title.is_empty() {
    return Err("task title must not be empty")
  }
  let id = match input.id {
    Some(custom) if !custom.trim().is_empty() => custom.trim().to_owned()
    _ => {
      self.next_seq += 1L
      "task-" + self.next_seq.to_string()
    }
  }
  if find_task_index(self.state.tasks, id) >= 0 {
    return Err("task '\{id}' already exists")
  }
  let deps = match
    validate_dependencies(self.state.tasks, id, input.dependencies) {
    Ok(d) => d
    Err(err) => return Err(err)
  }
  let now = (self.now_ms)()
  let task : BoardTask = {
    id,
    title,
    description: input.description,
    status: input.status,
    priority: input.priority,
    workspace: input.workspace,
    session_id: input.session_id,
    origin_session_id: input.origin_session_id,
    assignee_id: input.assignee_id,
    parent_id: input.parent_id,
    dependencies: deps,
    model: input.model,
    schedule: input.schedule,
    result_summary: input.result_summary,
    metadata: input.metadata,
    created_at_ms: now,
    updated_at_ms: now,
  }
  let next_tasks = self.state.tasks.map(fn(t) { t.copy_detached() })
  next_tasks.push(task)
  match self.commit(next_tasks) {
    Ok(_) => Ok(task.copy_detached())
    Err(err) => Err(err)
  }
}

///|
pub fn BoardService::update_task(
  self : BoardService,
  input : UpdateTaskInput,
) -> Result[BoardTask, String] {
  let idx = find_task_index(self.state.tasks, input.id)
  if idx < 0 {
    return Err("task '\{input.id}' not found")
  }
  let cur = self.state.tasks[idx]
  let title = match input.title {
    Some(raw) => {
      let trimmed = raw.trim().to_owned()
      if trimmed.is_empty() {
        return Err("task title must not be empty")
      }
      trimmed
    }
    None => cur.title
  }
  let deps = match input.dependencies {
    Some(raw_deps) =>
      match validate_dependencies(self.state.tasks, cur.id, raw_deps) {
        Ok(d) => d
        Err(err) => return Err(err)
      }
    None => cur.dependencies.copy()
  }
  let workspace = if input.clear_workspace {
    None
  } else {
    match input.workspace {
      Some(v) =>
        if v.trim().is_empty() {
          None
        } else {
          Some(v.trim().to_owned())
        }
      None => cur.workspace
    }
  }
  let assignee_id = if input.clear_assignee {
    None
  } else {
    match input.assignee_id {
      Some(v) =>
        if v.trim().is_empty() {
          None
        } else {
          Some(v.trim().to_owned())
        }
      None => cur.assignee_id
    }
  }
  let updated : BoardTask = {
    id: cur.id,
    title,
    description: input.description.unwrap_or(cur.description),
    status: input.status.unwrap_or(cur.status),
    priority: input.priority.unwrap_or(cur.priority),
    workspace,
    session_id: match input.session_id {
      Some(v) => Some(v)
      None => cur.session_id
    },
    origin_session_id: match input.origin_session_id {
      Some(v) => Some(v)
      None => cur.origin_session_id
    },
    assignee_id,
    parent_id: cur.parent_id,
    dependencies: deps,
    model: match input.model {
      Some(v) => Some(v)
      None => cur.model
    },
    schedule: input.schedule.unwrap_or(cur.schedule),
    result_summary: match input.result_summary {
      Some(v) => Some(v)
      None => cur.result_summary
    },
    metadata: match input.metadata {
      Some(v) => Some(v)
      None => cur.metadata
    },
    created_at_ms: cur.created_at_ms,
    updated_at_ms: (self.now_ms)(),
  }
  let next_tasks = self.state.tasks.map(fn(t) { t.copy_detached() })
  next_tasks[idx] = updated
  match self.commit(next_tasks) {
    Ok(_) => Ok(updated.copy_detached())
    Err(err) => Err(err)
  }
}

///|
pub fn BoardService::transition_task(
  self : BoardService,
  id : String,
  to~ : TaskStatus,
) -> Result[BoardTask, String] {
  self.update_task(UpdateTaskInput::new(id~, status=to))
}

///|
pub fn BoardService::delete_task(
  self : BoardService,
  id : String,
) -> Result[Unit, String] {
  let idx = find_task_index(self.state.tasks, id)
  if idx < 0 {
    return Err("task '\{id}' not found")
  }
  let next_tasks : Array[BoardTask] = []
  for task in self.state.tasks {
    if task.id == id {
      continue
    }
    let cleaned_deps : Array[String] = []
    for dep in task.dependencies {
      if dep != id {
        cleaned_deps.push(dep)
      }
    }
    next_tasks.push({ ..task.copy_detached(), dependencies: cleaned_deps, })
  }
  match self.commit(next_tasks) {
    Ok(_) => Ok(())
    Err(err) => Err(err)
  }
}

///|
fn normalize_ws_path(raw : String) -> String {
  let trimmed = raw.trim().to_owned()
  let unified = trimmed.replace_all(old="\\", new="/")
  unified.trim_end(chars="/").to_owned().to_lower()
}

///|
fn path_basename(raw : String) -> String {
  let norm = normalize_ws_path(raw)
  let mut last_slash = -1
  let len = norm.length()
  for i in 0..<len {
    if norm.code_unit_at(i).to_int() == '/'.to_int() {
      last_slash = i
    }
  }
  if last_slash >= 0 && last_slash + 1 < len {
    norm[last_slash + 1:len].to_owned()
  } else {
    norm
  }
}

///|
fn workspace_matches_filter(task_ws : String?, filter : String) -> Bool {
  let norm_filter = normalize_ws_path(filter)
  if norm_filter.is_empty() {
    return true
  }
  let ws = match task_ws {
    Some(w) => normalize_ws_path(w)
    None => return false
  }
  if ws.is_empty() {
    return false
  }
  if ws == norm_filter {
    return true
  }
  if !norm_filter.contains("/") {
    return path_basename(ws) == norm_filter
  }
  false
}

///|
fn task_matches_query(task : BoardTask, raw_query : String) -> Bool {
  let q = raw_query.trim().to_owned().to_lower()
  if q.is_empty() {
    return true
  }
  if task.id.to_lower().contains(q) ||
    task.title.to_lower().contains(q) ||
    task.description.to_lower().contains(q) {
    return true
  }
  match task.workspace {
    Some(w) if w.to_lower().contains(q) => return true
    _ => ()
  }
  match task.assignee_id {
    Some(a) if a.to_lower().contains(q) => return true
    _ => ()
  }
  match task.result_summary {
    Some(r) if r.to_lower().contains(q) => return true
    _ => ()
  }
  false
}

///|
pub fn BoardService::list_tasks(
  self : BoardService,
  status? : TaskStatus,
  workspace? : String,
  assignee_id? : String,
  priority? : TaskPriority,
  query? : String,
) -> Array[BoardTask] {
  let out : Array[BoardTask] = []
  for task in self.state.tasks {
    match status {
      Some(s) if task.status != s => continue
      _ => ()
    }
    match priority {
      Some(p) if task.priority != p => continue
      _ => ()
    }
    match workspace {
      Some(w) if !w.trim().is_empty() &&
        !workspace_matches_filter(task.workspace, w) => continue
      _ => ()
    }
    match assignee_id {
      Some(a) if !a.is_empty() && task.assignee_id != Some(a) => continue
      _ => ()
    }
    match query {
      Some(q) if !q.trim().is_empty() && !task_matches_query(task, q) =>
        continue
      _ => ()
    }
    out.push(task.copy_detached())
  }
  out
}

///|
/// Execute a declarative UI action (`task.create` | `task.update` |
/// `task.transition` | `task.delete`) directly against this service.
pub fn BoardService::apply_ui_action(
  self : BoardService,
  action : String,
  payload : Json?,
) -> Result[Unit, String] {
  let fields = match payload {
    Some(Json::Object(f)) => f
    _ => return Err("board action '\{action}' requires a JSON object payload")
  }
  match action {
    "task.create" => {
      let title = match json_opt_string(fields, "title") {
        Some(t) => t
        None => return Err("task.create requires non-empty 'title'")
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
      let input : CreateTaskInput = {
        id: json_opt_string(fields, "id"),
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
      }
      self.create_task(input).map(fn(_) { () })
    }
    "task.update" => {
      let id = match json_opt_string(fields, "id") {
        Some(v) => v
        None => return Err("task.update requires 'id'")
      }
      let status = match json_opt_string(fields, "status") {
        Some(s) =>
          match TaskStatus::parse(s) {
            Some(parsed) => Some(parsed)
            None => return Err("invalid status '\{s}'")
          }
        None => None
      }
      let priority = match json_opt_string(fields, "priority") {
        Some(s) =>
          match TaskPriority::parse(s) {
            Some(parsed) => Some(parsed)
            None => return Err("invalid priority '\{s}'")
          }
        None => None
      }
      let deps = match fields.get("dependencies") {
        Some(_) => Some(json_string_array(fields, "dependencies"))
        None => None
      }
      let clear_workspace = match fields.get("workspace") {
        Some(Json::Null) | Some(Json::String("")) => true
        _ => false
      }
      let clear_assignee = match fields.get("assignee_id") {
        Some(Json::Null) | Some(Json::String("")) => true
        _ => false
      }
      let input : UpdateTaskInput = {
        id,
        title: json_opt_string(fields, "title"),
        description: match fields.get("description") {
          Some(Json::String(s)) => Some(s)
          _ => None
        },
        status,
        priority,
        workspace: json_opt_string(fields, "workspace"),
        clear_workspace,
        session_id: json_opt_string(fields, "session_id"),
        origin_session_id: json_opt_string(fields, "origin_session_id"),
        assignee_id: json_opt_string(fields, "assignee_id"),
        clear_assignee,
        dependencies: deps,
        model: json_opt_string(fields, "model"),
        schedule: match fields.get("schedule") {
          Some(raw) => Some(TaskSchedule::from_json(Some(raw)))
          None => None
        },
        result_summary: json_opt_string(fields, "result_summary"),
        metadata: fields.get("metadata"),
      }
      self.update_task(input).map(fn(_) { () })
    }
    "task.transition" => {
      let id = match json_opt_string(fields, "id") {
        Some(v) => v
        None => return Err("task.transition requires 'id'")
      }
      let to_raw = match json_opt_string(fields, "status") {
        Some(v) => v
        None =>
          match json_opt_string(fields, "to") {
            Some(v) => v
            None => return Err("task.transition requires 'status'")
          }
      }
      let to = match TaskStatus::parse(to_raw) {
        Some(v) => v
        None => return Err("invalid status '\{to_raw}'")
      }
      self.transition_task(id, to~).map(fn(_) { () })
    }
    "task.delete" => {
      let id = match json_opt_string(fields, "id") {
        Some(v) => v
        None => return Err("task.delete requires 'id'")
      }
      self.delete_task(id)
    }
    other => Err("unknown board action '\{other}'")
  }
}

///|
pub fn BoardService::ui_resource_draft(
  self : BoardService,
) -> @posoco.UiResourceDraft {
  let snap = self.snapshot()
  @posoco.UiResourceDraft::new(
    key=BOARD_RESOURCE_KEY,
    kind=board_resource_kind(),
    scope=@posoco.UiResourceScope::AgentScope,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="Board",
    body=@posoco.UiResourceBody::Custom(snap.to_resource_body_json()),
    actions=[
      { id: "task.create", label: "Create task", payload: JsonPayload, },
      { id: "task.update", label: "Update task", payload: JsonPayload, },
      { id: "task.transition", label: "Move task", payload: JsonPayload, },
      { id: "task.delete", label: "Delete task", payload: JsonPayload, },
    ],
  )
}
