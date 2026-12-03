///|
/// Provider-owned OAuth and model routing. Host composition supplies the
/// authorized client id; it is not a secret. No API-key auth contribution.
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
  model : String,
  protocol : @custom.CustomProtocol,
  context_window : Int32?,
) -> @llm.ModelSlot {
  let base_url = copilot_api_origin(credential.access_token).unwrap_or("")
  let config = @custom.CustomConfig::CustomConfig(
    credential.access_token,
    base_url~,
    model~,
    protocol~,
    auth=@custom.CustomAuth::Bearer,
    context_window~,
  )
  let port : &@posoco.ModelPort = @custom.CustomModelPort::CustomModelPort(
    copilot_provider_id,
    config,
    request_headers=fn() {
      Map([("User-Agent", "posoco-ext-copilot")])
    },
  )
  @llm.ModelSlot::ModelSlot(
    id=copilot_provider_id + "/" + model,
    label="GitHub Copilot / " + model,
    provider_id=copilot_provider_id,
    model_id=model,
    port~,
    oauth=Some(auth),
    context_window~,
    capabilities=["chat", "streaming", "oauth"],
    display_group=Some("GitHub Copilot"),
    rebuild_on_credential=Some(fn(updated) {
      // Invalid refreshed endpoints fail closed rather than reusing old tokens.
      copilot_slot(auth, updated, model, protocol, context_window)
    }),
  )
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
  let credential = match source.effective_credential(copilot_provider_id) {
    None => return @llm.ProviderBuildResult::Unconfigured
    Some(@oauth.ProviderCredential::OAuth(value)) => value
    Some(@oauth.ProviderCredential::ApiKey(_)) =>
      raise @posoco.CompositionError::ManifestSchemaError(
        manifest_id="posoco_ext_copilot",
        detail="GitHub Copilot requires OAuth",
      )
  }
  if copilot_api_origin(credential.access_token) is None {
    raise @posoco.CompositionError::ManifestSchemaError(
      manifest_id="posoco_ext_copilot",
      detail="GitHub Copilot credential has no trusted inference origin; log in again",
    )
  }
  // Until account catalog discovery is implemented, require explicit model
  // and wire settings; never assume all subscriptions expose the same models.
  let model = match copilot_setting(source, "model") {
    Some(value) => value
    None => return @llm.ProviderBuildResult::Unconfigured
  }
  let protocol = match copilot_setting(source, "protocol") {
    Some(value) =>
      match @custom.custom_protocol_of_id(value) {
        Some(kind) => kind
        None => raise @posoco.CompositionError::ManifestSchemaError(
          manifest_id="posoco_ext_copilot",
          detail="unsupported Copilot protocol",
        )
      }
    None => return @llm.ProviderBuildResult::Unconfigured
  }
  let context_window = source.context_window_setting(manifest_id="posoco_ext_copilot")
  let oauth : &@oauth.OAuthProvider = self.oauth
  @llm.ProviderBuildResult::Ready(
    @llm.ProviderModelCatalog::ProviderModelCatalog(
      provider_id=copilot_provider_id,
      slots=[copilot_slot(oauth, credential, model, protocol, context_window)],
      capabilities=["chat", "streaming", "oauth"],
    ),
  )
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
