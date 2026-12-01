///|
test "WorkflowExtension enforces Token Economy and CRUD + run lifecycle" {
  let now = Ref(1000L)
  let svc = WorkflowService::new(now_ms=fn() { now.val })
  let ext = WorkflowExtension(service=svc)
  let m = ext.manifest()
  assert_eq(m.prompt_contributors.length(), 0)
  assert_eq(m.tools.length(), 1)
  assert_eq(ext.list_tools()[0].name.to_string(), "workflow_manage")

  let triggered : Array[String] = []
  svc.set_run_handler(fn(wf_id, _sid) { triggered.push(wf_id) })

  let created = svc.apply_ui_action(
    "workflow.create",
    Some({
      "name": "Release Check",
      "description": "Verify build and summarize diff",
      "stages": [
        {
          "id": "scan",
          "title": "Scan repo",
          "kind": "script",
          "code": "ctx.call(\"glob\", {\"pattern\": \"*.mod\"})",
        },
        {
          "id": "review",
          "title": "Summarize",
          "kind": "agent",
          "prompt": "Summarize changes",
        },
        {
          "id": "gate",
          "title": "Approve release",
          "kind": "approval",
          "prompt": "Ship build?",
        },
      ],
    }),
  )
  guard created is Ok(Json::Object(obj)) else { fail("workflow.create failed") }
  let wf_id = match obj.get("id") {
    Some(Json::String(s)) => s
    _ => fail("missing id")
  }
  assert_eq(svc.snapshot().workflows.length(), 1)
  assert_eq(svc.snapshot().workflows[0].stages.length(), 3)

  assert_true(
    svc.apply_ui_action("workflow.run", Some({ "id": wf_id })) is Ok(_),
  )
  assert_eq(triggered, [wf_id])

  let run = match svc.begin_run(wf_id, "s-wf-1") {
    Ok(r) => r
    Err(e) => fail("begin_run failed: " + e)
  }
  assert_true(
    svc.update_stage_run(run.run_id, "scan", "done", "4 files", 210L) is Ok(_),
  )
  assert_true(svc.finish_run(run.run_id, "done", "All green") is Ok(_))
  assert_eq(svc.snapshot().workflows[0].last_status, "done")
  assert_eq(svc.snapshot().runs.length(), 1)

  // Save directly from a Bunraku script.
  let promoted = svc.apply_ui_action(
    "workflow.save_from_script",
    Some({ "name": "Dep Audit", "code": "ctx.stage(\"a\", \"Audit\")\n{}" }),
  )
  assert_true(promoted is Ok(_))
  assert_eq(svc.snapshot().workflows.length(), 2)
  assert_eq(svc.snapshot().workflows[1].source_origin, "bunraku")
}
