///|
priv struct FakeFuwapodBackend {
  mut state : PodLifecycleState
  files : Map[String, String]
}

///|
fn FakeFuwapodBackend::build_snapshot(
  self : FakeFuwapodBackend,
) -> Result[PodSnapshot, String] {
  Ok({
    node_uri: "fuwapod://local-vz/ws-band-1",
    trust_domain: "band-work",
    state: self.state,
    enforce_fuwabox: true,
    displays: [
      {
        kind: "remote_desktop",
        target_id: "webrtc:track-0",
        width: 1440,
        height: 900,
      },
    ],
    cdp_endpoint: Some("ws://127.0.0.1:9222/devtools/browser/1"),
  })
}

///|
impl FuwapodBackend for FakeFuwapodBackend with fn snapshot(
  self : FakeFuwapodBackend,
) -> Result[PodSnapshot, String] noraise {
  self.build_snapshot()
}

///|
impl FuwapodBackend for FakeFuwapodBackend with fn exec(
  self : FakeFuwapodBackend,
  program : String,
  args : Array[String],
  _cwd : String?,
) -> Result[PodExecOutput, String] noraise {
  match self.state {
    NeedsHuman(..) => Err("pod awaiting human takeover")
    _ =>
      Ok({ exit_code: 0, stdout: program + " " + args.join(" "), stderr: "", })
  }
}

///|
impl FuwapodBackend for FakeFuwapodBackend with fn read_file(
  self : FakeFuwapodBackend,
  path : String,
) -> Result[String, String] noraise {
  match self.files.get(path) {
    Some(v) => Ok(v)
    None => Err("missing file: " + path)
  }
}

///|
impl FuwapodBackend for FakeFuwapodBackend with fn write_file(
  self : FakeFuwapodBackend,
  path : String,
  content : String,
) -> Result[Unit, String] noraise {
  self.files[path] = content
  Ok(())
}

///|
impl FuwapodBackend for FakeFuwapodBackend with fn request_takeover(
  self : FakeFuwapodBackend,
  kind : String,
  detail : String,
) -> Result[PodSnapshot, String] noraise {
  self.state = NeedsHuman(kind~, detail~)
  self.build_snapshot()
}

///|
test "pod_ui_resource_draft projects running and needs_human takeover actions" {
  let running_snap : PodSnapshot = {
    node_uri: "fuwapod://local-vz/ws-1",
    trust_domain: "corporate",
    state: Running,
    enforce_fuwabox: true,
    displays: [],
    cdp_endpoint: None,
  }
  let running_draft = pod_ui_resource_draft(running_snap, session_id="sess-1")
  assert_eq(running_draft.key, "fuwapod_status")
  assert_eq(running_draft.kind.namespace_, EXTENSION_ID)
  assert_eq(running_draft.kind.name, "pod")
  assert_eq(running_draft.actions.length(), 2)
  assert_eq(running_draft.actions[0].id, "open_mirror")

  let takeover_snap : PodSnapshot = {
    ..running_snap,
    state: NeedsHuman(kind="captcha", detail="Complete Cloudflare challenge"),
  }
  let takeover_draft = pod_ui_resource_draft(takeover_snap, session_id="sess-1")
  assert_eq(takeover_draft.actions.length(), 2)
  assert_eq(takeover_draft.actions[1].id, "hand_back")
  match takeover_draft.body {
    @posoco.UiResourceBody::Custom(Json::Object(fields)) => {
      assert_eq(fields.get("state"), Some(Json::string("needs_human")))
      assert_eq(fields.get("takeover_kind"), Some(Json::string("captcha")))
    }
    _ => fail("expected custom JSON body")
  }
}

///|
test "FuwapodExtension advertises four tools under posoco_ext_fuwapod" {
  let backend : FakeFuwapodBackend = { state: Running, files: Map([]), }
  let ext = FuwapodExtension::new(backend, session_id="sess-band")
  assert_eq(ext.extension_id(), EXTENSION_ID)
  let tools = ext.list_tools()
  assert_eq(tools.length(), 4)
  assert_eq(tools[0].name.to_string(), "pod_status")
  assert_eq(tools[1].name.to_string(), "pod_exec")
  assert_eq(tools[2].name.to_string(), "pod_files")
  assert_eq(tools[3].name.to_string(), "pod_request_takeover")
}
