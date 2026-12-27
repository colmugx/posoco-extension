///|
priv struct FakeLayerFsBackend {
  branches : Map[String, SwarmBranchRecord]
  mut next_commit : Int32
  mut next_exec_exit : Int32
  unmounted : Array[String]
}

///|
fn FakeLayerFsBackend::new() -> FakeLayerFsBackend {
  {
    branches: Map::from_array([]),
    next_commit: 1,
    next_exec_exit: 0,
    unmounted: [],
  }
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn doctor(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
) -> Result[LayerFsDoctorReport, String] {
  Ok({
    installed: true,
    version: "2.0.0",
    machine_ready: true,
    store_ready: true,
    host_repo_clean: true,
    warnings: [],
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn workspace_snapshot(
  self : FakeLayerFsBackend,
  config : LayerFsConfig,
) -> Result[LayerFsWorkspaceSnapshot, String] {
  let workspaces : Array[LayerFsWorkspaceEntry] = []
  self.branches.each(fn(_k, b) {
    workspaces.push({
      branch: b.branch,
      workspace_path: b.workspace_path,
      caller: b.caller,
      mounted: b.status == SwarmBranchStatus::Active,
      dirty_files: b.files_changed,
      head_commit: b.head_commit,
    })
  })
  Ok({
    project: config.project,
    machine: config.machine,
    store: config.store,
    base_branch: config.base_branch,
    doctor: {
      installed: true,
      version: "2.0.0",
      machine_ready: true,
      store_ready: true,
      host_repo_clean: true,
      warnings: [],
    },
    workspaces,
    orphan_count: 1,
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn fork_branch(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  parent_branch : String,
  agent_id : String,
  role : String,
  caller : String,
) -> Result[SwarmBranchRecord, String] {
  let rec : SwarmBranchRecord = {
    branch,
    parent_branch,
    agent_id,
    role,
    workspace_path: "/tmp/layerfs/ws/" + branch,
    caller,
    status: SwarmBranchStatus::Active,
    files_changed: 0,
    insertions: 0,
    deletions: 0,
    head_commit: "c0",
    summary: "",
  }
  self.branches[branch] = rec
  Ok(rec)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn list_branches(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
) -> Result[Array[SwarmBranchRecord], String] {
  let out : Array[SwarmBranchRecord] = []
  self.branches.each(fn(_k, v) { out.push(v) })
  Ok(out)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn commit_workspace(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  message : String,
  _caller : String,
) -> Result[TurnCheckpoint, String] {
  let id = "c" + self.next_commit.to_string()
  let turn = self.next_commit
  self.next_commit += 1
  match self.branches.get(branch) {
    Some(b) => self.branches[branch] = { ..b, head_commit: id }
    None => ()
  }
  Ok({
    turn_index: turn,
    branch,
    commit_id: id,
    label: message,
    created_at_ms: 1700000000000L,
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn diff_branch(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  base_branch : String,
) -> Result[LayerFsBranchDiff, String] {
  Ok({
    branch,
    base_branch,
    files_changed: 2,
    insertions: 42,
    deletions: 7,
    patch_summary: "Updated swarm coordinator and tests",
    files: ["src/swarm.mbt", "src/swarm_wbtest.mbt"],
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn exec_in_workspace(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  program : String,
  args : Array[String],
  _caller : String,
) -> Result[LayerFsCliOutput, String] {
  Ok({
    exit_code: self.next_exec_exit,
    stdout: "[\{branch}] " + program + " " + args.join(" "),
    stderr: if self.next_exec_exit == EXIT_CODE_OUTCOME_UNKNOWN {
      "rpc timeout after write"
    } else {
      ""
    },
    duration_ms: 12L,
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn deliver_branch(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  target_branch : String,
  _caller : String,
) -> Result[String, String] {
  match self.branches.get(branch) {
    Some(b) =>
      self.branches[branch] = { ..b, status: SwarmBranchStatus::Delivered }
    None => ()
  }
  Ok("Merged \{branch} into \{target_branch}")
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn discard_branch(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  _caller : String,
) -> Result[Unit, String] {
  match self.branches.get(branch) {
    Some(b) =>
      self.branches[branch] = { ..b, status: SwarmBranchStatus::Discarded }
    None => ()
  }
  Ok(())
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn rewind_to_checkpoint(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  commit_id : String,
  _caller : String,
) -> Result[Unit, String] {
  match self.branches.get(branch) {
    Some(b) => self.branches[branch] = { ..b, head_commit: commit_id }
    None => ()
  }
  Ok(())
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn unmount_workspace(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  _caller : String,
) -> Result[Unit, String] {
  self.unmounted.push(branch)
  Ok(())
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn cleanup_orphans(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  _caller_prefix : String,
) -> Result[Int32, String] {
  Ok(1)
}

///|
test "build_layerfs_argv enforces --caller, --json and blocks --force and --password" {
  let cfg = LayerFsConfig::default(caller="scena:s1:worker-a", project="scena")
  match build_layerfs_argv(cfg, "branch", "create", ["swarm/a"]) {
    Ok(argv) => {
      assert_eq(
        argv,
        [
          "branch", "create", "swarm/a", "--caller", "scena:s1:worker-a", "--json",
        ],
      )
    }
    Err(err) => fail("unexpected error: " + err)
  }
  assert_true(
    build_layerfs_argv(cfg, "branch", "publish", ["swarm/a", "--force"])
    is Err(_),
  )
  assert_true(
    build_layerfs_argv(cfg, "sandbox", "remove", ["sb-1", "-f"]) is Err(_),
  )
  assert_true(
    build_layerfs_argv(cfg, "store", "init", ["--password", "secret"]) is Err(_),
  )
}

///|
test "UiResourceDraft builders emit expected kinds, keys, and actions" {
  let ws_draft = workspace_ui_resource_draft(
    {
      project: "scena",
      machine: "macos-host",
      store: "default",
      base_branch: "main",
      doctor: {
        installed: true,
        version: "2.0.0",
        machine_ready: true,
        store_ready: true,
        host_repo_clean: true,
        warnings: [],
      },
      workspaces: [],
      orphan_count: 0,
    },
    session_id="sess-42",
  )
  assert_eq(ws_draft.key, LAYERFS_WORKSPACE_KEY)
  assert_eq(ws_draft.kind.namespace_, EXTENSION_ID)
  assert_eq(ws_draft.kind.name, "workspace")
  assert_eq(ws_draft.actions.length(), 4)
  assert_eq(ws_draft.actions[0].id, "doctor.run")

  let graph_draft = graph_ui_resource_draft(
    { project: "scena", base_branch: "main", branches: [], checkpoints: [] },
    session_id="sess-42",
  )
  assert_eq(graph_draft.key, LAYERFS_GRAPH_KEY)
  assert_eq(graph_draft.kind.name, "graph")
  assert_eq(graph_draft.actions.length(), 5)
  assert_eq(graph_draft.actions[1].id, "branch.deliver")

  let log_draft = call_log_ui_resource_draft([], session_id="sess-42")
  assert_eq(log_draft.key, LAYERFS_CALL_LOG_KEY)
  assert_eq(log_draft.kind.name, "call_log")
  assert_eq(log_draft.actions.length(), 1)
}

///|
test "LayerFsExtension advertises 9 tools and /layerfs command" {
  let backend = FakeLayerFsBackend::new()
  let ext = LayerFsExtension::new(
    backend,
    config=LayerFsConfig::default(project="scena"),
  )
  assert_eq(ext.extension_id(), EXTENSION_ID)
  let tools = ext.list_tools()
  assert_eq(tools.length(), 9)
  assert_eq(tools[0].name.to_string(), "layerfs_status")
  assert_eq(tools[1].name.to_string(), "layerfs_branch_fork")
  assert_eq(tools[8].name.to_string(), "layerfs_rewind")
  let cmds = ext.commands()
  assert_eq(cmds.length(), 1)
  assert_eq(cmds[0].id, "layerfs")
}

///|
async test "UiPort governance fails closed headless, respects decline, and delivers on approval" {
  let backend = FakeLayerFsBackend::new()
  let ext = LayerFsExtension::new(
    backend,
    config=LayerFsConfig::default(project="scena"),
  )
  // Fork branch via backend first
  ignore(
    backend.fork_branch(
      ext.config(),
      "swarm/alpha",
      "main",
      "worker-1",
      "coder",
      "scena:default:worker-1",
    ),
  )
  ignore(ext.refresh_state())

  // 1. Headless without UiPort -> fail closed on destructive deliver
  let headless_res = ext.apply_ui_action(
    "branch.deliver",
    Some(Json::object(Map::from_array([("branch", Json::string("swarm/alpha"))]))),
  )
  assert_true(headless_res is Err(_))

  // 2. User declines via UiPort -> blocked
  ext.confirm_override = Some(async fn(_prompt) { Ok(false) })
  let declined = ext.apply_ui_action(
    "branch.deliver",
    Some(Json::object(Map::from_array([("branch", Json::string("swarm/alpha"))]))),
  )
  assert_true(declined is Err(_))

  // 3. User approves via UiPort -> delivered and graph updated
  ext.confirm_override = Some(async fn(_prompt) { Ok(true) })
  let approved = ext.apply_ui_action(
    "branch.deliver",
    Some(Json::object(Map::from_array([("branch", Json::string("swarm/alpha"))]))),
  )
  assert_true(approved is Ok(_))
  match ext.branches.get("swarm/alpha") {
    Some(b) => assert_eq(b.status, SwarmBranchStatus::Delivered)
    None => fail("expected swarm/alpha branch record")
  }
}

///|
async test "CommandPort /layerfs supports bind, doctor, branch, checkpoint, and rewind" {
  let backend = FakeLayerFsBackend::new()
  let ext = LayerFsExtension::new(
    backend,
    config=LayerFsConfig::default(project=""),
  )
  ext.confirm_override = Some(async fn(_prompt) { Ok(true) })

  match
    ext.invoke(
      "layerfs",
      Json::object(
        Map::from_array([
          ("action", Json::string("bind")),
          ("target", Json::string("scena")),
        ]),
      ),
    ) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("scena"))
    other => fail("expected Success, got \{repr(other)}")
  }
  assert_eq(ext.config().project, "scena")

  match
    ext.invoke(
      "layerfs",
      Json::object(
        Map::from_array([
          ("action", Json::string("branch")),
          ("target", Json::string("swarm/ui")),
        ]),
      ),
    ) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("swarm/ui"))
    other => fail("expected Success, got \{repr(other)}")
  }

  match
    ext.invoke(
      "layerfs",
      Json::object(
        Map::from_array([
          ("action", Json::string("checkpoint")),
          ("target", Json::string("swarm/ui")),
          ("message", Json::string("turn-1")),
        ]),
      ),
    ) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("turn-1"))
    other => fail("expected Success, got \{repr(other)}")
  }
  assert_eq(ext.checkpoints.length(), 1)

  match
    ext.invoke(
      "layerfs",
      Json::object(
        Map::from_array([
          ("action", Json::string("rewind")),
          ("target", Json::string("c1")),
        ]),
      ),
    ) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("c1"))
    other => fail("expected Success, got \{repr(other)}")
  }
}
