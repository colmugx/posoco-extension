///|
/// trim.mbt — posoco-kit-compact-trim: deterministic, LLM-free compact
/// fallback for overflow recovery.

///|
#derive(Eq, Debug)
pub(all) enum TrimError {
  AlreadyWithinBudget
  NoProgress
  EmptyInput
}

///|
#inline
pub fn ceil_div4(chars : Int32) -> Int32 {
  if chars <= 0 {
    0
  } else {
    chars / 4 + (if chars % 4 == 0 { 0 } else { 1 })
  }
}

///|
#inline
pub fn kept_tokens_for_cut(
  head_tokens : Int32,
  total_tokens : Int32,
  cut_prefix_tokens : Int32,
) -> Int32 {
  head_tokens + (total_tokens - cut_prefix_tokens)
}

///|
fn content_chars(content : Array[@posoco.Content]) -> Int32 {
  let mut total = 0
  for block in content {
    match block {
      Text(text) => total += text.length()
      Image(media_type~, ..) => total += media_type.length()
    }
  }
  total
}

///|
fn message_chars(message : @posoco.Message) -> Int32 {
  let mut total = 0
  match message {
    SystemMessage(content~) => total += content_chars(content)
    UserMessage(content~) => total += content_chars(content)
    AssistantMessage(content~, tool_calls~, ..) => {
      total += content_chars(content)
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
        NotExecuted(reason~, ..) => total += reason.to_string().length()
      }
  }
  total
}

///|
pub fn estimate_tokens(messages : Array[@posoco.Message]) -> Int32 {
  let mut total = 0
  for message in messages {
    total += ceil_div4(message_chars(message))
  }
  total
}

///|
pub fn trim_fallback(
  messages : Array[@posoco.Message],
  target_tokens : Int32,
) -> Result[@posoco.CompactResult, TrimError] {
  if messages.is_empty() {
    return Err(TrimError::EmptyInput)
  }
  let input_tokens = estimate_tokens(messages)
  if input_tokens <= target_tokens {
    return Err(TrimError::AlreadyWithinBudget)
  }
  let n = messages.length()
  // Protected head: the leading run of SystemMessages plus any orphan
  // messages sitting before the first UserMessage (unreachable by any legal
  // cut, which must land immediately before a UserMessage).
  let mut sys_end = 0
  while sys_end < n {
    if !(messages[sys_end] is UserMessage(..)) {
      sys_end += 1
    } else {
      break
    }
  }
  let prefix : Array[Int32] = Array::make(n + 1, 0)
  for i in 0..<n {
    prefix[i + 1] = prefix[i] + ceil_div4(message_chars(messages[i]))
  }
  let total = prefix[n]
  let head_tokens = prefix[sys_end]
  let mut fit_cut : Int32? = None
  let mut i = sys_end
  while i < n {
    if messages[i] is UserMessage(..) {
      if kept_tokens_for_cut(head_tokens, total, prefix[i]) <= target_tokens {
        fit_cut = Some(i)
        break
      }
    }
    i += 1
  }
  let cut : Int32? = match fit_cut {
    Some(c) => Some(c)
    None =>
      match last_user_cut(messages, sys_end) {
        Some(c) =>
          if kept_tokens_for_cut(head_tokens, total, prefix[c]) < input_tokens {
            Some(c)
          } else {
            None
          }
        None => None
      }
  }
  match cut {
    Some(c) => {
      let kept : Array[@posoco.Message] = []
      for j in 0..<sys_end {
        kept.push(messages[j])
      }
      for j in c..<n {
        kept.push(messages[j])
      }
      Ok(@posoco.CompactResult::{
        compacted_messages: kept,
        mode: @posoco.CompactMode::Replace,
      })
    }
    None => Err(TrimError::NoProgress)
  }
}

///|
fn last_user_cut(messages : Array[@posoco.Message], start : Int32) -> Int32? {
  let mut last : Int32? = None
  for i in start..<messages.length() {
    if messages[i] is UserMessage(..) {
      last = Some(i)
    }
  }
  last
}
