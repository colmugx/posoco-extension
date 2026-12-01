///|
priv struct RegisteredPeerDelivery {
  message : PeerMessage
  payload : String
}

///|
/// A per-agent guard. Only a host delivery signal can restrict a turn or
/// authorize a reply correlation; model messages and transcript history
/// are never consulted. The guard never grants permission or consent.
pub struct PeerTurnGuard {
  priv validate_readonly : async (@posoco.ToolCall) -> Bool
  priv pending : Map[String, RegisteredPeerDelivery]
  priv reply_ids : Set[String]
  priv mut in_turn : Bool
  priv mut restricted : Bool
}

///|
/// `validate_readonly` audits the exact tool name and arguments against the
/// host's read-only tool and workspace policy. It must not run the tool,
/// rewrite the call, or request approval. A false result or a raise denies
/// the call. This callback does not apply to `peer_reply`.
pub fn PeerTurnGuard::new(
  validate_readonly~ : async (@posoco.ToolCall) -> Bool,
) -> PeerTurnGuard {
  {
    validate_readonly,
    pending: {},
    reply_ids: Set([]),
    in_turn: false,
    restricted: false,
  }
}

///|
/// Stage a transport-accepted message and its exact host-rendered payload
/// (canonical or legacy). `delivery_id` is a host-owned, one-shot delivery
/// identifier, not an envelope field. Registration alone never affects
/// tools. Do not register user input or transcript messages.
pub fn PeerTurnGuard::register_delivery(
  self : PeerTurnGuard,
  delivery_id : String,
  message : PeerMessage,
  payload : String,
) -> Bool {
  if delivery_id == "" ||
    payload == "" ||
    self.pending.contains(delivery_id) ||
    message.validate() is Err(_) {
    return false
  }
  self.pending[delivery_id] = { message, payload, }
  true
}

///|
/// Remove an undelivered registration (e.g. a dropped wakeup ticket).
pub fn PeerTurnGuard::discard_delivery(
  self : PeerTurnGuard,
  delivery_id : String,
) -> Unit {
  self.pending.remove(delivery_id)
}

///|
/// Host-only signal at the step boundary where this exact payload enters the
/// current turn. Consume a matching registration once. Call after turn begin
/// and before the corresponding model step can issue tools; never infer this
/// signal by scanning even the latest message text for an envelope.
pub fn PeerTurnGuard::confirm_delivery(
  self : PeerTurnGuard,
  delivery_id : String,
  payload : String,
) -> Bool {
  guard self.in_turn &&
    self.pending.get(delivery_id) is Some(delivery) &&
    delivery.payload == payload else {
    return false
  }
  self.pending.remove(delivery_id)
  self.restricted = true
  match delivery.message.kind {
    Ask | Delegate => self.reply_ids.insert(delivery.message.correlation_id)
    Send => ()
  }
  true
}

///|
pub impl @posoco.PipelineHook for PeerTurnGuard with fn on_turn_begin(
  self : PeerTurnGuard,
) -> Unit {
  // Reset at begin as well: hard cancellation can skip on_turn_end.
  self.in_turn = true
  self.restricted = false
  self.reply_ids.clear()
}

///|
pub impl @posoco.PipelineHook for PeerTurnGuard with fn on_turn_end(
  self : PeerTurnGuard,
) -> Unit {
  self.in_turn = false
  self.restricted = false
  self.reply_ids.clear()
}

///|
fn PeerTurnGuard::allows_reply(self : PeerTurnGuard, arguments : Json) -> Bool {
  match arguments {
    Json::Object(fields) =>
      fields.length() == 2 &&
      fields.get("correlation_id") is Some(Json::String(id)) &&
      self.reply_ids.contains(id) &&
      fields.get("text") is Some(Json::String(text)) &&
      text != ""
    _ => false
  }
}

///|
/// Terminal peer gate for a call. Passing leaves the normal permission
/// policy in charge. Call before any approval hook; if composition rewrites
/// calls afterwards, recheck the effective call before execution as well.
pub async fn PeerTurnGuard::check_tool(
  self : PeerTurnGuard,
  call : @posoco.ToolCall,
) -> Unit {
  if !self.restricted {
    return
  }
  if call.name.to_string() == "peer_reply" {
    if !self.allows_reply(call.arguments) {
      raise @posoco.HookAbort::Aborted(
        reason="peer turn: peer_reply must address a request delivered in this turn",
      )
    }
  } else if !(self.validate_readonly)(call) {
    raise @posoco.HookAbort::Aborted(
      reason="peer turn: only audited read-only tool calls are allowed",
    )
  }
}

///|
pub impl @posoco.PipelineHook for PeerTurnGuard with fn before_tool(
  self : PeerTurnGuard,
  call : @posoco.ToolCall,
) -> @posoco.ToolDecision {
  // Reject is not a hard restriction: Posoco lets consent override it.
  self.check_tool(call)
  @posoco.ToolDecision::Approve(call~)
}
