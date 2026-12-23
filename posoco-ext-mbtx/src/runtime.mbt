///|
pub using @protocol {type Outcome}

///|
#derive(Debug)
pub suberror RuntimeError {
  ToolchainUnavailable(String)
  BuildFailed(String)
  ProtocolFailure(String)
  GuestFailure(String)
  TimedOut(String)
  Cancelled
  Closed
  Invalid(String)
}

///|
pub extend RuntimeError with Debug::{to_repr}

///|
#derive(Debug)
pub(all) struct Diagnostic {
  level : String
  content : String
}

///|
pub extend Diagnostic with Debug::{to_repr}

///|
pub(all) struct ToolCallTrace {
  request_id : Int32
  name : String
  arguments : Json
  outcome : Outcome
}

///|
pub(all) struct InvocationResult {
  outcome : Outcome
  stderr : String
  logs : Array[Diagnostic]
  calls : Array[ToolCallTrace]
}

///|
/// Auto prefers moonx; Moon uses build-only followed by a directly owned moonrun.
#derive(Debug, Eq)
pub(all) enum Launcher {
  Auto
  Moon
  Moonx
}

///|
pub extend Launcher with Debug::{to_repr}

///|
pub extend Launcher with Eq::{equal, not_equal}

///|
struct Runtime {
  launcher : Launcher
  moon : String
  moonx : String
  moonrun : String
  toolchain : ToolchainManager
  build_cache : String?
  build_lock : @async.Mutex
  active : Map[String, () -> Unit]
  mut closed : Bool
}

///|
pub fn Runtime::Runtime(
  launcher~ : Launcher = Auto,
  moon~ : String = "moon",
  moonx~ : String = "moonx",
  moonrun~ : String = "moonrun",
  home? : String,
  prefer_system~ : Bool = true,
  build_cache? : String,
) -> Runtime {
  {
    launcher,
    moon,
    moonx,
    moonrun,
    toolchain: ToolchainManager(home?, prefer_system~),
    build_cache,
    build_lock: @async.Mutex(),
    active: Map([]),
    closed: false,
  }
}

///|
pub fn Runtime::cancel(self : Runtime, invocation_id : String) -> Bool {
  match self.active.get(invocation_id) {
    Some(cancel) => {
      cancel()
      true
    }
    None => false
  }
}

///|
pub fn Runtime::close(self : Runtime) -> Unit raise RuntimeError {
  if !self.active.is_empty() {
    raise RuntimeError::Invalid(
      "cancel and join active invocations before closing runtime",
    )
  }
  self.closed = true
}

///|
/// Read-only diagnostics; querying never triggers a download.
pub fn Runtime::toolchain_status(self : Runtime) -> String {
  self.toolchain.status()
}

///|
/// The caller owns the lifetime and cleanup of this persistent compiler cache.
pub fn Runtime::build_cache_directory(self : Runtime) -> String? {
  self.build_cache
}
