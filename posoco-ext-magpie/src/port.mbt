///|
/// port.mbt — the Magpie ModelPort.
///
/// `MagpieModelPort` turns the manager's active selection plus a validated
/// `MagpieProtocolPlan` into Posoco model execution. Every call re-plans
/// from the current catalog, so a plan is always validated against the
/// catalog it will run against; a selection that is pending, absent, or
/// unplannable raises before any request is sent. There is no fallback
/// between models or protocols, and no automatic retries: one call is one
/// plan, one endpoint, one attempt.

///|
/// Execution-time strictness dials. Each one becomes a hard requirement in
/// the execution plan. The default delegates routing groups to Magpie, but
/// leaves concrete models native-only and protects native-only fidelity.
struct MagpieModelPort {
  manager : MagpieManager
  transport : &MagpieTransport
  policy : MagpieTranslationPolicy
  preference : MagpiePreference
  require_signed_thinking_replay : Bool
  require_native_prompt_caching : Bool
  require_reasoning_output : Bool
  profiles : @profile.ModelProfileRegistry
  messages_cache_mode : @messages.MessagesCacheMode
  /// Observability sink invoked once per completed execution with the
  /// execution report. Failures and planning rejections produce no report.
  report_sink : (MagpieExecutionReport) -> Unit
}

///|
pub fn MagpieModelPort::MagpieModelPort(
  manager~ : MagpieManager,
  transport~ : &MagpieTransport = HttpMagpieTransport::HttpMagpieTransport(),
  policy~ : MagpieTranslationPolicy = AllowGatewayGroups,
  preference~ : MagpiePreference = Any,
  require_signed_thinking_replay~ : Bool = false,
  require_native_prompt_caching~ : Bool = false,
  require_reasoning_output~ : Bool = false,
  profiles~ : @profile.ModelProfileRegistry? = None,
  messages_cache_mode~ : @messages.MessagesCacheMode = @messages.MessagesCacheMode::CacheAutomatic5m,
  report_sink~ : (MagpieExecutionReport) -> Unit = fn(_report) { () },
) -> MagpieModelPort {
  let resolved_profiles = match profiles {
    Some(reg) => reg
    None => @registry.default_model_profiles(source="posoco-ext-magpie")
  }
  {
    manager,
    transport,
    policy,
    preference,
    require_signed_thinking_replay,
    require_native_prompt_caching,
    require_reasoning_output,
    profiles: resolved_profiles,
    messages_cache_mode,
    report_sink,
  }
}

///|
fn magpie_wire_protocol(protocol : MagpieProtocol) -> @profile.WireProtocol {
  match protocol {
    Messages => @profile.WireProtocol::Messages
    Responses => @profile.WireProtocol::Responses
    ChatCompletions => @profile.WireProtocol::ChatCompletions
  }
}

///|
fn magpie_endpoint_capabilities(
  plan : MagpieProtocolPlan,
  entry : MagpieCatalogEntry,
) -> @profile.EndpointCapabilities {
  let is_native = plan.kind is Native
  {
    wire: magpie_wire_protocol(plan.protocol),
    is_native_endpoint: is_native,
    wire_owns_reasoning_schema: false,
    allows_prompt_cache_key: false,
    allows_vendor_body_fields: is_native,
    supports_prefix_replay_compact: is_native &&
    plan.protocol is ChatCompletions,
    supports_images: model_supports_images(entry),
  }
}

///|
fn MagpieModelPort::resolve_profile(
  self : MagpieModelPort,
  entry : MagpieCatalogEntry,
) -> (@profile.ModelIdentity, @profile.ModelProfile) {
  let identity = @profile.ModelIdentity::parse(
    entry.meta.model_id,
    provider_hint=Some(entry.meta.provider_id),
    is_routing_group=entry.meta.is_routing_group,
  )
  let profile = self.profiles.resolve(identity)
  (identity, profile)
}

///|
/// Manual-compact parity default: keep the most recent tokens verbatim and
/// summarize the head. Unknown windows are never guessed; auto-compact only
/// arms itself on a declared catalog window.
const COMPACT_KEEP_RECENT_TOKENS : Int32 = 20000

