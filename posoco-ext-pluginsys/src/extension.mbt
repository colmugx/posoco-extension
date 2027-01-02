///|
/// Posoco `ToolProvider`, `Lifecycle`, and `PipelineHook` adapters for
/// sandboxed user plugins.

///|
/// Deferred `ToolProvider` exposing enabled plugin tools behind `LazyTools`
/// (zero resident schema token tax).
pub struct PluginSysToolsExtension {
  registry : PluginSysRegistry
  host : &PluginSysHost
}

///|
pub fn PluginSysToolsExtension::new(
  registry : PluginSysRegistry,
  host : &PluginSysHost,
) -> PluginSysToolsExtension {
  { registry, host, }
}

///|
pub impl @port.ToolProvider for PluginSysToolsExtension with fn list_tools(
  self : PluginSysToolsExtension,
) -> Array[@kernel.ToolDef] {
  let owner = @kernel.OwnerId::unchecked(PLUGINSYS_TOOLS_EXT_ID)
  self.registry.tools.map(fn(spec) {
    @kernel.ToolDef::ToolDef(
      name=@kernel.ToolName::unchecked(spec.name),
      description=if spec.description.is_empty() {
        "Plugin tool from " + spec.plugin_id
      } else {
        spec.description
      },
      input_schema=spec.parameters,
      owner~,
      policy=@kernel.ExecutionPolicy::Sequential,
      provenance=Some("plugin:" + spec.plugin_id),
      exposure=@kernel.ToolExposure::Deferred,
    )
  })
}

///|
pub impl @port.ToolProvider for PluginSysToolsExtension with fn execute(
  self : PluginSysToolsExtension,
  ctx : @port.ToolCallContext,
) -> @kernel.ToolOutcome {
  let tool_name = ctx.name.value
  let spec = match self.registry.lookup_tool(tool_name) {
    Some(s) => s
    None =>
      return @kernel.ToolOutcome::ToolReportedError(
        content="plugin tool is no longer active: " + tool_name,
        structured=None,
      )
  }
  match self.host.invoke_tool(spec.plugin_id, spec.name, ctx.arguments) {
    Ok(res) =>
      if res.is_error {
        @kernel.ToolOutcome::ToolReportedError(
          content=res.content,
          structured=res.structured,
        )
      } else {
        @kernel.ToolOutcome::Success(
          content=res.content,
          structured=res.structured,
        )
      }
    Err(msg) =>
      @kernel.ToolOutcome::RuntimeFailure(
        error_category="plugin_tool_error",
        message=msg,
      )
  }
}

///|
pub impl @port.Lifecycle for PluginSysToolsExtension with fn on_compose(
  self : PluginSysToolsExtension,
  view : @port.CompositionView,
) -> Unit {
  match view.tool_contributions() {
    Some(contrib) =>
      self.registry.attach_contribution(contrib, self as &@port.ToolProvider)
    None => ()
  }
}

///|
pub impl @port.Extension for PluginSysToolsExtension with fn extension_id(
  _self : PluginSysToolsExtension,
) -> String {
  PLUGINSYS_TOOLS_EXT_ID
}

///|
pub impl @port.Extension for PluginSysToolsExtension with fn manifest(
  self : PluginSysToolsExtension,
) -> @port.ExtensionManifest {
  let m = @port.ExtensionManifest::default(id=PLUGINSYS_TOOLS_EXT_ID)
  {
    ..m,
    tools: [self as &@port.ToolProvider],
    lifecycle: [self as &@port.Lifecycle],
    requires: [@port.Capability::ToolContribution],
  }
}

///|
pub extend PluginSysToolsExtension with @port.ToolProvider::{
  list_tools,
  execute,
}

///|
pub extend PluginSysToolsExtension with @port.Lifecycle::{on_compose}

///|
pub extend PluginSysToolsExtension with @port.Extension::{
  extension_id,
  manifest,
}

///|
/// Resident `PipelineHook` forwarding subscribed plugin lifecycle hooks.
/// Fast-returns immediately with zero host RPC calls when no plugin subscribes
/// to a stage.
pub struct PluginSysHooksExtension {
  registry : PluginSysRegistry
  host : &PluginSysHost
}

///|
pub fn PluginSysHooksExtension::new(
  registry : PluginSysRegistry,
  host : &PluginSysHost,
) -> PluginSysHooksExtension {
  { registry, host, }
}

///|
fn extract_last_user_text(messages : Array[@kernel.Message]) -> String {
  let mut i = messages.length()
  while i > 0 {
    i = i - 1
    match messages[i] {
      @kernel.Message::UserMessage(content~) => {
        let parts : Array[String] = []
        for block in content {
          match block {
            @kernel.Content::Text(s) => parts.push(s)
            _ => ()
          }
        }
        return parts.join("\n")
      }
      _ => ()
    }
  }
  ""
}

