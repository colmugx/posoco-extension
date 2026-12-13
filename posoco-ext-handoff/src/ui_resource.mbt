///|
/// Semantic Posoco `UiResourceDraft` (`posoco_ext_handoff:doc@1`) projection for
/// `posoco-ext-handoff`. Hosts can render this as a TUI summary card or a
/// docked/pop-out document surface in desktop hosts.

///|
pub fn handoff_ui_resource_draft(
  work : WorkSnapshot,
  workspace : WorkspaceSnapshot,
  document_path~ : String = "",
  session_id~ : String = "",
) -> @posoco.UiResourceDraft {
  let markdown = render_handoff_document(work, workspace)
  let resolved_path = if document_path.is_empty() && !workspace.root.is_empty() {
    handoff_dir(workspace.root) + "/HANDOFF.md"
  } else {
    document_path
  }
  let scope = if session_id.is_empty() {
    @posoco.UiResourceScope::AgentScope
  } else {
    @posoco.UiResourceScope::SessionScope(id=session_id)
  }
  let actions : Array[@posoco.UiActionSpec] = [
    {
      id: "open",
      label: "Open Document",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
    {
      id: "copy",
      label: "Copy Markdown",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
    {
      id: "continue",
      label: "Continue Work",
      payload: @posoco.UiActionPayloadKind::NoPayload,
    },
  ]
  @posoco.UiResourceDraft::new(
    key="handoff_doc",
    kind=@posoco.UiResourceKind::custom(
      namespace_="posoco_ext_handoff",
      name="doc",
      schema_version=1,
    ),
    scope~,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="Handoff",
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("document")),
          ("document_path", Json::string(resolved_path)),
          ("markdown", Json::string(markdown)),
          ("objective", Json::string(work.objective.unwrap_or(""))),
          ("current_work", Json::string(work.current_work.unwrap_or(""))),
          ("next_action", Json::string(work.next_action.unwrap_or(""))),
          ("root", Json::string(workspace.root)),
          ("branch", Json::string(workspace.branch.unwrap_or(""))),
          (
            "changes_count",
            Json::number(workspace.changes.length().to_double()),
          ),
        ]),
      ),
    ),
    actions~,
  )
}
