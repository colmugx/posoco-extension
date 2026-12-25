///|
priv struct FakeRemoteBuildTransport {
  mut build_count : Int32
  return_corrupt : Bool
}

///|
impl RemoteBuildTransport for FakeRemoteBuildTransport with fn transport_name(
  _self : FakeRemoteBuildTransport,
) -> String {
  "pod-build"
}

///|
impl RemoteBuildTransport for FakeRemoteBuildTransport with fn build_artifact(
  self : FakeRemoteBuildTransport,
  language : String,
  target : String,
  _source : String,
  _cache_key : String,
) -> Result[Bytes, String] noraise {
  self.build_count = self.build_count + 1
  if language != "moonbit" || target != "wasm" {
    return Err("unsupported profile: " + language + "/" + target)
  }
  if self.return_corrupt {
    return Ok(b"NOT_WASM")
  }
  Ok(b"\x00asm\x01\x00\x00\x00")
}

///|
priv struct FakeWasmLoader {
  modules : Map[String, Bytes]
}

///|
impl WasmModuleLoader for FakeWasmLoader with fn load_wasm(
  self : FakeWasmLoader,
  module_ref : String,
) -> Result[Bytes, String] noraise {
  match self.modules.get(module_ref) {
    Some(b) => Ok(b)
    None => Err("module not found: " + module_ref)
  }
}

///|
priv struct FakeWamrRuntime {
  runs : Array[(String, Int32)]
}

///|
impl WasmRuntimePort for FakeWamrRuntime with fn runtime_name(
  _self : FakeWamrRuntime,
) -> String {
  "wamr"
}

///|
impl WasmRuntimePort for FakeWamrRuntime with fn run_wasm(
  self : FakeWamrRuntime,
  wasm_bytes : Bytes,
  entry_point : String,
  input : Json,
  _max_memory_bytes : Int32,
  _timeout_ms : Int32,
  bridge : &GuestHostBridge,
) -> GuestExecutionOutcome noraise {
  self.runs.push((entry_point, wasm_bytes.length()))
  bridge.emit_stage("wasm-1", "Running in WAMR", false)
  ignore(bridge.call_tool("read_file", input))
  bridge.emit_stage("wasm-1", "Running in WAMR", true)
  GuestExecutionOutcome::success(
    Json::object(
      Map::from_array([
        ("runtime", Json::string("wamr")),
        ("bytes", Json::number(wasm_bytes.length().to_double())),
      ]),
    ),
  )
}

///|
async test "RemoteCompilerAdapter validates wasm magic and WasmGuestEngine caches compiled modules" {
  let corrupt_transport : FakeRemoteBuildTransport = {
    build_count: 0,
    return_corrupt: true,
  }
  let corrupt_compiler = RemoteCompilerAdapter::new(corrupt_transport)
  assert_true(
    corrupt_compiler.compile_to_wasm("fn main { () }", "k1") is Err(_),
  )

  let ok_transport : FakeRemoteBuildTransport = {
    build_count: 0,
    return_corrupt: false,
  }
  let compiler = RemoteCompilerAdapter::new(ok_transport)
  assert_eq(compiler.compiler_name(), "remote:pod-build")

  let rt : FakeWamrRuntime = { runs: [] }
  let engine = WasmGuestEngine::new(rt, compiler=Some(compiler))
  let router = MultiEngineRouter::new(compiler=Some(compiler))
  router.register(engine)

  assert_true(router.supports(Wasm))
  assert_true(router.has_compiler())
  assert_eq(engine.engine_id(), "wasm:wamr")

  let bridge : FakeHostBridge = { tools: [], stages: [], logs: [], }
  let req : GuestExecutionRequest = {
    invocation_id: "inv-wasm-1",
    kind: Wasm,
    source_or_ref: "pub fn execute() -> Int32 { 42 }",
    entry_point: "execute",
    input: Json::object(Map::from_array([("path", Json::string("README.md"))])),
    allowed_tools: ["read_file"],
    timeout_ms: 5000,
    max_memory_bytes: 16 * 1024 * 1024,
  }

  let first = router.dispatch(req, bridge)
  assert_true(first.ok)
  assert_eq(ok_transport.build_count, 1)
  assert_eq(engine.cached_artifacts_count(), 1)
  assert_eq(rt.runs.length(), 1)
  assert_eq(bridge.tools, ["read_file"])

  // Second run with identical source hits in-memory compiled cache (zero recompile).
  let second = router.dispatch({ ..req, invocation_id: "inv-wasm-2" }, bridge)
  assert_true(second.ok)
  assert_eq(ok_transport.build_count, 1)
  assert_eq(rt.runs.length(), 2)
}

///|
async test "WasmGuestEngine loads precompiled module without compiler and fails closed when unconfigured" {
  let rt : FakeWamrRuntime = { runs: [] }
  let loader : FakeWasmLoader = {
    modules: Map::from_array([
      ("plugins/echo.wasm", b"\x00asm\x01\x00\x00\x00"),
    ]),
  }
  let precompiled_engine = WasmGuestEngine::new(rt, loader=Some(loader))
  let bridge : FakeHostBridge = { tools: [], stages: [], logs: [], }
  let req : GuestExecutionRequest = {
    invocation_id: "inv-pre-1",
    kind: Wasm,
    source_or_ref: "plugins/echo.wasm",
    entry_point: "execute",
    input: Json::object(Map([])),
    allowed_tools: ["read_file"],
    timeout_ms: 3000,
    max_memory_bytes: 8 * 1024 * 1024,
  }
  let res = precompiled_engine.execute(req, bridge)
  assert_true(res.ok)
  assert_eq(rt.runs.length(), 1)

  // Missing loader and missing compiler must fail closed.
  let bare_engine = WasmGuestEngine::new(rt)
  let bare_res = bare_engine.execute(req, bridge)
  assert_false(bare_res.ok)
}
