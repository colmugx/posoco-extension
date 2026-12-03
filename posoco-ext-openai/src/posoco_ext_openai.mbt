///|
/// Configuration for the OpenAI Responses API adapter.
pub(all) struct OpenAIConfig {
  api_key : String
  model : String
  base_url : String // default: "https://api.openai.com/v1"
  organization : String?
  /// Required for ChatGPT/Codex subscription requests; absent for API-key
  /// OpenAI-compatible endpoints.
  account_id : String?
  /// Provider-declared reasoning effort selected by the model catalog.
  reasoning_effort : String?
  /// Context capacity reported by Codex model discovery, in tokens. `None`
  /// = unknown (API-key discovery reports no window); auto-compact stays
  /// off rather than guessing.
  context_window : Int32?
  supports_images : Bool
  use_responses_lite : Bool
  /// Provider-owned hosted Web Search mode. `Cached` by default — the official
  /// client default, which still declares the hosted tool.
  web_search : OpenAIWebSearchMode
}

///|
/// Create an OpenAIConfig with defaults.
pub fn OpenAIConfig::OpenAIConfig(
  api_key : String,
  model : String,
) -> OpenAIConfig {
  {
    api_key,
    model,
    base_url: "https://api.openai.com/v1".to_string(),
    organization: None,
    account_id: None,
    reasoning_effort: None,
    context_window: None,
    supports_images: false,
    use_responses_lite: false,
    web_search: OpenAIWebSearchMode::Cached,
  }
}

///|
/// Create an OpenAI Responses configuration for a compatible endpoint.
///
/// The default constructor remains the canonical OpenAI endpoint. Hosts that
/// deliberately inject a compatible Responses provider can use this explicit
/// constructor without reaching into the configuration representation.
pub fn OpenAIConfig::with_base_url(
  api_key : String,
  model : String,
  base_url : String,
) -> OpenAIConfig {
  {
    api_key,
    model,
    base_url,
    organization: None,
    account_id: None,
    reasoning_effort: None,
    context_window: None,
    supports_images: false,
    use_responses_lite: false,
    web_search: OpenAIWebSearchMode::Cached,
  }
}

///|
/// Build the provider-owned Codex OAuth configuration. The OAuth endpoint is
/// selected here so hosts do not need to parse or remember provider URLs.
pub fn OpenAIConfig::from_codex_credential(
  credential : @oauth.Credential,
  model : String,
) -> OpenAIConfig {
  let config = OpenAIConfig::with_base_url(
    credential.access_token,
    model,
    codex_oauth_api_base(),
  )
  { ..config, account_id: credential.metadata_value("account_id"), }
}

///|
/// Return a copy configured with one server-declared reasoning effort.  The
/// catalog owns validation of the advertised values; this method only carries
/// the selected value into the provider request body.
pub fn OpenAIConfig::with_reasoning_effort(
  self : OpenAIConfig,
  effort : String,
) -> OpenAIConfig {
  { ..self, reasoning_effort: Some(effort), }
}

///|
/// Return a copy configured with one hosted Web Search mode. Provider settings
/// own validation of the accepted mode names; this method only carries the
/// selected mode into the request declaration.
pub fn OpenAIConfig::with_web_search(
  self : OpenAIConfig,
  mode : OpenAIWebSearchMode,
) -> OpenAIConfig {
  { ..self, web_search: mode, }
}

///|
/// OpenAI ModelPort adapter — implements posoco's ModelPort trait.
pub(all) struct OpenAIModelPort {
  config : OpenAIConfig
  /// Captures Codex quota headers from chat responses when present. `None`
  /// on API-key endpoints and hosts that do not consume quota readings.
  quota_tracker : CodexQuotaTracker?
}

///|
pub fn OpenAIModelPort::OpenAIModelPort(
  config : OpenAIConfig,
  quota_tracker~ : CodexQuotaTracker? = None,
) -> OpenAIModelPort {
  { config, quota_tracker, }
}

///|
/// Redacted non-2xx body metadata. Keeping this as an ADT keeps the
/// HTTP-error formatting boundary explicit: size/category metadata plus a
/// bounded, whitespace-collapsed excerpt may cross it — the full provider
/// payload never does.
priv enum OpenAIErrorBodySummary {
  BodyChars(Int32)
  BodyBytesUtf8(Int32)
  BodyBytesInvalidUtf8(Int32)
  BodyReadFailed
  BodyUnavailable
}

