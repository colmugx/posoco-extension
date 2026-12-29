///|
/// GLM model-family matching and wire rules (Messages + Chat Completions).

///|
/// Match GLM model identities, including model-named routing groups
/// (`glm-5.3`, `glm-5.3-flash`, `z-ai/glm-5`, `group/glm-5`).
pub fn glm_matches(identity : @profile.ModelIdentity) -> Bool {
  let slug = identity.slug
  slug.has_prefix("glm-") ||
  slug == "glm" ||
  slug.has_prefix("glm4") ||
  slug.has_prefix("glm5")
}

///|
/// Validate Messages-wire temperature range for GLM endpoints.
pub fn glm_validate_messages_temperature(
  temperature : Double?,
) -> Unit raise @posoco.ModelError {
  match temperature {
    Some(t) if t > 1.0 =>
      raise @posoco.ModelError::RequestBuild(
        "glm request build failure (stage=temperature, category=range): messages temperature must be within [0, 1]",
      )
    _ => ()
  }
}

///|
/// Patch a Messages or Chat Completions request body for GLM models.
pub fn glm_patch_wire_body(
  body : Map[String, Json],
  req_ctx : @profile.RequestContext,
) -> Unit raise @posoco.ModelError {
  match req_ctx.capabilities.wire {
    @profile.WireProtocol::Messages => {
      match body.get("temperature") {
        Some(Json::Number(t, ..)) => glm_validate_messages_temperature(Some(t))
        _ => ()
      }
      if req_ctx.capabilities.allows_vendor_body_fields && req_ctx.thinking {
        body["thinking"] = Json::object({ "type": Json::string("enabled") })
        match req_ctx.effort {
          Some(value) if !value.is_empty() && value != "off" && value != "none" =>
            body["reasoning_effort"] = Json::string(value)
          _ => ()
        }
      }
    }
    @profile.WireProtocol::ChatCompletions =>
      if !req_ctx.capabilities.wire_owns_reasoning_schema &&
        req_ctx.capabilities.allows_vendor_body_fields &&
        req_ctx.thinking {
        body["thinking"] = Json::object({ "type": Json::string("enabled") })
        match req_ctx.effort {
          Some(value) if !value.is_empty() && value != "off" && value != "none" =>
            body["reasoning_effort"] = Json::string(value)
          _ => ()
        }
      }
    @profile.WireProtocol::Responses => ()
  }
}

///|
/// Construct the GLM `ModelProfile`.
pub fn glm_profile() -> @profile.ModelProfile {
  {
    id: "glm",
    matches: glm_matches,
    compact_threshold: None,
    prepare_request: fn(messages, tools, options, _req_ctx) {
      { messages, tools, options, strip_injected_tail: false, }
    },
    wire_hooks: fn(_req_ctx) {
      {
        patch_body: glm_patch_wire_body,
        inspect_stream: None,
        on_http_error: None,
        explicit_terminal_required: fn(_rctx) { false },
      }
    },
    should_retry_low_effort: fn(_completion, _req_ctx) { false },
    compact: None,
  }
}
