///|
priv struct FakeWorkerRunner {
  tokens_per_worker : Int32
  duration_ms : Int64
  cancelled : Array[String]
}

///|
fn FakeWorkerRunner::new(
  tokens_per_worker~ : Int32 = 1200,
  duration_ms~ : Int64 = 50L,
) -> FakeWorkerRunner {
  { tokens_per_worker, duration_ms, cancelled: [] }
}

///|
impl SwarmWorkerRunner for FakeWorkerRunner with fn run_worker(
  self : FakeWorkerRunner,
  req : SwarmWorkerRequest,
) -> Result[SwarmWorkerOutput, String] {
  let diff : SwarmWorkerDiff? = if req.read_only {
    None
  } else {
    Some({
      files_changed: 2,
      insertions: 30,
      deletions: 5,
      summary: "Candidate patch for " + req.label,
    })
  }
  Ok({
    summary: "Completed " + req.label,
    structured: None,
    tokens_used: self.tokens_per_worker,
    duration_ms: self.duration_ms,
    passed_checks: Some(req.worker_id == "w2" || req.read_only),
    diff,
  })
}

///|
impl SwarmWorkerRunner for FakeWorkerRunner with fn cancel_worker(
  self : FakeWorkerRunner,
  _run_id : String,
  worker_id : String,
) -> Unit {
  self.cancelled.push(worker_id)
}

///|
priv struct FakeIsolatedWorkspaceProvider {
  acquired : Array[String]
  delivered : Array[String]
  released : Array[String]
}

///|
fn FakeIsolatedWorkspaceProvider::new() -> FakeIsolatedWorkspaceProvider {
  { acquired: [], delivered: [], released: [] }
}

///|
impl SwarmWorkspaceLeaseProvider for FakeIsolatedWorkspaceProvider with fn provider_name(
  _self : FakeIsolatedWorkspaceProvider,
) -> String {
  "fake_isolated"
}

///|
impl SwarmWorkspaceLeaseProvider for FakeIsolatedWorkspaceProvider with fn acquire(
  self : FakeIsolatedWorkspaceProvider,
  run_id : String,
  worker_id : String,
  read_only : Bool,
) -> Result[SwarmWorkspaceLease, String] {
  let id = run_id + ":" + worker_id
  self.acquired.push(id)
  Ok({
    lease_id: id,
    provider: "fake_isolated",
    workspace_path: "/tmp/swarm/" + run_id + "/" + worker_id,
    branch: Some("swarm/" + run_id + "/" + worker_id),
    read_only,
  })
}

///|
impl SwarmWorkspaceLeaseProvider for FakeIsolatedWorkspaceProvider with fn deliver(
  self : FakeIsolatedWorkspaceProvider,
  lease : SwarmWorkspaceLease,
) -> Result[String, String] {
  self.delivered.push(lease.lease_id)
  Ok("Delivered " + lease.lease_id)
}

///|
impl SwarmWorkspaceLeaseProvider for FakeIsolatedWorkspaceProvider with fn release(
  self : FakeIsolatedWorkspaceProvider,
  lease : SwarmWorkspaceLease,
) -> Result[Unit, String] {
  self.released.push(lease.lease_id)
  Ok(())
}

///|
test "SwarmExtension advertises 6 tools and /swarm command" {
  let runner = FakeWorkerRunner::new()
  let ext = SwarmExtension::new(runner)
  assert_eq(ext.extension_id(), EXTENSION_ID)
  let tools = ext.list_tools()
  assert_eq(tools.length(), 6)
  assert_eq(tools[0].name.to_string(), "swarm_run")
  assert_eq(tools[3].name.to_string(), "swarm_deliver")
  let cmds = ext.commands()
  assert_eq(cmds.length(), 1)
  assert_eq(cmds[0].id, "swarm")
}

///|
async test "ReviewPanel runs read-only without UiPort confirmation and tracks critical path" {
  let runner = FakeWorkerRunner::new(tokens_per_worker=500, duration_ms=40L)
  let ext = SwarmExtension::new(
    runner,
    budget=SwarmBudget::default(max_workers=8, max_concurrency=2),
  )
  let shards : Array[SwarmShardSpec] = [
    { shard_key: "sec", label: "security", prompt: "audit sec", model_hint: None, dimension: Some("security") },
    { shard_key: "perf", label: "performance", prompt: "audit perf", model_hint: None, dimension: Some("performance") },
    { shard_key: "arch", label: "architecture", prompt: "audit arch", model_hint: None, dimension: Some("architecture") },
  ]
  match ext.start_run("Audit PR #235", SwarmStrategy::ReviewPanel, shards) {
    Err(err) => fail("unexpected error: " + err)
    Ok(snap) => {
      assert_eq(snap.status, SwarmRunStatus::Completed)
      assert_eq(snap.isolation, SwarmIsolationMode::SharedReadOnly)
      assert_eq(snap.total_tokens, 1500)
      // 3 workers with max_concurrency=2 -> 2 waves * 40ms = 80ms critical path
      assert_eq(snap.critical_path_ms, 80L)
      assert_true(snap.reduced_summary.contains("3/3 succeeded"))
    }
  }
}