///|
/// Pure non-2xx body classification. Callers pass only lengths and decode
/// success, so provider payloads cannot cross this boundary.
fn classify_openai_error_body(
  byte_length : Int32,
  decoded_chars : Int32?,
) -> OpenAIErrorBodySummary {
  match decoded_chars {
    Some(chars) => BodyChars(chars)
    None => BodyBytesInvalidUtf8(byte_length)
  }
}

///|
/// Drain a non-2xx response without exposing provider payloads.
/// Also returns the recovered UTF-8 text (in-process only) so the quota
/// classifier can read a stated reset time; the text is `None` when the
/// read failed or the body was not decodable.
async fn read_error_body_summary(
  client : @http.ClientConnection,
) -> (OpenAIErrorBodySummary, String?) {
  let data = client.read_all() catch { _ => return (BodyReadFailed, None) }
  let byte_length = data.length()
  let text = @utf8.decode(data) catch {
    _ => return (BodyBytesInvalidUtf8(byte_length), None)
  }
  (BodyBytesUtf8(byte_length), Some(text))
}

///|
/// Pure bounded error-body excerpt: trim, collapse every whitespace run
/// (including newlines) to single spaces, and hard-cap at `limit` chars.
/// Returns `None` when nothing usable remains.
fn bounded_error_excerpt(text : String, limit~ : Int32 = 240) -> String? {
  let buf = StringBuilder()
  let mut written = 0
  let mut pending_space = false
  for ch in text {
    if written >= limit {
      break
    }
    if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' {
      pending_space = true
    } else {
      if pending_space && written > 0 {
        buf.write_char(' ')
        written += 1
      }
      pending_space = false
      buf.write_char(ch)
      written += 1
    }
  }
  if written == 0 {
    return None
  }
  Some(buf.to_string())
}

///|
/// Format an HTTP failure from redacted metadata plus an optional bounded
/// body excerpt. The full response body is never accepted by this function
/// — only the size/category summary and a whitespace-collapsed excerpt pass.
fn format_openai_http_error(
  stage : String,
  status : Int32,
  body_summary : OpenAIErrorBodySummary,
  excerpt~ : String? = None,
) -> String {
  let summary = http_error_body_summary_text(body_summary)
  let excerpt_field = match excerpt {
    Some(text) => ", body_excerpt=\"\{text}\""
    None => ""
  }
  "OpenAI HTTP error (stage=\{stage}, status=\{status}, \{summary}\{excerpt_field})"
}

///|
fn is_openai_http_success(status : Int32) -> Bool {
  status >= 200 && status < 300
}

///|
/// Pure HTTP-status classification shared by streaming and non-streaming
/// paths. All 2xx statuses continue through success-body parsing; every
/// other status retains its code, redacted body metadata, and — when the
/// body was decodable — a bounded body excerpt.
fn classify_openai_http_status(
  stage : String,
  status : Int32,
  body_summary : OpenAIErrorBodySummary,
  excerpt~ : String? = None,
) -> @posoco.ModelError? {
  if is_openai_http_success(status) {
    None
  } else {
    Some(
      @posoco.ModelError::Transport(
        format_openai_http_error(stage, status, body_summary, excerpt~),
      ),
    )
  }
}

///|
/// 429 is a quota verdict, not a plain transport failure: every 429 becomes
/// the typed `RateLimited` — even with an empty or undecodable body (the
/// RateLimitGuard's probe backoff is the designed handler) — so the guard
/// can record the verdict and schedule resume. Any other status returns
/// None and keeps the generic HTTP-status path.
fn openai_quota_verdict(
  status : Int32,
  body_text : String?,
  retry_after : String?,
  now_ms~ : Int64,
) -> @posoco.ModelError? {
  if status != 429 {
    return None
  }
  @ratelimit.classify_rate_limit_error(
    status,
    match body_text {
      Some(text) => text
      None => ""
    },
    retry_after_header=retry_after,
    now_ms~,
  )
}

