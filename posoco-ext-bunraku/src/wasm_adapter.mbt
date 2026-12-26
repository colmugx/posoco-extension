///|
/// Decoupled Wasm execution and remote compilation adapters for
/// `posoco-ext-bunraku`.
///
/// Bounded-context invariants:
/// - Zero dependency on `fuwabox`, `fuwapod`, `elyra`, or any specific host.
/// - Hosts cooperatively plug in any `WasmRuntimePort` (e.g. Fuwabox WAMR)
///   and any `RemoteBuildTransport` (e.g. Fuwapod `pod.build`) at composition
///   time without altering Bunraku's core contracts.

///|
/// Narrow Wasm runtime port implemented by the embedding host (e.g. WAMR).
pub(open) trait WasmRuntimePort {
  fn runtime_name(Self) -> String
  async fn run_wasm(
    Self,
    wasm_bytes : Bytes,
    entry_point : String,
    input : Json,
    max_memory_bytes : Int32,
    timeout_ms : Int32,
    bridge : &GuestHostBridge,
  ) -> GuestExecutionOutcome noraise
}

///|
/// Optional loader resolving precompiled `.wasm` module references (e.g. plugin
/// `component_ref` paths) into raw WebAssembly binary bytes.
pub(open) trait WasmModuleLoader {
  async fn load_wasm(Self, module_ref : String) -> Result[Bytes, String] noraise
}

///|
/// Generic remote artifact build transport (e.g. backed by a remote build node
/// or persistent compute pod exposing `language + target -> wasm bytes`).
pub(open) trait RemoteBuildTransport {
  fn transport_name(Self) -> String
  async fn build_artifact(
    Self,
    language : String,
    target : String,
    source : String,
    cache_key : String,
  ) -> Result[Bytes, String] noraise
}

///|
/// Returns true when `bytes` begins with the standard WebAssembly binary magic
/// header (`\x00asm`).
pub fn is_valid_wasm_magic(bytes : Bytes) -> Bool {
  bytes.length() >= 4 &&
  bytes[0] == b'\x00' &&
  bytes[1] == b'a' &&
  bytes[2] == b's' &&
  bytes[3] == b'm'
}

///|
/// `CompilerPort` implementation delegating source compilation over any
/// `RemoteBuildTransport` with fail-closed `\x00asm` binary validation.
pub struct RemoteCompilerAdapter {
  transport : &RemoteBuildTransport
  language : String
  target : String
}

///|
pub fn RemoteCompilerAdapter::new(
  transport : &RemoteBuildTransport,
  language~ : String = "moonbit",
  target~ : String = "wasm",
) -> RemoteCompilerAdapter {
  { transport, language, target, }
}

///|
pub impl CompilerPort for RemoteCompilerAdapter with fn compiler_name(
  self : RemoteCompilerAdapter,
) -> String {
  "remote:" + self.transport.transport_name()
}

///|
pub impl CompilerPort for RemoteCompilerAdapter with fn compile_to_wasm(
  self : RemoteCompilerAdapter,
  source : String,
  cache_key : String,
) -> Result[Bytes, String] noraise {
  if source.trim().is_empty() {
    return Err("remote compiler requires non-empty source")
  }
  let clean_key = cache_key.trim().to_owned()
  let effective_key = if clean_key.is_empty() { "ephemeral" } else { clean_key }
  match
    self.transport.build_artifact(
      self.language,
      self.target,
      source,
      effective_key,
    ) {
    Err(err) => Err(err)
    Ok(wasm_bytes) =>
      if !is_valid_wasm_magic(wasm_bytes) {
        Err(
          "fail-closed: remote compiler returned invalid Wasm binary (missing \\0asm magic)",
        )
      } else {
        Ok(wasm_bytes)
      }
  }
}

///|
pub extend RemoteCompilerAdapter with CompilerPort::{
  compiler_name,
  compile_to_wasm,
}

///|
/// `GuestEngine` executing WebAssembly modules via any `WasmRuntimePort`.
/// Resolves bytes via:
/// 1. `WasmModuleLoader` (when `loader` is attached and recognizes `source_or_ref`)
/// 2. In-memory compiled artifact cache keyed by `source_or_ref`
/// 3. `CompilerPort` (e.g. `RemoteCompilerAdapter` or local `moonc`)
/// Fails closed if no valid `\x00asm` binary can be produced.
pub struct WasmGuestEngine {
  runtime : &WasmRuntimePort
  loader : &WasmModuleLoader?
  compiler : &CompilerPort?
  compiled_cache : Map[String, Bytes]
}

///|
pub fn WasmGuestEngine::new(
  runtime : &WasmRuntimePort,
  loader~ : &WasmModuleLoader? = None,
  compiler~ : &CompilerPort? = None,
) -> WasmGuestEngine {
  { runtime, loader, compiler, compiled_cache: Map([]), }
}

///|
pub fn WasmGuestEngine::cached_artifacts_count(self : WasmGuestEngine) -> Int32 {
  self.compiled_cache.length()
}

///|
async fn WasmGuestEngine::resolve_wasm_bytes(
  self : WasmGuestEngine,
  req : GuestExecutionRequest,
) -> Result[Bytes, String] noraise {
  match self.loader {
    Some(ldr) =>
      match ldr.load_wasm(req.source_or_ref) {
        Ok(bytes) =>
          if is_valid_wasm_magic(bytes) {
            return Ok(bytes)
          } else {
            return Err("fail-closed: loaded wasm artifact missing \\0asm magic")
          }
        Err(load_err) =>
          match self.compiler {
            None => return Err(load_err)
            Some(_) => ()
          }
      }
    None => ()
  }
  match self.compiled_cache.get(req.source_or_ref) {
    Some(cached) => return Ok(cached)
    None => ()
  }
  match self.compiler {
    None =>
      Err(
        "fail-closed: no WasmModuleLoader or CompilerPort configured to produce Wasm bytes",
      )
    Some(comp) =>
      match comp.compile_to_wasm(req.source_or_ref, req.invocation_id) {
        Err(err) => Err(err)
        Ok(bytes) =>
          if !is_valid_wasm_magic(bytes) {
            Err("fail-closed: compiler returned invalid Wasm binary")
          } else {
            self.compiled_cache[req.source_or_ref] = bytes
            Ok(bytes)
          }
      }
  }
}

///|
pub impl GuestEngine for WasmGuestEngine with fn engine_id(
  self : WasmGuestEngine,
) -> String {
  "wasm:" + self.runtime.runtime_name()
}

///|
pub impl GuestEngine for WasmGuestEngine with fn guest_kind(
  _self : WasmGuestEngine,
) -> GuestKind {
  Wasm
}

///|
pub impl GuestEngine for WasmGuestEngine with fn execute(
  self : WasmGuestEngine,
  req : GuestExecutionRequest,
  bridge : &GuestHostBridge,
) -> GuestExecutionOutcome noraise {
  let wasm_bytes = match self.resolve_wasm_bytes(req) {
    Ok(b) => b
    Err(err) => return GuestExecutionOutcome::failure(err)
  }
  self.runtime.run_wasm(
    wasm_bytes,
    req.entry_point,
    req.input,
    req.max_memory_bytes,
    req.timeout_ms,
    bridge,
  )
}

///|
pub extend WasmGuestEngine with GuestEngine::{engine_id, guest_kind, execute}
