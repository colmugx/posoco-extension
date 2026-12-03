///|
/// Build the provider-owned OpenAI model catalog.
///
/// OpenAI API-key and ChatGPT/Codex OAuth model discovery stay separate all
/// the way from response parsing to slot construction.  The router receives
/// only ready model slots and opaque provider capability metadata.

///|
fn openai_api_base_url() -> String {
  "https://api.openai.com/v1"
}

///|
fn openai_api_base_for_key(config : OpenAIConfig) -> String {
  if config.base_url == codex_oauth_api_base() {
    openai_api_base_url()
  } else {
    config.base_url
  }
}

///|
fn openai_apply_effort(config : OpenAIConfig, effort : String?) -> OpenAIConfig {
  match effort {
    Some(value) => config.with_reasoning_effort(value)
    None => config
  }
}

///|
fn openai_catalog_slot(
  config : OpenAIConfig,
  oauth : &@oauth.OAuthProvider,
  api_key : &@llm.ApiKeyFactory,
  label~ : String? = None,
  thinking_efforts~ : Array[String] = [],
  context_window~ : Int32? = None,
  context_window_source~ : String = "provider",
  capabilities~ : Array[String] = [],
  default_effort~ : String? = None,
  quota_tracker~ : CodexQuotaTracker? = None,
) -> @llm.ModelSlot {
  // Every slot port shares the factory port's quota tracker so switching
  // models (or rebuilding a slot on credential/effort change) never drops
  // the Codex header capture.
  let capabilities = capabilities.copy()
  if config.use_responses_lite && !capabilities.contains("use_responses_lite") {
    capabilities.push("use_responses_lite")
  }
  let config = { ..config, supports_images: capabilities.contains("image_in"), }
  let port : &@posoco.ModelPort = OpenAIModelPort(config, quota_tracker~)
  let slot_id = "openai/" + config.model
  let rebuild_on_effort : ((String) -> @llm.ModelSlot)? = if thinking_efforts.is_empty() {
    None
  } else {
    Some(fn(effort) {
      let refreshed = config.with_reasoning_effort(effort)
      openai_catalog_slot(
        refreshed,
        oauth,
        api_key,
        label~,
        thinking_efforts~,
        context_window~,
        context_window_source~,
        capabilities~,
        default_effort~,
        quota_tracker~,
      )
    })
  }
  @llm.ModelSlot::ModelSlot(
    id=slot_id,
    label=match label {
      Some(value) => value
      None => "OpenAI / " + config.model
    },
    provider_id="openai",
    model_id=config.model,
    port~,
    oauth=Some(oauth),
    api_key=Some(api_key),
    thinking_efforts~,
    context_window~,
    context_window_source~,
    capabilities~,
    default_effort~,
    rebuild_on_credential=Some(fn(credential) {
      let base = OpenAIConfig::from_codex_credential(credential, config.model)
      let base = {
        ..base,
        context_window: config.context_window,
        use_responses_lite: config.use_responses_lite,
        web_search: config.web_search,
      }
      let refreshed = openai_apply_effort(base, config.reasoning_effort)
      openai_catalog_slot(
        refreshed,
        oauth,
        api_key,
        label~,
        thinking_efforts~,
        context_window~,
        context_window_source~,
        capabilities~,
        default_effort~,
        quota_tracker~,
      )
    }),
    rebuild_on_api_key=Some(fn(credential) {
      let base = OpenAIConfig::with_base_url(
        credential.secret,
        config.model,
        openai_api_base_for_key(config),
      )
      let base = {
        ..base,
        context_window: config.context_window,
        use_responses_lite: config.use_responses_lite,
        web_search: config.web_search,
      }
      let refreshed = openai_apply_effort(base, config.reasoning_effort)
      openai_catalog_slot(
        refreshed,
        oauth,
        api_key,
        label~,
        thinking_efforts~,
        context_window~,
        context_window_source~,
        capabilities~,
        default_effort~,
        quota_tracker~,
      )
    }),
    rebuild_on_effort~,
  )
}

