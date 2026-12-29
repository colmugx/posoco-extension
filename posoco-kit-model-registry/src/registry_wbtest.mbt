///|
test "default_model_profiles resolves all families, groups, and generic fallback" {
  let reg = default_model_profiles()
  assert_eq(
    reg.resolve(@profile.ModelIdentity::parse("deepseek/deepseek-v4-pro")).id,
    "deepseek",
  )
  assert_eq(
    reg.resolve(@profile.ModelIdentity::parse("group/deepseek-v4.1-flash")).id,
    "deepseek",
  )
  assert_eq(
    reg.resolve(@profile.ModelIdentity::parse("moonshotai/kimi-k2.5")).id,
    "kimi",
  )
  assert_eq(
    reg.resolve(@profile.ModelIdentity::parse("auto/kimi-k2.5")).id,
    "kimi",
  )
  assert_eq(reg.resolve(@profile.ModelIdentity::parse("z-ai/glm-5")).id, "glm")
  assert_eq(
    reg.resolve(@profile.ModelIdentity::parse("qwen/qwen3-coder")).id,
    "qwen",
  )
  assert_eq(
    reg.resolve(@profile.ModelIdentity::parse("openai/gpt-5")).id,
    "openai",
  )
  assert_eq(
    reg.resolve(@profile.ModelIdentity::parse("group/auto")).id,
    "standard",
  )
  assert_eq(
    reg.resolve(@profile.ModelIdentity::parse("anthropic/messages-model")).id,
    "standard",
  )
}
