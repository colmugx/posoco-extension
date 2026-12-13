///|
/// Semantic Posoco `UiResourceDraft` (`posoco_ext_subagent:run@1`) projection
/// for `posoco-ext-subagent`. Hosts (TUI activity line, Scena desktop activity
/// card or sidebar) project active and completed child runs uniformly.

///|
pub fn SubagentTools::ui_resource_draft(
  self : SubagentTools,
) -> @posoco.UiResourceDraft {
  let mut running = 0
  let mut waiting_reply = 0
  let mut any_cancellable = false
  let children : Array[Json] = []
  for child_session, record in self.registry {
    let state_word = record_state_word(record.state)
    if state_word == "running" {
      running = running + 1
    } else if state_word == "waiting_reply" {
      waiting_reply = waiting_reply + 1
    }
    let cancellable = match self.live.get(child_session) {
      Some(entry) => !entry.exited && !entry.cancel_requested
      None => false
    }
    if cancellable {
      any_cancellable = true
    }
    children.push(
      Json::object(
        Map::from_array([
          ("child_session", Json::string(child_session)),
          ("kind", Json::string(record.kind)),
          ("parent_session", Json::string(record.session)),
          ("run_id", Json::string(record.run_id)),
          ("state", Json::string(state_word)),
          ("cancellable", Json::boolean(cancellable)),
        ]),
      ),
    )
  }
  let actions : Array[@posoco.UiActionSpec] = []
  if !children.is_empty() {
    actions.push({
      id: "inspect",
      label: "Inspect",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    })
  }
  if any_cancellable {
    actions.push({
      id: "cancel",
      label: "Cancel",
      payload: @posoco.UiActionPayloadKind::JsonPayload,
    })
  }
  let scope = match self.session {
    Some(sid) if !sid.is_empty() =>
      @posoco.UiResourceScope::SessionScope(id=sid)
    _ => @posoco.UiResourceScope::AgentScope
  }
  @posoco.UiResourceDraft::new(
    key="subagent_runs",
    kind=@posoco.UiResourceKind::custom(
      namespace_="posoco_ext_subagent",
      name="run",
      schema_version=1,
    ),
    scope~,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="Subagents",
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("activity")),
          ("total", Json::number(children.length().to_double())),
          ("running", Json::number(running.to_double())),
          ("waiting_reply", Json::number(waiting_reply.to_double())),
          ("children", Json::array(children)),
        ]),
      ),
    ),
    actions~,
  )
}
