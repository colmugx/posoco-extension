///|
/// Verdict returned by a stream inspector on each accumulated SSE step.
#derive(Eq, Debug)
pub(all) enum StreamVerdict {
  Continue
  Abort(category~ : String, message~ : String)
}

///|
pub extend StreamVerdict with Eq::{equal, not_equal}

///|
pub extend StreamVerdict with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Immutable per-request context passed to profile preparation and wire hooks.
pub(all) struct RequestContext {
  identity : ModelIdentity
  capabilities : EndpointCapabilities
  session_id : String?
  tools_present : Bool
  streaming : Bool
  thinking : Bool
  effort : String?
  is_compact : Bool
}

///|
pub fn RequestContext::RequestContext(
  identity~ : ModelIdentity,
  capabilities~ : EndpointCapabilities,
  session_id~ : String? = None,
  tools_present~ : Bool = false,
  streaming~ : Bool = false,
  thinking~ : Bool = false,
  effort~ : String? = None,
  is_compact~ : Bool = false,
) -> RequestContext {
  {
    identity,
    capabilities,
    session_id,
    tools_present,
    streaming,
    thinking,
    effort,
    is_compact,
  }
}

///|
/// Wire-level hooks executed inside a protocol transport loop.
pub(all) struct WireHooks {
  patch_body : (Map[String, Json], RequestContext) -> Unit raise @posoco.ModelError
  inspect_stream : ((@posoco.StreamAccumulator, Bool) -> StreamVerdict)?
  on_http_error : ((Int32, String) -> Unit)?
  explicit_terminal_required : (RequestContext) -> Bool
}

///|
pub fn WireHooks::noop() -> WireHooks {
  {
    patch_body: fn(_body, _ctx) { () },
    inspect_stream: None,
    on_http_error: None,
    explicit_terminal_required: fn(_ctx) { false },
  }
}

///|
/// Apply `patch_body` to a JSON object body in place.
pub fn WireHooks::apply_body(
  self : WireHooks,
  body : Map[String, Json],
  ctx : RequestContext,
) -> Unit raise @posoco.ModelError {
  (self.patch_body)(body, ctx)
}

///|
/// Apply `patch_body` to a `Json` value when it is an object.
pub fn WireHooks::apply_json_body(
  self : WireHooks,
  body : Json,
  ctx : RequestContext,
) -> Json raise @posoco.ModelError {
  match body {
    Json::Object(fields) => {
      (self.patch_body)(fields, ctx)
      Json::object(fields)
    }
    other => other
  }
}

///|
/// Run `inspect_stream` if present, returning `Continue` otherwise.
pub fn WireHooks::check_stream(
  self : WireHooks,
  acc : @posoco.StreamAccumulator,
  done~ : Bool,
) -> StreamVerdict {
  match self.inspect_stream {
    Some(inspect) => inspect(acc, done)
    None => StreamVerdict::Continue
  }
}

///|
/// Notify `on_http_error` when present.
pub fn WireHooks::notify_http_error(
  self : WireHooks,
  status : Int32,
  body_text : String,
) -> Unit {
  match self.on_http_error {
    Some(handler) => handler(status, body_text)
    None => ()
  }
}

///|
/// Whether the wire loop must reject EOF without an explicit terminal event.
pub fn WireHooks::requires_explicit_terminal(
  self : WireHooks,
  ctx : RequestContext,
) -> Bool {
  (self.explicit_terminal_required)(ctx)
}
