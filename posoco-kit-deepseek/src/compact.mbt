///|
/// DeepSeek client-side compaction, two tiers by trigger.
///
/// Manual `/compact` runs the full replay summary: the summary request replays
/// the head messages verbatim and appends the compaction instruction as the
/// final user message so prefix KV blocks are reused when the endpoint supports
/// prefix replay. Auto runs the cheaper tier first: evict tool-call/result
/// pairs older than the three most recent user turns, escalating to the replay
/// summary only when nothing is evictable or occupancy remains at/above the
/// escalation line (75% of the context window).

///|
pub const DEEPSEEK_COMPACTION_INSTRUCTION : String =
  #|You are now acting as a compaction engine for this AI coding assistant. Compress the conversation ABOVE into a structured checkpoint that another model will use to continue the work, with no access to the original messages. This is lossless compression: shorten the transcript, never the information — anything you drop is lost to the next model forever.
  #|
  #|Output EXACTLY the Markdown structure below: keep every section, in order. Use terse bullets, not prose paragraphs. Write "(none)" for an empty section — never drop a section.
  #|
  #|## Primary Request and Intent
  #|- [the user's original and evolving goals; quote the exact wording wherever it carries meaning]
  #|
  #|## Key Technical Concepts
  #|- [technologies, frameworks, patterns, and conventions in play]
  #|
  #|## Files and Code
  #|- [exact path: why it matters, key changes or snippets]
  #|
  #|## Errors and Fixes
  #|- [error: how it was resolved, plus any related user feedback]
  #|
  #|## Pending Jobs
  #|- [explicitly requested work not yet completed]
  #|
  #|## Current Work
  #|- [precisely what was in progress at this checkpoint]
  #|
  #|## Next Step
  #|- [the single next action, directly in line with the most recent request, or "(none)"]
  #|
  #|## Critical Context
  #|- [decisions and their rationale, constraints, user preferences, open questions, data needed to continue]
  #|
  #|Compression rules — what must survive:
  #|- Preserve verbatim: file paths, commands, error strings, identifiers, numeric values, function signatures, API shapes, and syntax fragments. Never paraphrase any of these into something a shell or compiler would treat differently.
  #|- Preserve every user instruction, correction, and preference faithfully — corrections especially.
  #|- Preserve uncertainty as uncertainty: record open questions and unresolved errors instead of resolving them by guesswork.
  #|- Drop only what no future step can need: repeated retries, duplicated tool output, superseded plans, social padding. When in doubt, keep it.
  #|- Write concise English engineering prose.
  #|
  #|Output rules:
  #|- Do NOT mention this summarization request or that the context was compacted.
  #|- Output only the checkpoint text: do not call any tool or take any other action.
  #|- If the conversation ABOVE already contains a compaction checkpoint (a <posoco-context type="compact"> envelope), recompress it together with the newer messages: preserve still-true facts, drop stale ones, and merge everything into one consolidated summary under the same structure.

///|
pub const DEEPSEEK_CHECKPOINT_PREAMBLE : String =
  #|This is an automatically generated checkpoint condensing an earlier span of the conversation to free up context. Treat the captured context as established background and build on it without restating it. Continue the task directly from the messages that follow, without acknowledging this checkpoint.

///|
pub fn ds_compact_checkpoint_text(summary : String) -> String {
  DEEPSEEK_CHECKPOINT_PREAMBLE +
  "\n\n" +
  @devkit.posoco_envelope(kind="compact", trust=true, content=summary)
}

///|
fn ds_compact_estimate_chars(chars : Int32) -> Int32 {
  (chars + 3) / 4
}

///|
pub fn ds_compact_message_chars(message : @posoco.Message) -> Int32 {
  let mut total = 0
  match message {
    SystemMessage(content~) | UserMessage(content~) =>
      for block in content {
        match block {
          Text(text) => total += text.length()
          Image(..) => ()
        }
      }
    AssistantMessage(content~, tool_calls~, reasoning~, ..) => {
      for block in content {
        match block {
          Text(text) => total += text.length()
          Image(..) => ()
        }
      }
      match reasoning {
        Some(r) => total += r.content.length()
        None => ()
      }
      for call in tool_calls {
        total += call.name.to_string().length()
        total += call.arguments.stringify().length()
      }
    }
    ToolMessage(outcome~, ..) =>
      match outcome {
        Success(content~, ..) => total += content.length()
        SuccessWithAttachments(content~, attachments~, ..) => {
          total += content.length()
          for block in attachments {
            match block {
              Text(t) => total += t.length()
              Image(..) => total += 1024
            }
          }
        }
        ToolReportedError(content~, ..) => total += content.length()
        RuntimeFailure(message~, ..) => total += message.length()
        NotExecuted(..) => ()
      }
  }
  total
}

///|
pub fn ds_compact_tail_start(messages : Array[@posoco.Message]) -> Int32? {
  let mut running = 0
  let mut i = messages.length() - 1
  let mut candidate = -1
  while i >= 0 {
    running += ds_compact_estimate_chars(ds_compact_message_chars(messages[i]))
    if running >= 20_000 {
      candidate = i
      break
    }
    i -= 1
  }
  if candidate < 0 {
    return None
  }
  let mut boundary = candidate
  while boundary > 0 {
    match messages[boundary] {
      UserMessage(..) => break
      _ => boundary -= 1
    }
  }
  if boundary == 0 {
    return None
  }
  Some(boundary)
}

