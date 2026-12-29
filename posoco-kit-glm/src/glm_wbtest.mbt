///|
test "glm_matches recognizes direct, z-ai, and group ids" {
  assert_true(glm_matches(@profile.ModelIdentity::parse("glm-5.3-flash")))
  assert_true(glm_matches(@profile.ModelIdentity::parse("z-ai/glm-5")))
  assert_true(glm_matches(@profile.ModelIdentity::parse("group/glm-5.3")))
  assert_false(glm_matches(@profile.ModelIdentity::parse("group/auto")))
  assert_false(
    glm_matches(@profile.ModelIdentity::parse("deepseek/deepseek-v4")),
  )
}

///|
test "glm_patch_wire_body enforces messages temperature range and vendor thinking" {
  let profile = glm_profile()
  let identity = @profile.ModelIdentity::parse("z-ai/glm-5.3")
  let msg_ctx = @profile.RequestContext::RequestContext(
    identity~,
    capabilities=@profile.EndpointCapabilities::native(Messages),
    thinking=true,
    effort=Some("high"),
  )
  let hooks = profile.hooks(msg_ctx)
  let ok_body : Map[String, Json] = { "temperature": Json::number(0.8) }
  hooks.apply_body(ok_body, msg_ctx)
  assert_eq(
    ok_body.get("thinking"),
    Some(Json::object({ "type": Json::string("enabled") })),
  )
  assert_eq(ok_body.get("reasoning_effort"), Some(Json::string("high")))

  let bad_body : Map[String, Json] = { "temperature": Json::number(1.2) }
  let failed = try {
    hooks.apply_body(bad_body, msg_ctx)
    false
  } catch {
    @posoco.ModelError::RequestBuild(_) => true
    _ => false
  }
  assert_true(failed)

  // Gateway-translated endpoint skips vendor fields.
  let tr_ctx = @profile.RequestContext::RequestContext(
    identity=@profile.ModelIdentity::parse("group/glm-5.3"),
    capabilities=@profile.EndpointCapabilities::gateway_translated(
      ChatCompletions,
    ),
    thinking=true,
    effort=Some("high"),
  )
  let tr_body : Map[String, Json] = Map([])
  profile.hooks(tr_ctx).apply_body(tr_body, tr_ctx)
  assert_eq(tr_body.get("thinking"), None)
}
