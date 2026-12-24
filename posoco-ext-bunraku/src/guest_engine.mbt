///|
/// Multi-engine execution contracts for `posoco-ext-bunraku` (P0).
///
/// Decouples Bunraku from requiring a host-installed `moon` / `moonrun`
/// toolchain and prepares Bunraku to serve both `run_code` and the upcoming
/// multi-language plugin system:
/// - `Wasm`: Precompiled MoonBit/Rust/etc. `.wasm` modules via `Fuwabox` WAMR.
/// - `Js`: Native JS Realm on JS/Bun hosts, or `moejs` on Go (Scena) hosts.
/// - `Lua`: Reserved for future embedded Lua guest engine.

///|
pub(all) enum GuestKind {
  Wasm
  Js
  Lua
} derive(Show, Eq)

///|
pub fn GuestKind::parse(raw : String) -> Result[GuestKind, String] {
  match raw.trim().to_lower() {
    "wasm" | "moonbit" | "mbtx" => Ok(Wasm)
    "js" | "javascript" | "moejs" => Ok(Js)
    "lua" => Ok(Lua)
    other => Err("unsupported bunraku guest kind: " + other)
  }
}

///|
/// Unified invocation payload handed to any `GuestEngine`.
pub(all) struct GuestExecutionRequest {
  invocation_id : String
  kind : GuestKind
  /// Source code (for JS/Lua or JIT-compiled MoonBit) OR precompiled module ref.
  source_or_ref : String
  /// Exported function / entry point name (e.g. "execute", "run", "on-poll").
  entry_point : String
  input : Json
  allowed_tools : Array[String]
  timeout_ms : Int32
  max_memory_bytes : Int32
} derive(Show, Eq)

///|
pub(all) struct GuestExecutionOutcome {
  ok : Bool
  output : Json
  error : String?
  logs : Array[String]
} derive(Show, Eq)

///|
pub fn GuestExecutionOutcome::success(
  output : Json,
  logs? : Array[String] = [],
) -> GuestExecutionOutcome {
  { ok: true, output, error: None, logs }
}

///|
pub fn GuestExecutionOutcome::failure(
  message : String,
  logs? : Array[String] = [],
) -> GuestExecutionOutcome {
  { ok: false, output: Json::null(), error: Some(message), logs }
}

///|
/// Host-side bridge injected into any guest engine (`Wasm`, `Js`/`moejs`, `Lua`)
/// so every guest language shares identical tool allowlisting, stage reporting,
/// and capability enforcement.
pub(open) trait GuestHostBridge {
  async fn call_tool(Self, name : String, arguments : Json) -> Result[Json, String] noraise
  fn emit_stage(Self, stage_id : String, label : String, done : Bool) -> Unit
  fn log(Self, message : String) -> Unit
}

///|
/// Generic language execution backend registered inside Bunraku.
pub(open) trait GuestEngine {
  fn engine_id(Self) -> String
  fn guest_kind(Self) -> GuestKind
  async fn execute(
    Self,
    req : GuestExecutionRequest,
    bridge : &GuestHostBridge,
  ) -> GuestExecutionOutcome noraise
}

///|
/// Narrow JS engine port designed for:
/// - Direct JS/Bun Realm execution on JS targets
/// - `moejs` embedded execution on Go (Scena) hosts via `go_bridge`
pub(open) trait JsEnginePort {
  fn runtime_name(Self) -> String
  async fn eval_sandboxed(
    Self,
    code : String,
    entry_point : String,
    input : Json,
    timeout_ms : Int32,
    bridge : &GuestHostBridge,
  ) -> GuestExecutionOutcome noraise
}

///|
/// Adapter exposing any `JsEnginePort` (e.g. `moejs` or Bun Realm) as a
/// first-class Bunraku `GuestEngine`.
pub struct JsGuestEngine {
  port : &JsEnginePort
}

///|
pub fn JsGuestEngine::new(port : &JsEnginePort) -> JsGuestEngine {
  { port, }
}

///|
pub impl GuestEngine for JsGuestEngine with fn engine_id(self : JsGuestEngine) -> String {
  "js:" + self.port.runtime_name()
}

///|
pub impl GuestEngine for JsGuestEngine with fn guest_kind(_self : JsGuestEngine) -> GuestKind {
  Js
}

///|
pub impl GuestEngine for JsGuestEngine with async fn execute(
  self : JsGuestEngine,
  req : GuestExecutionRequest,
  bridge : &GuestHostBridge,
) -> GuestExecutionOutcome noraise {
  self.port.eval_sandboxed(
    req.source_or_ref,
    req.entry_point,
    req.input,
    req.timeout_ms,
    bridge,
  )
}

///|
/// Pluggable compiler port decoupling MoonBit source-to-Wasm compilation from
/// a host-installed `moon` toolchain.
/// Implementations can delegate to:
/// 1. `Fuwapod` (`pod.compile_mbtx` inside a Linux Pod with prewarmed cache)
/// 2. Minimal standalone `moonc` bundle
/// 3. Existing local `moon` toolchain when available
pub(open) trait CompilerPort {
  fn compiler_name(Self) -> String
  async fn compile_to_wasm(
    Self,
    source : String,
    cache_key : String,
  ) -> Result[Bytes, String] noraise
}

///|
/// Multi-engine router dispatching Bunraku `run_code` and plugin invocations by
/// `GuestKind` without requiring a local `moon` installation.
pub struct MultiEngineRouter {
  engines : Map[String, &GuestEngine]
  compiler : (&CompilerPort)?
}

///|
pub fn MultiEngineRouter::new(
  compiler? : (&CompilerPort)? = None,
) -> MultiEngineRouter {
  { engines: Map::new(), compiler }
}

///|
fn kind_key(kind : GuestKind) -> String {
  match kind {
    Wasm => "wasm"
    Js => "js"
    Lua => "lua"
  }
}

///|
pub fn MultiEngineRouter::register(
  self : MultiEngineRouter,
  engine : &GuestEngine,
) -> Unit {
  self.engines.set(kind_key(engine.guest_kind()), engine)
}

///|
pub fn MultiEngineRouter::supports(
  self : MultiEngineRouter,
  kind : GuestKind,
) -> Bool {
  self.engines.contains(kind_key(kind))
}

///|
pub fn MultiEngineRouter::has_compiler(self : MultiEngineRouter) -> Bool {
  self.compiler is Some(_)
}

///|
pub async fn MultiEngineRouter::dispatch(
  self : MultiEngineRouter,
  req : GuestExecutionRequest,
  bridge : &GuestHostBridge,
) -> GuestExecutionOutcome noraise {
  match self.engines.get(kind_key(req.kind)) {
    Some(engine) => engine.execute(req, bridge)
    None =>
      GuestExecutionOutcome::failure(
        "fail-closed: no Bunraku GuestEngine registered for kind: " +
        kind_key(req.kind),
      )
  }
}
