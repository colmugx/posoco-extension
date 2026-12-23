///|
/// Posoco-owned OAuth application identity, supplied by host composition.
pub(all) struct CopilotProvider {
  oauth : CopilotOAuth
  ctx : @devkit.ExtContext
}

///|
pub fn CopilotProvider::CopilotProvider(
  client_id : String,
  transport~ : &@oauth.OAuthHttpTransport = @oauth.DefaultOAuthHttpTransport::DefaultOAuthHttpTransport(),
  ctx~ : @devkit.ExtContext = @devkit.ExtContext::default(),
) -> CopilotProvider {
  { oauth: CopilotOAuth(client_id, transport~), ctx, }
}

///|
fn copilot_setting(
  source : @llm.ProviderConfigSource,
  key : String,
) -> String? raise @posoco.CompositionError {
  match source.setting(key) {
    None => None
    Some(Json::String(value)) if value.trim().length() > 0 => Some(value)
    _ =>
      raise @posoco.CompositionError::ManifestSchemaError(
        manifest_id="posoco_ext_copilot",
        detail="expected non-empty string for " + key,
      )
  }
}

///|
fn copilot_protocol_overrides(
  source : @llm.ProviderConfigSource,
) -> Map[String, String] raise @posoco.CompositionError {
  let overrides : Map[String, String] = Map([])
  match source.setting("protocol_overrides") {
    None => ()
    Some(Json::Object(fields)) =>
      for id, value in fields {
        match value {
          Json::String(wire) =>
            match @custom.custom_protocol_of_id(wire) {
              Some(_) => overrides[id] = wire
              None =>
                raise @posoco.CompositionError::ManifestSchemaError(
                  manifest_id="posoco_ext_copilot",
                  detail="protocol_overrides names an unknown wire for \{id}: \{wire}",
                )
            }
          _ =>
            raise @posoco.CompositionError::ManifestSchemaError(
              manifest_id="posoco_ext_copilot",
              detail="protocol_overrides values must be strings: \{id}",
            )
        }
      }
    Some(_) =>
      raise @posoco.CompositionError::ManifestSchemaError(
        manifest_id="posoco_ext_copilot",
        detail="setting protocol_overrides must be an object",
      )
  }
  overrides
}

///|
fn copilot_register_quota_source(
  access_token : String,
  transport : &@oauth.OAuthHttpTransport,
) -> Unit {
  if access_token.length() == 0 {
    return
  }
  let source : &@posoco.QuotaPort = CopilotQuotaSource(
    access_token~,
    transport~,
  )
  @devkit.quota_registry_register_port(copilot_provider_id, source)
}

///|
fn copilot_slot_with_config(
  auth : &@oauth.OAuthProvider,
  transport : &@oauth.OAuthHttpTransport,
  live : Ref[@oauth.Credential],
  store : &@oauth.ProviderCredentialStore?,
  credential : @oauth.Credential,
  selected : CopilotModel,
  config : @custom.CustomConfig,
  overrides : Map[String, String],
  allowed : Bool,
) -> @llm.ModelSlot {
  let wire_port : &@posoco.ModelPort = @custom.CustomModelPort::CustomModelPort(
    copilot_provider_id,
    config,
    request_headers=fn() {
      let headers = Map([
        ("User-Agent", "posoco-ext-copilot"),
        ("X-GitHub-Api-Version", "2026-08-01"),
      ])
      // The shared grant is renewed in place, so the live token rides here
      // instead of a port rebuild per rotation. A slot without account access
      // stays on its empty config token.
      if allowed {
        headers["Authorization"] = "Bearer " + live.val.access_token
      }
      headers
    },
  )
  let port : &@posoco.ModelPort = if allowed {
    let wrapped : &@posoco.ModelPort = CopilotRateLimitModelPort(
      inner=wire_port,
      live~,
      oauth=Some(auth),
      store~,
      transport~,
    )
    wrapped
  } else {
    wire_port
  }
  let capabilities = if selected.supports_images {
    ["chat", "streaming", "oauth", "image_in"]
  } else {
    ["chat", "streaming", "oauth"]
  }
  let slot_efforts = selected.thinking_efforts.copy()
  let selectable = !slot_efforts.is_empty()
  let default_effort : String? = if selectable {
    match config.reasoning_effort {
      Some(effort) => Some(effort)
      None => copilot_default_effort(slot_efforts)
    }
  } else {
    None
  }
  let rebuild_on_effort : ((String) -> @llm.ModelSlot)? = if selectable {
    Some(fn(effort) {
      let rebuilt_config = config.with_reasoning_effort(effort) catch {
        err =>
          abort("Copilot catalog effort rebuild failed: " + err.to_string())
      }
      copilot_slot_with_config(
        auth, transport, live, store, credential, selected, rebuilt_config, overrides,
        allowed,
      )
    })
  } else {
    None
  }
  @llm.ModelSlot::ModelSlot(
    id=copilot_provider_id + "/" + selected.id,
    label="GitHub Copilot / " + selected.id,
    provider_id=copilot_provider_id,
    model_id=selected.id,
    port~,
    oauth=Some(auth),
    context_window=selected.context_window,
    thinking_efforts=slot_efforts,
    capabilities~,
    default_effort~,
    display_group=Some("GitHub Copilot"),
    rebuild_on_credential=Some(fn(updated) {
      live.val = updated
      if copilot_credential_origin(updated) is Some(_) {
        copilot_register_quota_source(updated.access_token, transport)
      }
      copilot_slot(auth, transport, live, store, updated, selected, overrides)
    }),
    rebuild_on_effort~,
  )
}

