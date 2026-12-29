///|
/// Explicit capability declaration of the endpoint carrying a model request.
///
/// Family profiles inspect these flags rather than guessing from provider names
/// or model spellings, so vendor-specific wire fields never collide with
/// gateway schemas or protocol translators.
#derive(Eq, Debug)
pub(all) struct EndpointCapabilities {
  wire : WireProtocol
  is_native_endpoint : Bool
  /// True when the endpoint/gateway owns the reasoning wire schema (for
  /// example OpenRouter's `include_reasoning` / `reasoning_details`). When
  /// true, family kits must not inject `thinking` or `reasoning_content`.
  wire_owns_reasoning_schema : Bool
  /// True when the endpoint accepts `prompt_cache_key` as a routing hint.
  allows_prompt_cache_key : Bool
  /// True when the endpoint accepts vendor-private request body fields such
  /// as `thinking`, `enable_thinking`, `preserve_thinking`, or `tool_stream`.
  allows_vendor_body_fields : Bool
  /// True when the endpoint supports replaying full conversation head + tools
  /// verbatim for KV-cache-friendly compaction summaries.
  supports_prefix_replay_compact : Bool
  /// True when the model/endpoint accepts typed image input blocks.
  supports_images : Bool
}

///|
pub extend EndpointCapabilities with Eq::{equal, not_equal}

///|
pub extend EndpointCapabilities with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Native direct or declared-native gateway endpoint capabilities.
pub fn EndpointCapabilities::native(
  wire : WireProtocol,
  allows_prompt_cache_key~ : Bool = false,
  allows_vendor_body_fields~ : Bool = true,
  supports_prefix_replay_compact~ : Bool = false,
  supports_images~ : Bool = false,
) -> EndpointCapabilities {
  {
    wire,
    is_native_endpoint: true,
    wire_owns_reasoning_schema: false,
    allows_prompt_cache_key,
    allows_vendor_body_fields,
    supports_prefix_replay_compact,
    supports_images,
  }
}

///|
/// OpenRouter Chat Completions capabilities: OpenRouter owns the reasoning
/// schema (`include_reasoning` / `reasoning_details`), forbids DeepSeek's
/// `reasoning_content` / vendor body fields, and optionally accepts
/// `prompt_cache_key`.
pub fn EndpointCapabilities::openrouter(
  supports_images~ : Bool = false,
  allows_prompt_cache_key~ : Bool = false,
) -> EndpointCapabilities {
  {
    wire: ChatCompletions,
    is_native_endpoint: false,
    wire_owns_reasoning_schema: true,
    allows_prompt_cache_key,
    allows_vendor_body_fields: false,
    supports_prefix_replay_compact: false,
    supports_images,
  }
}

///|
/// Gateway-translated or dynamically routed endpoint capabilities: private
/// vendor fields and prompt-cache key assumptions are disabled, while
/// protocol-agnostic protections (tool ordering, convergence hints, stream
/// guards, compaction) remain active.
pub fn EndpointCapabilities::gateway_translated(
  wire : WireProtocol,
  supports_images~ : Bool = false,
) -> EndpointCapabilities {
  {
    wire,
    is_native_endpoint: false,
    wire_owns_reasoning_schema: false,
    allows_prompt_cache_key: false,
    allows_vendor_body_fields: false,
    supports_prefix_replay_compact: false,
    supports_images,
  }
}