///|
fn openai_oauth_factory() -> &@oauth.OAuthProvider {
  let implementation = CodexOAuth::CodexOAuth()
  implementation
}

///|
fn openai_api_key_factory() -> &@llm.ApiKeyFactory {
  let implementation = OpenAIProvider()
  implementation
}

///|
pub fn OpenAIModelPort::model_catalog(
  self : OpenAIModelPort,
) -> @llm.ProviderModelCatalog raise @posoco.CompositionError {
  let oauth = openai_oauth_factory()
  let api_key = openai_api_key_factory()
  @llm.ProviderModelCatalog::ProviderModelCatalog(
    provider_id="openai",
    slots=[
      openai_catalog_slot(
        self.config,
        oauth,
        api_key,
        capabilities=["chat", "streaming", "image_in"],
        quota_tracker=self.quota_tracker,
      ),
    ],
    capabilities=["chat", "streaming", "api_key", "oauth"],
  )
}

///|
fn preferred_openai_models(
  models : Array[OpenAIModelInfo],
  preferred_id : String,
) -> Array[OpenAIModelInfo] {
  let result : Array[OpenAIModelInfo] = []
  let mut preferred : OpenAIModelInfo? = None
  for model in models {
    if model.id == preferred_id {
      preferred = Some(model)
    } else {
      result.push(model)
    }
  }
  match preferred {
    Some(model) => {
      let ordered : Array[OpenAIModelInfo] = [model]
      ordered.append(result)
      ordered
    }
    None => models
  }
}

///|
pub fn OpenAIModelPort::model_catalog_from_api_models(
  self : OpenAIModelPort,
  models : Array[OpenAIModelInfo],
) -> @llm.ProviderModelCatalog raise @posoco.CompositionError {
  if models.is_empty() {
    raise @posoco.CompositionError::ManifestSchemaError(
      manifest_id="posoco_ext_openai",
      detail="OpenAI API models endpoint returned an empty catalog",
    )
  }
  let oauth = openai_oauth_factory()
  let api_key = openai_api_key_factory()
  let slots : Array[@llm.ModelSlot] = []
  for info in preferred_openai_models(models, self.config.model) {
    let config = OpenAIConfig::with_base_url(
      self.config.api_key,
      info.id,
      self.config.base_url,
    )
    let config = {
      ..config,
      use_responses_lite: info.use_responses_lite,
      web_search: self.config.web_search,
    }
    slots.push(
      openai_catalog_slot(
        config,
        oauth,
        api_key,
        label=Some(info.display_name),
        capabilities=["chat", "streaming", "api_key", "image_in"],
        quota_tracker=self.quota_tracker,
      ),
    )
  }
  @llm.ProviderModelCatalog::ProviderModelCatalog(
    provider_id="openai",
    slots~,
    capabilities=["chat", "streaming", "api_key"],
  )
}

///|
/// Visibility filter mirroring the Codex CLI's `ModelPreset::filter_by_auth`:
/// in ChatGPT mode all models with `visibility == "list"` are shown
/// (`supported_in_api` is ignored — subscription models are usable through the
/// Codex endpoint even when the plain API does not support them); API-key mode
/// additionally requires `supported_in_api`.
fn preferred_codex_models(
  models : Array[CodexModelInfo],
  preferred_id : String,
  chatgpt_mode~ : Bool,
) -> Array[CodexModelInfo] {
  let visible : Array[CodexModelInfo] = []
  for model in models {
    // The endpoint includes records that are hidden or, in API-key mode, not
    // usable through the plain Responses API.  They are metadata, not
    // selectable model slots.
    let selectable = if chatgpt_mode {
      model.visibility == "list"
    } else {
      model.visibility == "list" && model.supported_in_api
    }
    if selectable {
      visible.push(model)
    }
  }
  let result : Array[CodexModelInfo] = []
  let mut preferred : CodexModelInfo? = None
  for model in visible {
    if model.slug == preferred_id {
      preferred = Some(model)
    } else {
      result.push(model)
    }
  }
  match preferred {
    Some(model) => {
      let ordered : Array[CodexModelInfo] = [model]
      ordered.append(result)
      ordered
    }
    None => result
  }
}