///|
fn copilot_slot(
  auth : &@oauth.OAuthProvider,
  transport : &@oauth.OAuthHttpTransport,
  live : Ref[@oauth.Credential],
  store : &@oauth.ProviderCredentialStore?,
  credential : @oauth.Credential,
  info : CopilotModel,
  overrides : Map[String, String],
) -> @llm.ModelSlot {
  // A revoked or no-longer-selectable slot must not retain a usable token.
  // The host reconciles slots on catalog refresh; until then fail closed.
  let available = copilot_cached_models(credential).filter(fn(candidate) {
    candidate.id == info.id
  })
  let selected = available.get(0).unwrap_or(info)
  let origin = copilot_credential_origin(credential)
  let allowed = !available.is_empty() && origin is Some(_)
  let (protocol, prefix) = resolve_copilot_wire(
    selected.id,
    selected.protocol,
    selected.prefix,
    overrides~,
  )
  let config = @custom.CustomConfig::CustomConfig(
    if allowed {
      credential.access_token
    } else {
      ""
    },
    base_url=if allowed { origin.unwrap_or("") } else { "" },
    model=selected.id,
    endpoint_prefix=prefix,
    protocol~,
    auth=@custom.CustomAuth::Bearer,
    reasoning_effort=copilot_default_effort(selected.thinking_efforts),
    thinking_efforts=selected.thinking_efforts.copy(),
    context_window=selected.context_window,
    supports_images=selected.supports_images,
    max_output_tokens=selected.max_output_tokens.unwrap_or(8192),
  )
  copilot_slot_with_config(
    auth, transport, live, store, credential, selected, config, overrides, allowed,
  )
}

///|
fn CopilotProvider::catalog(
  self : CopilotProvider,
  credential : @oauth.Credential,
  source : @llm.ProviderConfigSource,
) -> @llm.ProviderBuildResult raise @posoco.CompositionError {
  if copilot_credential_origin(credential) is None {
    raise @posoco.CompositionError::ManifestSchemaError(
      manifest_id="posoco_ext_copilot",
      detail="GitHub Copilot credential has no trusted inference origin; log in again",
    )
  }
  let models = copilot_cached_models(credential)
  if models.is_empty() {
    raise @posoco.CompositionError::ManifestSchemaError(
      manifest_id="posoco_ext_copilot",
      detail="No account model catalog; log in again or refresh the provider",
    )
  }
  let preferred = copilot_setting(source, "model")
  let overrides = copilot_protocol_overrides(source)
  let oauth : &@oauth.OAuthProvider = self.oauth
  let live : Ref[@oauth.Credential] = { val: credential, }
  let store = source.credential_store
  let slots : Array[@llm.ModelSlot] = []
  // Preferred model only changes picker order. It does not grant access or
  // override the wire declared by the account's catalog.
  for info in models {
    if preferred == Some(info.id) {
      slots.push(
        copilot_slot(
          oauth,
          self.oauth.transport,
          live,
          store,
          credential,
          info,
          overrides,
        ),
      )
    }
  }
  for info in models {
    if preferred != Some(info.id) {
      slots.push(
        copilot_slot(
          oauth,
          self.oauth.transport,
          live,
          store,
          credential,
          info,
          overrides,
        ),
      )
    }
  }
  copilot_register_quota_source(credential.access_token, self.oauth.transport)
  @llm.ProviderBuildResult::Ready(
    @llm.ProviderModelCatalog::ProviderModelCatalog(
      provider_id=copilot_provider_id,
      slots~,
      capabilities=["chat", "streaming", "oauth"],
    ),
  )
}

