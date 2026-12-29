///|
/// The wire dialect spoken to an upstream endpoint.
#derive(Eq, Debug)
pub(all) enum WireProtocol {
  ChatCompletions
  Responses
  Messages
}

///|
pub extend WireProtocol with Eq::{equal, not_equal}

///|
pub extend WireProtocol with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub impl Show for WireProtocol with fn to_string(self : WireProtocol) -> String {
  match self {
    ChatCompletions => "chat_completions"
    Responses => "responses"
    Messages => "messages"
  }
}

///|
pub extend WireProtocol with Show::{to_string, output}

///|
pub fn WireProtocol::to_id(self : WireProtocol) -> String {
  self.to_string()
}

///|
/// Canonical identity extracted from a raw catalog model ID (or routing-group ID).
///
/// Routing groups named after a concrete model family (such as
/// `group/deepseek-v4.1-flash` or `auto/kimi-k2.5`) strip the `group/` or
/// `auto/` prefix to expose the canonical `slug`, letting model-family policies
/// apply cleanly. Generic groups (such as `group/auto` or `group/default`)
/// yield slugs (`"auto"`, `"default"`) that match no family and fall back to
/// the no-op standard profile.
#derive(Eq, Debug)
pub(all) struct ModelIdentity {
  raw_id : String
  provider_hint : String?
  vendor_prefix : String?
  slug : String
  is_routing_group : Bool
}

///|
pub extend ModelIdentity with Eq::{equal, not_equal}

///|
pub extend ModelIdentity with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Parse a raw model identifier into a normalized `ModelIdentity`.
pub fn ModelIdentity::parse(
  model_id : String,
  provider_hint~ : String? = None,
  is_routing_group~ : Bool = false,
) -> ModelIdentity {
  let trimmed = model_id.trim().to_owned()
  let lower = trimmed.to_lower()
  let inferred_group = is_routing_group ||
    lower.has_prefix("group/") ||
    lower.has_prefix("auto/")
  let vendor_prefix : String? = match lower.find("/") {
    Some(at) if at > 0 => Some(lower[:at].to_owned())
    _ => None
  }
  let stripped = if lower.has_prefix("group/") {
    lower["group/".length():].to_owned()
  } else if lower.has_prefix("auto/") {
    lower["auto/".length():].to_owned()
  } else {
    lower
  }
  let slug = match stripped.rev_find("/") {
    Some(at) if at + 1 < stripped.length() => stripped[at + 1:].to_owned()
    _ => stripped
  }
  let normalized_hint : String? = match provider_hint {
    Some(h) => {
      let ht = h.trim().to_owned().to_lower()
      if ht.is_empty() {
        None
      } else {
        Some(ht)
      }
    }
    None => None
  }
  {
    raw_id: trimmed,
    provider_hint: normalized_hint,
    vendor_prefix,
    slug,
    is_routing_group: inferred_group,
  }
}