///|
async test "MapReduce enforces max_workers and trips token budget circuit breaker" {
  let runner = FakeWorkerRunner::new(tokens_per_worker=1000, duration_ms=10L)
  let ext = SwarmExtension::new(
    runner,
    budget=SwarmBudget::default(
      max_workers=2,
      max_concurrency=1,
      max_total_tokens=1500,
    ),
  )
  let too_many : Array[SwarmShardSpec] = [
    { shard_key: "a", label: "a", prompt: "a", model_hint: None, dimension: None },
    { shard_key: "b", label: "b", prompt: "b", model_hint: None, dimension: None },
    { shard_key: "c", label: "c", prompt: "c", model_hint: None, dimension: None },
  ]
  assert_true(
    ext.start_run("Too big", SwarmStrategy::MapReduce, too_many) is Err(_),
  )

  let ok_shards : Array[SwarmShardSpec] = [
    { shard_key: "a", label: "a", prompt: "a", model_hint: None, dimension: None },
    { shard_key: "b", label: "b", prompt: "b", model_hint: None, dimension: None },
  ]
  match ext.start_run("Token bound", SwarmStrategy::MapReduce, ok_shards) {
    Err(err) => fail("unexpected error: " + err)
    Ok(snap) => {
      // 2 workers * 1000 tokens = 2000 > 1500 -> budget error recorded
      assert_true(snap.error is Some(_))
    }
  }
}

///|
async test "BestOfN enforces UiPort pre-flight and settlement, delivers winner, and releases all leases" {
  let runner = FakeWorkerRunner::new()
  let ws = FakeIsolatedWorkspaceProvider::new()
  let ext = SwarmExtension::new(runner, workspace_provider=ws)
  let candidates : Array[SwarmShardSpec] = [
    { shard_key: "c1", label: "Approach A", prompt: "solve A", model_hint: None, dimension: None },
    { shard_key: "c2", label: "Approach B", prompt: "solve B", model_hint: None, dimension: None },
  ]

  // 1. Headless without UiPort -> fail closed
  assert_true(
    ext.start_run("Fix race", SwarmStrategy::BestOfN, candidates, write_mode=true)
    is Err(_),
  )

  // 2. User declines pre-flight -> blocked before acquiring any workspace
  ext.confirm_override = Some(async fn(_p) { Ok(false) })
  assert_true(
    ext.start_run("Fix race", SwarmStrategy::BestOfN, candidates, write_mode=true)
    is Err(_),
  )
  assert_eq(ws.acquired.length(), 0)

  // 3. User approves -> runs both on isolated leases, enters AwaitingSelection
  ext.confirm_override = Some(async fn(_p) { Ok(true) })
  let snap = match
    ext.start_run("Fix race", SwarmStrategy::BestOfN, candidates, write_mode=true) {
    Ok(s) => s
    Err(err) => fail("unexpected error: " + err)
  }
  assert_eq(snap.status, SwarmRunStatus::AwaitingSelection)
  assert_eq(ws.acquired.length(), 2)
  assert_eq(ws.released.length(), 0)

  // Verify UiResourceDraft exposes winner selection & delivery actions
  let draft = swarm_run_ui_resource_draft(snap, session_id="s1")
  assert_eq(draft.key, SWARM_ACTIVE_KEY)
  assert_eq(draft.kind.namespace_, EXTENSION_ID)
  assert_eq(draft.kind.name, "run")
  assert_eq(draft.actions.length(), 3)
  assert_eq(draft.actions[1].id, "swarm.deliver")

  // 4. Select w2 and deliver via UiHost bidirectional action
  assert_true(
    ext.apply_ui_action(
      "swarm.winner.select",
      Some(Json::object(Map::from_array([("worker_id", Json::string("w2"))]))),
    )
    is Ok(_),
  )
  assert_true(ext.apply_ui_action("swarm.deliver", None) is Ok(_))
  assert_eq(ws.delivered, [snap.run_id + ":w2"])
  assert_eq(ws.released.length(), 2)

  match ext.get_run(snap.run_id) {
    Some(done) => {
      assert_eq(done.status, SwarmRunStatus::Completed)
      assert_eq(done.workers[0].status, SwarmWorkerStatus::Discarded)
      assert_eq(done.workers[1].status, SwarmWorkerStatus::Selected)
    }
    None => fail("expected completed run snapshot")
  }
}

///|
async test "CommandPort /swarm runs review and reports status" {
  let runner = FakeWorkerRunner::new()
  let ext = SwarmExtension::new(runner)
  match
    ext.invoke(
      "swarm",
      Json::object(
        Map::from_array([
          ("action", Json::string("review")),
          ("target", Json::string("posoco-ext-swarm")),
        ]),
      ),
    ) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("4/4 succeeded"))
    other => fail("expected Success, got \{repr(other)}")
  }
  match
    ext.invoke(
      "swarm",
      Json::object(Map::from_array([("action", Json::string("status"))])),
    ) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("review_panel"))
    other => fail("expected Success, got \{repr(other)}")
  }
}