///|
fn codex_model_efforts(info : CodexModelInfo) -> Array[String] {
  info.supported_reasoning_levels.map(fn(level) { level.effort })
}

///|
fn codex_catalog_slot_from_info(
  base_config : OpenAIConfig,
  info : CodexModelInfo,
  oauth : &@oauth.OAuthProvider,
  api_key : &@llm.ApiKeyFactory,
  quota_tracker : CodexQuotaTracker?,
) -> @llm.ModelSlot {
  let efforts = codex_model_efforts(info)
  let selected_effort = match base_config.reasoning_effort {
    Some(value) if efforts.contains(value) => Some(value)
    _ => info.default_reasoning_level
  }
  let config = OpenAIConfig::with_base_url(
    base_config.api_key,
    info.slug,
    codex_oauth_api_base(),
  )
  let config = {
    ..config,
    account_id: base_config.account_id,
    reasoning_effort: selected_effort,
    context_window: info.context_window,
    use_responses_lite: info.use_responses_lite,
    web_search: base_config.web_search,
  }
  let capabilities : Array[String] = ["chat", "streaming", "oauth", "image_in"]
  if info.use_responses_lite {
    capabilities.push("use_responses_lite")
  }
  if !efforts.is_empty() {
    capabilities.push("reasoning")
  }
  openai_catalog_slot(
    config,
    oauth,
    api_key,
    label=Some(info.display_name),
    thinking_efforts=efforts,
    context_window=info.context_window,
    capabilities~,
    default_effort=info.default_reasoning_level,
    quota_tracker~,
  )
}

///|
/// Build one offline slot from a cached discovery record over the Codex
/// OAuth endpoint. Mirrors `codex_catalog_slot_from_info`: the record is the
/// already-filtered projection of a refreshed catalog, so no visibility rule
/// re-runs here; the selected effort honours the base config when still
/// advertised.
fn codex_catalog_slot_from_cached(
  base_config : OpenAIConfig,
  info : OpenAICachedModel,
  oauth : &@oauth.OAuthProvider,
  api_key : &@llm.ApiKeyFactory,
  quota_tracker : CodexQuotaTracker?,
) -> @llm.ModelSlot {
  let selected_effort = match base_config.reasoning_effort {
    Some(value) if info.thinking_efforts.contains(value) => Some(value)
    _ => info.default_effort
  }
  let config = OpenAIConfig::with_base_url(
    base_config.api_key,
    info.model_id,
    codex_oauth_api_base(),
  )
  let config = {
    ..config,
    account_id: base_config.account_id,
    reasoning_effort: selected_effort,
    context_window: info.context_window,
    use_responses_lite: info.use_responses_lite,
    web_search: base_config.web_search,
  }
  let capabilities : Array[String] = ["chat", "streaming", "oauth"]
  if info.use_responses_lite {
    capabilities.push("use_responses_lite")
  }
  if info.image_in {
    capabilities.push("image_in")
  }
  if !info.thinking_efforts.is_empty() {
    capabilities.push("reasoning")
  }
  openai_catalog_slot(
    config,
    oauth,
    api_key,
    thinking_efforts=info.thinking_efforts,
    context_window=info.context_window,
    context_window_source="provider_cache",
    capabilities~,
    default_effort=info.default_effort,
    quota_tracker~,
  )
}

