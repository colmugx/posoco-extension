///|
test "SubagentTools::ui_resource_draft projects child registry contract" {
  let tools = test_tools(composer=FakeComposer(response_text="ok"))
  tools.session = Some("parent-sess")
  let rec = BackgroundRecord(kind="research", session="parent-sess")
  rec.run_id = "run-1"
  tools.registry["child-1"] = rec
  let draft = tools.ui_resource_draft()
  assert_eq(draft.key, "subagent_runs")
  assert_eq(draft.kind.namespace_, "posoco_ext_subagent")
  assert_eq(draft.kind.name, "run")
  assert_eq(draft.actions.length(), 1)
  assert_eq(draft.actions[0].id, "inspect")
  match draft.body {
    @posoco.UiResourceBody::Custom(Json::Object(fields)) => {
      assert_eq(fields.get("surface"), Some(Json::string("activity")))
      assert_eq(fields.get("total"), Some(Json::number(1.0)))
      assert_eq(fields.get("running"), Some(Json::number(1.0)))
    }
    _ => fail("expected custom JSON body")
  }
}
