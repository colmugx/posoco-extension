///|
/// Posoco extension exposing `RoutineService` via `UiResources`, Agent tools,
/// and `SystemPromptContributor` so conversational guides can build and run
/// scheduled/event automations directly from natural language.
pub struct RoutineExtension {
  priv service : RoutineService
  priv mut ui_resources : @posoco.UiResources?
  priv mut sub_id : Int32?
}

///|
pub fn RoutineExtension::RoutineExtension(
  service~ : RoutineService = RoutineService::new(),
) -> RoutineExtension {
  { service, ui_resources: None, sub_id: None, }
}

///|
pub fn RoutineExtension::service(self : RoutineExtension) -> RoutineService {
  self.service
}

///|
fn RoutineExtension::publish_snapshot(self : RoutineExtension) -> Unit {
  match self.ui_resources {
    Some(res) => ignore(res.publish(draft=self.service.ui_resource_draft()))
    None => ()
  }
}

///|
pub impl @posoco.Extension for RoutineExtension with fn extension_id(
  _self : RoutineExtension,
) -> String {
  ROUTINE_EXTENSION_ID
}

///|
pub impl @posoco.Extension for RoutineExtension with fn manifest(
  self : RoutineExtension,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id=ROUTINE_EXTENSION_ID,
    tools=[self],
    lifecycle=[self],
    prompt_contributors=[self],
    requires=[@posoco.Capability::Ui],
  )
}

///|
pub impl @posoco.Lifecycle for RoutineExtension with fn on_compose(
  self : RoutineExtension,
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
pub impl @posoco.Lifecycle for RoutineExtension with fn on_shutdown(
  self : RoutineExtension,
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
pub impl @posoco.SystemPromptContributor for RoutineExtension with fn system_prompt(
  self : RoutineExtension,
) -> String {
  let snap = self.service.snapshot()
  "You have access to Automations/Routines (currently \{snap.enabled_count()} active out of \{snap.routines.length()}). When the user asks for recurring briefings, scheduled checks, or event-triggered workflows (e.g., 'every morning at 9', 'whenever a task finishes'), use `routine_create`, `routine_list`, `routine_toggle`, `routine_update`, `routine_delete`, or `routine_run_now`."
}

///|
fn routine_tool_def(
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
    owner=@posoco.OwnerId::unchecked(ROUTINE_EXTENSION_ID),
    policy=@posoco.ExecutionPolicy::Sequential,
    provenance=Some(ROUTINE_EXTENSION_ID),
  )
}

///|
pub impl @posoco.ToolProvider for RoutineExtension with fn list_tools(
  _self : RoutineExtension,
) -> Array[@posoco.ToolDef] {
  [
    routine_tool_def(
      "routine_list",
      "List all saved automations (Routines) and their recent execution history.",
      [],
      [],
    ),
    routine_tool_def(
      "routine_create",
      "Create a new scheduled or event-driven automation (Routine). `trigger` is an object like `{kind: \"daily\", hour: 9, minute: 0}`, `{kind: \"weekly\", weekday: 1, hour: 9, minute: 0}`, `{kind: \"interval\", every_minutes: 60}`, `{kind: \"cron\", expr: \"0 9 * * 1\"}`, `{kind: \"event\", event_kind: \"board.task.done\"}`, or `{kind: \"manual\"}`.",
      [
        (
          "name",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "instruction",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "description",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "trigger",
          Json::object(Map::from_array([("type", Json::string("object"))])),
        ),
        (
          "target_member_id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "workspace",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "report_policy",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
      ],
      ["name", "instruction"],
    ),
    routine_tool_def(
      "routine_toggle",
      "Enable or pause an existing Routine by id.",
      [
        (
          "id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "enabled",
          Json::object(Map::from_array([("type", Json::string("boolean"))])),
        ),
      ],
      ["id", "enabled"],
    ),
    routine_tool_def(
      "routine_delete",
      "Delete an existing Routine by id.",
      [
        (
          "id",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
      ],
      ["id"],
    ),
    routine_tool_def(
      "routine_run_now",
      "Trigger a Routine immediately in its own isolated execution session.",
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
pub impl @posoco.ToolProvider for RoutineExtension with fn execute(
  self : RoutineExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let name = ctx.name.to_string()
  match name {
    "routine_list" => {
      let body = self.service.snapshot().to_resource_body_json()
      @posoco.ToolOutcome::Success(
        content=body.stringify(),
        structured=Some(body),
      )
    }
    "routine_create" =>
      match
        self.service.apply_ui_action("routine.create", Some(ctx.arguments)) {
        Ok(_) => {
          let snap = self.service.snapshot()
          let body = snap.to_resource_body_json()
          @posoco.ToolOutcome::Success(
            content="Routine created (" +
              snap.routines.length().to_string() +
              " total).",
            structured=Some(body),
          )
        }
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="routine_create: " + err,
            structured=None,
          )
      }
    "routine_toggle" =>
      match
        self.service.apply_ui_action("routine.toggle", Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Routine toggled.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="routine_toggle: " + err,
            structured=None,
          )
      }
    "routine_delete" =>
      match
        self.service.apply_ui_action("routine.delete", Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Routine deleted.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="routine_delete: " + err,
            structured=None,
          )
      }
    "routine_run_now" =>
      match
        self.service.apply_ui_action("routine.run_now", Some(ctx.arguments)) {
        Ok(_) =>
          @posoco.ToolOutcome::Success(
            content="Routine execution queued in an isolated session.",
            structured=None,
          )
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="routine_run_now: " + err,
            structured=None,
          )
      }
    _ =>
      raise @posoco.RuntimeError::UnknownTool(
        "posoco_ext_routine: unknown tool '\{name}'",
      )
  }
}

///|
pub extend RoutineExtension with @posoco.Extension::{extension_id, manifest}

///|
pub extend RoutineExtension with @posoco.Lifecycle::{on_compose, on_shutdown}

///|
pub extend RoutineExtension with @posoco.ToolProvider::{execute, list_tools}

///|
pub extend RoutineExtension with @posoco.SystemPromptContributor::{
  system_prompt,
}