///|
/// Build the HTTP headers for OpenAI API requests. Every request carries a
/// posoco User-Agent; the Codex subscription endpoint additionally receives
/// the official protocol header shape (`compact` adds the installation id).
fn build_headers(
  config : OpenAIConfig,
  session_id : String?,
  stream : Bool,
) -> @http.Headers {
  let headers : @http.Headers = {
    "Authorization": "Bearer \{config.api_key}",
    "Content-Type": "application/json",
  }
  headers.set("User-Agent", identity_user_agent_now())
  match config.organization {
    Some(org) => headers.set("OpenAI-Organization", org)
    None => ()
  }
  match config.account_id {
    Some(account_id) => headers.set("chatgpt-account-id", account_id)
    None => ()
  }
  if config.base_url == codex_oauth_api_base() {
    let sid = match session_id {
      Some(id) => id
      None => identity_fallback_session_id()
    }
    for key, value in codex_protocol_headers(sid, stream) {
      headers[@http.CaseInsensitiveString(key)] = value
    }
  }
  if config.use_responses_lite {
    headers.set("x-openai-internal-codex-responses-lite", "true")
  }
  if stream {
    headers.set("Accept", "text/event-stream")
  }
  headers
}

///|
/// Split a base URL into the client origin and the endpoint path prefix.
/// `@http.Client::Client` only accepts `scheme://host[:port]` — any path makes
/// it raise `InvalidFormat` at stage=create_client — while its request paths
/// are host-relative. So `https://api.openai.com/v1` connects to
/// `https://api.openai.com` and prefixes every endpoint path with `/v1`. A
/// trailing slash is not part of the prefix; a bare host yields an empty one.
fn split_openai_base_url(
  base_url : String,
) -> (String, String) raise @posoco.ModelError {
  guard base_url.find("://") is Some(scheme_len) else {
    raise @posoco.ModelError::Transport(
      "OpenAI base_url must be scheme://host[:port][/prefix]",
    )
  }
  let host_start = scheme_len + 3
  let rest : StringView = base_url[host_start:]
  match rest.find("/") {
    Some(i) => {
      let origin = base_url[:host_start + i].to_owned()
      let prefix : StringView = rest[i:]
      if prefix == "/" {
        (origin, "")
      } else if prefix.has_suffix("/") {
        (origin, prefix[:prefix.length() - 1].to_owned())
      } else {
        (origin, prefix.to_owned())
      }
    }
    None => (base_url, "")
  }
}

///|
/// A Codex subscription endpoint rejects requests without the account header.
/// Validate before opening a client so a malformed persisted credential cannot
/// become an opaque provider 401.
fn validate_openai_config(
  config : OpenAIConfig,
) -> Unit raise @posoco.ModelError {
  if config.base_url == codex_oauth_api_base() {
    match config.account_id {
      Some(value) if value.length() > 0 => ()
      _ =>
        raise @posoco.ModelError::Transport(
          "Codex request requires chatgpt-account-id metadata",
        )
    }
  }
}

///|
/// Lift the base-instruction system items out of an encoded input window.
/// Chat and compact share this lift so the two request paths cannot drift on
/// instructions placement: the joined text becomes the leading developer
/// message (ordinary branch — the standing kit placement contract) or the
/// developer-message Lite prefix, and the remaining history items keep
/// their order.
fn split_openai_base_instructions(
  input : Array[Json],
) -> (Array[Json], Array[String]) raise @posoco.ModelError {
  let history : Array[Json] = []
  let instructions : Array[String] = []
  for item in input {
    match item {
      Json::Object(fields) if fields.get("role") == Some(Json::string("system")) =>
        instructions.push(
          @responses.message_item_text(provider="OpenAI", fields),
        )
      _ => history.push(item)
    }
  }
  (history, instructions)
}

