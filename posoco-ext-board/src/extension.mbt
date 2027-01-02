///|
/// Posoco extension binding a shared `BoardService` to:
/// - `UiResources` (publishes `posoco_ext_board:board@1` with `surface: "rail_page"`
///   and handles bidirectional `task.*` UI actions);
/// - `ToolProvider` (`board_list`, `board_create`, `board_update`,
///   `board_transition`, `board_delete`);
/// - `SystemPromptContributor` (teaches agents and orchestrators how to read
///   and schedule board tasks).
struct BoardExtension {
  service : BoardService
  mut ui_resources : @posoco.UiResources?
  mut sub_id : Int32?
}

///|
pub fn BoardExtension::BoardExtension(
  service~ : BoardService = BoardService::new(),
) -> BoardExtension {
  { service, ui_resources: None, sub_id: None, }
}

///|
pub fn BoardExtension::service(self : BoardExtension) -> BoardService {
  self.service
}

///|
fn BoardExtension::publish_snapshot(self : BoardExtension) -> Unit {
  match self.ui_resources {
    Some(res) => ignore(res.publish(draft=self.service.ui_resource_draft()))
    None => ()
  }
}

///|
pub impl @posoco.Extension for BoardExtension with fn extension_id(
  _self : BoardExtension,
) -> String {
  BOARD_EXTENSION_ID
}

///|
pub impl @posoco.Extension for BoardExtension with fn manifest(
  self : BoardExtension,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id=BOARD_EXTENSION_ID,
    tools=[self],
    lifecycle=[self],
    prompt_contributors=[self],
    requires=[@posoco.Capability::Ui],
  )
}

///|
pub impl @posoco.Lifecycle for BoardExtension with fn on_compose(
  self : BoardExtension,
  ctx : @posoco.CompositionView,
) -> Unit raise @posoco.CompositionError {
  self.ui_resources = ctx.ui_resources()
  match self.ui_resources {
    Some(res) => {
      ignore(
        res.set_action_handler(handler=invocation => {
          self.service.apply_ui_action(invocation.action, invocation.payload)
        }),
      )
      let sub = self.service.subscribe(fn(_snap) { self.publish_snapshot() })
      self.sub_id = Some(sub)
      self.publish_snapshot()
    }
    None => ()
  }
}

///|
pub impl @posoco.Lifecycle for BoardExtension with fn on_shutdown(
  self : BoardExtension,
) -> Unit {
  match self.sub_id {
    Some(id) => {
      self.service.unsubscribe(id)
      self.sub_id = None
    }
    None => ()
  }
  self.ui_resources = None
}

///|
pub impl @posoco.SystemPromptContributor for BoardExtension with fn system_prompt(
  self : BoardExtension,
) -> String {
  let snap = self.service.snapshot()
  let active = snap.active_count()
  "You have access to the shared Lean/Agile Kanban Work Board (currently \{active} active task(s), \{snap.tasks.length()} total). This board tracks durable team requirements and todos — NOT every ad-hoc chat or session. Use `board_list` (pass `workspace`/`project`, `query`, `status`, `priority`, or `assignee_id`) to inspect tasks, `board_create` to capture real requirements (default status `backlog`, assignee optional), `board_update` to refine details/assignee/dependencies, `board_transition` to move tasks (`backlog` | `todo` | `in_progress` | `review` | `paused` | `done` | `cancelled`), and `board_delete` to remove obsolete tasks. CRITICAL: When you finish executing a task, move it to `review` (awaiting human acceptance). NEVER transition a task to `done` unless the human user explicitly asks you to mark it done. Move stalled or invalidated tasks to `paused`."
}

///|
fn board_tool_def(
  name : String,
  description : String,
  properties : Array[(String, Json)],
  required : Array[String],
) -> @posoco.ToolDef {
  let schema_fields : Array[(String, Json)] = [
    ("type", Json::string("object")),
    ("properties", Json::object(Map::from_array(properties))),
  ]
  if !required.is_empty() {
    schema_fields.push(
      ("required", Json::array(required.map(fn(r) { Json::string(r) }))),
    )
  }
  @posoco.ToolDef(
    name=@posoco.ToolName::unchecked(name),
    description~,
    input_schema=Json::object(Map::from_array(schema_fields)),
    owner=@posoco.OwnerId::unchecked(BOARD_EXTENSION_ID),
    policy=@posoco.ExecutionPolicy::Sequential,
    provenance=Some(BOARD_EXTENSION_ID),
  )
}

///|
fn status_schema() -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("string")),
      (
        "enum",
        Json::array([
          Json::string("backlog"),
          Json::string("todo"),
          Json::string("in_progress"),
          Json::string("review"),
          Json::string("done"),
          Json::string("paused"),
          Json::string("cancelled"),
        ]),
      ),
    ]),
  )
}

///|
fn priority_schema() -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("string")),
      (
        "enum",
        Json::array([
          Json::string("low"),
          Json::string("normal"),
          Json::string("high"),
          Json::string("critical"),
        ]),
      ),
    ]),
  )
}

