///|
/// Posoco extension exposing `WorkflowService` under strict Token Economy:
/// - 0 resident system prompt contributors (`prompt_contributors = []`)
/// - 1 compact deferred tool (`workflow_manage`) for list/create/run/delete
/// - Zero-token `CommandPort` (`workflow`) + Posoco `UiResources` / `UiAction`
pub struct WorkflowExtension {
  priv service : WorkflowService
  priv mut ui_resources : @posoco.UiResources?
  priv mut sub_id : Int32?
}

///|
pub fn WorkflowExtension::WorkflowExtension(
  service~ : WorkflowService = WorkflowService::new(),
) -> WorkflowExtension {
  { service, ui_resources: None, sub_id: None, }
}

///|
pub fn WorkflowExtension::service(self : WorkflowExtension) -> WorkflowService {
  self.service
}

///|
fn WorkflowExtension::publish_snapshot(self : WorkflowExtension) -> Unit {
  match self.ui_resources {
    Some(res) => ignore(res.publish(draft=self.service.ui_resource_draft()))
    None => ()
  }
}

///|
pub impl @posoco.Extension for WorkflowExtension with fn extension_id(
  _self : WorkflowExtension,
) -> String {
  WORKFLOW_EXTENSION_ID
}

///|
pub impl @posoco.Extension for WorkflowExtension with fn manifest(
  self : WorkflowExtension,
) -> @posoco.ExtensionManifest {
  let m = @posoco.ExtensionManifest::default(id=WORKFLOW_EXTENSION_ID)
  // Token Economy: 0 system prompt contributors, 1 compact deferred tool.
  {
    ..m,
    tools: [self],
    commands: [self],
    lifecycle: [self],
    requires: [@posoco.Capability::Ui],
  }
}

///|
pub extend WorkflowExtension with @posoco.Extension::{extension_id, manifest}

///|
pub impl @posoco.Lifecycle for WorkflowExtension with fn on_compose(
  self : WorkflowExtension,
  ctx : @posoco.CompositionView,
) -> Unit raise @posoco.CompositionError {
  self.ui_resources = ctx.ui_resources()
  match self.ui_resources {
    Some(res) => {
      ignore(
        res.set_action_handler(handler=invocation => {
          match
            self.service.apply_ui_action(invocation.action, invocation.payload) {
            Ok(_) => Ok(())
            Err(e) => Err(e)
          }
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
pub impl @posoco.Lifecycle for WorkflowExtension with fn on_shutdown(
  self : WorkflowExtension,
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
pub extend WorkflowExtension with @posoco.Lifecycle::{
  on_compose,
  on_start,
  on_shutdown,
}

///|
fn WorkflowExtension::dispatch_action(
  self : WorkflowExtension,
  args : Json,
) -> Result[Json, String] {
  let action = match args {
    Json::Object(fields) =>
      wf_opt_str(fields, "action").unwrap_or("list").to_lower()
    _ => "list"
  }
  match action {
    "list" => Ok(self.service.snapshot().to_resource_body_json())
    "create" => self.service.apply_ui_action("workflow.create", Some(args))
    "save_from_script" =>
      self.service.apply_ui_action("workflow.save_from_script", Some(args))
    "update" => self.service.apply_ui_action("workflow.update", Some(args))
    "delete" => self.service.apply_ui_action("workflow.delete", Some(args))
    "run" => self.service.apply_ui_action("workflow.run", Some(args))
    other => Err("unknown workflow_manage action: " + other)
  }
}

///|
pub impl @posoco.ToolProvider for WorkflowExtension with fn list_tools(
  _self : WorkflowExtension,
) -> Array[@posoco.ToolDef] {
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked(WORKFLOW_TOOL_NAME),
      description="List, create, run, or delete reusable multi-stage Dynamic Workflows (`stages`: agent, script, tool, or approval steps). Pipelines show stage-by-stage progress in transcript cards and can be triggered manually or from Routines.",
      input_schema={
        "type": "object",
        "properties": {
          "action": {
            "type": "string",
            "enum": [
              "list", "create", "save_from_script", "update", "delete", "run",
            ],
          },
          "id": { "type": "string" },
          "name": { "type": "string" },
          "description": { "type": "string" },
          "workspace": { "type": "string" },
          "code": { "type": "string" },
          "stages": { "type": "array", "items": { "type": "object" } },
        },
        "required": ["action"],
      },
      owner=@posoco.OwnerId::unchecked(WORKFLOW_EXTENSION_ID),
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some(WORKFLOW_EXTENSION_ID),
    ),
  ]
}

///|
pub impl @posoco.ToolProvider for WorkflowExtension with fn execute(
  self : WorkflowExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  if ctx.name.to_string() != WORKFLOW_TOOL_NAME {
    return @posoco.ToolOutcome::ToolReportedError(
      content="posoco_ext_workflow only handles workflow_manage",
      structured=None,
    )
  }
  match self.dispatch_action(ctx.arguments) {
    Ok(payload) =>
      @posoco.ToolOutcome::Success(
        content=payload.stringify(indent=2),
        structured=Some(payload),
      )
    Err(msg) =>
      @posoco.ToolOutcome::ToolReportedError(content=msg, structured=None)
  }
}

///|
pub extend WorkflowExtension with @posoco.ToolProvider::{list_tools, execute}

///|
pub impl @posoco.CommandPort for WorkflowExtension with fn commands(
  _self : WorkflowExtension,
) -> Array[@posoco.CommandDef] {
  [
    @posoco.CommandDef::{
      id: WORKFLOW_COMMAND_ID,
      label: "Workflow",
      description: "Inspect, create, or run reusable Dynamic Workflows with zero prompt token cost",
      category: "posoco",
      ctype: @posoco.CommandType::Action,
      params: [],
      aliases: ["wf"],
      shortcut: None,
      icon: None,
      visible: true,
      metadata: None,
    },
  ]
}

///|
pub impl @posoco.CommandPort for WorkflowExtension with fn invoke(
  self : WorkflowExtension,
  id : String,
  args : Json,
) -> @posoco.CommandOutcome raise @posoco.CommandError {
  if id != WORKFLOW_COMMAND_ID && id != "wf" {
    return @posoco.CommandOutcome::Failure(reason="unknown command: " + id)
  }
  match self.dispatch_action(args) {
    Ok(payload) =>
      @posoco.CommandOutcome::Success(
        feedback=payload.stringify(indent=2),
        structured=Some(payload),
        ui_hint=Some(@posoco.UiHint::None),
      )
    Err(msg) => @posoco.CommandOutcome::Failure(reason=msg)
  }
}

///|
pub extend WorkflowExtension with @posoco.CommandPort::{commands, invoke}
