///|
/// Output of `ModelProfile::prepare_request`.
pub(all) struct PreparedRequest {
  messages : Array[@posoco.Message]
  tools : Array[@posoco.ToolDef]
  options : @posoco.ChatOptions
  /// When true, `profiled_model_port` restores the caller's original messages
  /// in `processed_messages` so request-local hints never enter session state.
  strip_injected_tail : Bool
}

///|
/// Context supplied to a profile's compaction implementation.
pub(all) struct CompactContext {
  scope : @posoco.InvocationScope
  messages : Array[@posoco.Message]
  tools : Array[@posoco.ToolDef]
  options : @posoco.ChatOptions
  trigger : @posoco.CompactTrigger
  context_window : Int32?
  identity : ModelIdentity
  capabilities : EndpointCapabilities
  /// Execute a summary completion over the underlying endpoint.
  /// Arguments: `(messages, tools, options, stream, disable_thinking)`.
  call_model : async (
    Array[@posoco.Message],
    Array[@posoco.ToolDef],
    @posoco.ChatOptions,
    Bool,
    Bool,
  ) -> @posoco.Completion raise @posoco.ModelError
}

///|
/// A composable model-family policy unit. All hooks default to no-ops via
/// `ModelProfile::standard()`.
pub(all) struct ModelProfile {
  id : String
  matches : (ModelIdentity) -> Bool
  compact_threshold : Double?
  prepare_request : (
    Array[@posoco.Message],
    Array[@posoco.ToolDef],
    @posoco.ChatOptions,
    RequestContext,
  ) -> PreparedRequest
  wire_hooks : (RequestContext) -> WireHooks
  should_retry_low_effort : (@posoco.Completion, RequestContext) -> Bool
  compact : (async (CompactContext) -> @posoco.CompactResult raise @posoco.ModelError)?
}

///|
/// No-op fallback profile for unrecognized models and generic routing groups.
pub fn ModelProfile::standard() -> ModelProfile {
  {
    id: "standard",
    matches: fn(_identity) { true },
    compact_threshold: None,
    prepare_request: fn(messages, tools, options, _ctx) {
      { messages, tools, options, strip_injected_tail: false, }
    },
    wire_hooks: fn(_ctx) { WireHooks::noop() },
    should_retry_low_effort: fn(_completion, _ctx) { false },
    compact: None,
  }
}

///|
/// Prepare a request copy according to this profile.
pub fn ModelProfile::prepare(
  self : ModelProfile,
  messages : Array[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  ctx : RequestContext,
) -> PreparedRequest {
  (self.prepare_request)(messages, tools, options, ctx)
}

///|
/// Build wire hooks for a request context.
pub fn ModelProfile::hooks(
  self : ModelProfile,
  ctx : RequestContext,
) -> WireHooks {
  (self.wire_hooks)(ctx)
}

///|
/// Ordered registry of model-family profiles. First matching profile wins;
/// unmatched identities resolve to `ModelProfile::standard()`.
pub struct ModelProfileRegistry {
  profiles : Array[ModelProfile]
}

///|
pub fn ModelProfileRegistry::new(
  profiles : Array[ModelProfile],
) -> ModelProfileRegistry {
  { profiles: profiles.copy(), }
}

///|
/// Resolve the first matching profile, or `ModelProfile::standard()`.
pub fn ModelProfileRegistry::resolve(
  self : ModelProfileRegistry,
  identity : ModelIdentity,
) -> ModelProfile {
  for profile in self.profiles {
    if (profile.matches)(identity) {
      return profile
    }
  }
  ModelProfile::standard()
}

///|
/// Look up a profile by exact id (`"standard"` always resolves).
pub fn ModelProfileRegistry::by_id(
  self : ModelProfileRegistry,
  id : String,
) -> ModelProfile? {
  let target = id.trim().to_owned().to_lower()
  if target == "standard" || target == "none" {
    return Some(ModelProfile::standard())
  }
  for profile in self.profiles {
    if profile.id.to_lower() == target {
      return Some(profile)
    }
  }
  None
}

///|
/// Resolve a profile honoring an optional user/config override:
/// - `None` or `"auto"` -> match by `identity`
/// - `"none"` or `"standard"` -> `ModelProfile::standard()`
/// - explicit family id -> matching profile by id, falling back to `identity`
pub fn ModelProfileRegistry::resolve_override(
  self : ModelProfileRegistry,
  identity : ModelIdentity,
  override_id : String?,
) -> ModelProfile {
  match override_id {
    None => self.resolve(identity)
    Some(raw) => {
      let trimmed = raw.trim().to_owned().to_lower()
      if trimmed.is_empty() || trimmed == "auto" {
        self.resolve(identity)
      } else if trimmed == "none" || trimmed == "standard" {
        ModelProfile::standard()
      } else {
        match self.by_id(trimmed) {
          Some(profile) => profile
          None => self.resolve(identity)
        }
      }
    }
  }
}
