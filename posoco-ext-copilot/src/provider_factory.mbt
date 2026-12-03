///|
/// Posoco-owned OAuth application identity, supplied by host composition.
pub(all) struct CopilotProvider {
  oauth : CopilotOAuth
}

///|
pub fn CopilotProvider::CopilotProvider(
  client_id : String,
  transport~ : &@oauth.OAuthHttpTransport = @oauth.DefaultOAuthHttpTransport::DefaultOAuthHttpTransport(),
) -> CopilotProvider {
  { oauth: CopilotOAuth(client_id, transport~), }
}

///|
fn copilot_setting(
  source : @llm.ProviderConfigSource,
  key : String,
) -> String? raise @posoco.CompositionError {
  match source.setting(key) {
    None => None
    Some(Json::String(value)) if value.trim().length() > 0 => Some(value)
    _ => raise @posoco.CompositionError::ManifestSchemaError(
      manifest_id="posoco_ext_copilot",
      detail="expected non-empty string for " + key,
    )
  }
}

///|
fn copilot_slot(
  auth : &@oauth.OAuthProvider,
  credential : @oauth.Credential,
  info : CopilotModel,
) -> @llm.ModelSlot {
  // A revoked or no-longer-selectable slot must not retain a usable token.
  // The host reconciles slots on catalog refresh; until then fail closed.
  let available = copilot_cached_models(credential).filter(fn(candidate) {
    candidate.id == info.id
  })
  let selected = available.get(0).unwrap_or(info)
  let origin = copilot_api_origin(credential.access_token)
  let allowed = !available.is_empty() && origin is Some(_)
  let config = @custom.CustomConfig::CustomConfig(
    if allowed { credential.access_token } else { "" },
    base_url=if allowed { origin.unwrap_or("") } else { "" },
    model=selected.id,
    endpoint_prefix=selected.prefix,
    protocol=selected.protocol,
    auth=@custom.CustomAuth::Bearer,
    context_window=selected.context_window,
    supports_images=selected.supports_images,
    max_output_tokens=selected.max_output_tokens.unwrap_or(8192),
  )
  let port : &@posoco.ModelPort = @custom.CustomModelPort::CustomModelPort(
    copilot_provider_id,
    config,
    request_headers=fn() {
      Map([("User-Agent", "posoco-ext-copilot")])
    },
  )
  let capabilities = if selected.supports_images {
    ["chat", "streaming", "oauth", "image_in"]
  } else {
    ["chat", "streaming", "oauth"]
  }
  @llm.ModelSlot::ModelSlot(
    id=copilot_provider_id + "/" + selected.id,
    label="GitHub Copilot / " + selected.id,
    provider_id=copilot_provider_id,
    model_id=selected.id,
    port~,
    oauth=Some(auth),
    context_window=selected.context_window,
    capabilities~,
    display_group=Some("GitHub Copilot"),
    rebuild_on_credential=Some(fn(updated) {
      copilot_slot(auth, updated, selected)
    }),
  )
}

///|
fn CopilotProvider::catalog(
  self : CopilotProvider,
  credential : @oauth.Credential,
  source : @llm.ProviderConfigSource,
) -> @llm.ProviderBuildResult raise @posoco.CompositionError {
  if copilot_api_origin(credential.access_token) is None {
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
  let oauth : &@oauth.OAuthProvider = self.oauth
  let slots : Array[@llm.ModelSlot] = []
  // Preferred model only changes picker order. It does not grant access or
  // override the wire declared by the account's catalog.
  for info in models {
    if preferred == Some(info.id) {
      slots.push(copilot_slot(oauth, credential, info))
    }
  }
  for info in models {
    if preferred != Some(info.id) {
      slots.push(copilot_slot(oauth, credential, info))
    }
  }
  @llm.ProviderBuildResult::Ready(
    @llm.ProviderModelCatalog::ProviderModelCatalog(
      provider_id=copilot_provider_id,
      slots~,
      capabilities=["chat", "streaming", "oauth"],
    ),
  )
}

///|
fn copilot_source_credential(source : @llm.ProviderConfigSource) -> @oauth.Credential? raise @posoco.CompositionError {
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
pub impl @llm.ProviderFactory for CopilotProvider with fn provider_id(_self : CopilotProvider) -> String {
  copilot_provider_id
}

///|
pub impl @llm.ProviderFactory for CopilotProvider with fn credential_id(_self : CopilotProvider) -> String {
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
pub impl @llm.RefreshableProviderFactory for CopilotProvider with fn provider_id(_self : CopilotProvider) -> String {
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
  // Do not mint or persist a second session token here: credential refresh is
  // owned by the router's OAuth lifecycle. This path refreshes the model
  // snapshot against the active short-lived credential only.
  let updated = self.oauth.with_account_catalog(credential) catch {
    _ => raise @posoco.CompositionError::ManifestSchemaError(
      manifest_id="posoco_ext_copilot",
      detail="Copilot account model refresh failed; check credential validity and subscription access",
    )
  }
  match source.credential_store {
    Some(store) => store.write(copilot_provider_id, @oauth.ProviderCredential::OAuth(updated)) catch {
      _ => raise @posoco.CompositionError::ManifestSchemaError(
        manifest_id="posoco_ext_copilot",
        detail="Copilot catalog persistence failed",
      )
    }
    None => ()
  }
  self.catalog(updated, source)
}

///|
pub impl @llm.OAuthFactory for CopilotProvider with fn provider_id(_self : CopilotProvider) -> String {
  copilot_provider_id
}

///|
pub impl @llm.OAuthFactory for CopilotProvider with fn credential_id(_self : CopilotProvider) -> String {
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
pub extend CopilotProvider with @llm.ProviderFactory::{provider_id, credential_id, build}

///|
pub extend CopilotProvider with @llm.OAuthFactory::{login}

///|
pub extend CopilotProvider with @llm.RefreshableProviderFactory::{refresh}