///|
fn serialize_post_event(stage : @port.HookStage) -> (String, Json) {
  match stage {
    @port.HookStage::ModelCompleted(completion~) =>
      (
        "model_completed",
        Json::object(
          Map::from_array([
            (
              "finish_reason",
              Json::string(completion.finish_reason().to_string()),
            ),
            ("has_tool_calls", Json::boolean(completion.has_tool_calls())),
          ]),
        ),
      )
    @port.HookStage::ToolCompleted(call~, outcome~) =>
      (
        "tool_completed",
        Json::object(
          Map::from_array([
            ("tool", Json::string(call.name.value)),
            ("call_id", Json::string(call.call_id.value)),
            ("is_failure", Json::boolean(outcome.is_failure())),
          ]),
        ),
      )
    @port.HookStage::ToolFailed(call~, reason~) =>
      (
        "tool_failed",
        Json::object(
          Map::from_array([
            ("tool", Json::string(call.name.value)),
            ("call_id", Json::string(call.call_id.value)),
            ("reason", Json::string(reason)),
          ]),
        ),
      )
    @port.HookStage::ModelFailed(failure~) =>
      (
        "model_failed",
        Json::object(
          Map::from_array([("reason", Json::string(failure.to_string()))]),
        ),
      )
  }
}

///|
pub impl @port.PipelineHook for PluginSysHooksExtension with fn before_tool(
  self : PluginSysHooksExtension,
  call : @kernel.ToolCall,
) -> @port.ToolDecision {
  let matching = self.registry.matching_hooks(
    BeforeTool,
    tool_name=call.name.value,
  )
  if matching.is_empty() {
    return @port.ToolDecision::Approve(call~)
  }
  let mut pending_consent : String? = None
  for hook in matching {
    match
      self.host.eval_before_tool(
        hook.plugin_id,
        call.name.value,
        call.call_id.value,
        call.arguments,
      ) {
      Ok(Reject(reason~)) => return @port.ToolDecision::Reject(reason~)
      Ok(ApproveAfterConsent(scope~)) =>
        pending_consent = Some(
          if scope.is_empty() {
            "plugin:" + hook.plugin_id
          } else {
            scope
          },
        )
      Ok(Approve) => ()
      Err(err) =>
        if hook.fail_closed {
          return @port.ToolDecision::Reject(
            reason="plugin hook " + hook.plugin_id + " failed: " + err,
          )
        }
    }
  }
  match pending_consent {
    Some(scope) =>
      @port.ToolDecision::ApproveAfterConsent(call~, consent_scope=scope)
    None => @port.ToolDecision::Approve(call~)
  }
}

///|
pub impl @port.PipelineHook for PluginSysHooksExtension with fn before_model(
  self : PluginSysHooksExtension,
  messages : Array[@kernel.Message],
) -> Array[@kernel.Message] raise @port.HookAbort {
  let matching = self.registry.matching_hooks(BeforeModel)
  if matching.is_empty() {
    return messages
  }
  let last_user_text = extract_last_user_text(messages)
  let msg_count = messages.length()
  let extras : Array[String] = []
  for hook in matching {
    match
      self.host.eval_before_model(hook.plugin_id, last_user_text, msg_count) {
      Ok(res) => {
        match res.abort_reason {
          Some(reason) if !reason.trim().is_empty() =>
            raise @port.HookAbort::Aborted(reason~)
          _ => ()
        }
        match res.append_ephemeral_context {
          Some(ctx_text) if !ctx_text.trim().is_empty() => extras.push(ctx_text)
          _ => ()
        }
      }
      Err(err) =>
        if hook.fail_closed {
          raise @port.HookAbort::Aborted(
            reason="plugin hook " + hook.plugin_id + " failed: " + err,
          )
        }
    }
  }
  if extras.is_empty() {
    return messages
  }
  let out = messages.copy()
  out.push(
    @kernel.Message::UserMessage(content=[
      @kernel.Content::Text(extras.join("\n\n")),
    ]),
  )
  out
}

///|
pub impl @port.PipelineHook for PluginSysHooksExtension with fn on_post_event(
  self : PluginSysHooksExtension,
  _scope : @types.EventScope?,
  stage : @port.HookStage,
) -> Unit noraise {
  let matching = self.registry.matching_hooks(OnPostEvent)
  if matching.is_empty() {
    return
  }
  let (stage_name, payload) = serialize_post_event(stage)
  for hook in matching {
    self.host.notify_post_event(hook.plugin_id, stage_name, payload)
  }
}

///|
pub impl @port.PipelineHook for PluginSysHooksExtension with fn on_turn_begin(
  self : PluginSysHooksExtension,
) -> Unit {
  let matching = self.registry.matching_hooks(OnTurnBegin)
  if matching.is_empty() {
    return
  }
  for hook in matching {
    self.host.notify_turn(hook.plugin_id, "begin")
  }
}

///|
pub impl @port.PipelineHook for PluginSysHooksExtension with fn on_turn_end(
  self : PluginSysHooksExtension,
) -> Unit {
  let matching = self.registry.matching_hooks(OnTurnEnd)
  if matching.is_empty() {
    return
  }
  for hook in matching {
    self.host.notify_turn(hook.plugin_id, "end")
  }
}

///|
pub impl @port.Extension for PluginSysHooksExtension with fn extension_id(
  _self : PluginSysHooksExtension,
) -> String {
  PLUGINSYS_HOOKS_EXT_ID
}

///|
pub impl @port.Extension for PluginSysHooksExtension with fn manifest(
  self : PluginSysHooksExtension,
) -> @port.ExtensionManifest {
  let m = @port.ExtensionManifest::default(id=PLUGINSYS_HOOKS_EXT_ID)
  { ..m, hooks: [self as &@port.PipelineHook], }
}

///|
pub extend PluginSysHooksExtension with @port.PipelineHook::{
  before_tool,
  before_model,
  on_post_event,
  on_turn_begin,
  on_turn_end,
}

///|
pub extend PluginSysHooksExtension with @port.Extension::{
  extension_id,
  manifest,
}