///|
/// Resolves the active selection into an executable call context, planning
/// fresh against the current catalog. Raises before any request when the
/// selection is pending/absent or no protocol satisfies the requirements.
fn MagpieModelPort::prepare_execution(
  self : MagpieModelPort,
  scope : @posoco.InvocationScope,
  entry_requirements~ : MagpieRequirements,
  tools_present~ : Bool = false,
  streaming~ : Bool = false,
  effort_override~ : String?? = None,
  is_compact~ : Bool = false,
) -> (
  ExecCall,
  MagpieCatalogEntry,
  @profile.ModelIdentity,
  @profile.ModelProfile,
) raise @posoco.ModelError {
  let selection = self.manager.active_selection()
  if selection.pending {
    raise @posoco.ModelError::RequestBuild(
      "magpie request build failure (stage=selection): model \"\{selection.model_id}\" is pending or absent from the current catalog",
    )
  }
  let entry = match self.manager.catalog_entry(selection.model_id) {
    Some(entry) => entry
    None =>
      raise @posoco.ModelError::RequestBuild(
        "magpie request build failure (stage=selection): model \"\{selection.model_id}\" vanished from the catalog",
      )
  }
  let outcome = plan_protocol(
    entry,
    requirements=entry_requirements,
    preference=self.preference,
    policy=self.policy,
  )
  let plan = match outcome {
    Planned(plan) => plan
    Incompatible(blocked) => {
      let reasons = blocked.blockers
        .map(fn(blocker) {
          "\{blocker.protocol}: \{blocker.reasons.join("; ")}"
        })
        .join(" | ")
      raise @posoco.ModelError::RequestBuild(
        "magpie request build failure (stage=planning): no protocol satisfies the requirements for \"\{blocked.model_id}\" under \{blocked.policy} (\{reasons})",
      )
    }
  }
  let (identity, profile) = self.resolve_profile(entry)
  let effective_effort = match effort_override {
    Some(ov) => ov
    None => selection.effort
  }
  let thinking = if is_compact {
    false
  } else {
    match effective_effort {
      Some("off") | Some("none") | Some("") => false
      Some(_) => true
      None => entry.meta.reasoning_declared == Some(true)
    }
  }
  let capabilities = magpie_endpoint_capabilities(plan, entry)
  let session = session_identity(scope)
  let req_ctx = @profile.RequestContext::RequestContext(
    identity~,
    capabilities~,
    session_id=session,
    tools_present~,
    streaming~,
    thinking~,
    effort=effective_effort,
    is_compact~,
  )
  let hooks = profile.hooks(req_ctx)
  (
    {
      config: self.manager.config,
      transport: self.transport,
      plan,
      model_id: selection.model_id,
      effort: effective_effort,
      session,
      lossy: plan.lossy_opt_in,
      supports_images: model_supports_images(entry),
      catalog_max_output_tokens: entry.meta.max_output_tokens,
      req_ctx,
      hooks,
      messages_cache_mode: self.messages_cache_mode,
    },
    entry,
    identity,
    profile,
  )
}

///|
/// One chat call over the selected plan, enriched with the resolved
/// model-family profile (including model-named routing groups).
pub impl @posoco.ModelPort for MagpieModelPort with fn chat(
  self : MagpieModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  stream : @posoco.StreamMode,
) -> @posoco.ModelCallResult raise @posoco.ModelError {
  let original_messages = messages.to_owned()
  let streaming = stream is Stream(_)
  let requirements = MagpieRequirements::MagpieRequirements(
    tools=tools.length() > 0,
    streaming~,
    images=transcript_has_images(original_messages),
    reasoning_output=self.require_reasoning_output,
    signed_thinking_replay=self.require_signed_thinking_replay,
    reasoning_effort=self.manager.active_selection().effort,
    native_prompt_caching=self.require_native_prompt_caching,
    token_usage_integrity=false,
    cancellation=true,
  )
  let (call, entry, _identity, profile) = self.prepare_execution(
    scope,
    entry_requirements=requirements,
    tools_present=!tools.is_empty(),
    streaming~,
  )
  let prepared = profile.prepare(
    original_messages,
    tools,
    options,
    call.req_ctx,
  )
  let (first_result, first_report) = execute_planned(
    call,
    prepared.messages,
    prepared.tools,
    prepared.options,
    stream,
  )
  (self.report_sink)(first_report)
  let has_low_effort = match entry.meta.reasoning_levels {
    Some(levels) => levels.contains("low")
    None => false
  }
  let can_low_retry = !streaming &&
    (profile.should_retry_low_effort)(first_result.completion, call.req_ctx) &&
    has_low_effort
  let final_result = if can_low_retry {
    let low_req = MagpieRequirements::MagpieRequirements(
      tools=prepared.tools.length() > 0,
      streaming=false,
      images=transcript_has_images(prepared.messages),
      reasoning_output=self.require_reasoning_output,
      signed_thinking_replay=self.require_signed_thinking_replay,
      reasoning_effort=Some("low"),
      native_prompt_caching=self.require_native_prompt_caching,
      token_usage_integrity=false,
      cancellation=true,
    )
    let (retry_call, _, _, _) = self.prepare_execution(
      scope,
      entry_requirements=low_req,
      tools_present=!prepared.tools.is_empty(),
      streaming=false,
      effort_override=Some(Some("low")),
    )
    let (retry_result, retry_report) = execute_planned(
      retry_call,
      prepared.messages,
      prepared.tools,
      prepared.options,
      @posoco.StreamMode::NoStream,
    )
    (self.report_sink)(retry_report)
    retry_result
  } else {
    first_result
  }
  if prepared.strip_injected_tail {
    {
      completion: final_result.completion,
      processed_messages: original_messages,
    }
  } else {
    final_result
  }
}

