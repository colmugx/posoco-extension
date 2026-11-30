///|
/// Encode a credential as the canonical tagged record string. The record
/// carries an explicit method tag, so a provider which supports both OAuth
/// and API keys has one durable source of truth across recomposition and
/// process restarts.
pub fn encode_provider_credential(
  credential : @oauth.ProviderCredential,
) -> String {
  credential.to_json().stringify()
}

///|
/// Parse one tagged credential record. Malformed records raise a typed
/// composition error without including secret values.
pub fn parse_provider_credential(
  json : Json,
  provider_id : String,
) -> @oauth.ProviderCredential raise @posoco.CompositionError {
  parse_credential_shape(json, Some(provider_id))
}

///|
fn record_schema_error(
  message : String,
  provider_id : String?,
) -> @posoco.CompositionError {
  let detail = match provider_id {
    Some(id) => message + " for provider " + id
    None => message
  }
  @posoco.CompositionError::ManifestSchemaError(
    manifest_id="posoco-ext-credentials",
    detail~,
  )
}

///|
fn parse_credential_shape(
  json : Json,
  provider_id : String?,
) -> @oauth.ProviderCredential raise @posoco.CompositionError {
  match @oauth.ProviderCredential::from_json(json) {
    Some(value) => value
    None =>
      raise record_schema_error(
        "credential record has an invalid tagged shape", provider_id,
      )
  }
}

///|
/// Parse one tagged credential record from its persisted text form. An
/// invalid-JSON failure and an invalid-shape failure carry distinct details
/// so store diagnostics can point at the real corruption.
pub fn parse_provider_credential_text(
  text : String,
  provider_id : String,
) -> @oauth.ProviderCredential raise @posoco.CompositionError {
  parse_credential_record(text, Some(provider_id))
}

///|
fn parse_credential_record(
  text : String,
  provider_id : String?,
) -> @oauth.ProviderCredential raise @posoco.CompositionError {
  let json = @json.parse(text) catch {
    _ =>
      raise record_schema_error(
        "credential record is not valid JSON", provider_id,
      )
  }
  parse_credential_shape(json, provider_id)
}
