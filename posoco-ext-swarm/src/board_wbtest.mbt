///|
/// Unit tests for pure persistent board routing, watchdogs, JSON round-trip,
/// `SwarmExtension` board lifecycle, and `posoco_ext_swarm:board@1` draft.

///|
priv struct RecordingSessionHost {
  spawned : Array[(String, String, Bool)]
  delivered : Array[(String, String, String)]
  cancelled : Array[String]
  retired : Array[String]
}

///|
fn RecordingSessionHost::new() -> RecordingSessionHost {
  { spawned: [], delivered: [], cancelled: [], retired: [], }
}

///|
impl SwarmSessionHost for RecordingSessionHost with fn spawn_member_session(
  self : RecordingSessionHost,
  swarm_id : String,
  member_name : String,
  _system_prompt : String,
  workspace : SwarmWorkspaceLease?,
  _model_hint : String?,
) -> Result[String, String] {
  let isolated = match workspace {
    Some(l) => !l.read_only
    None => false
  }
  self.spawned.push((swarm_id, member_name, isolated))
  Ok("sess-" + member_name)
}

///|
impl SwarmSessionHost for RecordingSessionHost with fn deliver_to_member(
  self : RecordingSessionHost,
  _swarm_id : String,
  mbr : SwarmMember,
  message : String,
  dedupe_key : String,
) -> Result[Unit, String] {
  self.delivered.push((mbr.name, dedupe_key, message))
  Ok(())
}

///|
impl SwarmSessionHost for RecordingSessionHost with fn cancel_member(
  self : RecordingSessionHost,
  _swarm_id : String,
  mbr : SwarmMember,
) -> Unit {
  self.cancelled.push(mbr.name)
}

///|
impl SwarmSessionHost for RecordingSessionHost with fn retire_member(
  self : RecordingSessionHost,
  _swarm_id : String,
  mbr : SwarmMember,
) -> Unit {
  self.retired.push(mbr.name)
}

///|
priv struct DummyLeaseProvider {
  released : Array[String]
}

///|
impl SwarmWorkspaceLeaseProvider for DummyLeaseProvider with fn provider_name(
  _self : DummyLeaseProvider,
) -> String {
  "dummy"
}

///|
impl SwarmWorkspaceLeaseProvider for DummyLeaseProvider with fn acquire(
  _self : DummyLeaseProvider,
  run_id : String,
  worker_id : String,
  read_only : Bool,
) -> Result[SwarmWorkspaceLease, String] {
  Ok({
    lease_id: run_id + "-" + worker_id,
    provider: if read_only {
      "shared_read_only"
    } else {
      "jj_workspace"
    },
    workspace_path: "/tmp/lease/" + worker_id,
    branch: if read_only {
      None
    } else {
      Some(worker_id)
    },
    read_only,
  })
}

///|
impl SwarmWorkspaceLeaseProvider for DummyLeaseProvider with fn deliver(
  _self : DummyLeaseProvider,
  lease : SwarmWorkspaceLease,
) -> Result[String, String] {
  Ok("delivered " + lease.lease_id)
}

///|
impl SwarmWorkspaceLeaseProvider for DummyLeaseProvider with fn release(
  self : DummyLeaseProvider,
  lease : SwarmWorkspaceLease,
) -> Result[Unit, String] {
  self.released.push(lease.lease_id)
  Ok(())
}

///|
priv struct NoopWorkerRunner {}

///|
impl SwarmWorkerRunner for NoopWorkerRunner with fn run_worker(
  _self : NoopWorkerRunner,
  _req : SwarmWorkerRequest,
) -> Result[SwarmWorkerOutput, String] {
  Ok({
    summary: "ok",
    structured: None,
    tokens_used: 0,
    duration_ms: 0L,
    passed_checks: None,
    diff: None,
    session_id: None,
  })
}

///|
impl SwarmWorkerRunner for NoopWorkerRunner with fn cancel_worker(
  _self : NoopWorkerRunner,
  _run_id : String,
  _worker_id : String,
) -> Unit {
  ()
}

///|
test "normalize_member_name, parse_mentions, and parse_refs handle edge cases" {
  assert_eq(normalize_member_name("  Alice_1 "), Ok("alice_1"))
  assert_true(normalize_member_name("coordinator") is Err(_))
  assert_true(normalize_member_name("all") is Err(_))
  assert_true(normalize_member_name("you") is Err(_))
  assert_true(normalize_member_name("-bad") is Err(_))
  assert_eq(
    parse_mentions("ping @alice, email foo@bar.com, @#perf, @all, @you #12 #4"),
    ["alice", "#perf", "all", "you"],
  )
  assert_eq(parse_refs("see #12 and #4, ignore foo#99"), [12, 4])
  assert_true(is_done_post("all tests green [DONE]"))
  assert_false(is_done_post("still working"))
}

