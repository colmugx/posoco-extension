///|
test "loop_jobs_ui_resource_draft projects semantic panel contract" {
  let jobs : Array[LoopJob] = [
    {
      id: "job-1",
      session_id: "sess-1",
      prompt: "check CI status",
      interval_ms: 300000L,
      next_due_at_ms: 600000L,
      status: "active",
      run_count: 2,
      failure_count: 0,
    },
  ]
  let draft = loop_jobs_ui_resource_draft(jobs, session_id="sess-1")
  assert_eq(draft.key, "loop_jobs")
  assert_eq(draft.kind.namespace_, "posoco_ext_loop")
  assert_eq(draft.kind.name, "jobs")
  assert_eq(draft.kind.schema_version, 1)
  assert_eq(draft.actions.length(), 3)
  match draft.body {
    @posoco.UiResourceBody::Custom(Json::Object(fields)) => {
      assert_eq(fields.get("surface"), Some(Json::string("panel")))
      assert_eq(fields.get("job_count"), Some(Json::number(1.0)))
      assert_eq(fields.get("active_count"), Some(Json::number(1.0)))
    }
    _ => fail("expected custom JSON body")
  }
}