///|
pub impl @posoco.ToolProvider for BoardExtension with fn list_tools(
  _self : BoardExtension,
) -> Array[@posoco.ToolDef] {
  [
    board_tool_def(
      "board_list",
      "Search and list tasks on the Work Board, filtered by workspace/project (exact path or folder basename), keyword query, status, priority, or assignee_id.",
      [
        (
          "query",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "project",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "workspace",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        ("status", status_schema()),
        ("priority", priority_schema()),
        (
          "assignee_id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
      ],
      [],
    ),
    board_tool_def(
      "board_create",
      "Create a durable requirement or todo on the Work Board (defaults to 'backlog', assignee optional). Do not create board cards for transient Q&A or routine chat.",
      [
        (
          "title",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "description",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        ("status", status_schema()),
        ("priority", priority_schema()),
        (
          "workspace",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "assignee_id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "dependencies",
          Json::object(
            Map::from_array([
              ("type", Json::string("array")),
              (
                "items",
                Json::object(
                  Map::from_array([("type", Json::string("string"))]),
                ),
              ),
            ]),
          ),
        ),
      ],
      ["title"],
    ),
    board_tool_def(
      "board_update",
      "Update fields of an existing Work Board task by id.",
      [
        (
          "id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "title",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "description",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        ("status", status_schema()),
        ("priority", priority_schema()),
        (
          "workspace",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "assignee_id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
      ],
      ["id"],
    ),
    board_tool_def(
      "board_transition",
      "Move a Work Board task to a new Kanban status ('backlog' | 'todo' | 'in_progress' | 'review' | 'paused' | 'done' | 'cancelled'). When work completes autonomously, move to 'review' — only transition to 'done' when the human user explicitly instructs you to.",
      [
        (
          "id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        ("status", status_schema()),
      ],
      ["id", "status"],
    ),
    board_tool_def(
      "board_delete",
      "Delete a task from the Work Board by id.",
      [
        (
          "id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
      ],
      ["id"],
    ),
  ]
}

///|
fn render_tasks_summary(tasks : Array[BoardTask], revision : Int64) -> String {
  if tasks.is_empty() {
    return "Work Board is empty (revision \{revision})."
  }
  let lines : Array[String] = [
    "Work Board (revision \{revision}, \{tasks.length()} task(s)):",
  ]
  for task in tasks {
    let ws = match task.workspace {
      Some(w) => " [\{w}]"
      None => ""
    }
    let assignee = match task.assignee_id {
      Some(a) => " @\{a}"
      None => ""
    }
    lines.push(
      "- [\{task.status}] \{task.id}: \{task.title} (\{task.priority})\{ws}\{assignee}",
    )
  }
  lines.join("\n")
}

///|
pub impl @posoco.ToolProvider for BoardExtension with fn execute(
  self : BoardExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let name = ctx.name.to_string()
  let args = ctx.arguments
  match name {
    "board_list" => {
      let fields = match args {
        Json::Object(f) => f
        _ => Map::from_array([])
      }
      let status = match json_opt_string(fields, "status") {
        Some(s) => TaskStatus::parse(s)
        None => None
      }
      let priority = match json_opt_string(fields, "priority") {
        Some(s) => TaskPriority::parse(s)
        None => None
      }
      let workspace = match json_opt_string(fields, "workspace") {
        Some(w) => Some(w)
        None => json_opt_string(fields, "project")
      }
      let query = json_opt_string(fields, "query")
      let assignee_id = json_opt_string(fields, "assignee_id")
      let tasks = self.service.list_tasks(
        status?,
        workspace?,
        assignee_id?,
        priority?,
        query?,
      )
      let snap = self.service.snapshot()
      @posoco.ToolOutcome::Success(
        content=render_tasks_summary(tasks, snap.revision),
        structured=Some(
          Json::object(
            Map::from_array([
              ("revision", Json::number(snap.revision.to_double())),
              ("tasks", Json::array(tasks.map(fn(t) { t.to_json() }))),
            ]),
          ),
        ),
      )
    }
    "board_create" =>
      match self.service.apply_ui_action("task.create", Some(args)) {
        Ok(_) => {
          let snap = self.service.snapshot()
          @posoco.ToolOutcome::Success(
            content="Task created.\n" +
              render_tasks_summary(snap.tasks, snap.revision),
            structured=Some(snap.to_resource_body_json()),
          )
        }
        Err(reason) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="board_create: \{reason}",
            structured=None,
          )
      }
    "board_update" =>
      match self.service.apply_ui_action("task.update", Some(args)) {
        Ok(_) => {
          let snap = self.service.snapshot()
          @posoco.ToolOutcome::Success(
            content="Task updated.\n" +
              render_tasks_summary(snap.tasks, snap.revision),
            structured=Some(snap.to_resource_body_json()),
          )
        }
        Err(reason) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="board_update: \{reason}",
            structured=None,
          )
      }
    "board_transition" =>
      match self.service.apply_ui_action("task.transition", Some(args)) {
        Ok(_) => {
          let snap = self.service.snapshot()
          @posoco.ToolOutcome::Success(
            content="Task status updated.\n" +
              render_tasks_summary(snap.tasks, snap.revision),
            structured=Some(snap.to_resource_body_json()),
          )
        }
        Err(reason) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="board_transition: \{reason}",
            structured=None,
          )
      }
    "board_delete" =>
      match self.service.apply_ui_action("task.delete", Some(args)) {
        Ok(_) => {
          let snap = self.service.snapshot()
          @posoco.ToolOutcome::Success(
            content="Task deleted.\n" +
              render_tasks_summary(snap.tasks, snap.revision),
            structured=Some(snap.to_resource_body_json()),
          )
        }
        Err(reason) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="board_delete: \{reason}",
            structured=None,
          )
      }
    _ =>
      raise @posoco.RuntimeError::UnknownTool(
        "posoco_ext_board: unknown tool '\{name}'",
      )
  }
}

///|
pub extend BoardExtension with @posoco.Extension::{extension_id, manifest}

///|
pub extend BoardExtension with @posoco.Lifecycle::{
  on_compose,
  on_shutdown,
  on_start,
}

///|
pub extend BoardExtension with @posoco.ToolProvider::{execute, list_tools}

///|
pub extend BoardExtension with @posoco.SystemPromptContributor::{system_prompt}