///|
test "resolve_recipients handles direct, group, channel, all, and killed exclusions" {
  let state : SwarmBoardState = {
    ..SwarmBoardState::new("b-1", "coord-sid", title="Demo", now_ms=10L),
    channels: ["perf"],
    members: [
      {
        name: "coordinator",
        role: SwarmMemberRole::Coordinator,
        parent: "",
        group: "",
        session_id: "coord-sid",
        channels: [],
        state: SwarmMemberState::Working,
        done: false,
        brief_seq: 0,
        last_read_seq: 0,
        woke_at: 0,
        nudged_at: 0,
        answered_seq: 0,
        workspace: None,
      },
      {
        name: "ui-1",
        role: SwarmMemberRole::Worker,
        parent: "coordinator",
        group: "ui",
        session_id: "s-ui-1",
        channels: ["perf"],
        state: SwarmMemberState::Waiting,
        done: false,
        brief_seq: 0,
        last_read_seq: 0,
        woke_at: 0,
        nudged_at: 0,
        answered_seq: 0,
        workspace: None,
      },
      {
        name: "ui-2",
        role: SwarmMemberRole::Worker,
        parent: "ui-1",
        group: "ui",
        session_id: "s-ui-2",
        channels: [],
        state: SwarmMemberState::Killed,
        done: false,
        brief_seq: 0,
        last_read_seq: 0,
        woke_at: 0,
        nudged_at: 0,
        answered_seq: 0,
        workspace: None,
      },
      {
        name: "core",
        role: SwarmMemberRole::Worker,
        parent: "coordinator",
        group: "",
        session_id: "s-core",
        channels: ["perf"],
        state: SwarmMemberState::Waiting,
        done: false,
        brief_seq: 0,
        last_read_seq: 0,
        woke_at: 0,
        nudged_at: 0,
        answered_seq: 0,
        workspace: None,
      },
    ],
  }
  let (g_to, g_all) = resolve_recipients(state, "coordinator", "@ui check")
  assert_false(g_all)
  assert_eq(g_to, ["ui-1"])
  let (ch_to, _) = resolve_recipients(state, "core", "@#perf report")
  assert_eq(ch_to, ["ui-1"])
  let (all_to, is_all) = resolve_recipients(state, "coordinator", "@all sync")
  assert_true(is_all)
  assert_eq(all_to, ["ui-1", "core"])
  assert_true(may_manage(state, "coordinator", "ui-1"))
  assert_true(may_manage(state, "ui-1", "ui-2"))
  assert_false(may_manage(state, "core", "ui-1"))
}

///|
test "stall_tick and check_nudge_needed watchdogs trigger once per interval" {
  let base = SwarmBoardState::new(
    "b-2",
    "coord",
    title="Watchdog",
    now_ms=1000L,
  )
  let state : SwarmBoardState = {
    ..base,
    members: [
      base.members[0],
      {
        name: "alpha",
        role: SwarmMemberRole::Worker,
        parent: "coordinator",
        group: "",
        session_id: "s-alpha",
        channels: [],
        state: SwarmMemberState::Working,
        done: false,
        brief_seq: 1,
        last_read_seq: 1,
        woke_at: 1,
        nudged_at: 0,
        answered_seq: 0,
        workspace: None,
      },
    ],
  }
  let (_, none_yet) = stall_tick(state, 1000L + 60000L)
  assert_true(none_yet is None)
  let (stalled, stall_post) = stall_tick(state, 1000L + SWARM_STALL_QUIET_MS)
  assert_true(stall_post is Some(_))
  assert_eq(stalled.monitor.alert_count, 1)
  let (_, no_repeat) = stall_tick(stalled, 1000L + SWARM_STALL_QUIET_MS + 1000L)
  assert_true(no_repeat is None)

  let (nudged, nudge_msg) = check_nudge_needed(state, "alpha")
  assert_true(nudge_msg is Some(_))
  let (_, second_nudge) = check_nudge_needed(nudged, "alpha")
  assert_true(second_nudge is None)
}

///|
async test "SwarmExtension persistent board lifecycle, doorbells, JSON round-trip, and lease release" {
  let host = RecordingSessionHost::new()
  let leases : DummyLeaseProvider = { released: [], }
  let store = MemorySwarmStore::new()
  let ext = SwarmExtension::new(
    NoopWorkerRunner::{ } as &SwarmWorkerRunner,
    workspace_provider=leases as &SwarmWorkspaceLeaseProvider,
    store=store as &SwarmStore,
    session_id="coord-1",
  )
  ext.set_session_host(Some(host as &SwarmSessionHost))
  assert_true(ext.board_set_title("MyGO Migration") is Ok(_))
  assert_true(
    ext.board_add_member(
      name="events",
      brief="Audit event routing",
      channels=["ui"],
      isolated=true,
    )
    is Ok(_),
  )
  assert_eq(host.spawned.length(), 1)
  assert_eq(host.spawned[0].2, true)
  assert_eq(host.delivered.length(), 1)
  assert_eq(host.delivered[0].0, "events")

  assert_true(
    ext.board_post(from="events", text="@coordinator [done] events clean")
    is Ok(_),
  )
  let snap = ext.active_board().unwrap()
  assert_true(is_swarm_done(snap))
  assert_eq(compute_edges(snap).length(), 2)
  let restored = SwarmBoardState::from_json(snap.to_json())
  assert_eq(restored, Ok(snap))

  let draft = swarm_board_ui_resource_draft(snap, session_id="coord-1")
  assert_eq(draft.key, SWARM_BOARD_KEY)
  assert_eq(draft.title, Some("MyGO Migration"))

  assert_true(ext.board_end() is Ok(_))
  assert_true(leases.released.length() >= 1)
  assert_eq(host.retired, ["events"])
}
