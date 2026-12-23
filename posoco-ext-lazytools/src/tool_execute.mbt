///|
/// The `tool_execute` handler: re-enter the kernel child pipeline for one
/// deferred tool. The child keeps its own identity — schema validation, the
/// owner gate from `tool_call_owners`, the composed hook chain (permission,
/// plan, rewriting), budget/depth accounting, cancellation and
/// `ToolChildDeclared` attribution — so this gateway adds discovery, not a
/// second execution path.

///|
/// Look up `name` in this operation's deferred face. The kernel face is derived
/// from the same `tool_call_owners` declaration, so an absent name is either
/// unknown or owned by someone this gateway may not reach; both are answered
/// here with steering instead of a bare rejection reason.
fn LazyTools::find_in_live_face(
  _self : LazyTools,
  ctx : @posoco.ToolCallContext,
  name : String,
) -> @posoco.ToolDef? {
  for def in ctx.tools() {
    if def.name.to_string() == name {
      return Some(def)
    }
  }
  None
}

///|
fn required_fields_hint(schema : Json) -> String {
  match schema {
    Json::Object(fields) =>
      match fields.get("required") {
        Some(Json::Array(items)) => {
          let required : Array[String] = []
          for item in items {
            if item is Json::String(name) && name != "" {
              required.push(name)
            }
          }
          if required.is_empty() {
            ""
          } else {
            " Required fields: [" + required.join(", ") + "]."
          }
        }
        _ => ""
      }
    _ => ""
  }
}

///|
/// Translate a child `NotExecutedReason` into a model-actionable error string.
/// `tool_execute` itself already executed; forwarding a child's `NotExecuted`
/// outcome verbatim violates the host contract and aborts the turn.
fn explain_deferred_not_executed(
  tool : String,
  def : @posoco.ToolDef,
  reason : @posoco.NotExecutedReason,
) -> String {
  match reason {
    @posoco.NotExecutedReason::SchemaMismatch(json_path~, expected~, actual~) => {
      let req_hint = required_fields_hint(def.input_schema)
      "Deferred tool '\{tool}' was not executed: invalid arguments at \{json_path} (\{actual}; expected \{expected}).\{req_hint} Check the schema with tool_list and retry."
    }
    @posoco.NotExecutedReason::RejectedByHook(reason~) =>
      "Deferred tool '\{tool}' was not executed: rejected by policy hook (\{reason})."
    @posoco.NotExecutedReason::UnknownTool =>
      "Deferred tool '\{tool}' was not executed: unknown tool name. Use tool_list to discover available tools."
    @posoco.NotExecutedReason::NotOffered =>
      "Deferred tool '\{tool}' was not executed: tool is not currently offered."
    @posoco.NotExecutedReason::OwnerNotAllowed =>
      "Deferred tool '\{tool}' was not executed: caller is not permitted to invoke this tool's owner."
    @posoco.NotExecutedReason::InvocationLimit =>
      "Deferred tool '\{tool}' was not executed: nested tool invocation limit or depth exceeded."
    @posoco.NotExecutedReason::PolicyConflict =>
      "Deferred tool '\{tool}' was not executed: tool requires stronger isolation than the gateway scope allows."
    @posoco.NotExecutedReason::Revoked =>
      "Deferred tool '\{tool}' was not executed: tool capability was revoked before execution."
    @posoco.NotExecutedReason::SupersededByMessage =>
      "Deferred tool '\{tool}' was not executed: superseded by a newer user message."
  }
}

///|
async fn LazyTools::execute_deferred(
  self : LazyTools,
  ctx : @posoco.ToolCallContext,
  call : @posoco.ToolCall,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let args = arguments_object("tool_execute", call)
  let tool = required_string("tool_execute", args, "tool")
  let inner_args = optional_object("tool_execute", args, "arguments")
  let target_def = match self.find_in_live_face(ctx, tool) {
    Some(def) => def
    None =>
      return @posoco.ToolOutcome::ToolReportedError(
        content="Unknown deferred tool '\{tool}'. Use tool_list (optionally with a keyword) to discover the tools reachable in this operation.",
        structured=None,
      )
  }
  let result = ctx.invoke(tool, Json::object(inner_args))
  match result {
    @posoco.InvocationResult::Completed(
      @posoco.ToolOutcome::NotExecuted(reason~, ..),
    ) =>
      @posoco.ToolOutcome::ToolReportedError(
        content=explain_deferred_not_executed(tool, target_def, reason),
        structured=None,
      )
    @posoco.InvocationResult::Completed(outcome) => outcome
    // An ended invocation scope is not a child failure; the reason and
    // cancellation state travel to the model verbatim instead of being
    // reported as a clean miss.
    @posoco.InvocationResult::Interrupted(
      reason~,
      cancellation~,
      side_effects_possible~,
    ) =>
      @posoco.ToolOutcome::ToolReportedError(
        content="Deferred tool '\{tool}' did not run: \{reason} (cancellation=\{cancellation.to_string()}, side_effects_possible=\{side_effects_possible.to_string()})",
        structured=None,
      )
  }
}