///|
pub fn ds_compact_split(
  messages : Array[@posoco.Message],
) -> (Array[@posoco.Message], Array[@posoco.Message])? {
  let tail_start = match ds_compact_tail_start(messages) {
    Some(i) => i
    None => return None
  }
  let head : Array[@posoco.Message] = []
  let tail : Array[@posoco.Message] = []
  for i in 0..<tail_start {
    head.push(messages[i])
  }
  for i in tail_start..<messages.length() {
    tail.push(messages[i])
  }
  Some((head, tail))
}

///|
pub fn ds_compact_summary_text(completion : @posoco.Completion) -> String {
  completion.message.content
  .filter_map(fn(block) {
    match block {
      Text(text) => Some(text)
      Image(..) => None
    }
  })
  .join(" ")
  .trim()
  .to_owned()
}

///|
pub const DS_AUTO_ESCALATION_PERCENT : Int32 = 75

///|
pub(all) enum DsAutoPlan {
  SummarizeOnly
  EvictOnly
  EvictAndSummarize
}

///|
pub fn ds_auto_plan(
  evicted : @evict.EvictResult,
  window : Int32?,
  exact : (Int32, Int32, Int32)?,
) -> DsAutoPlan {
  if evicted.evicted_tool_calls == 0 {
    return SummarizeOnly
  }
  match exact {
    Some((occupancy, threshold_percent, w)) => {
      let remaining = occupancy - evicted.evicted_tokens
      if remaining * 100 >= threshold_percent * w {
        EvictAndSummarize
      } else {
        EvictOnly
      }
    }
    None =>
      match window {
        None => EvictOnly
        Some(w) => {
          let kept = @evict.estimate_transcript_tokens(evicted.messages)
          if kept * 100 >= w * DS_AUTO_ESCALATION_PERCENT {
            EvictAndSummarize
          } else {
            EvictOnly
          }
        }
      }
  }
}

///|
fn ds_evict_result(evicted : @evict.EvictResult) -> @posoco.CompactResult {
  @posoco.CompactResult::{
    compacted_messages: evicted.messages,
    mode: @posoco.CompactMode::Replace,
  }
}

///|
/// Build the replay-summary message sequence for a DeepSeek checkpoint call.
pub fn ds_compact_replay_messages(
  head : Array[@posoco.Message],
) -> Array[@posoco.Message] {
  let request_messages : Array[@posoco.Message] = []
  for message in head {
    request_messages.push(message)
  }
  request_messages.push(
    @posoco.Message::UserMessage(content=[
      @posoco.Content::Text(DEEPSEEK_COMPACTION_INSTRUCTION),
    ]),
  )
  request_messages
}

///|
async fn ds_compact_summarize(
  ctx : @profile.CompactContext,
  messages : Array[@posoco.Message],
) -> @posoco.CompactResult raise @posoco.ModelError {
  let (head, tail) = match ds_compact_split(messages) {
    Some(split) => split
    None =>
      raise @posoco.ModelError::ResponseParse(
        "DeepSeek compact has nothing to summarize",
      )
  }
  let replay_messages = ds_compact_replay_messages(head)
  let summary_tools = if ctx.capabilities.supports_prefix_replay_compact {
    canonical_tool_order(ctx.tools)
  } else {
    []
  }
  let completion = (ctx.call_model)(
    replay_messages,
    summary_tools,
    ctx.options,
    false,
    false,
  )
  if completion.tool_calls().length() > 0 {
    raise @posoco.ModelError::ResponseParse(
      "DeepSeek compact returned tool calls instead of a checkpoint",
    )
  }
  let summary = ds_compact_summary_text(completion)
  if summary.length() == 0 {
    raise @posoco.ModelError::ResponseParse(
      "DeepSeek compact produced an empty summary",
    )
  }
  let checkpoint : Array[@posoco.Message] = [
    @posoco.Message::UserMessage(content=[
      @posoco.Content::Text(ds_compact_checkpoint_text(summary)),
    ]),
  ]
  for message in tail {
    checkpoint.push(message)
  }
  @posoco.CompactResult::{
    compacted_messages: checkpoint,
    mode: @posoco.CompactMode::Replace,
  }
}

///|
/// DeepSeek two-tier compaction strategy usable by any provider or gateway.
pub async fn deepseek_compact(
  ctx : @profile.CompactContext,
) -> @posoco.CompactResult raise @posoco.ModelError {
  match ctx.trigger {
    Manual => ds_compact_summarize(ctx, ctx.messages)
    Auto => {
      let evicted = @evict.evict_old_tool_results(ctx.messages)
      let window = match ctx.scope.pressure {
        Some(pressure) => pressure.window_tokens
        None => ctx.context_window
      }
      let exact : (Int32, Int32, Int32)? = match ctx.scope.pressure {
        Some(pressure) =>
          match (pressure.window_tokens, pressure.occupancy_tokens) {
            (Some(w), Some(o)) =>
              Some((o, (pressure.compact_threshold * 100.0).to_int(), w))
            _ => None
          }
        None => None
      }
      match ds_auto_plan(evicted, window, exact) {
        SummarizeOnly => ds_compact_summarize(ctx, ctx.messages)
        EvictOnly => ds_evict_result(evicted)
        EvictAndSummarize =>
          match ds_compact_split(evicted.messages) {
            Some(_) => ds_compact_summarize(ctx, evicted.messages)
            None => ds_evict_result(evicted)
          }
      }
    }
  }
}
