///|
fn build_headers(config : DeepSeekConfig) -> @http.Headers {
  {
    "Authorization": "Bearer \{config.api_key}",
    "Content-Type": "application/json",
  }
}

///|
fn chat_url(config : DeepSeekConfig) -> String {
  config.base_url + config.endpoint_prefix + "/chat/completions"
}

///|
/// The full FIM completions URL (beta variant): base_url + /beta + endpoint_prefix + /completions.
fn fim_url(config : DeepSeekConfig) -> String {
  let base = if config.base_url.has_suffix("/beta") {
    config.base_url
  } else {
    config.base_url + "/beta"
  }
  base + config.endpoint_prefix + "/completions"
}

///|
/// The full prefix-completion URL (beta variant): base_url + /beta + endpoint_prefix + /chat/completions.
fn prefix_url(config : DeepSeekConfig) -> String {
  let base = if config.base_url.has_suffix("/beta") {
    config.base_url
  } else {
    config.base_url + "/beta"
  }
  base + config.endpoint_prefix + "/chat/completions"
}

///|
/// V4.1 renderer effort normalization delegated to `posoco-kit-deepseek`.
fn deepseek_v41_canonical_effort(effort : String) -> String {
  @dk.deepseek_v41_canonical_effort(effort)
}

///|
/// DeepSeek's provider-owned thinking config delegated to `posoco-kit-deepseek`.
fn DeepSeekModelPort::default_thinking_config(
  self : DeepSeekModelPort,
) -> (Json, String?) {
  let thinking = self.config.reasoning_effort != ""
  let effort = if thinking { Some(self.config.reasoning_effort) } else { None }
  @dk.deepseek_thinking_config(
    thinking,
    effort,
    prompt_profile=self.config.prompt_profile,
  )
}

///|
/// The public ModelPort chat entry: request-shape decisions (thinking
/// config, message materialization) plus mode dispatch. The HTTP loops live
/// in `chat_nonstream.mbt` and `chat_stream.mbt`.
pub impl @posoco.ModelPort for DeepSeekModelPort with fn chat(
  self : DeepSeekModelPort,
  _scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  stream : @posoco.StreamMode,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  let (thinking_json, effort_str) = self.default_thinking_config()
  let messages_owned = messages.to_owned()
  match stream {
    NoStream =>
      DeepSeekModelPort::chat_nonstream(
        self, messages_owned, tools, options, thinking_json, effort_str,
      )
    Stream(on_chunk) =>
      DeepSeekModelPort::chat_stream(
        self, messages_owned, tools, options, thinking_json, effort_str, on_chunk,
      )
  }
}

///|
pub extend DeepSeekModelPort with @posoco.ModelPort::{
  provider_config,
  chat,
  compact,
}

///|
pub impl @posoco.ModelPort for DeepSeekModelPort with fn provider_config(
  self : DeepSeekModelPort,
) -> @posoco.ProviderConfig {
  @posoco.ProviderConfig::ProviderConfig(
    reasoning_effort_values=[],
    context_window=self.config.context_window,
    compact_threshold=Some(0.80),
  )
}
