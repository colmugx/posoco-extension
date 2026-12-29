///|
/// Default registry aggregating every model-family kit in deterministic order.
/// Multi-provider relays and gateways (OpenCode Zen/Go, OpenRouter, Custom,
/// Copilot, Magpie) compose this single helper to inherit all family policies.
pub fn default_model_profiles(
  deepseek_policy~ : @dk.DeepSeekPolicy = @dk.DeepSeekPolicy::default_protections(),
  deepseek_prompt_profile~ : String = "unknown",
  kimi_send_prompt_cache_key~ : Bool = true,
  kimi_rejection_state~ : Ref[Bool]? = None,
  qwen_config~ : @qwen_kit.QwenWireConfig = @qwen_kit.QwenWireConfig::default(),
  openai_send_prompt_cache_key~ : Bool = true,
  ctx~ : @devkit.ExtContext = @devkit.ExtContext::default(),
  source~ : String = "posoco-kit-model-registry",
) -> @profile.ModelProfileRegistry {
  @profile.ModelProfileRegistry::new([
    @dk.deepseek_profile(
      policy=deepseek_policy,
      prompt_profile=deepseek_prompt_profile,
      ctx~,
      source~,
    ),
    @kimi_kit.kimi_profile(
      send_prompt_cache_key=kimi_send_prompt_cache_key,
      rejection_state=kimi_rejection_state,
    ),
    @glm_kit.glm_profile(),
    @qwen_kit.qwen_profile(config=qwen_config),
    @openai_kit.openai_profile(
      send_prompt_cache_key=openai_send_prompt_cache_key,
    ),
  ])
}
