///|
priv struct FakeWorkerRunner {
  tokens_per_worker : Int32
  duration_ms : Int64
  sleep_ms : Int32
  mut in_flight : Int32
  mut peak_in_flight : Int32
  cancelled : Array[String]
}

///|
fn FakeWorkerRunner::new(
  tokens_per_worker~ : Int32 = 1200,
  duration_ms~ : Int64 = 50L,
  sleep_ms~ : Int32 = 0,
) -> FakeWorkerRunner {
  {
    tokens_per_worker,
    duration_ms,
    sleep_ms,
    in_flight: 0,
    peak_in_flight: 0,
    cancelled: [],
  }
}

///|
impl SwarmWorkerRunner for FakeWorkerRunner with fn run_worker(
  self : FakeWorkerRunner,
  req : SwarmWorkerRequest,
) -> Result[SwarmWorkerOutput, String] {
  self.in_flight += 1
  if self.in_flight > self.peak_in_flight {
    self.peak_in_flight = self.in_flight
  }
  if self.sleep_ms > 0 {
    @async.sleep(self.sleep_ms)
  }
  self.in_flight -= 1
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
    session_id: Some("swarm-child-" + req.worker_id),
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
  { acquired: [], delivered: [], released: [], }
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
fn shard(key : String, label : String) -> SwarmShardSpec {
  {
    shard_key: key,
    label,
    prompt: "task " + label,
    model_hint: None,
    dimension: None,
  }
}

///|
test "SwarmExtension advertises single aggregated swarm tool and /swarm command" {
  let runner = FakeWorkerRunner::new()
  let ext = SwarmExtension::new(runner)
  assert_eq(ext.extension_id(), EXTENSION_ID)
  let tools = ext.list_tools()
  assert_eq(tools.length(), 1)
  assert_eq(tools[0].name.to_string(), "swarm")
  assert_true(ext.manifest().prompt_contributors.is_empty())
  assert_true(ext.manifest().requires.is_empty())
  let cmds = ext.commands()
  assert_eq(cmds.length(), 1)
  assert_eq(cmds[0].id, "swarm")
}

///|
async test "ReviewPanel runs truly concurrently under max_concurrency semaphore" {
  let runner = FakeWorkerRunner::new(
    tokens_per_worker=400,
    duration_ms=0L,
    sleep_ms=60,
  )
  let ext = SwarmExtension::new(
    runner,
    budget=SwarmBudget::default(max_workers=8, max_concurrency=2),
  )
  let shards = [
    shard("sec", "security"),
    shard("perf", "performance"),
    shard("arch", "architecture"),
    shard("test", "tests"),
  ]
  match ext.start_run("Audit PR #235", SwarmStrategy::ReviewPanel, shards) {
    Err(err) => fail("unexpected error: " + err)
    Ok(snap) => {
      assert_eq(snap.status, SwarmRunStatus::Completed)
      assert_eq(snap.isolation, SwarmIsolationMode::SharedReadOnly)
      assert_eq(snap.total_tokens, 1600)
      assert_eq(runner.peak_in_flight, 2)
      assert_true(snap.reduced_summary.contains("4/4 succeeded"))
      // 4 workers * 60ms with concurrency 2 should finish near 120ms (< 200ms).
      assert_true(snap.critical_path_ms < 200L)
      assert_eq(snap.workers[0].session_id, Some("swarm-child-w1"))
    }
  }
}

///|
async test "Cancelling a running Swarm stops workers and preserves Cancelled status" {
  let runner = FakeWorkerRunner::new(
    tokens_per_worker=100,
    duration_ms=0L,
    sleep_ms=80,
  )
  let ext = SwarmExtension::new(
    runner,
    budget=SwarmBudget::default(max_workers=4, max_concurrency=1),
  )
  let shards = [shard("a", "A"), shard("b", "B")]
  let outcome : Ref[Result[SwarmRunSnapshot, String]?] = Ref(None)
  @async.with_task_group(async fn(group) {
    group.spawn_bg(async fn() {
      outcome.val = Some(
        ext.start_run("Cancel me", SwarmStrategy::ReviewPanel, shards),
      )
    })
    @async.sleep(20)
    assert_true(ext.apply_ui_action("swarm.cancel", None) is Ok(_))
  })
  match outcome.val {
    Some(Ok(snap)) => {
      assert_eq(snap.status, SwarmRunStatus::Cancelled)
      assert_true(runner.cancelled.contains("w1"))
      for w in snap.workers {
        assert_true(w.status != SwarmWorkerStatus::Queued)
        assert_true(w.status != SwarmWorkerStatus::Running)
      }
    }
    _ => fail("expected Cancelled snapshot")
  }
}

///|
async test "MapReduce enforces max_workers and budget circuit breaker cancels remaining shards" {
  let runner = FakeWorkerRunner::new(tokens_per_worker=1000, duration_ms=10L)
  let ext = SwarmExtension::new(
    runner,
    budget=SwarmBudget::default(
      max_workers=2,
      max_concurrency=1,
      max_total_tokens=900,
    ),
  )
  let too_many = [shard("a", "a"), shard("b", "b"), shard("c", "c")]
  assert_true(
    ext.start_run("Too big", SwarmStrategy::MapReduce, too_many) is Err(_),
  )
  let ok_shards = [shard("a", "a"), shard("b", "b")]
  match ext.start_run("Token bound", SwarmStrategy::MapReduce, ok_shards) {
    Err(err) => fail("unexpected error: " + err)
    Ok(snap) => {
      assert_true(snap.error is Some(_))
      assert_eq(snap.workers[0].status, SwarmWorkerStatus::Succeeded)
      assert_eq(snap.workers[1].status, SwarmWorkerStatus::Cancelled)
    }
  }
}

///|
async test "MapReduce write_mode delivers all succeeded shards cleanly" {
  let runner = FakeWorkerRunner::new()
  let ws = FakeIsolatedWorkspaceProvider::new()
  let ext = SwarmExtension::new(runner, workspace_provider=ws)
  ext.set_confirm_override(Some(fn(_p) noraise { Ok(true) }))
  let shards = [
    shard("m1", "mod-a"),
    shard("m2", "mod-b"),
    shard("m3", "mod-c"),
  ]
  let snap = match
    ext.start_run(
      "Refactor 3 modules",
      SwarmStrategy::MapReduce,
      shards,
      write_mode=true,
    ) {
    Ok(s) => s
    Err(err) => fail("unexpected error: " + err)
  }
  assert_eq(snap.status, SwarmRunStatus::AwaitingSelection)
  assert_eq(ws.acquired.length(), 3)
  let draft = swarm_run_ui_resource_draft(snap, session_id="s-mr")
  assert_eq(draft.actions[0].label, "Deliver All")
  assert_true(ext.apply_ui_action("swarm.deliver", None) is Ok(_))
  assert_eq(ws.delivered.length(), 3)
  assert_eq(ws.released.length(), 3)
  match ext.get_run(snap.run_id) {
    Some(done) => {
      assert_eq(done.status, SwarmRunStatus::Completed)
      for w in done.workers {
        assert_eq(w.status, SwarmWorkerStatus::Selected)
      }
    }
    None => fail("expected completed snapshot")
  }
}

///|
async test "BestOfN enforces UiPort pre-flight and settlement, picks passed_checks winner" {
  let runner = FakeWorkerRunner::new()
  let ws = FakeIsolatedWorkspaceProvider::new()
  let store = MemorySwarmStore::new()
  let ext = SwarmExtension::new(
    runner,
    workspace_provider=ws,
    store~,
    session_id="s-bon",
  )
  let candidates = [shard("c1", "Approach A"), shard("c2", "Approach B")]

  assert_true(
    ext.start_run(
      "Fix race",
      SwarmStrategy::BestOfN,
      candidates,
      write_mode=true,
    )
    is Err(_),
  )
  ext.set_confirm_override(Some(fn(_p) noraise { Ok(false) }))
  assert_true(
    ext.start_run(
      "Fix race",
      SwarmStrategy::BestOfN,
      candidates,
      write_mode=true,
    )
    is Err(_),
  )
  assert_eq(ws.acquired.length(), 0)

  ext.set_confirm_override(Some(fn(_p) noraise { Ok(true) }))
  let snap = match
    ext.start_run(
      "Fix race",
      SwarmStrategy::BestOfN,
      candidates,
      write_mode=true,
    ) {
    Ok(s) => s
    Err(err) => fail("unexpected error: " + err)
  }
  assert_eq(snap.status, SwarmRunStatus::AwaitingSelection)
  assert_eq(snap.selected_worker_id, Some("w2"))
  assert_true(ext.apply_ui_action("swarm.deliver", None) is Ok(_))
  assert_eq(ws.delivered, [snap.run_id + ":w2"])
  assert_eq(ws.released.length(), 2)

  // Verify persistence round-trip via SwarmStore.
  let restored_ext = SwarmExtension::new(runner, store~, session_id="s-bon")
  match restored_ext.load_persisted("s-bon") {
    Some(r) => {
      assert_eq(r.run_id, snap.run_id)
      assert_eq(r.status, SwarmRunStatus::Completed)
      assert_eq(r.workers[0].status, SwarmWorkerStatus::Discarded)
      assert_eq(r.workers[1].status, SwarmWorkerStatus::Selected)
    }
    None => fail("expected persisted snapshot")
  }
}

///|
async test "CommandPort /swarm runs review and reports status" {
  let runner = FakeWorkerRunner::new()
  let ext = SwarmExtension::new(runner)
  match ext.invoke("swarm", Json::string("review posoco-ext-swarm")) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("4/4 succeeded"))
    other => fail("expected Success, got \{repr(other)}")
  }
  match ext.invoke("swarm", Json::string("status")) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("review_panel"))
    other => fail("expected Success, got \{repr(other)}")
  }
  assert_true(
    ext.invoke("swarm", Json::string("clear"))
    is @posoco.CommandOutcome::Success(..),
  )
  assert_true(ext.active_run() is None)
}
