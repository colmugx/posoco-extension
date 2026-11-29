///|
test "routine service CRUD, coalesce next_run, and event matching" {
  let clock = Ref(1_700_000_000_000L)
  let svc = RoutineService::new(now_ms=fn() { clock.val })
  let r = svc
    .create_routine(
      CreateRoutineInput::new(
        name="Morning Briefing",
        instruction="Summarize active board tasks",
        trigger=Interval(every_minutes=30),
      ),
    )
    .unwrap()
  assert_eq(r.id, "routine-1")
  assert_true(r.next_run_at_ms is Some(_))

  // Sleep 3 hours (6 missed intervals) -> claim_due_routines coalesces to 1 run
  // and advances next_run strictly beyond now_ms.
  let wake = clock.val + 10_800_000L
  let due = svc.claim_due_routines(wake)
  assert_eq(due.length(), 1)
  match due[0].next_run_at_ms {
    Some(next_ts) => assert_true(next_ts > wake)
    None => fail("expected next_run_at_ms after coalesce")
  }

  // Event trigger matches case-insensitively.
  ignore(
    svc
      .create_routine(
        CreateRoutineInput::new(
          name="Review on Done",
          instruction="Run review",
          trigger=Event(event_kind="board.task.done"),
        ),
      )
      .unwrap(),
  )
  assert_eq(svc.matching_event_routines("board.task.done").length(), 1)

  // Run lifecycle records history.
  let run = svc.begin_run(r.id, "routine-sess-1").unwrap()
  assert_eq(svc.get_routine(r.id).unwrap().last_status, "running")
  svc.finish_run(run.run_id, "ok", "3 tasks reviewed").unwrap()
  assert_eq(svc.get_routine(r.id).unwrap().last_status, "ok")
  assert_eq(svc.snapshot().runs.length(), 1)
}

///|
test "routine ui action roundtrip and run_now callback" {
  let ran : Array[String] = []
  let svc = RoutineService::new(now_ms=fn() { 1000L })
  svc.set_run_handler(fn(id) { ran.push(id) })
  svc
    .apply_ui_action(
      "routine.create",
      Some(
        Json::object(
          Map::from_array([
            ("name", Json::string("Check inbox")),
            ("instruction", Json::string("Check pending items")),
            (
              "trigger",
              Json::object(
                Map::from_array([
                  ("kind", Json::string("daily")),
                  ("hour", Json::number(9.0)),
                  ("minute", Json::number(30.0)),
                ]),
              ),
            ),
          ]),
        ),
      ),
    )
    .unwrap()
  assert_eq(svc.snapshot().routines.length(), 1)
  svc
    .apply_ui_action(
      "routine.run_now",
      Some(Json::object(Map::from_array([("id", Json::string("routine-1"))]))),
    )
    .unwrap()
  assert_eq(ran, ["routine-1"])
}
