///|
/// Kimi compaction strategy: preserve the two most recent user/assistant
/// messages verbatim and summarize the head with the `KimiXml` template.

///|
pub fn kimi_tail_start(messages : Array[@posoco.Message]) -> Int32? {
  let mut seen = 0
  let mut i = messages.length() - 1
  while i >= 0 {
    match messages[i] {
      UserMessage(..) | AssistantMessage(..) => {
        seen += 1
        if seen == 2 {
          return Some(i)
        }
      }
      _ => ()
    }
    i -= 1
  }
  None
}

///|
pub fn kimi_compact_split(
  messages : Array[@posoco.Message],
) -> (Array[@posoco.Message], Array[@posoco.Message])? {
  let tail_start = match kimi_tail_start(messages) {
    Some(i) => i
    None => return None
  }
  if tail_start == 0 {
    return None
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
pub fn kimi_summary_text(completion : @posoco.Completion) -> String {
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
pub async fn kimi_compact(
  ctx : @profile.CompactContext,
) -> @posoco.CompactResult raise @posoco.ModelError {
  let (head, tail) = match kimi_compact_split(ctx.messages) {
    Some(split) => split
    None =>
      raise @posoco.ModelError::ResponseParse(
        "kimi compact has nothing to summarize (fewer than two user/assistant messages)",
      )
  }
  let prompt = @compact_summary.build_summary_prompt(
    @compact_summary.SummaryTemplate::KimiXml,
    @compact_summary.serialize_for_summary(head),
  )
  let completion = (ctx.call_model)(
    prompt,
    [],
    { temperature: None, max_output_tokens: None, },
    false,
    true,
  )
  let summary = kimi_summary_text(completion)
  if summary.length() == 0 {
    raise @posoco.ModelError::ResponseParse(
      "kimi compact produced an empty summary",
    )
  }
  @compact_summary.build_replace_result(summary, tail)
}