///|
/// Compaction rides the selected protocol as a streamed summarization call:
/// when the resolved model-family profile supplies a compaction strategy
/// (e.g. DeepSeek two-tier evict + KV replay, Kimi KimiXml, Qwen no-thinking),
/// run it over the Magpie execution plan; otherwise fall back to the generic
/// structured Markdown summary.
pub impl @posoco.ModelPort for MagpieModelPort with fn compact(
  self : MagpieModelPort,
  scope : @posoco.InvocationScope,
  messages : ArrayView[@posoco.Message],
  tools : Array[@posoco.ToolDef],
  options : @posoco.ChatOptions,
  trigger : @posoco.CompactTrigger,
) -> @posoco.CompactResult raise @posoco.ModelError {
  let all = messages.to_owned()
  let requirements = MagpieRequirements::MagpieRequirements(
    reasoning_effort=self.manager.active_selection().effort,
    streaming=true,
    cancellation=true,
  )
  let (call, entry, identity, profile) = self.prepare_execution(
    scope,
    entry_requirements=requirements,
    tools_present=!tools.is_empty(),
    streaming=true,
    is_compact=true,
  )
  match profile.compact {
    Some(compact_fn) =>
      compact_fn({
        scope,
        messages: all,
        tools,
        options,
        trigger,
        context_window: entry.meta.context_window,
        identity,
        capabilities: call.req_ctx.capabilities,
        call_model: async fn(
          req_messages,
          req_tools,
          req_options,
          _stream,
          disable_thinking,
        ) raise @posoco.ModelError {
          let effort_override : String?? = if disable_thinking {
            Some(None)
          } else {
            None
          }
          let compact_req = MagpieRequirements::MagpieRequirements(
            tools=req_tools.length() > 0,
            reasoning_effort=if disable_thinking {
              None
            } else {
              self.manager.active_selection().effort
            },
            streaming=true,
            cancellation=true,
          )
          let (summary_call, _, _, _) = self.prepare_execution(
            scope,
            entry_requirements=compact_req,
            tools_present=!req_tools.is_empty(),
            streaming=true,
            effort_override~,
            is_compact=true,
          )
          let (call_result, report) = execute_planned(
            summary_call,
            req_messages,
            req_tools,
            req_options,
            Stream(fn(_chunk) { () }),
          )
          (self.report_sink)(report)
          call_result.completion
        },
      })
    None => {
      let cut = @summary.select_cut(all, COMPACT_KEEP_RECENT_TOKENS)
      if cut.head_end == 0 {
        raise @posoco.ModelError::ResponseParse(
          "magpie compact parse failure (stage=compact, category=nothing_to_summarize)",
        )
      }
      let head : Array[@posoco.Message] = []
      for index in 0..<cut.head_end {
        head.push(all[index])
      }
      let tail : Array[@posoco.Message] = []
      for index in cut.kept_from..<all.length() {
        tail.push(all[index])
      }
      let prompt = @summary.build_summary_prompt(
        @summary.SummaryTemplate::StructuredMd,
        @summary.serialize_for_summary(head),
      )
      let (call_result, report) = execute_planned(
        call,
        prompt,
        [],
        options,
        Stream(fn(_chunk) { () }),
      )
      (self.report_sink)(report)
      let summary_text = call_result.completion.message.content
        .filter_map(fn(block) {
          match block {
            @posoco.Content::Text(text) => Some(text)
            _ => None
          }
        })
        .join("")
      if summary_text.length() == 0 {
        raise @posoco.ModelError::ResponseParse(
          "magpie compact parse failure (stage=compact, category=empty_summary)",
        )
      }
      @summary.build_replace_result(summary_text, tail)
    }
  }
}

///|
/// Self-description from the current catalog: the active model's advertised
/// effort ladder, declared context window, and (when a window is declared) the
/// matched model-family profile's `compact_threshold`. Unknown windows stay
/// unknown and keep auto-compact disabled rather than guessing.
pub impl @posoco.ModelPort for MagpieModelPort with fn provider_config(
  self : MagpieModelPort,
) -> @posoco.ProviderConfig {
  let selection = self.manager.active_selection()
  match self.manager.catalog_entry(selection.model_id) {
    Some(entry) => {
      let threshold = match entry.meta.context_window {
        Some(w) if w > 0 => {
          let (_, profile) = self.resolve_profile(entry)
          profile.compact_threshold
        }
        _ => None
      }
      @posoco.ProviderConfig::ProviderConfig(
        reasoning_effort_values=match entry.meta.reasoning_levels {
          Some(levels) => levels
          None => []
        },
        context_window=entry.meta.context_window,
        compact_threshold=threshold,
      )
    }
    None => @posoco.ProviderConfig::empty()
  }
}

///|
pub extend MagpieModelPort with @posoco.ModelPort::{
  provider_config,
  chat,
  compact,
}
