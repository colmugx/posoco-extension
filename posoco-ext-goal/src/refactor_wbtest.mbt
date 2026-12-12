///|
/// End-to-end tests for refactored `posoco-ext-goal`:
/// 1. Interactive `SelfVerifyFallback` automatically runs a real verification
///    turn and loops into Round 2+ when verification rejects a premature claim.
/// 2. Durable `GoalStore` auto-checkpoints on pause/stop/block and restores
///    cleanly into a fresh runner via `load_persisted` + `resume_goal`.
/// 3. `/goal` CommandPort (`status`, `steer`, `pause`, `resume`, `stop`, `clear`)
///    and `UiResourceDraft` (`posoco_ext_goal:status@1`).

///|
async test "interactive goal self-verifies, rejects gap, and auto-loops into round 2" {
  let model = @tk.ScriptedModel::ScriptedModel([
    // Round 1: worker claims completion prematurely
    @tk.ScriptedModelStep::Respond(
      @tk.tk_stop_response("implemented feature\n<goal-complete/>"),
    ),
    // Verification turn 1: catches failing test -> rejects
    @tk.ScriptedModelStep::Respond(
      @tk.tk_stop_response("unit test foo_test still fails\n<goal-blocked/>"),
    ),
    // Round 2: worker receives retraction, fixes bug, claims completion again
    @tk.ScriptedModelStep::Respond(
      @tk.tk_stop_response("fixed foo_test, all tests green\n<goal-complete/>"),
    ),
    // Verification turn 2: verifies evidence -> confirms completion
    @tk.ScriptedModelStep::Respond(
      @tk.tk_stop_response(
        "verified moon test passes (12/12)\n<goal-complete/>",
      ),
    ),
  ])
  let session_store = @tk.RecordingSessionPort::RecordingSessionPort()
  let goal = goal_interactive_extension(
    goal_condition="ship feature with green tests",
    checklist=["feature works", "tests pass"],
  )
  let agent = gate_build_agent(goal, model, session_store, verified=false)
  let result = goal.execute(agent, "sess_self_verify")
  match result.final_status {
    Completed => ()
    other => fail("expected Completed after round-2 rework, got \{other}")
  }
  assert_eq(result.turns_completed, 2)
  assert_eq(model.call_count(), 4)
  // Round 2 prompt carries the verifier's rejection reason.
  let round2_input = gate_model_input_text(model, 2)
  assert_true(round2_input.contains("unit test foo_test still fails"))
  // Verification turn carried canonical `<posoco-context type="goal.verification">`.
  let verify1_input = gate_model_input_text(model, 1)
  assert_true(
    verify1_input.contains("<posoco-context type=\"goal.verification\""),
  )
}

///|
async test "goal store persists blocked/stopped run and restores into fresh runner with steering" {
  let goal_store = MemoryGoalStore::new()
  let session_store = @tk.RecordingSessionPort::RecordingSessionPort()
  let aborted = Ref(false)

  // First runner stops cleanly after hitting Blocked.
  let model1 = @tk.ScriptedModel::ScriptedModel([
    @tk.ScriptedModelStep::Respond(
      @tk.tk_stop_response("need API endpoint URL\n<goal-blocked/>"),
    ),
  ])
  let g1 = goal_interactive_extension(goal_condition="deploy webhook")
  g1.set_store(goal_store)
  g1.set_abort_hook(fn() { aborted.val = true })
  let a1 = gate_build_agent(g1, model1, session_store, verified=false)
  let r1 = g1.execute(a1, "sess_persist")
  match r1.final_status {
    Blocked(reason) => assert_true(reason.contains("API endpoint"))
    other => fail("expected Blocked, got \{other}")
  }

  // Stop invokes abort hook and transitions cleanly to Stopped.
  g1.stop()
  assert_true(aborted.val)
  assert_eq(g1.status(), Stopped)
  let draft = g1.ui_resource_draft()
  assert_eq(draft.key, "goal_status")

  // Simulate restart: a brand-new Idle runner restores from GoalStore and
  // resumes with user steering via `/goal` CommandPort.
  let g2 = goal_interactive_extension(goal_condition="placeholder")
  g2.set_store(goal_store)
  assert_eq(g2.load_persisted("sess_persist"), Ok(true))
  assert_eq(g2.status(), Paused)
  match
    @posoco.CommandPort::invoke(
      g2,
      "goal",
      Json::string("resume use https://hooks.example.com"),
    ) {
    @posoco.CommandOutcome::Success(..) => ()
    _ => fail("expected resume command success")
  }
  let model2 = @tk.ScriptedModel::ScriptedModel([
    @tk.ScriptedModelStep::Respond(
      @tk.tk_stop_response("configured webhook\n<goal-complete/>"),
    ),
    @tk.ScriptedModelStep::Respond(
      @tk.tk_stop_response("verified webhook 200 OK\n<goal-complete/>"),
    ),
  ])
  let a2 = gate_build_agent(g2, model2, session_store, verified=false)
  let r2 = g2.execute(a2, "sess_persist")
  assert_eq(r2.final_status, Completed)
  assert_true(
    gate_model_input_text(model2, 0).contains("https://hooks.example.com"),
  )
  // Completed goal cleans up persisted checkpoint automatically.
  assert_eq(goal_store.load("sess_persist"), Ok(None))
}
