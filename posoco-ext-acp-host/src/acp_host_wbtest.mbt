///|
priv struct MemWorkspaceFs {
  files : Map[String, String]
}

///|
fn MemWorkspaceFs::new() -> MemWorkspaceFs {
  { files: Map::from_array([]), }
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn read_file(
  self : MemWorkspaceFs,
  path : String,
) -> String raise @workspace.WorkspaceFsError {
  match self.files.get(path) {
    Some(text) => text
    None =>
      raise @workspace.WorkspaceFsError::WorkspaceFsError("not found: " + path)
  }
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn write_file(
  self : MemWorkspaceFs,
  path : String,
  content : String,
) -> Unit raise @workspace.WorkspaceFsError {
  self.files[path] = content
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn write_file_atomic(
  self : MemWorkspaceFs,
  path : String,
  content : String,
) -> Unit raise @workspace.WorkspaceFsError {
  self.files[path] = content
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn exists(
  self : MemWorkspaceFs,
  path : String,
) -> Bool raise @workspace.WorkspaceFsError {
  self.files.contains(path)
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn kind(
  self : MemWorkspaceFs,
  path : String,
  follow_symlink~ : Bool,
) -> @workspace.WorkspaceFileKind raise @workspace.WorkspaceFsError {
  ignore(follow_symlink)
  if self.files.contains(path) {
    @workspace.WorkspaceFileKind::File
  } else {
    raise @workspace.WorkspaceFsError::WorkspaceFsError("not found: " + path)
  }
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn mkdir(
  _self : MemWorkspaceFs,
  _path : String,
  recursive~ : Bool,
) -> Unit raise @workspace.WorkspaceFsError {
  ignore(recursive)
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn readdir(
  _self : MemWorkspaceFs,
  _path : String,
  include_hidden~ : Bool,
) -> Array[String] raise @workspace.WorkspaceFsError {
  ignore(include_hidden)
  []
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn rename(
  self : MemWorkspaceFs,
  from : String,
  to : String,
  replace~ : Bool,
) -> Unit raise @workspace.WorkspaceFsError {
  ignore(replace)
  match self.files.get(from) {
    Some(content) => {
      self.files.remove(from)
      self.files[to] = content
    }
    None => ()
  }
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn realpath(
  _self : MemWorkspaceFs,
  path : String,
) -> String raise @workspace.WorkspaceFsError {
  path
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn walk(
  _self : MemWorkspaceFs,
  _path : String,
  _visit : async (String, Array[String]) -> Unit,
) -> Unit raise @workspace.WorkspaceFsError {
  ()
}

///|
impl @workspace.WorkspaceFs for MemWorkspaceFs with fn remove(
  self : MemWorkspaceFs,
  path : String,
) -> Unit raise @workspace.WorkspaceFsError {
  self.files.remove(path)
}

///|
async test "acp_host_registry_defaults_empty_and_persists_cleanly" {
  let fs = MemWorkspaceFs::new()
  let path = "/tmp/scena-test/acp.json"
  // Zero ACP agents bound by default when file is missing.
  match load_acp_registry(fs as &@workspace.WorkspaceFs, path) {
    Ok(list) => assert_eq(list.length(), 0)
    Err(e) => fail(e)
  }
  let agy = builtin_acp_presets()[0]
  match save_acp_registry(fs as &@workspace.WorkspaceFs, path, [agy]) {
    Ok(saved) => assert_eq(saved.length(), 1)
    Err(e) => fail(e)
  }
  match load_acp_registry(fs as &@workspace.WorkspaceFs, path) {
    Ok(reloaded) => {
      assert_eq(reloaded.length(), 1)
      assert_eq(reloaded[0].id, "agy")
      assert_eq(reloaded[0].engine_name(), "acp:agy")
      assert_eq(enabled_acp_agents(reloaded).length(), 1)
    }
    Err(e) => fail(e)
  }
  // Probe uses non-invasive fs lookup, never spawns the binary.
  fs.files["/usr/local/bin/fake-acp"] = "#!/bin/sh\n"
  let probe = probe_agent(fs as &@workspace.WorkspaceFs, {
    ..agy,
    command: "/usr/local/bin/fake-acp",
  })
  assert_true(probe.available)
  assert_eq(probe.resolved_path, "/usr/local/bin/fake-acp")
}

///|
async test "acp_host_mcp_sharing_merges_user_workspace_and_orchestration" {
  let fs = MemWorkspaceFs::new()
  let user_mcp =
    #|{"mcpServers":{"fs":{"command":"npx","args":["-y","fs-mcp"]},"off":{"disabled":true,"command":"nope"}}}
  let ws_mcp =
    #|{"mcpServers":{"docs":{"type":"http","url":"http://127.0.0.1:9000/mcp","headers":{"X-Key":"abc"}}}}
  fs.files["/home/.scena/mcp.json"] = user_mcp
  fs.files["/proj/.mcp.json"] = ws_mcp
  let shared = load_shared_mcp_servers(
    fs as &@workspace.WorkspaceFs,
    "/home/.scena/mcp.json",
    "/proj",
  )
  assert_eq(shared.length(), 2)
  let merged = merge_mcp_servers(shared, [
    AcpMcpServerConfig::http(
      ORCHESTRATION_MCP_SERVER_NAME,
      "http://127.0.0.1:9123/mcp",
      headers=[("Authorization", "Bearer tok")],
    ),
  ])
  assert_eq(merged.length(), 3)
  assert_eq(merged[2].name, ORCHESTRATION_MCP_SERVER_NAME)
}

///|
async test "acp_host_client_initialize_stream_permission_and_resume" {
  @async.with_task_group(async fn(group) {
    let inbox : @async.Queue[String] = @async.Queue(kind=Unbounded)
    let enqueue = fn(s : String) { ignore(inbox.try_put(s)) catch { _ => () } }
    let saw_init_no_tools : Ref[Bool] = { val: false, }
    let saw_orch_mcp : Ref[Bool] = { val: false, }
    let saw_perm_tc : Ref[String] = { val: "", }
    let saw_perm_selected : Ref[String] = { val: "", }

    let transport : AcpTransport = {
      read_line: async fn() -> String? noraise {
        let res : String? = Some(inbox.get()) catch { _ => None }
        res
      },
      write_line: fn(line : String) -> Result[Unit, String] noraise {
        let parsed = @json.parse(line) catch { _ => return Ok(()) }
        let fields = match parsed {
          Json::Object(m) => m
          _ => return Ok(())
        }
        let method_name = json_str(fields, "method")
        let req_id = fields.get("id").unwrap_or(Json::null())
        if method_name == "initialize" {
          let params_s = fields
            .get("params")
            .unwrap_or(Json::null())
            .stringify()
          saw_init_no_tools.val = params_s.contains("\"readTextFile\":false") &&
            params_s.contains("\"terminal\":false")
          let resp = Json::object(
            Map::from_array([
              ("jsonrpc", Json::string("2.0")),
              ("id", req_id),
              (
                "result",
                Json::object(
                  Map::from_array([
                    ("protocolVersion", Json::number(1.0)),
                    (
                      "agentCapabilities",
                      Json::object(
                        Map::from_array([("loadSession", Json::boolean(true))]),
                      ),
                    ),
                  ]),
                ),
              ),
            ]),
          )
          enqueue(resp.stringify())
        } else if method_name == "session/new" {
          let params_s = fields
            .get("params")
            .unwrap_or(Json::null())
            .stringify()
          saw_orch_mcp.val = params_s.contains(ORCHESTRATION_MCP_SERVER_NAME)
          let resp = Json::object(
            Map::from_array([
              ("jsonrpc", Json::string("2.0")),
              ("id", req_id),
              (
                "result",
                Json::object(
                  Map::from_array([("sessionId", Json::string("acp-s-1"))]),
                ),
              ),
            ]),
          )
          enqueue(resp.stringify())
        } else if method_name == "session/prompt" {
          // Stream reasoning, tool call, permission ask, then answer, then prompt result.
          let thought =
            #|{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"acp-s-1","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"thinking..."}}}}
          let perm_req =
            #|{"jsonrpc":"2.0","id":9001,"method":"session/request_permission","params":{"sessionId":"acp-s-1","toolCall":{"toolCallId":"tc-1","title":"Run tests","kind":"execute"},"options":[{"optionId":"allow_once","name":"Allow once","kind":"allow_once"}]}}
          let answer =
            #|{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"acp-s-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"All done from fake ACP!"}}}}
          enqueue(thought)
          enqueue(perm_req)
          enqueue(answer)
          let resp = Json::object(
            Map::from_array([
              ("jsonrpc", Json::string("2.0")),
              ("id", req_id),
              (
                "result",
                Json::object(
                  Map::from_array([("stopReason", Json::string("end_turn"))]),
                ),
              ),
            ]),
          )
          enqueue(resp.stringify())
        } else if fields.contains("result") {
          // Capture reverse permission response sent by client.
          let res_s = fields.get("result").unwrap_or(Json::null()).stringify()
          if res_s.contains("allow_once") {
            saw_perm_selected.val = "allow_once"
          }
        }
        Ok(())
      },
      close: fn() { () },
    }

    let updates : Array[String] = []
    let runner = AcpHostRunner::new(
      transport_factory=Some(fn(
        cfg,
        _cwd,
        cbs,
      ) -> Result[AcpClient, String] noraise {
        let client = AcpClient::from_transport(cfg.id, transport, callbacks=cbs)
        client.start_reader(group)
        Ok(client)
      }),
    )
    runner.sync_agents([builtin_acp_presets()[0]])
    let res = runner.run_turn(
      group,
      "scena-s-1",
      "agy",
      "/tmp/proj",
      "verify build",
      mcp_servers=[
        AcpMcpServerConfig::http(
          ORCHESTRATION_MCP_SERVER_NAME,
          "http://127.0.0.1:9123/mcp",
        ),
      ],
      on_update=fn(u) { updates.push(u.kind) },
      on_permission=fn(req) -> AcpPermissionOutcome noraise {
        saw_perm_tc.val = req.tool_call_id
        AcpPermissionOutcome::Selected("allow_once")
      },
    )
    match res {
      Err(e) => fail(e)
      Ok(turn) => {
        assert_eq(turn.acp_session_id, "acp-s-1")
        assert_eq(turn.stop_reason, "end_turn")
        assert_eq(turn.assistant_text, "All done from fake ACP!")
        assert_eq(turn.reasoning_text, "thinking...")
      }
    }
    assert_true(saw_init_no_tools.val)
    assert_true(saw_orch_mcp.val)
    assert_eq(saw_perm_tc.val, "tc-1")
    assert_eq(saw_perm_selected.val, "allow_once")
    assert_true(updates.contains("agent_message_chunk"))
    runner.shutdown()
  })
}

///|
test "parse_session_new_capabilities reads configOptions (grouped & flat) and legacy models" {
  let raw_cfg =
    #|{"sessionId":"s1","configOptions":[
    #|  {"id":"model","category":"model","currentValue":"gemini-2.5-pro","options":[
    #|    {"group":"Google","name":"Google","options":[
    #|      {"value":"gemini-2.5-pro","name":"Gemini 2.5 Pro"},
    #|      {"value":"gemini-2.5-flash","name":"Gemini 2.5 Flash"}
    #|    ]}
    #|  ]},
    #|  {"id":"effort","category":"thought_level","currentValue":"high","options":[
    #|    {"value":"low","name":"Low"},
    #|    {"value":"high","name":"High"}
    #|  ]}
    #|]}
  guard (@json.parse(raw_cfg) catch { _ => Json::null() })
    is Json::Object(fields) else {
    fail("expected object")
  }
  let caps = parse_session_new_capabilities(fields)
  assert_eq(caps.session_id, "s1")
  assert_eq(caps.current_model_id, "gemini-2.5-pro")
  assert_eq(caps.model_config_id, "model")
  assert_eq(caps.effort_config_id, "effort")
  assert_eq(caps.current_effort, "high")
  assert_eq(caps.models.length(), 2)
  assert_eq(caps.models[0].id, "gemini-2.5-pro")
  assert_eq(caps.models[0].group, "Google")
  assert_eq(caps.models[0].efforts, ["low", "high"])

  let raw_legacy =
    #|{"sessionId":"s2","models":{"currentModelId":"claude-sonnet-4","availableModels":[
    #|  {"modelId":"claude-sonnet-4","name":"Claude Sonnet 4"},
    #|  {"modelId":"claude-opus-4","name":"Claude Opus 4"}
    #|]}}
  guard (@json.parse(raw_legacy) catch { _ => Json::null() })
    is Json::Object(legacy_fields) else {
    fail("expected legacy object")
  }
  let legacy = parse_session_new_capabilities(legacy_fields)
  assert_eq(legacy.session_id, "s2")
  assert_eq(legacy.current_model_id, "claude-sonnet-4")
  assert_eq(legacy.model_config_id, "")
  assert_eq(legacy.models.length(), 2)
  assert_eq(legacy.models[1].id, "claude-opus-4")
  assert_eq(legacy.models[1].name, "Claude Opus 4")
}

///|
test "parse_session_new_capabilities derives per-model efforts and excludes effort-less Orchestrator" {
  let raw =
    #|{
    #|  "sessionId": "agy-s-1",
    #|  "models": {
    #|    "currentModelId": "gemini-4-neon-high",
    #|    "availableModels": [
    #|      {"modelId": "gemini-4-neon-low", "name": "Gemini Neon (Low)"},
    #|      {"modelId": "gemini-4-neon-medium", "name": "Gemini Neon (Medium)"},
    #|      {"modelId": "gemini-4-neon-high", "name": "Gemini Neon (High)"},
    #|      {"modelId": "gemini-4-neon-xhigh", "name": "Gemini Neon (XHigh)"},
    #|      {"modelId": "gemini-pro-orchestrator-neon", "name": "Orchestrator (Neon)"},
    #|      {"modelId": "claude-opus-5-5-low", "name": "Claude Opus 5.5 (Low)"},
    #|      {"modelId": "claude-opus-5-5-medium", "name": "Claude Opus 5.5 (Medium)"},
    #|      {"modelId": "claude-opus-5-5-high", "name": "Claude Opus 5.5 (High)"}
    #|    ]
    #|  },
    #|  "modes": {
    #|    "currentModeId": "default",
    #|    "availableModes": [
    #|      {"id": "default", "name": "Default"},
    #|      {"id": "accept-edits", "name": "Accept edits"},
    #|      {"id": "auto", "name": "Auto"},
    #|      {"id": "plan", "name": "Plan"}
    #|    ]
    #|  },
    #|  "configOptions": [
    #|    {
    #|      "id": "model",
    #|      "category": "model",
    #|      "currentValue": "gemini-4-neon",
    #|      "options": [
    #|        {"value": "gemini-4-neon", "name": "Gemini Neon"},
    #|        {"value": "gemini-pro-orchestrator-neon", "name": "Orchestrator (Neon)"},
    #|        {"value": "claude-opus-5-5", "name": "Claude Opus 5.5"}
    #|      ]
    #|    },
    #|    {
    #|      "id": "thought_level",
    #|      "category": "thought_level",
    #|      "currentValue": "high",
    #|      "options": [
    #|        {"value": "low", "name": "Low"},
    #|        {"value": "medium", "name": "Medium"},
    #|        {"value": "high", "name": "High"},
    #|        {"value": "xhigh", "name": "Extra"}
    #|      ]
    #|    },
    #|    {
    #|      "id": "mode",
    #|      "category": "mode",
    #|      "currentValue": "default",
    #|      "options": [
    #|        {"value": "default", "name": "Default"},
    #|        {"value": "auto", "name": "Auto"}
    #|      ]
    #|    }
    #|  ]
    #|}
  guard (@json.parse(raw) catch { _ => Json::null() }) is Json::Object(fields) else {
    fail("expected object")
  }
  let caps = parse_session_new_capabilities(fields)
  assert_eq(caps.effort_config_id, "thought_level")
  assert_eq(caps.mode_config_id, "mode")
  assert_eq(caps.modes, ["default", "auto", "accept-edits", "plan"])
  assert_eq(caps.models.length(), 3)
  // Neon supports 4 levels
  assert_eq(caps.models[0].id, "gemini-4-neon")
  assert_eq(caps.models[0].efforts, ["low", "medium", "high", "xhigh"])
  assert_eq(caps.models[0].default_effort, "high")
  // Orchestrator has NO effort variants
  assert_eq(caps.models[1].id, "gemini-pro-orchestrator-neon")
  assert_eq(caps.models[1].efforts, [])
  assert_eq(caps.models[1].default_effort, "")
  // Claude Opus supports 3 levels (no xhigh)
  assert_eq(caps.models[2].id, "claude-opus-5-5")
  assert_eq(caps.models[2].efforts, ["low", "medium", "high"])
  assert_eq(caps.models[2].default_effort, "high")
}

///|
async test "acp_host_runner reuses warm connection, skips effort for Orchestrator, and captures plan & tools" {
  @async.with_task_group(async fn(group) {
    let inbox : @async.Queue[String] = @async.Queue(kind=Unbounded)
    let enqueue = fn(s : String) { ignore(inbox.try_put(s)) catch { _ => () } }
    let spawn_count : Ref[Int32] = { val: 0, }
    let config_calls : Array[(String, String)] = []

    let transport : AcpTransport = {
      read_line: async fn() -> String? noraise {
        let res : String? = Some(inbox.get()) catch { _ => None }
        res
      },
      write_line: fn(line : String) -> Result[Unit, String] noraise {
        let parsed = @json.parse(line) catch { _ => return Ok(()) }
        let fields = match parsed {
          Json::Object(m) => m
          _ => return Ok(())
        }
        let method_name = json_str(fields, "method")
        let req_id = fields.get("id").unwrap_or(Json::null())
        if method_name == "initialize" {
          enqueue(
            Json::object(
              Map::from_array([
                ("jsonrpc", Json::string("2.0")),
                ("id", req_id),
                (
                  "result",
                  Json::object(
                    Map::from_array([("protocolVersion", Json::number(1.0))]),
                  ),
                ),
              ]),
            ).stringify(),
          )
        } else if method_name == "session/new" {
          let resp =
            #|{"jsonrpc":"2.0","id":2,"result":{"sessionId":"warm-1","configOptions":[{"id":"model","category":"model","currentValue":"gemini-4-neon","options":[{"value":"gemini-4-neon","name":"Gemini Neon"},{"value":"gemini-pro-orchestrator-neon","name":"Orchestrator (Neon)"}]},{"id":"thought_level","category":"thought_level","currentValue":"high","options":[{"value":"low","name":"Low"},{"value":"high","name":"High"},{"value":"xhigh","name":"Extra"}]},{"id":"mode","category":"mode","currentValue":"default","options":[{"value":"default","name":"Default"},{"value":"auto","name":"Auto"}]}]}}
          enqueue(resp)
        } else if method_name == "session/set_config_option" {
          match fields.get("params") {
            Some(Json::Object(pm)) => {
              let cid = json_str(pm, "configId")
              let val = json_str(pm, "value")
              config_calls.push((cid, val))
              let opts_json : Json = if cid == "model" &&
                val == "gemini-pro-orchestrator-neon" {
                let raw_orch =
                  #|[{"id":"model","category":"model","currentValue":"gemini-pro-orchestrator-neon","options":[{"value":"gemini-4-neon","name":"Gemini Neon"},{"value":"gemini-pro-orchestrator-neon","name":"Orchestrator (Neon)"}]},{"id":"mode","category":"mode","currentValue":"auto","options":[{"value":"default","name":"Default"},{"value":"auto","name":"Auto"}]}]
                @json.parse(raw_orch) catch {
                  _ => Json::array([])
                }
              } else {
                let raw_neon =
                  #|[{"id":"model","category":"model","currentValue":"gemini-4-neon","options":[{"value":"gemini-4-neon","name":"Gemini Neon"},{"value":"gemini-pro-orchestrator-neon","name":"Orchestrator (Neon)"}]},{"id":"thought_level","category":"thought_level","currentValue":"xhigh","options":[{"value":"low","name":"Low"},{"value":"high","name":"High"},{"value":"xhigh","name":"Extra"}]},{"id":"mode","category":"mode","currentValue":"auto","options":[{"value":"default","name":"Default"},{"value":"auto","name":"Auto"}]}]
                @json.parse(raw_neon) catch {
                  _ => Json::array([])
                }
              }
              enqueue(
                Json::object(
                  Map::from_array([
                    ("jsonrpc", Json::string("2.0")),
                    ("id", req_id),
                    (
                      "result",
                      Json::object(
                        Map::from_array([("configOptions", opts_json)]),
                      ),
                    ),
                  ]),
                ).stringify(),
              )
            }
            _ => ()
          }
        } else if method_name == "session/prompt" {
          let plan_evt =
            #|{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"warm-1","update":{"sessionUpdate":"plan","entries":[{"content":"Analyze codebase","priority":"high","status":"completed"},{"content":"Apply fix","priority":"high","status":"in_progress"}]}}}
          let tc_evt =
            #|{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"warm-1","update":{"sessionUpdate":"tool_call","toolCallId":"tc-9","title":"read_file","kind":"read","status":"running","rawInput":{"path":"main.mbt"}}}}
          let tcu_evt =
            #|{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"warm-1","update":{"sessionUpdate":"tool_call_update","toolCallId":"tc-9","title":"read_file","status":"completed","rawOutput":"fn main {}"}}}
          let msg_evt =
            #|{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"warm-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Done."}}}}
          enqueue(plan_evt)
          enqueue(tc_evt)
          enqueue(tcu_evt)
          enqueue(msg_evt)
          enqueue(
            Json::object(
              Map::from_array([
                ("jsonrpc", Json::string("2.0")),
                ("id", req_id),
                (
                  "result",
                  Json::object(
                    Map::from_array([("stopReason", Json::string("end_turn"))]),
                  ),
                ),
              ]),
            ).stringify(),
          )
        }
        Ok(())
      },
      close: fn() { () },
    }

    let runner = AcpHostRunner::new(
      transport_factory=Some(fn(
        cfg,
        _cwd,
        cbs,
      ) -> Result[AcpClient, String] noraise {
        spawn_count.val += 1
        let client = AcpClient::from_transport(cfg.id, transport, callbacks=cbs)
        client.start_reader(group)
        Ok(client)
      }),
    )
    runner.sync_agents([builtin_acp_presets()[0]])
    let saw_plan_count : Ref[Int32] = { val: 0, }
    // Turn 1: Neon + xhigh + auto
    match
      runner.run_turn(
        group,
        "scena-warm-1",
        "agy",
        "/tmp/proj",
        "first turn",
        mode="auto",
        model="gemini-4-neon",
        effort="xhigh",
        on_update=fn(u) {
          if u.kind == "plan" {
            saw_plan_count.val = u.plan_entries.length()
          }
        },
      ) {
      Ok(turn) => {
        assert_eq(turn.tool_calls.length(), 1)
        assert_eq(turn.tool_calls[0].tool_call_id, "tc-9")
        assert_eq(turn.tool_calls[0].status, "completed")
      }
      Err(e) => fail(e)
    }
    assert_eq(spawn_count.val, 1)
    assert_eq(saw_plan_count.val, 2)
    assert_true(config_calls.contains(("thought_level", "xhigh")))
    assert_true(config_calls.contains(("mode", "auto")))

    // Turn 2: switch to Orchestrator on same warm connection — should NOT respawn
    // and must NOT emit `thought_level` after Orchestrator drops it.
    config_calls.clear()
    match
      runner.run_turn(
        group,
        "scena-warm-1",
        "agy",
        "/tmp/proj",
        "second turn",
        mode="auto",
        model="gemini-pro-orchestrator-neon",
        effort="xhigh",
      ) {
      Ok(_) => ()
      Err(e) => fail(e)
    }
    assert_eq(spawn_count.val, 1)
    assert_true(
      config_calls.contains(("model", "gemini-pro-orchestrator-neon")),
    )
    assert_false(config_calls.any(fn(pair) { pair.0 == "thought_level" }))
    runner.shutdown()
  })
}

///|
async test "acp_host_client close cancels blocked reader before running cleanup" {
  let events : Array[String] = []
  let finished = @async.with_timeout_opt(2000, async fn() {
    @async.with_task_group(async fn(group) {
      let inbox : @async.Queue[String] = @async.Queue(kind=Unbounded)
      let transport : AcpTransport = {
        read_line: async fn() -> String? noraise {
          events.push("read_line_enter")
          defer events.push("read_line_exit")
          let res : String? = Some(inbox.get()) catch { _ => None }
          res
        },
        write_line: fn(_line : String) -> Result[Unit, String] noraise {
          Ok(())
        },
        close: fn() { events.push("transport_close") },
      }
      let client = AcpClient::from_transport_with_cleanup(
        "mock",
        transport,
        on_reader_exit=fn() { events.push("on_reader_exit") },
      )
      client.start_reader(group)
      // Yield so the reader coroutine parks inside `inbox.get()`.
      @async.pause()
      client.close()
    })
  })
  assert_true(finished is Some(_))
  let enter_idx = events.search("read_line_enter")
  let close_idx = events.search("transport_close")
  let read_exit_idx = events.search("read_line_exit")
  let cleanup_idx = events.search("on_reader_exit")
  assert_true(enter_idx is Some(_))
  assert_true(close_idx is Some(_))
  assert_true(read_exit_idx is Some(_))
  assert_true(cleanup_idx is Some(_))
  match (close_idx, read_exit_idx, cleanup_idx) {
    (Some(ci), Some(re), Some(ce)) => {
      assert_true(ci < re)
      assert_true(re < ce)
    }
    _ => fail("expected transport_close < read_line_exit < on_reader_exit")
  }
}
