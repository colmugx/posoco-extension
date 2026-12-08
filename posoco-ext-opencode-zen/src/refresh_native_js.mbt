///|
/// RefreshableProviderFactory::refresh impl via @http.

///|
pub impl @llm.RefreshableProviderFactory for OpenCodeZenProvider with fn refresh(
  self : OpenCodeZenProvider,
  source : @llm.ProviderConfigSource,
) -> @llm.ProviderBuildResult raise @posoco.CompositionError {
  let api_key = match zen_resolve_api_key(source) {
    Some(value) => value
    None => return @llm.ProviderBuildResult::Unconfigured
  }
  let base_url = zen_resolve_base_url(source)
  let preferred = zen_resolve_model(source)
  let overrides = zen_protocol_overrides(source)
  let config = OpenCodeZenConfig(api_key, base_url~, model=preferred)
  let models = fetch_zen_models(config.base_url, config.api_key) catch {
    err =>
      raise @posoco.CompositionError::ManifestSchemaError(
        manifest_id="posoco_ext_opencode_zen",
        detail="OpenCode Zen model catalog refresh failed: " + err.to_string(),
      )
  }
  let metas : Map[String, ZenModelMeta] = fetch_models_dev_meta() catch {
    _ => Map::from_array([])
  }
  let api_key_factory : &@llm.ApiKeyFactory = self
  let catalog = zen_model_catalog(
    config,
    models,
    preferred,
    metas,
    api_key_factory,
    overrides~,
  )
  zen_register_quota_sources()
  @llm.ProviderBuildResult::Ready(catalog)
}

///|
pub extend OpenCodeZenProvider with @posoco/ext-llm.RefreshableProviderFactory::{
  refresh,
}
