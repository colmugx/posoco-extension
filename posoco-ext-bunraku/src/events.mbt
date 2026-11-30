///|
/// One settled nested call inside a run_code invocation — an append-only
/// terminal fact for flow rendering: the enclosing run_code tool call is the
/// visible node, and each guest `ctx.call` hangs beneath it via
/// `parent_call`. Emitted once per call, after it settles; intermediate
/// states are not observable at the host and are never fabricated.
#derive(Debug)
pub(all) struct NestedCallEvent {
  parent_call : String
  request_id : Int32
  name : String
  arguments : Json
  outcome : Json
}

///|
pub extend NestedCallEvent with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One nested `ctx.call` attached to a Bunraku stage for live transcript card
/// rendering.
#derive(Debug)
pub(all) struct BunrakuStageCall {
  request_id : Int32
  name : String
  summary : String
  status : String
  elapsed_ms : Int64
}

///|
pub extend BunrakuStageCall with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One logical segment inside a `run_code` IIFE execution (either explicitly
/// demarcated by `ctx.stage(id, title)` or synthesized for implicit calls).
#derive(Debug)
pub(all) struct BunrakuStageSnapshot {
  id : String
  title : String
  status : String
  detail : String
  elapsed_ms : Int64
  calls : Array[BunrakuStageCall]
}

///|
pub extend BunrakuStageSnapshot with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Live stage-by-stage snapshot emitted while a `run_code` invocation compiles,
/// progresses through stages / nested calls, and settles.
#derive(Debug)
pub(all) struct BunrakuStageEvent {
  parent_call : String
  description : String
  status : String
  elapsed_ms : Int64
  source_preview : String
  result_summary : String
  stages : Array[BunrakuStageSnapshot]
}

///|
pub extend BunrakuStageEvent with @moonbitlang/core/debug.Debug::{to_repr}