///|
/// Build the JSON request body fields for the Responses API from an already
/// encoded input window. Base instructions normally arrive empty: the
/// shared preparation carries them in the leading developer message (see
/// the kit placement contract) and the top-level `instructions` field is
/// reserved for genuinely per-request guidance, which cetas does not send.
/// Tools go to the top-level `tools` field, sent only when non-empty (no
/// `[]`/"" placeholders).
fn build_request_body(
  input_items : Array[Json],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  model : String,
  reasoning_effort : String?,
  instructions~ : String = "",
  stream~ : Bool = false,
  web_search~ : OpenAIWebSearchMode = OpenAIWebSearchMode::Disabled,
) -> Json {
  let fields : Array[(String, Json)] = [
    ("model", Json::string(model)),
    ("input", Json::array(input_items)),
    // Codex parity: run stateless (ZDR-friendly). The server keeps no
    // response state; the full window is replayed as input on every call,
    // with encrypted reasoning / compaction items carrying the model state.
    ("store", Json::boolean(false)),
  ]
  if stream {
    fields.push(("stream", Json::boolean(true)))
  }
  if instructions.length() > 0 {
    fields.push(("instructions", Json::string(instructions)))
  }
  // The hosted web_search tool is a peer of the ordinary function tools in the
  // same `tools` array; `Disabled` contributes nothing, so the plain shape is
  // byte-identical to the pre-web-search request.
  let tool_defs = tools.map(fn(t) { @responses.tool_to_responses_wire(t) })
  match openai_web_search_tool(web_search) {
    Some(hosted) => tool_defs.push(hosted)
    None => ()
  }
  if !tool_defs.is_empty() {
    fields.push(("tools", Json::array(tool_defs)))
  }
  match reasoning_effort {
    Some(effort) => {
      // Codex parity: ask for the summary text AND the encrypted reasoning
      // payload. The encrypted_content is what makes replayed reasoning items
      // carry real state across turns (official reasoning guide); without it
      // the verbatim replay is a hollow shell.
      fields.push(
        (
          "reasoning",
          Json::object(
            Map::from_array([
              ("effort", Json::string(effort)),
              ("summary", Json::string("auto")),
            ]),
          ),
        ),
      )
      fields.push(
        ("include", Json::array([Json::string("reasoning.encrypted_content")])),
      )
    }
    None => ()
  }
  let options : @posoco.ChatOptions = match reasoning_effort {
    // Reasoning-model requests (Codex / gpt-5 family) reject temperature with
    // 400 "Unsupported parameter"; hosts tune temperature=0.0 by default, so
    // strip it instead of failing the turn.
    Some(_) => { ..options, temperature: None, }
    None => options
  }
  let final_fields = append_options(fields, options)
  Json::object(Map::from_array(final_fields))
}

///|
/// Shared private request preparation used by both chat and compact: builds
/// the ordinary Responses body from the encoded window and lifted base
/// instructions, applies the caller's compact-only control fields, then
/// applies the current model's `use_responses_lite` shaping. Because both
/// entry points end here, instructions/tools/Lite encoding cannot drift
/// between them; the Lite shaping stays the final authority (it removes the
/// top-level instructions/tools and pins `parallel_tool_calls` to false).
fn openai_prepare_request_body(
  config : OpenAIConfig,
  session_id : String,
  input_items : Array[Json],
  instructions : Array[String],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  stream~ : Bool = false,
  extra_fields~ : Array[(String, Json)] = [],
) -> Json {
  // Lite parity: the Lite body carries tools as an inline `additional_tools`
  // developer item, which has no hosted-tool slot, so the official client
  // never sends hosted search there. Suppressing it here also keeps the
  // additional-tools id derivation (which hashes the tool array) unchanged.
  let web_search = if config.use_responses_lite {
    OpenAIWebSearchMode::Disabled
  } else {
    config.web_search
  }
  // Standing kit placement contract: reusable system content rides the
  // leading developer message inside the cacheable input prefix, and the
  // top-level `instructions` field stays empty (per-request guidance only —
  // GPT-6.2+ bills that field as uncached input on every request). Placement
  // never guesses from the model id, so aliased deployments cannot silently
  // fall back to full-price input. Two backends keep their own shape and
  // pass eligible=false: the Codex chatgpt backend fixes the top-level
  // field, and Responses Lite shaping performs its own placement with
  // derived ids.
  let (items, instructions_field) = @responses.place_reusable_instructions(
    input_items,
    instructions.join("\n\n"),
    eligible=!config.use_responses_lite &&
      config.base_url != codex_oauth_api_base(),
  )
  let body = build_request_body(
    items,
    tools,
    options,
    config.model,
    config.reasoning_effort,
    instructions=instructions_field,
    stream~,
    web_search~,
  )
  guard body is Json::Object(fields) else { abort("request builder object") }
  // The ChatGPT Codex backend keys prompt-cache affinity off the session id;
  // state it in the body explicitly (codex's prompt_cache_key, and what the
  // compact path already sends). Explicit caller fields keep priority.
  if config.base_url == codex_oauth_api_base() {
    fields["prompt_cache_key"] = Json::string(session_id)
  }
  for entry in extra_fields {
    fields[entry.0] = entry.1
  }
  if config.use_responses_lite {
    apply_responses_lite_shape(fields, session_id)
  }
  body
}

