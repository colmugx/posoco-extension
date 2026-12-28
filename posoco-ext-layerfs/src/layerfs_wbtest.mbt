///|
priv struct FakeLayerFsBackend {
  unmounted : Array[String]
  delivered : Array[String]
  discarded : Array[String]
  rewound : Array[String]
  files : Map[String, String]
  heads : Map[String, String]
  mut seq : Int32
}

///|
fn FakeLayerFsBackend::new() -> FakeLayerFsBackend {
  {
    unmounted: [],
    delivered: [],
    discarded: [],
    rewound: [],
    files: Map::from_array([]),
    heads: Map::from_array([("main", "c0")]),
    seq: 0,
  }
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn branch_head(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
) -> Result[String, String] {
  match self.heads.get(branch) {
    Some(c) => Ok(c)
    None => Err("branch not found: " + branch)
  }
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn list_commits(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  _limit : Int32,
) -> Result[(Array[LayerFsCommitEntry], String), String] {
  match self.heads.get(branch) {
    Some(c) =>
      Ok(
        (
          [
            {
              commit_id: c,
              message: "head of " + branch,
              caller: "scena:test",
              created_at: "",
              parent: "",
            },
          ],
          "main",
        ),
      )
    None => Ok(([], ""))
  }
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn detailed_diff(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  target_ref : String,
  from_ref : String,
  _path : String,
) -> Result[LayerFsDetailedDiff, String] {
  Ok({
    ref_name: target_ref,
    from_ref,
    files_changed: 0,
    insertions: 0,
    deletions: 0,
    items: [],
    unified_patch: "",
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn workspace_changes(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  _branch : String,
) -> Result[Array[LayerFsWorkspaceChange], String] {
  Ok([])
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn fork_branch_at(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  commit_id : String,
  _caller : String,
) -> Result[String, String] {
  self.heads[branch] = commit_id
  Ok(commit_id)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn init_project(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  _project_ref : String,
  _folder : String,
) -> Result[String, String] {
  Ok("c0")
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn export_project(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  _project_ref : String,
  _branch : String,
  destination : String,
) -> Result[String, String] {
  Ok(destination)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn file_stat(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[LayerFsFileStat?, String] {
  let key = branch + ":" + vpath
  match self.files.get(key) {
    Some(content) =>
      Ok(
        Some({ kind: "file", size: content.length().to_int64(), mode: "0644", }),
      )
    None => {
      let prefix = if vpath == "/" { branch + ":/" } else { key + "/" }
      for k, _ in self.files {
        if k.has_prefix(prefix) {
          return Ok(Some({ kind: "dir", size: 0L, mode: "0755", }))
        }
      }
      Ok(None)
    }
  }
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn file_read(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[String, String] {
  match self.files.get(branch + ":" + vpath) {
    Some(c) => Ok(c)
    None => Err("not found: " + vpath)
  }
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn file_write(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  vpath : String,
  content : String,
  _message : String,
) -> Result[String, String] {
  self.seq += 1
  let commit = "c" + self.seq.to_string()
  self.files[branch + ":" + vpath] = content
  self.heads[branch] = commit
  Ok(commit)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn file_list(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[Array[LayerFsDirEntry], String] {
  let seen : Map[String, String] = Map::from_array([])
  let prefix = if vpath == "/" {
    branch + ":/"
  } else {
    branch + ":" + vpath + "/"
  }
  for k, _ in self.files {
    if k.has_prefix(prefix) {
      let rest = k[prefix.length():].to_owned()
      match rest.find("/") {
        Some(idx) => {
          let name = rest[:idx].to_owned()
          seen[name] = "dir"
        }
        None => if !rest.is_empty() { seen[rest] = "file" }
      }
    }
  }
  let out : Array[LayerFsDirEntry] = []
  for name, kind in seen {
    out.push({ name, kind, })
  }
  out.sort_by(fn(a, b) { a.name.compare(b.name) })
  Ok(out)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn file_rm(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[Unit, String] {
  self.files.remove(branch + ":" + vpath)
  Ok(())
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn file_mv(
  self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  from_vpath : String,
  to_vpath : String,
) -> Result[Unit, String] {
  match self.files.get(branch + ":" + from_vpath) {
    Some(c) => {
      self.files.remove(branch + ":" + from_vpath)
      self.files[branch + ":" + to_vpath] = c
      Ok(())
    }
    None => Err("not found: " + from_vpath)
  }
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn file_mkdir(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  _branch : String,
  _vpath : String,
) -> Result[Unit, String] {
  Ok(())
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn discover(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
) -> Result[LayerFsDiscoveryReport, String] {
  Ok({
    installed: true,
    resolved_binary: "/usr/local/bin/layerfs",
    version: "2.0.1",
    home_initialized: true,
    machines: [
      {
        name: "vm",
        platform: "apple-container",
        state: "ready",
        status: "ok",
        message: "",
      },
    ],
    stores: [{ name: "dev", engine: "sqlite", machine: "vm", }],
    sandboxes: [],
    projects: [{ name: "dev/scena", store: "dev", head_commit: "abc12345", }],
    warnings: [],
  })
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn create_store(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  name : String,
  _machine : String,
) -> Result[String, String] {
  Ok(name)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn create_sandbox(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  name : String,
  _machine : String,
) -> Result[String, String] {
  Ok(name)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn start_machine(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  machine : String,
) -> Result[String, String] {
  Ok(machine)
}

///|
impl LayerFsBackend for FakeLayerFsBackend with fn init_home(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
) -> Result[String, String] {
  Ok("initialized")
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
  assert_eq(ext.manifest().requires, [@posoco.Capability::Ui])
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

///|
test "LayerFS 2.0.1 defaults, refs, and identifier validation" {
  let def = LayerFsConfig::default()
  assert_eq(def.binary, "")
  assert_eq(def.machine, "")
  assert_eq(def.store, "")
  assert_eq(def.sandbox, "")
  assert_eq(def.base_branch, "main")

  let host_cfg = LayerFsConfig::default(project="web", store="dev", sandbox="")
  assert_eq(layerfs_project_ref(host_cfg), "dev/web")
  assert_eq(layerfs_workspace_ref(host_cfg, "work"), "host:work")

  let sb_cfg = LayerFsConfig::default(
    project="dev/web",
    store="ignored",
    sandbox="box",
  )
  assert_eq(layerfs_project_ref(sb_cfg), "dev/web")
  assert_eq(layerfs_workspace_ref(sb_cfg, "work"), "box:work")

  assert_true(validate_layerfs_identifier("dev_01.box") is Ok("dev_01.box"))
  assert_true(validate_layerfs_identifier("") is Err(_))
  assert_true(validate_layerfs_identifier("-bad") is Err(_))
  assert_true(validate_layerfs_identifier(".hidden") is Err(_))
  assert_true(validate_layerfs_identifier("a/b") is Err(_))
  assert_true(validate_layerfs_identifier("a:b") is Err(_))
  assert_true(validate_layerfs_identifier("has space") is Err(_))
  assert_true(validate_layerfs_identifier("a;rm") is Err(_))
}

///|
test "rail_page_ui_resource_draft declares rail_page surface and layers icon" {
  let draft = rail_page_ui_resource_draft({
    enabled: true,
    installed: true,
    version: "2.0.1",
    resolved_binary: "/usr/local/bin/layerfs",
    home_initialized: true,
    machine: "vm",
    store: "dev",
    sandbox: "",
    base_branch: "main",
    active_project: "dev/scena",
    active_branch: "s-1",
    machine_ready: true,
    store_ready: true,
    status_code: "connected",
    status_detail: "",
    machines: [],
    stores: [],
    sandboxes: [],
    projects: [{ name: "dev/scena", store: "dev", head_commit: "abc12345", }],
    workspaces: [],
    branches: [],
    checkpoints: [],
    call_log: [],
    orphan_count: 0,
  })
  assert_eq(draft.key, LAYERFS_RAIL_KEY)
  assert_eq(draft.title, Some("LayerFS"))
  match draft.body {
    @posoco.UiResourceBody::Custom(Json::Object(fields)) => {
      assert_eq(fields.get("surface"), Some(Json::string("rail_page")))
      assert_eq(fields.get("icon"), Some(Json::string("layers")))
      assert_eq(fields.get("badge_count"), Some(Json::number(0.0)))
    }
    _ => fail("expected Custom object body")
  }
}

///|
test "map_host_path_to_layerfs enforces workspace boundary strictly" {
  assert_eq(map_host_path_to_layerfs("/repo/app", "/repo/app"), Some("/"))
  assert_eq(
    map_host_path_to_layerfs("/repo/app/", "/repo/app/src/main.mbt"),
    Some("/src/main.mbt"),
  )
  assert_eq(map_host_path_to_layerfs("/repo/app", "."), Some("/"))
  assert_eq(
    map_host_path_to_layerfs("/repo/app", "./src/a.mbt"),
    Some("/src/a.mbt"),
  )
  assert_eq(map_host_path_to_layerfs("/repo/app", "../escape.txt"), None)
  assert_eq(map_host_path_to_layerfs("/repo/app", "/repo/app-other/x"), None)
  assert_eq(map_host_path_to_layerfs("/repo/app", "/tmp/outside.txt"), None)
}

///|
async test "LayerFsWorkspaceFs routes workspace IO to LayerFS and external paths to fallback" {
  let backend = FakeLayerFsBackend::new()
  let cfg = LayerFsConfig::default(
    caller="scena:t1",
    project="dev/app",
    store="dev",
  )
  let branch_ref : Ref[String] = { val: "s-t1", }
  let fallback = @workspace.NativeWorkspaceFs()
  let wfs = LayerFsWorkspaceFs::new(
    backend,
    cfg,
    workspace_root="/repo/app",
    branch_ref~,
    fallback=fallback as &@workspace.WorkspaceFs,
  )
  let fs = wfs as &@workspace.WorkspaceFs
  fs.write_file("/repo/app/src/hello.mbt", "fn hi() {}")
  assert_true(fs.exists("/repo/app/src/hello.mbt"))
  assert_eq(fs.read_file("/repo/app/src/hello.mbt"), "fn hi() {}")
  assert_eq(fs.readdir("/repo/app/src", include_hidden=false), ["hello.mbt"])
  let walked : Array[String] = []
  fs.walk("/repo/app", fn(dir, entries) {
    walked.push(dir + ":" + entries.join(","))
  })
  assert_eq(walked, ["/repo/app:src", "/repo/app/src:hello.mbt"])
  fs.rename("/repo/app/src/hello.mbt", "/repo/app/src/world.mbt", replace=true)
  assert_false(fs.exists("/repo/app/src/hello.mbt"))
  assert_true(fs.exists("/repo/app/src/world.mbt"))
  fs.remove("/repo/app/src/world.mbt")
  assert_false(fs.exists("/repo/app/src/world.mbt"))
}

///|
test "LayerFsShellWrapper builds persistent session mount with auto-commit" {
  let branch_ref : Ref[String] = { val: "s-t1", }
  let sb_cfg = LayerFsConfig::default(
    caller="scena:t1",
    project="dev/app",
    store="dev",
    sandbox="box",
  )
  let wrapper = LayerFsShellWrapper::new(
    sb_cfg,
    workspace_root="/repo/app",
    branch_ref~,
    resolved_binary="/usr/local/bin/layerfs",
  )
  let raw = @bash.ShellCommandSpec::for_sh(
    "moon test",
    cwd=Some("/repo/app/sub"),
  )
  match @bash.ShellCommandWrapper::wrap_command(wrapper, raw) {
    Ok(wrapped) => {
      assert_eq(wrapped.program, "/bin/sh")
      let script = wrapped.args[1]
      assert_true(script.contains("--sandbox 'box'"))
      assert_true(script.contains("--cwd 'sub'"))
      assert_true(script.contains("ws_ref='box:s-t1'"))
      assert_false(script.contains("-sh-"))
      assert_true(script.contains("workspace status \"$ws_ref\""))
      assert_true(script.contains("branch_moved"))
      assert_true(script.contains("workspace exec \"$ws_ref\" 'moon test'"))
      assert_true(script.contains("workspace commit \"$ws_ref\" -m \"bash\""))
      assert_false(script.contains("trap "))
      assert_true(script.contains("exit $rc"))
    }
    Err(err) => fail("unexpected wrap error: " + err)
  }

  let unbound_cfg = LayerFsConfig::default(caller="scena:t1")
  let bad = LayerFsShellWrapper::new(
    unbound_cfg,
    workspace_root="/repo/app",
    branch_ref~,
  )
  assert_true(@bash.ShellCommandWrapper::wrap_command(bad, raw) is Err(_))
}

///|
async test "LayerFsExtension time-machine ensures branch, checkpoints turns, forks and rewinds" {
  let backend = FakeLayerFsBackend::new()
  let store = MemoryLayerFsCheckpointStore::new()
  let branch_ref : Ref[String] = { val: "", }
  let cfg = LayerFsConfig::default(
    caller="scena:s1",
    project="dev/app",
    store="dev",
  )
  let ext = LayerFsExtension::new(
    backend,
    config=cfg,
    session_id="s1",
    checkpoint_store=Some(store as &LayerFsCheckpointStore),
    branch_ref=Some(branch_ref),
  )
  let b1 = ext.ensure_session_branch("s1").unwrap()
  assert_eq(b1, "s-s1")
  assert_eq(branch_ref.val, "s-s1")

  ignore(LayerFsBackend::file_write(backend, cfg, b1, "/a.txt", "v1", "t1"))
  let cp1 = ext.record_turn_checkpoint("s1", 1).unwrap()
  assert_eq(cp1.commit_id, "c1")

  ignore(LayerFsBackend::file_write(backend, cfg, b1, "/a.txt", "v2", "t2"))
  let cp2 = ext.record_turn_checkpoint("s1", 2).unwrap()
  assert_eq(cp2.commit_id, "c2")

  let forked_b = ext.fork_for_session("s1", "s2", 1).unwrap()
  assert_eq(forked_b, "s-s2")
  assert_eq(backend.heads.get("s-s2"), Some("c1"))
  assert_eq(LayerFsCheckpointStore::load_turn_commits(store, "s2").length(), 2) // baseline + turn 1

  let rewound_b = ext.rewind_for_session("s1", 2).unwrap()
  assert_eq(rewound_b, "r-1-s1")
  assert_eq(branch_ref.val, "r-1-s1")
  assert_eq(backend.heads.get("r-1-s1"), Some("c1"))
  assert_eq(LayerFsCheckpointStore::load_turn_commits(store, "s1").length(), 2) // baseline + turn 1
}

///|
test "looks_like_special_file_refusal matches LayerFS socket/FIFO error" {
  let real_err = "{\"error\":\"InvalidInput\",\"message\":\"adding posoco refused /Users/colmugx/My_Program/AI/posoco/.git/fsmonitor--daemon.ipc: a socket, FIFO or device file; Init takes regular files, directories and symbolic links\"}"
  assert_true(looks_like_special_file_refusal(real_err))
  assert_true(
    looks_like_special_file_refusal(
      "Init takes regular files, directories and symbolic links",
    ),
  )
  assert_false(looks_like_special_file_refusal("store not found"))
  assert_false(looks_like_special_file_refusal(""))
}

///|
async test "stage_folder_without_special_files skips sockets and fifos" {
  let src = "/tmp/posoco_lfs_stage_src_\{@async.now()}"
  let _ = @process.run(
    "rm",
    ["-rf", src],
    stdin=Empty,
    stdout=Collect,
    stderr=Collect,
    no_console_window=true,
  )
  @fs.mkdir(src, permission=0o755)
  @fs.mkdir(src + "/.git", permission=0o755)
  @fs.write_text(
    src + "/hello.txt",
    "hi\n",
    create_mode=CreateOrTruncate,
    permission=0o644,
  )
  @fs.write_text(
    src + "/.git/HEAD",
    "ref: refs/heads/main\n",
    create_mode=CreateOrTruncate,
    permission=0o644,
  )
  let _ = @process.run(
    "ln",
    ["-s", "hello.txt", src + "/link.txt"],
    stdin=Empty,
    stdout=Collect,
    stderr=Collect,
    no_console_window=true,
  )
  let fifo_proc = @process.run(
    "mkfifo",
    [src + "/pipe.fifo"],
    stdin=Empty,
    stdout=Collect,
    stderr=Collect,
    no_console_window=true,
  )
  assert_eq(fifo_proc.exit_code, 0)

  let staged = match stage_folder_without_special_files(src + "/", 15_000) {
    Ok(dir) => dir
    Err(err) => {
      cleanup_staging_dir(src)
      fail("staging failed: " + err)
    }
  }
  assert_true(@fs.exists(staged + "/hello.txt"))
  assert_true(@fs.exists(staged + "/.git/HEAD"))
  assert_true(@fs.exists(staged + "/link.txt"))
  assert_false(@fs.exists(staged + "/pipe.fifo"))
  // Source stays untouched
  assert_true(@fs.exists(src + "/pipe.fifo"))

  cleanup_staging_dir(staged)
  cleanup_staging_dir(src)
}

///|
async test "ensure_session_branch auto-heals stale persisted branch" {
  let backend = FakeLayerFsBackend::new()
  let store = MemoryLayerFsCheckpointStore::new()
  LayerFsCheckpointStore::save_session_branch(
    store, "s1", "scena/posoco", "r-1-stale-branch",
  )
  LayerFsCheckpointStore::save_turn_commit(
    store, "s1", 1, "r-1-stale-branch", "deadbeef", "turn 1",
  )
  let branch_ref : Ref[String] = { val: "", }
  let cfg = LayerFsConfig::default(
    caller="scena:s1",
    project="scena/posoco",
    store="scena",
  )
  let ext = LayerFsExtension::new(
    backend,
    config=cfg,
    session_id="s1",
    checkpoint_store=Some(store as &LayerFsCheckpointStore),
    branch_ref=Some(branch_ref),
  )
  let resolved = ext.ensure_session_branch("s1").unwrap()
  assert_eq(resolved, "s-s1")
  assert_eq(branch_ref.val, "s-s1")
  assert_eq(backend.heads.get("s-s1"), Some("c0"))
  assert_eq(
    LayerFsCheckpointStore::load_session_branch(store, "s1"),
    Some(("scena/posoco", "s-s1")),
  )
  let commits = LayerFsCheckpointStore::load_turn_commits(store, "s1")
  assert_eq(commits.length(), 1)
  assert_eq(commits[0].branch, "s-s1")
}

///|
test "looks_like_path_not_found distinguishes missing branch/project/store from missing file" {
  assert_true(
    looks_like_path_not_found(
      "{\"error\":\"NotFound\",\"message\":\"path /AGENTS.md not found\"}",
    ),
  )
  assert_true(looks_like_path_not_found("No such file or directory"))
  assert_false(
    looks_like_path_not_found(
      "{\"error\":\"NotFound\",\"message\":\"no Branch r-1-scena-1798101244933-1\"}",
    ),
  )
  assert_false(looks_like_path_not_found("Branch s-foo does not exist"))
  assert_false(looks_like_path_not_found("no Project scena/posoco"))
  assert_false(looks_like_path_not_found("no Store scena"))
}

///|
test "check_store_sandbox_compatibility flags non-host store with empty sandbox" {
  let machines : Array[LayerFsMachineInfo] = [
    {
      name: "macos-host",
      platform: "host",
      state: "ready",
      status: "ok",
      message: "",
    },
    {
      name: "vm",
      platform: "apple-container",
      state: "ready",
      status: "ok",
      message: "",
    },
  ]
  let vm_stores : Array[LayerFsStoreInfo] = [
    { name: "scena", engine: "sqlite", machine: "vm", },
  ]
  let host_stores : Array[LayerFsStoreInfo] = [
    { name: "local", engine: "sqlite", machine: "macos-host", },
  ]
  match check_store_sandbox_compatibility(machines, vm_stores, "scena", "") {
    Some(msg) => {
      assert_true(msg.contains("Sandbox"))
      assert_true(msg.contains("layerfs store move scena macos-host"))
    }
    None =>
      fail("expected incompatibility warning for vm store without sandbox")
  }
  assert_eq(
    check_store_sandbox_compatibility(machines, vm_stores, "scena", "box"),
    None,
  )
  assert_eq(
    check_store_sandbox_compatibility(machines, host_stores, "local", ""),
    None,
  )
}

///|
test "parse_diff_hunks reads CLI hunks into patch text and line counts" {
  let df : Map[String, Json] = Map::from_array([
    ("path", Json::string("/src/foo.mbt")),
    ("change", Json::string("modified")),
    (
      "hunks",
      Json::array([
        Json::object({
          "op": Json::string(" "),
          "text": Json::string("let x = 1"),
        }),
        Json::object({
          "op": Json::string("-"),
          "text": Json::string("let y = 2"),
        }),
        Json::object({
          "op": Json::string("+"),
          "text": Json::string("let y = 3"),
        }),
        Json::object({
          "op": Json::string("+"),
          "text": Json::string("let z = 4"),
        }),
      ]),
    ),
  ])
  let hunks = parse_diff_hunks(df)
  assert_eq(count_hunk_lines(hunks), (2, 1))
  assert_eq(
    render_diff_patch("/src/foo.mbt", hunks, "", false),
    "--- a/src/foo.mbt\n+++ b/src/foo.mbt\n@@\n let x = 1\n-let y = 2\n+let y = 3\n+let z = 4",
  )
}

///|
test "render_diff_patch names the reason when a file has no hunks" {
  assert_eq(
    render_diff_patch("/a.bin", [], "binary", false),
    "no text diff (binary)",
  )
  assert_eq(
    render_diff_patch("/big.txt", [], "", true),
    "diff too large to include",
  )
  assert_eq(render_diff_patch("/same.txt", [], "", false), "")
}
