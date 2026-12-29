///|
test "openai_matches recognizes gpt, o-series, codex, and group ids" {
  assert_true(openai_matches(@profile.ModelIdentity::parse("openai/gpt-5")))
  assert_true(
    openai_matches(@profile.ModelIdentity::parse("codex/gpt-responses")),
  )
  assert_true(openai_matches(@profile.ModelIdentity::parse("group/gpt-5-mini")))
  assert_true(openai_matches(@profile.ModelIdentity::parse("o3-mini")))
  assert_false(openai_matches(@profile.ModelIdentity::parse("group/auto")))
}

///|
test "openai_patch_wire_body strips reasoning temperature and adds prompt_cache_key" {
  let profile = openai_profile()
  let req_ctx = @profile.RequestContext::RequestContext(
    identity=@profile.ModelIdentity::parse("openai/gpt-5"),
    capabilities=@profile.EndpointCapabilities::native(
      Responses,
      allows_prompt_cache_key=true,
    ),
    session_id=Some("sess-oa"),
    thinking=true,
    effort=Some("high"),
  )
  let body : Map[String, Json] = { "temperature": Json::number(0.0) }
  profile.hooks(req_ctx).apply_body(body, req_ctx)
  assert_false(body.contains("temperature"))
  assert_true(body.contains("prompt_cache_key"))

  // Non-reasoning gpt-4o keeps temperature.
  let chat_ctx = @profile.RequestContext::RequestContext(
    identity=@profile.ModelIdentity::parse("openai/gpt-4o"),
    capabilities=@profile.EndpointCapabilities::native(ChatCompletions),
    thinking=true,
  )
  let chat_body : Map[String, Json] = { "temperature": Json::number(0.5) }
  profile.hooks(chat_ctx).apply_body(chat_body, chat_ctx)
  assert_eq(chat_body.get("temperature"), Some(Json::number(0.5)))
}