///|
/// Chat-side shared preparation: the shared window encoder replays a compact
/// raw anchor's stored output verbatim after validating its canonical
/// projection, ordinary messages encode normally, and the base instructions
/// are lifted before the shared body preparation runs. Compact reuses the
/// same preparation and only appends its trailing `compaction_trigger`.
fn openai_prepare_request(
  config : OpenAIConfig,
  session_id : String,
  messages : Array[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  stream~ : Bool = false,
) -> Json raise @posoco.ModelError {
  let input = openai_encode_window_items(
    messages,
    supports_images=config.supports_images,
  )
  let (history, instructions) = split_openai_base_instructions(input)
  openai_prepare_request_body(
    config,
    session_id,
    history,
    instructions,
    tools,
    options,
    stream~,
  )
}

///|
/// Append ChatOptions to request body fields.
fn append_options(
  fields : Array[(String, Json)],
  options : @posoco.ChatOptions,
) -> Array[(String, Json)] {
  let result : Array[(String, Json)] = []
  for f in fields {
    result.push(f)
  }
  match options.temperature {
    Some(t) => result.push(("temperature", Json::number(t)))
    None => ()
  }
  match options.max_output_tokens {
    Some(n) => result.push(("max_output_tokens", Json::number(n.to_double())))
    None => ()
  }
  result
}

///|
pub impl @posoco.ModelPort for OpenAIModelPort with fn chat(
  self : OpenAIModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  stream : @posoco.StreamMode,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  let messages_owned = messages.to_owned()
  let session_id = scope.session_id.to_string()
  match stream {
    NoStream => self.chat_nonstream(session_id, messages_owned, tools, options)
    Stream(on_chunk) => {
      // WebSocket transport for the Codex subscription endpoint, on by
      // default wherever a transport exists. Anything unsupported or any
      // transport failure lands here permanently falling back to the SSE
      // stream below.
      if codex_ws_supported() &&
        self.config.base_url == codex_oauth_api_base() &&
        !codex_ws_session_is_fallback(session_id) {
        match
          self.codex_ws_chat(
            session_id, messages_owned, tools, options, on_chunk,
          ) {
          Done(result) => return result
          FallBack => codex_ws_mark_session_fallback(session_id)
        }
      }
      self.chat_stream(session_id, messages_owned, tools, options, on_chunk)
    }
  }
}

///|
pub extend OpenAIModelPort with @posoco.ModelPort::{
  provider_config,
  chat,
  compact,
}

///|
/// Mid-stream read failures are retryable transport errors. The router-level
/// transient retry (posoco-ext-llm) keys on the exact "stage=read_stream"
/// wording via @chatkit.is_transient_model_error, so the message construction
/// stays anchored here — transient_contract_wbtest pins the classification.
fn read_stream_transport_error(err : Error) -> @posoco.ModelError {
  @posoco.ModelError::Transport(
    "OpenAI transport failure (stage=read_stream): " + err.to_string(),
  )
}

///|
async fn OpenAIModelPort::chat_stream(
  self : OpenAIModelPort,
  session_id : String,
  messages : Array[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  on_chunk : (@posoco.StreamChunk) -> Unit,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  validate_openai_config(self.config)
  let body = openai_prepare_request(
    self.config,
    session_id,
    messages,
    tools,
    options,
    stream=true,
  )
  let payload = codex_stream_body(self.config, body.stringify())
  let headers = build_headers(self.config, Some(session_id), true)
  codex_apply_body_headers(headers, payload)
  let (origin, path_prefix) = split_openai_base_url(self.config.base_url)
  let client = @http.post_stream(origin + path_prefix + "/responses", headers~) catch {
    err =>
      raise @posoco.ModelError::Transport(
        "OpenAI transport failure (stage=create_client): " + err.to_string(),
      )
  }
  // Every exit closes the client exactly once — including a coroutine
  // cancellation that unwinds a pending read without reaching an error
  // handler. Double-close is not safe on the JS backend: re-closing an
  // errored response stream re-drops the rejected cancel() promise.
  defer client.close()
  match payload {
    Compressed(bytes, _) =>
      client.write(bytes) catch {
        err =>
          raise @posoco.ModelError::Transport(
            "OpenAI transport failure (stage=write_body): " +
            @debug.Repr(err).to_string(),
          )
      }
    Plain(text) =>
      client.write(@utf8.encode(text)[:]) catch {
        err =>
          raise @posoco.ModelError::Transport(
            "OpenAI transport failure (stage=write_body): " +
            @debug.Repr(err).to_string(),
          )
      }
  }
  client.flush_partial_data() catch {
    err =>
      raise @posoco.ModelError::Transport(
        "OpenAI transport failure (stage=flush): " + err.to_string(),
      )
  }
  let response = client.end_request() catch {
    err =>
      raise @posoco.ModelError::Transport(
        "OpenAI transport failure (stage=end_request): " + err.to_string(),
      )
  }
  // Capture before the status branch: an exhausted 429 still states the
  // authoritative percentages and reset times.
  match self.quota_tracker {
    Some(tracker) => tracker.capture(response.headers)
    None => ()
  }
  if !is_openai_http_success(response.code) {
    let (err_summary, body_text) = read_error_body_summary(client) catch {
      _ => (BodyUnavailable, None)
    }
    match
      openai_quota_verdict(
        response.code,
        body_text,
        response.headers.get("Retry-After"),
        now_ms=@async.now(),
      ) {
      Some(err) => raise err
      None => ()
    }
    let excerpt = match body_text {
      Some(text) => bounded_error_excerpt(text)
      None => None
    }
    match
      classify_openai_http_status(
        "http_status",
        response.code,
        err_summary,
        excerpt~,
      ) {
      Some(err) => raise err
      None => ()
    }
  }
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let response_state = OpenAIResponseState::OpenAIResponseState(session_id)
  defer response_state.cleanup()
  let mut done = false
  let mut last_yield = @async.now()
  while !done {
    let line = client.read_until(b"\n") catch {
      err => raise read_stream_transport_error(err)
    }
    match line {
      Some(data) => {
        let chunk = @utf8.decode(data) catch {
          _ =>
            raise @posoco.ModelError::ResponseParse(
              "OpenAI response parse failure (stage=decode_utf8, category=invalid_utf8)",
            )
        }
        let trimmed = chunk.trim()
        if trimmed.has_prefix("data:") {
          let payload = trimmed["data:".length():].to_owned()
          let pl = payload.trim()
          if pl == "[DONE]" {
            done = true
          } else if pl.length() > 0 {
            done = openai_process_response_event(
              pl.to_owned(),
              acc,
              on_chunk,
              response_state,
            )
          }
        }
      }
      None =>
        match
          @responses.classify_stream_termination(
            provider="OpenAI",
            @responses.StreamTermination::CleanEof,
          ) {
          Some(err) => raise err
          None => done = true
        }
    }
    // A buffered SSE burst makes read_until complete without suspending,
    // so this loop can spin through the whole stream in one coroutine
    // chain and the host never dispatches stdin (ESC/interrupt). Yield at
    // most every 16ms so the event loop can breathe; the pause is also a
    // cancellation point, which is what makes abort responsive.
    let now = @async.now()
    if now - last_yield >= 16L {
      @async.pause()
      last_yield = now
    }
  }
  match
    @responses.classify_stream_termination(
      provider="OpenAI",
      @responses.StreamTermination::ExplicitTerminal,
    ) {
    Some(err) => raise err
    None => ()
  }
  let completion = openai_finish_response(
    openai_stream_completion(acc),
    response_state,
  )
  @posoco.ModelCallResult::{ completion, processed_messages: messages, }
}

///|
/// Use the canonical accumulator projection while retaining the provider
/// boundary in parse diagnostics (shared implementation in the responses kit).
fn openai_stream_completion(
  acc : @posoco.StreamAccumulator,
) -> @posoco.Completion raise @posoco.ModelError {
  @responses.responses_stream_completion(provider="OpenAI", acc)
}

///|
/// Attach the reasoning items captured from output_item events to the
/// accumulated completion, so later requests replay them verbatim (official
/// reasoning guide: pass back all reasoning items since the last user
/// message when manually managing state).
fn attach_reasoning_items_responses(
  completion : @posoco.Completion,
  state : @responses.SseStreamState,
) -> @posoco.Completion {
  if state.items.is_empty() {
    return completion
  }
  let content = match completion.message.reasoning {
    Some(r) => if r.content == "" { state.summary } else { r.content }
    None => state.summary
  }
  let reasoning = @posoco.Reasoning::{
    content,
    raw: Some(Json::array(state.items)),
  }
  @posoco.Completion::Completion(
    content=completion.message.content,
    tool_calls=completion.message.tool_calls,
    reasoning=Some(reasoning),
    finish_reason=completion.message.finish_reason,
    usage=completion.usage,
  )
}

///|
/// POST helper for the Responses API family: builds the client, sends
/// the JSON body, classifies transport/HTTP failures, and parses the response
/// JSON. Used by chat (non-stream); compact streams through its own V2 path.
async fn openai_post_json(
  config : OpenAIConfig,
  path : String,
  body : Json,
  session_id : String?,
  quota_tracker~ : CodexQuotaTracker? = None,
) -> Json raise @posoco.ModelError {
  let headers = build_headers(config, session_id, false)
  let (origin, path_prefix) = split_openai_base_url(config.base_url)
  let client = @http.post_stream(origin + path_prefix + path, headers~) catch {
    err =>
      raise @posoco.ModelError::Transport(
        "OpenAI transport failure (stage=create_client): " + err.to_string(),
      )
  }
  // Every exit closes the client — including a coroutine cancellation that
  // unwinds a pending send/read without ever reaching an error handler.
  defer client.close()
  let response = try {
    client.write(@utf8.encode(body.stringify())[:])
    client.end_request()
  } catch {
    err =>
      raise @posoco.ModelError::Transport(
        "OpenAI transport failure (stage=send_request): " + err.to_string(),
      )
  }
  match quota_tracker {
    Some(tracker) => tracker.capture(response.headers)
    None => ()
  }
  let body_data = client.read_all() catch {
    _ => {
      match
        openai_quota_verdict(
          response.code,
          None,
          response.headers.get("Retry-After"),
          now_ms=@async.now(),
        ) {
        Some(err) => raise err
        None => ()
      }
      match
        classify_openai_http_status(
          "http_status",
          response.code,
          BodyReadFailed,
        ) {
        Some(err) => raise err
        None =>
          raise @posoco.ModelError::Transport(
            "OpenAI transport failure (stage=read_response)",
          )
      }
    }
  }
  if !is_openai_http_success(response.code) {
    let body_text : String? = Some(@utf8.decode(body_data)) catch { _ => None }
    let decoded_chars : Int32? = match body_text {
      Some(text) => Some(text.length())
      None => None
    }
    match
      openai_quota_verdict(
        response.code,
        body_text,
        response.headers.get("Retry-After"),
        now_ms=@async.now(),
      ) {
      Some(err) => raise err
      None => ()
    }
    let body_summary = classify_openai_error_body(
      body_data.length(),
      decoded_chars,
    )
    let excerpt = match body_text {
      Some(text) => bounded_error_excerpt(text)
      None => None
    }
    match
      classify_openai_http_status(
        "http_status",
        response.code,
        body_summary,
        excerpt~,
      ) {
      Some(err) => raise err
      None => ()
    }
  }
  let body_text = @utf8.decode(body_data) catch {
    _ =>
      raise @posoco.ModelError::ResponseParse(
        "OpenAI response parse failure (stage=decode_utf8, body_bytes=\{body_data.length()})",
      )
  }
  @json.parse(body_text) catch {
    _ =>
      raise @posoco.ModelError::ResponseParse(
        "OpenAI response parse failure (stage=json, body_chars=\{body_text.length()})",
      )
  }
}

///|
async fn OpenAIModelPort::chat_nonstream(
  self : OpenAIModelPort,
  session_id : String,
  messages : Array[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  validate_openai_config(self.config)
  let body = openai_prepare_request(
    self.config,
    session_id,
    messages,
    tools,
    options,
  )
  let resp_json = openai_post_json(
    self.config,
    "/responses",
    body,
    Some(session_id),
    quota_tracker=self.quota_tracker,
  )
  let completion = openai_parse_response(resp_json, session_id)
  @posoco.ModelCallResult::{ completion, processed_messages: messages, }
}

///|
pub impl @posoco.ModelPort for OpenAIModelPort with fn provider_config(
  self : OpenAIModelPort,
) -> @posoco.ProviderConfig {
  @posoco.ProviderConfig::ProviderConfig(
    reasoning_effort_values=[],
    context_window=self.config.context_window,
  )
}
