///|
priv struct FakeLayerFsBackend {
  unmounted : Array[String]
  delivered : Array[String]
  discarded : Array[String]
  rewound : Array[String]
}

///|
fn FakeLayerFsBackend::new() -> FakeLayerFsBackend {
  { unmounted: [], delivered: [], discarded: [], rewound: [], }
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn doctor(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
) -> Result[LayerFsDoctorReport, String] {
  Ok({
    installed: true,
    version: "2.1.0",
    machine_ready: true,
    store_ready: true,
    host_repo_clean: true,
    warnings: [],
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn workspace_snapshot(
  _self : FakeLayerFsBackend,
  config : LayerFsConfig,
) -> Result[LayerFsWorkspaceSnapshot, String] {
  Ok({
    project: config.project,
    machine: config.machine,
    store: config.store,
    base_branch: config.base_branch,
    doctor: LayerFsDoctorReport::unknown(),
    workspaces: [
      {
        branch: "swarm/w1",
        workspace_path: "/tmp/lfs/w1",
        caller: config.caller + ":w1",
        mounted: true,
        dirty_files: 1,
        head_commit: "abc123",
      },
    ],
    orphan_count: 0,
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn fork_branch(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  parent_branch : String,
  agent_id : String,
  role : String,
  caller : String,
) -> Result[SwarmBranchRecord, String] {
  Ok({
    branch,
    parent_branch,
    agent_id,
    role,
    workspace_path: "/tmp/lfs/" + branch,
    caller,
    status: SwarmBranchStatus::Active,
    files_changed: 0,
    insertions: 0,
    deletions: 0,
    head_commit: "c1",
    summary: "",
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn list_branches(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
) -> Result[Array[SwarmBranchRecord], String] {
  Ok([])
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn commit_workspace(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  message : String,
  _caller : String,
) -> Result[TurnCheckpoint, String] {
  Ok({
    turn_index: 1,
    branch,
    commit_id: "cp-1",
    label: message,
    created_at_ms: 100L,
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
    insertions: 18,
    deletions: 4,
    patch_summary: "2 files changed",
    files: ["a.mbt", "b.mbt"],
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn exec_in_workspace(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  _branch : String,
  _program : String,
  args : Array[String],
  _caller : String,
) -> Result[LayerFsCliOutput, String] {
  if is_force_flag_blocked(args) {
    return Err("blocked --force")
  }
  Ok({ exit_code: 0, stdout: "ok", stderr: "", duration_ms: 12L, })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn deliver_branch(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  target_branch : String,
  _caller : String,
) -> Result[String, String] {
  self.delivered.push(branch + "->" + target_branch)
  Ok("delivered")
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn discard_branch(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  _caller : String,
) -> Result[Unit, String] {
  self.discarded.push(branch)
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
  self.rewound.push(branch + "@" + commit_id)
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
test "build_layerfs_argv enforces safety guardrails" {
  let cfg = LayerFsConfig::default(caller="scena:s1", project="demo")
  assert_true(
    build_layerfs_argv(cfg, "branch", "delete", ["--force", "x"]) is Err(_),
  )
  assert_true(
    build_layerfs_argv(cfg, "branch", "delete", ["-f", "x"]) is Err(_),
  )
  assert_true(
    build_layerfs_argv(cfg, "branch", "delete", ["--force=true"]) is Err(_),
  )
  assert_true(
    build_layerfs_argv(cfg, "store", "auth", ["--password", "pw"]) is Err(_),
  )
  assert_true(
    build_layerfs_argv(cfg, "store", "auth", ["--password=pw"]) is Err(_),
  )
  match build_layerfs_argv(cfg, "workspace", "status", ["--project", "demo"]) {
    Ok(argv) =>
      assert_eq(argv, [
        "workspace", "status", "--project", "demo", "--caller", "scena:s1", "--json",
      ])
    Err(err) => fail("unexpected error: " + err)
  }
}

///|
test "LayerFsExtension exposes single aggregated tool and zero resident bloat" {
  let ext = LayerFsExtension::new(FakeLayerFsBackend::new())
  assert_eq(ext.extension_id(), EXTENSION_ID)
  let tools = ext.list_tools()
  assert_eq(tools.length(), 1)
  assert_eq(tools[0].name.to_string(), "layerfs")
  assert_true(ext.manifest().requires.is_empty())
  assert_true(ext.manifest().prompt_contributors.is_empty())
  assert_eq(ext.commands()[0].id, "layerfs")
}

///|
async test "Destructive LayerFS actions fail closed without UiPort and succeed when approved" {
  let backend = FakeLayerFsBackend::new()
  let ext = LayerFsExtension::new(
    backend,
    config=LayerFsConfig::default(caller="scena:s1", project="demo"),
  )
  let payload = Some(Json::object({ "branch": Json::string("swarm/w1") }))
  assert_true(ext.apply_ui_action("branch.deliver", payload) is Err(_))
  assert_true(ext.apply_ui_action("branch.discard", payload) is Err(_))
  assert_true(
    ext.apply_ui_action(
      "turn.rewind",
      Some(Json::object({ "commit_id": Json::string("cp-1") })),
    )
    is Err(_),
  )
  assert_true(ext.apply_ui_action("orphans.cleanup", None) is Err(_))

  ext.set_confirm_override(Some(fn(_p) noraise { Ok(false) }))
  assert_true(ext.apply_ui_action("branch.deliver", payload) is Err(_))
  assert_eq(backend.delivered.length(), 0)

  ext.set_confirm_override(Some(fn(_p) noraise { Ok(true) }))
  assert_true(ext.apply_ui_action("branch.deliver", payload) is Ok(_))
  assert_eq(backend.delivered, ["swarm/w1->main"])
  assert_true(ext.apply_ui_action("branch.discard", payload) is Ok(_))
  assert_eq(backend.discarded, ["swarm/w1"])
  assert_true(
    ext.apply_ui_action(
      "turn.rewind",
      Some(Json::object({ "commit_id": Json::string("cp-1") })),
    )
    is Ok(_),
  )
  assert_eq(backend.rewound, ["main@cp-1"])
}

///|
async test "CommandPort /layerfs supports status, doctor, bind, and rejects unknown id" {
  let ext = LayerFsExtension::new(FakeLayerFsBackend::new())
  assert_true(
    ext.invoke("layerfs", Json::string("doctor"))
    is @posoco.CommandOutcome::Success(..),
  )
  assert_true(
    ext.invoke("layerfs", Json::string("bind my-proj"))
    is @posoco.CommandOutcome::Success(..),
  )
  assert_eq(ext.config().project, "my-proj")
  let bad = try {
    ignore(ext.invoke("nope", Json::null()))
    false
  } catch {
    @posoco.CommandError::NotFound(_) => true
    _ => false
  }
  assert_true(bad)
}
