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
impl LayerFsBackend for FakeLayerFsBackend with fn export_project_at(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  _project_ref : String,
  _branch : String,
  _commit_id : String,
  _vpath : String,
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
impl LayerFsBackend for FakeLayerFsBackend with fn merge_branch(
  _self : FakeLayerFsBackend,
  _config : LayerFsConfig,
  branch : String,
  from_branch : String,
  _message : String,
  _caller : String,
) -> Result[LayerFsMergeResult, String] {
  Ok({
    ok: true,
    commit_id: "merge-1",
    fast_forward: false,
    unchanged: false,
    conflicts: [],
    message: "Merged '\{from_branch}' into '\{branch}'",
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
) -> Result[String, String] {
  self.rewound.push(branch + "@" + commit_id)
  Ok(branch + ".r1")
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
    run_in_layerfs: true,
    installed: true,
    version: "2.0.1",
    resolved_binary: "/usr/local/bin/layerfs",
    home_initialized: true,
    machine: "vm",
    store: "dev",
    sandbox: "",
    base_branch: "main",
    active_project: "dev/scena",
    selected_project: "dev/scena",
    source_folder: "/repo/scena",
    active_branch: "s-1",
    machine_ready: true,
    store_ready: true,
    status_code: "connected",
    status_detail: "",
    last_refreshed_ms: 1234L,
    project_bindings: Map::from_array([("/repo/scena", "dev/scena")]),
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
      assert_true(script.contains("workspace changes \"$ws_ref\""))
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

///|
test "sync_back ignores VCS and build artifacts and rejects path traversal" {
  assert_true(is_sync_back_ignored("/.git/index"))
  assert_true(is_sync_back_ignored("/_build/native/debug/a.o"))
  assert_true(is_sync_back_ignored("/external/ears/_build/.moon_db"))
  assert_true(is_sync_back_ignored("/web/node_modules/pkg/index.js"))
  assert_true(is_sync_back_ignored("/rust/target/debug/app"))
  assert_true(is_sync_back_ignored("/py/__pycache__/a.pyc"))
  assert_true(is_sync_back_ignored("/.mooncakes/foo"))
  assert_true(is_sync_back_ignored("/src/.DS_Store"))
  assert_false(is_sync_back_ignored("/src/main.mbt"))
  assert_false(is_sync_back_ignored("/README.md"))

  assert_eq(validate_sync_rel_path("/src/a.mbt"), Some("src/a.mbt"))
  assert_eq(validate_sync_rel_path("../etc/passwd"), None)
  assert_eq(validate_sync_rel_path("/src/../../escape"), None)
  assert_eq(validate_sync_rel_path("/"), None)
}

///|
test "LayerFsExtension embedded skill descriptor exposes layerfs skill" {
  let d = LayerFsExtension::embedded_descriptor()
  assert_eq(d.name, "layerfs")
  assert_false(d.user_invoked_only)
  assert_eq(LayerFsExtension::embedded_descriptors().length(), 1)
}

///|
async test "LayerFsControlPlane selects projects independently and probes cleanly" {
  let cp = LayerFsControlPlane::new(FakeLayerFsBackend::new())
  let cfg = LayerFsConfig::default(caller="scena:", store="dev")
  cp.probe(cfg, "")
  assert_eq(cp.status_code, "connected")
  assert_eq(cp.effective_project("", "dev"), "dev/scena")
  cp.select_project("other/proj")
  // Fallback when selected project is not in discovered list:
  assert_eq(cp.effective_project("dev/scena", "dev"), "dev/scena")
  cp.projects.push({ name: "other/proj", store: "other", head_commit: "xyz", })
  assert_eq(cp.effective_project("dev/scena", "dev"), "other/proj")
}

///|
priv struct SyncBackFakeBackend {
  inner : FakeLayerFsBackend
  diff_items : Array[LayerFsDiffItem]
  export_files : Map[String, String]
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn branch_head(
  self,
  c,
  b,
) {
  LayerFsBackend::branch_head(self.inner, c, b)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn fork_branch_at(
  self,
  c,
  b,
  cid,
  caller,
) {
  LayerFsBackend::fork_branch_at(self.inner, c, b, cid, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn init_project(
  self,
  c,
  p,
  f,
) {
  LayerFsBackend::init_project(self.inner, c, p, f)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn export_project(
  self,
  _c,
  _p,
  _b,
  dest,
) {
  @fs.mkdir(dest, permission=0o755) catch {
    err => return Err(err.to_string())
  }
  for rel, content in self.export_files {
    let full = dest + "/" + rel
    let parent = host_parent_dir(full)
    ignore(
      @process.run(
        "mkdir",
        ["-p", parent],
        stdin=Empty,
        stdout=Collect,
        stderr=Collect,
        no_console_window=true,
      ) catch {
        _ => return Err("mkdir failed")
      },
    )
    @fs.write_text(
      full,
      content,
      create_mode=CreateOrTruncate,
      permission=0o644,
    ) catch {
      err => return Err(err.to_string())
    }
  }
  Ok(dest)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn export_project_at(
  self,
  c,
  p,
  b,
  _cid,
  _vpath,
  dest,
) {
  LayerFsBackend::export_project(self, c, p, b, dest)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn file_stat(self, c, b, p) {
  LayerFsBackend::file_stat(self.inner, c, b, p)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn file_read(self, c, b, p) {
  LayerFsBackend::file_read(self.inner, c, b, p)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn file_write(
  self,
  c,
  b,
  p,
  content,
  m,
) {
  LayerFsBackend::file_write(self.inner, c, b, p, content, m)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn file_list(self, c, b, p) {
  LayerFsBackend::file_list(self.inner, c, b, p)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn file_rm(self, c, b, p) {
  LayerFsBackend::file_rm(self.inner, c, b, p)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn file_mv(self, c, b, f, t) {
  LayerFsBackend::file_mv(self.inner, c, b, f, t)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn file_mkdir(self, c, b, p) {
  LayerFsBackend::file_mkdir(self.inner, c, b, p)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn discover(self, c) {
  LayerFsBackend::discover(self.inner, c)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn create_store(self, c, n, m) {
  LayerFsBackend::create_store(self.inner, c, n, m)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn create_sandbox(
  self,
  c,
  n,
  m,
) {
  LayerFsBackend::create_sandbox(self.inner, c, n, m)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn start_machine(self, c, m) {
  LayerFsBackend::start_machine(self.inner, c, m)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn init_home(self, c) {
  LayerFsBackend::init_home(self.inner, c)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn doctor(self, c) {
  LayerFsBackend::doctor(self.inner, c)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn workspace_snapshot(
  self,
  c,
) {
  LayerFsBackend::workspace_snapshot(self.inner, c)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn fork_branch(
  self,
  c,
  b,
  p,
  a,
  r,
  caller,
) {
  LayerFsBackend::fork_branch(self.inner, c, b, p, a, r, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn list_branches(self, c) {
  LayerFsBackend::list_branches(self.inner, c)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn commit_workspace(
  self,
  c,
  b,
  m,
  caller,
) {
  LayerFsBackend::commit_workspace(self.inner, c, b, m, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn diff_branch(self, c, b, base) {
  LayerFsBackend::diff_branch(self.inner, c, b, base)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn exec_in_workspace(
  self,
  c,
  b,
  p,
  a,
  caller,
) {
  LayerFsBackend::exec_in_workspace(self.inner, c, b, p, a, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn merge_branch(
  self,
  c,
  b,
  f,
  m,
  caller,
) {
  LayerFsBackend::merge_branch(self.inner, c, b, f, m, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn deliver_branch(
  self,
  c,
  b,
  t,
  caller,
) {
  LayerFsBackend::deliver_branch(self.inner, c, b, t, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn discard_branch(
  self,
  c,
  b,
  caller,
) {
  LayerFsBackend::discard_branch(self.inner, c, b, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn rewind_to_checkpoint(
  self,
  c,
  b,
  cid,
  caller,
) {
  LayerFsBackend::rewind_to_checkpoint(self.inner, c, b, cid, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn unmount_workspace(
  self,
  c,
  b,
  caller,
) {
  LayerFsBackend::unmount_workspace(self.inner, c, b, caller)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn cleanup_orphans(
  self,
  c,
  prefix,
) {
  LayerFsBackend::cleanup_orphans(self.inner, c, prefix)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn list_commits(
  self,
  c,
  b,
  limit,
) {
  LayerFsBackend::list_commits(self.inner, c, b, limit)
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn detailed_diff(
  self,
  _c,
  target_ref,
  from_ref,
  _path,
) {
  Ok({
    ref_name: target_ref,
    from_ref,
    files_changed: self.diff_items.length(),
    insertions: 2,
    deletions: 1,
    items: self.diff_items,
    unified_patch: "",
  })
}

///|
impl LayerFsBackend for SyncBackFakeBackend with fn workspace_changes(
  self,
  c,
  b,
) {
  LayerFsBackend::workspace_changes(self.inner, c, b)
}

///|
async test "apply_sync_back writes modified/added files, deletes removed files, and skips ignored artifacts" {
  let dest = "/tmp/posoco_lfs_sync_dest_\{@async.now()}"
  cleanup_staging_dir(dest)
  @fs.mkdir(dest, permission=0o755)
  @fs.write_text(
    dest + "/old.txt",
    "gone",
    create_mode=CreateOrTruncate,
    permission=0o644,
  )
  let sb = SyncBackFakeBackend::{
    inner: FakeLayerFsBackend::new(),
    diff_items: [
      {
        path: "/src/new.mbt",
        kind: "added",
        insertions: 1,
        deletions: 0,
        patch: "",
      },
      {
        path: "/old.txt",
        kind: "removed",
        insertions: 0,
        deletions: 1,
        patch: "",
      },
      {
        path: "/_build/cache.o",
        kind: "modified",
        insertions: 1,
        deletions: 0,
        patch: "",
      },
    ],
    export_files: Map::from_array([
      ("src/new.mbt", "fn hello() {}"),
      ("_build/cache.o", "junk"),
    ]),
  }
  let cfg = LayerFsConfig::default(
    caller="scena:",
    project="dev/app",
    store="dev",
  )
  let preview = preview_sync_back(sb, cfg, "s-1", "main", dest).unwrap()
  assert_eq(preview.items.length(), 3)
  assert_false(preview.items[0].ignored)
  assert_true(preview.items[2].ignored)

  let res = apply_sync_back(sb, cfg, "s-1", "main", dest, []).unwrap()
  assert_eq(res.synced_files, ["/src/new.mbt"])
  assert_eq(res.removed_files, ["/old.txt"])
  assert_eq(res.skipped_files, ["/_build/cache.o"])
  assert_true(@fs.exists(dest + "/src/new.mbt"))
  assert_false(@fs.exists(dest + "/old.txt"))
  assert_false(@fs.exists(dest + "/_build/cache.o"))
  cleanup_staging_dir(dest)
}