///|
fn copilot_source_credential(
  source : @llm.ProviderConfigSource,
) -> @oauth.Credential? raise @posoco.CompositionError {
  match source.effective_credential(copilot_provider_id) {
    None => None
    Some(@oauth.ProviderCredential::OAuth(value)) => Some(value)
    Some(@oauth.ProviderCredential::ApiKey(_)) =>
      raise @posoco.CompositionError::ManifestSchemaError(
        manifest_id="posoco_ext_copilot",
        detail="GitHub Copilot requires OAuth",
      )
  }
}

///|
pub impl @llm.ProviderFactory for CopilotProvider with fn provider_id(
  _self : CopilotProvider,
) -> String {
  copilot_provider_id
}

///|
pub impl @llm.ProviderFactory for CopilotProvider with fn credential_id(
  _self : CopilotProvider,
) -> String {
  copilot_provider_id
}

///|
pub impl @llm.ProviderFactory for CopilotProvider with fn build(
  self : CopilotProvider,
  source : @llm.ProviderConfigSource,
) -> @llm.ProviderBuildResult raise @posoco.CompositionError {
  match copilot_source_credential(source) {
    None => @llm.ProviderBuildResult::Unconfigured
    Some(credential) => self.catalog(credential, source)
  }
}

///|
pub impl @llm.RefreshableProviderFactory for CopilotProvider with fn provider_id(
  _self : CopilotProvider,
) -> String {
  copilot_provider_id
}

///|
pub impl @llm.RefreshableProviderFactory for CopilotProvider with fn refresh(
  self : CopilotProvider,
  source : @llm.ProviderConfigSource,
) -> @llm.ProviderBuildResult raise @posoco.CompositionError {
  let credential = match copilot_source_credential(source) {
    None => return @llm.ProviderBuildResult::Unconfigured
    Some(value) => value
  }
  // Refresh entitlement and account endpoint without rotating the grant.
  let updated = self.oauth.refresh(credential) catch {
    _ =>
      raise @posoco.CompositionError::ManifestSchemaError(
        manifest_id="posoco_ext_copilot",
        detail="Copilot account model refresh failed; check credential validity and subscription access",
      )
  }
  match source.credential_store {
    Some(store) =>
      store.write(
        copilot_provider_id,
        @oauth.ProviderCredential::OAuth(updated),
      ) catch {
        _ =>
          raise @posoco.CompositionError::ManifestSchemaError(
            manifest_id="posoco_ext_copilot",
            detail="Copilot catalog persistence failed",
          )
      }
    None => ()
  }
  self.catalog(updated, source)
}

///|
pub impl @llm.OAuthFactory for CopilotProvider with fn provider_id(
  _self : CopilotProvider,
) -> String {
  copilot_provider_id
}

///|
pub impl @llm.OAuthFactory for CopilotProvider with fn credential_id(
  _self : CopilotProvider,
) -> String {
  copilot_provider_id
}

///|
pub impl @llm.OAuthFactory for CopilotProvider with fn login(
  self : CopilotProvider,
  interaction : &@oauth.AuthInteraction,
) -> @oauth.Credential raise @oauth.OAuthError {
  self.oauth.login(interaction)
}

///|
pub extend CopilotProvider with @llm.ProviderFactory::{
  provider_id,
  credential_id,
  build,
}

///|
pub extend CopilotProvider with @llm.OAuthFactory::{login}

///|
pub extend CopilotProvider with @llm.RefreshableProviderFactory::{refresh}
