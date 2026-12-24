///|
priv struct FakeMoeJsPort {
  calls : Array[String]
}

///|
impl JsEnginePort for FakeMoeJsPort with fn runtime_name(_self : FakeMoeJsPort) -> String {
  "moejs"
}

///|
impl JsEnginePort for FakeMoeJsPort with async fn eval_sandboxed(
  self : FakeMoeJsPort,
  code : String,
  entry_point : String,
  input : Json,
  _timeout_ms : Int32,
  bridge : &GuestHostBridge,
) -> GuestExecutionOutcome noraise {
  self.calls.push(entry_point + ":" + code)
  bridge.emit_stage("js-1", "Running in moejs", false)
  let _ = bridge.call_tool("read_file", input)
  bridge.emit_stage("js-1", "Running in moejs", true)
  GuestExecutionOutcome::success(
    Json::object(
      Map::from_array([
        ("engine", Json::string("moejs")),
        ("input", input),
      ]),
    ),
  )
}

///|
priv struct FakeHostBridge {
  tools : Array[String]
  stages : Array[(String, Bool)]
  logs : Array[String]
}

///|
impl GuestHostBridge for FakeHostBridge with async fn call_tool(
  self : FakeHostBridge,
  name : String,
  _arguments : Json,
) -> Result[Json, String] noraise {
  self.tools.push(name)
  Ok(Json::object(Map::from_array([("ok", Json::boolean(true))])))
}

///|
impl GuestHostBridge for FakeHostBridge with fn emit_stage(
  self : FakeHostBridge,
  stage_id : String,
  _label : String,
  done : Bool,
) -> Unit {
  self.stages.push((stage_id, done))
}

///|
impl GuestHostBridge for FakeHostBridge with fn log(
  self : FakeHostBridge,
  message : String,
) -> Unit {
  self.logs.push(message)
}

///|
async test "MultiEngineRouter dispatches JS (moejs) without moon toolchain and fails closed on missing Lua" {
  let moejs : FakeMoeJsPort = { calls: [], }
  let router = MultiEngineRouter::new()
  router.register(JsGuestEngine::new(moejs))

  assert_true(router.supports(Js))
  assert_false(router.supports(Lua))
  assert_false(router.has_compiler())

  let bridge : FakeHostBridge = { tools: [], stages: [], logs: [], }
  let req : GuestExecutionRequest = {
    invocation_id: "inv-js-1",
    kind: Js,
    source_or_ref: "export function execute(input) { return input; }",
    entry_point: "execute",
    input: Json::object(Map::from_array([("path", Json::string("README.md"))])),
    allowed_tools: ["read_file"],
    timeout_ms: 5000,
    max_memory_bytes: 16 * 1024 * 1024,
  }
  let res = router.dispatch(req, bridge)
  assert_true(res.ok)
  assert_eq(moejs.calls.length(), 1)
  assert_eq(bridge.tools, ["read_file"])
  assert_eq(bridge.stages.length(), 2)

  let lua_req : GuestExecutionRequest = { ..req, kind: Lua, }
  let lua_res = router.dispatch(lua_req, bridge)
  assert_false(lua_res.ok)
}

///|
test "decode_plugin_manifest parses Elyra-compatible wasm tool and moejs channel manifests" {
  let elyra_tool = Json::object(
    Map::from_array([
      ("type", Json::string("tool")),
      ("tool_id", Json::string("diagnostic_echo")),
      ("version", Json::string("0.2.0")),
      ("description", Json::string("Elyra diagnostic tool")),
      (
        "permissions",
        Json::object(
          Map::from_array([
            (
              "workspace_read",
              Json::object(
                Map::from_array([
                  ("enabled", Json::boolean(true)),
                  ("allowed_roots", Json::array([Json::string(".")])),
                ]),
              ),
            ),
            (
              "http",
              Json::object(
                Map::from_array([
                  ("enabled", Json::boolean(true)),
                  (
                    "allow",
                    Json::array([
                      Json::object(
                        Map::from_array([
                          ("host", Json::string("api.github.com")),
                        ]),
                      ),
                    ]),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
      (
        "entry",
        Json::object(
          Map::from_array([
            (
              "wasm",
              Json::object(
                Map::from_array([
                  ("component_ref", Json::string("tools/echo.wasm")),
                  ("wit_world", Json::string("sandboxed-tool")),
                  ("export_name", Json::string("execute")),
                ]),
              ),
            ),
          ]),
        ),
      ),
    ]),
  )
  let parsed = match decode_plugin_manifest(elyra_tool) {
    Ok(m) => m
    Err(err) => fail("unexpected decode error: " + err)
  }
  assert_eq(parsed.plugin_id, "diagnostic_echo")
  assert_eq(parsed.kind, Tool)
  assert_eq(parsed.guest_kind, Wasm)
  assert_eq(parsed.wit_world, Some("sandboxed-tool"))
  assert_eq(parsed.permissions.workspace_read_roots, ["."])
  assert_eq(parsed.permissions.http_allow_hosts, ["api.github.com"])
  assert_false(parsed.permissions.is_high_risk())

  let js_channel = Json::object(
    Map::from_array([
      ("type", Json::string("channel")),
      ("plugin_id", Json::string("discord_bridge")),
      ("description", Json::string("Discord channel via moejs")),
      (
        "permissions",
        Json::object(
          Map::from_array([
            (
              "channel",
              Json::object(
                Map::from_array([
                  (
                    "allowed_paths",
                    Json::array([Json::string("/discord/events")]),
                  ),
                  ("allow_polling", Json::boolean(true)),
                ]),
              ),
            ),
          ]),
        ),
      ),
      (
        "entry",
        Json::object(
          Map::from_array([
            (
              "js",
              Json::object(
                Map::from_array([
                  ("script_ref", Json::string("plugins/discord.js")),
                  ("export_name", Json::string("onPoll")),
                ]),
              ),
            ),
          ]),
        ),
      ),
    ]),
  )
  let parsed_ch = match decode_plugin_manifest(js_channel) {
    Ok(m) => m
    Err(err) => fail("unexpected channel decode error: " + err)
  }
  assert_eq(parsed_ch.kind, Channel)
  assert_eq(parsed_ch.guest_kind, Js)
  assert_eq(parsed_ch.export_name, "onPoll")
  assert_true(parsed_ch.permissions.channel_allow_polling)
}
