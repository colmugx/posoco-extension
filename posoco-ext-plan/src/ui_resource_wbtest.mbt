///|
test "PlanMode::ui_resource_draft reflects planning and approval states" {
  let pm = PlanMode(session_name="sess-plan")
  let idle = pm.ui_resource_draft()
  assert_eq(idle.kind.namespace_, "posoco_ext_plan")
  assert_eq(idle.kind.name, "draft")
  assert_eq(idle.actions.length(), 0)

  pm.start()
  let planning = pm.ui_resource_draft()
  assert_eq(planning.actions.length(), 1)
  assert_eq(planning.actions[0].id, "exit")

  assert_true(pm.submit_plan("refactor-ui", "# Refactor\n- Step 1"))
  let ready = pm.ui_resource_draft()
  assert_eq(ready.title, Some("Plan: refactor-ui"))
  assert_eq(ready.actions.length(), 3)
  assert_eq(ready.actions[0].id, "approve")
  assert_eq(ready.actions[1].id, "revise")
  assert_eq(ready.actions[2].id, "dismiss")
  match ready.body {
    @posoco.UiResourceBody::Custom(Json::Object(fields)) => {
      assert_eq(fields.get("surface"), Some(Json::string("review_surface")))
      assert_eq(fields.get("status"), Some(Json::string("ready_for_approval")))
      assert_eq(fields.get("plan_name"), Some(Json::string("refactor-ui")))
    }
    _ => fail("expected custom JSON body")
  }
}
