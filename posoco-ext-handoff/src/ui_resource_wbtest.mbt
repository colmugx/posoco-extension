///|
test "handoff_ui_resource_draft projects semantic document contract" {
  let work : WorkSnapshot = {
    ..WorkSnapshot::empty(),
    objective: Some("Ship M1"),
    current_work: Some("Adding UiResourceDrafts"),
    next_action: Some("Verify test suite"),
  }
  let ws : WorkspaceSnapshot = {
    root: "/tmp/demo",
    branch: Some("main"),
    head: Some("abc123"),
    changes: [{ path: "README.md", status: "M", }],
  }
  let draft = handoff_ui_resource_draft(work, ws, session_id="sess-ho")
  assert_eq(draft.key, "handoff_doc")
  assert_eq(draft.kind.namespace_, "posoco_ext_handoff")
  assert_eq(draft.kind.name, "doc")
  assert_eq(draft.actions.length(), 3)
  match draft.body {
    @posoco.UiResourceBody::Custom(Json::Object(fields)) => {
      assert_eq(fields.get("surface"), Some(Json::string("document")))
      assert_eq(
        fields.get("document_path"),
        Some(Json::string("/tmp/demo/.handoff/HANDOFF.md")),
      )
      assert_eq(fields.get("changes_count"), Some(Json::number(1.0)))
    }
    _ => fail("expected custom JSON body")
  }
}