///|
/// Build one offline slot from a cached discovery record over the plain
/// OpenAI-compatible API endpoint.
fn api_catalog_slot_from_cached(
  base_config : OpenAIConfig,
  info : OpenAICachedModel,
  oauth : &@oauth.OAuthProvider,
  api_key : &@llm.ApiKeyFactory,
  quota_tracker : CodexQuotaTracker?,
) -> @llm.ModelSlot {
  let config = OpenAIConfig::with_base_url(
    base_config.api_key,
    info.model_id,
    base_config.base_url,
  )
  let config = {
    ..config,
    context_window: info.context_window,
    reasoning_effort: match base_config.reasoning_effort {
      Some(value) if info.thinking_efforts.contains(value) => Some(value)
      _ => info.default_effort
    },
    use_responses_lite: info.use_responses_lite,
    web_search: base_config.web_search,
  }
  let capabilities : Array[String] = ["chat", "streaming", "api_key"]
  if info.use_responses_lite {
    capabilities.push("use_responses_lite")
  }
  if info.image_in {
    capabilities.push("image_in")
  }
  if !info.thinking_efforts.is_empty() {
    capabilities.push("reasoning")
  }
  openai_catalog_slot(
    config,
    oauth,
    api_key,
    thinking_efforts=info.thinking_efforts,
    context_window=info.context_window,
    context_window_source="provider_cache",
    capabilities~,
    default_effort=info.default_effort,
    quota_tracker~,
  )
}

///|
/// Rebuild the multi-slot catalog offline from host-cached discovery
/// records, so a restart announces the previously refreshed model list
/// without a network request. `chatgpt_mode~` selects the Codex OAuth slot
/// shape; records arrive in the refreshed catalog's order.
pub fn OpenAIModelPort::model_catalog_from_cached_models(
  self : OpenAIModelPort,
  models : Array[OpenAICachedModel],
  chatgpt_mode~ : Bool,
) -> @llm.ProviderModelCatalog raise @posoco.CompositionError {
  if models.is_empty() {
    raise @posoco.CompositionError::ManifestSchemaError(
      manifest_id="posoco_ext_openai",
      detail="cached OpenAI model records are empty",
    )
  }
  let oauth = openai_oauth_factory()
  let api_key = openai_api_key_factory()
  let slots : Array[@llm.ModelSlot] = []
  let mut has_reasoning = false
  for info in models {
    if !info.thinking_efforts.is_empty() {
      has_reasoning = true
    }
    slots.push(
      if chatgpt_mode {
        codex_catalog_slot_from_cached(
          self.config,
          info,
          oauth,
          api_key,
          self.quota_tracker,
        )
      } else {
        api_catalog_slot_from_cached(
          self.config,
          info,
          oauth,
          api_key,
          self.quota_tracker,
        )
      },
    )
  }
  let capabilities : Array[String] = if chatgpt_mode {
    ["chat", "streaming", "oauth"]
  } else {
    ["chat", "streaming", "api_key"]
  }
  if has_reasoning {
    capabilities.push("reasoning")
  }
  @llm.ProviderModelCatalog::ProviderModelCatalog(
    provider_id="openai",
    slots~,
    capabilities~,
  )
}

///|
/// Build the catalog from a live Codex `/models` response.  Only the ChatGPT
/// OAuth refresh path reaches here (the endpoint requires the account header),
/// so the ChatGPT-auth visibility rule applies: `supported_in_api` does not
/// gate subscription models.
pub fn OpenAIModelPort::model_catalog_from_codex_models(
  self : OpenAIModelPort,
  models : Array[CodexModelInfo],
) -> @llm.ProviderModelCatalog raise @posoco.CompositionError {
  let visible = preferred_codex_models(
    models,
    self.config.model,
    chatgpt_mode=true,
  )
  if visible.is_empty() {
    raise @posoco.CompositionError::ManifestSchemaError(
      manifest_id="posoco_ext_openai",
      detail="Codex models endpoint returned no selectable models",
    )
  }
  let oauth = openai_oauth_factory()
  let api_key = openai_api_key_factory()
  let slots : Array[@llm.ModelSlot] = []
  let mut has_reasoning = false
  for info in visible {
    if !info.supported_reasoning_levels.is_empty() {
      has_reasoning = true
    }
    slots.push(
      codex_catalog_slot_from_info(
        self.config,
        info,
        oauth,
        api_key,
        self.quota_tracker,
      ),
    )
  }
  let capabilities : Array[String] = ["chat", "streaming", "oauth"]
  if has_reasoning {
    capabilities.push("reasoning")
  }
  @llm.ProviderModelCatalog::ProviderModelCatalog(
    provider_id="openai",
    slots~,
    capabilities~,
  )
}
