///|
test "board service CRUD, dependency cycle guard, and persistence" {
  let store = MemoryBoardStore::MemoryBoardStore()
  let mut clock = 100L
  let svc = BoardService::new(store=store as &BoardStore, now_ms=fn() {
    clock += 10L
    clock
  })
  let t1 = svc
    .create_task(
      CreateTaskInput::new(title="Design UiHost bridge", workspace="/scena"),
    )
    .unwrap()
  assert_eq(t1.id, "task-1")
  assert_eq(t1.status, TaskStatus::Backlog)
  let t2 = svc
    .create_task(
      CreateTaskInput::new(title="Wire Board UI", priority=TaskPriority::High, dependencies=[
        t1.id,
      ]),
    )
    .unwrap()
  assert_eq(t2.dependencies, [t1.id])
  // Cycle must be rejected.
  assert_true(
    svc.update_task(UpdateTaskInput::new(id=t1.id, dependencies=[t2.id]))
    is Err(_),
  )
  let moved = svc.transition_task(t1.id, to=TaskStatus::InProgress).unwrap()
  assert_eq(moved.status, TaskStatus::InProgress)
  // Only canonical Lean Kanban status names are accepted.
  assert_eq(TaskStatus::parse("backlog"), Some(TaskStatus::Backlog))
  assert_eq(TaskStatus::parse("todo"), Some(TaskStatus::Todo))
  assert_eq(TaskStatus::parse("in_progress"), Some(TaskStatus::InProgress))
  assert_eq(TaskStatus::parse("review"), Some(TaskStatus::Review))
  assert_eq(TaskStatus::parse("paused"), Some(TaskStatus::Paused))
  assert_eq(TaskStatus::parse("done"), Some(TaskStatus::Done))
  assert_eq(TaskStatus::parse("cancelled"), Some(TaskStatus::Cancelled))
  assert_eq(TaskStatus::parse("queued"), None)
  assert_eq(TaskStatus::parse("running"), None)
  assert_eq(TaskStatus::parse("blocked"), None)
  // Reload from store preserves tasks & revision.
  let reloaded = BoardService::new(store=store as &BoardStore)
  assert_eq(reloaded.snapshot().tasks.length(), 2)
  assert_eq(reloaded.snapshot().revision, 3L)
  assert_true(svc.delete_task(t1.id) is Ok(_))
  assert_eq(svc.snapshot().tasks[0].dependencies.length(), 0)
}

///|
async test "board extension publishes UiResource and handles bidirectional UiAction + agent tools" {
  let svc = BoardService::new()
  let board = BoardExtension::BoardExtension(service=svc)
  let agent = @posoco.Agent(
    exts=[
      @tk.tk_ext(id="model", model=Some(@tk.ScriptedModel([]))),
      board as &@posoco.Extension,
    ],
    config=@posoco.agent_config(),
    events=@posoco.EventSystem(),
  )
  let host = agent.ui_host()
  let baseline = host.snapshot().unwrap()
  assert_eq(baseline.resources.length(), 1)
  assert_eq(baseline.resources[0].resource.owner, BOARD_EXTENSION_ID)
  assert_eq(baseline.resources[0].resource.key, BOARD_RESOURCE_KEY)

  // User creates a task through Posoco UiHost dispatch.
  let create_req : @posoco.UiActionRequest = {
    resource: baseline.resources[0].resource,
    action: "task.create",
    expected_revision: baseline.resources[0].revision,
    request_id: "req-1",
    payload: Some(
      Json::object(
        Map::from_array([
          ("title", Json::string("Schedule weekly release")),
          ("priority", Json::string("high")),
        ]),
      ),
    ),
  }
  assert_true(host.dispatch(request=create_req) is Ok(_))
  assert_eq(svc.snapshot().tasks.length(), 1)
  assert_eq(svc.snapshot().tasks[0].title, "Schedule weekly release")

  // Agent transitions the task via board_transition tool and UI snapshot updates.
  let move_call = @tk.tk_tool_call_ctx(
    name="board_transition",
    arguments=Json::object(
      Map::from_array([
        ("id", Json::string("task-1")),
        ("status", Json::string("in_progress")),
      ]),
    ),
  )
  match board.execute(move_call) {
    @posoco.ToolOutcome::Success(..) => ()
    other => fail("expected Success, got \{repr(other)}")
  }
  assert_eq(svc.snapshot().tasks[0].status, TaskStatus::InProgress)
  let after = host.snapshot().unwrap()
  assert_true(after.resources[0].revision > baseline.resources[0].revision)
}

///|
async test "board_list searches by query, priority, full workspace path, and project basename" {
  let svc = BoardService::new()
  let board = BoardExtension::BoardExtension(service=svc)
  ignore(
    svc.create_task(
      CreateTaskInput::new(
        title="Fix OpenUI table wrapping",
        description="Support multi-line Chinese tables",
        priority=TaskPriority::High,
        workspace="/Users/dev/scena",
        assignee_id="cetas",
      ),
    ),
  )
  ignore(
    svc.create_task(
      CreateTaskInput::new(
        title="Audit grain pricing sheet",
        priority=TaskPriority::Low,
        workspace="/Users/dev/grainy",
      ),
    ),
  )
  assert_eq(svc.list_tasks(workspace="scena").length(), 1)
  assert_eq(svc.list_tasks(workspace="/Users/dev/scena/").length(), 1)
  assert_eq(svc.list_tasks(query="openui").length(), 1)
  assert_eq(svc.list_tasks(query="chinese").length(), 1)
  assert_eq(svc.list_tasks(priority=TaskPriority::Low).length(), 1)
  assert_eq(svc.list_tasks(workspace="grainy", query="openui").length(), 0)

  let call = @tk.tk_tool_call_ctx(
    name="board_list",
    arguments=Json::object(
      Map::from_array([
        ("project", Json::string("scena")),
        ("query", Json::string("wrapping")),
      ]),
    ),
  )
  match board.execute(call) {
    @posoco.ToolOutcome::Success(content~, ..) =>
      assert_true(content.contains("Fix OpenUI table wrapping"))
    other => fail("expected Success, got \{repr(other)}")
  }
}
