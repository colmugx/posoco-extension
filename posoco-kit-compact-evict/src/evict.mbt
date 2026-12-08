///|
// evict.mbt — turn-protected tool-result eviction for Auto compaction.

///|
#inline
pub fn estimate_tokens(text : String) -> Int32 {
  (text.length() + 3) / 4
}

///|
#inline
pub fn clamp_protected_turns(protect_user_turns : Int32) -> Int32 {
  if protect_user_turns < 1 {
    1
  } else {
    protect_user_turns
  }
}

///|
#derive(Eq)
pub(all) struct EvictResult {
  messages : Array[@posoco.Message]
  evicted_tool_calls : Int32
  evicted_tokens : Int32
}

///|
fn protected_turn_start(
  messages : Array[@posoco.Message],
  turns : Int32,
) -> Int32 {
  let mut seen = 0
  for i = messages.length() - 1; i >= 0; i = i - 1 {
    match messages[i] {
      UserMessage(..) => {
        seen += 1
        if seen == turns {
          return i
        }
      }
      _ => ()
    }
  }
  0
}

///|
fn content_tokens(content : Array[@posoco.Content]) -> Int32 {
  let mut total = 0
  for block in content {
    match block {
      Text(text) => total += estimate_tokens(text)
      Image(..) => total += 1
    }
  }
  total
}

///|
fn tool_call_tokens(call : @posoco.ToolCall) -> Int32 {
  estimate_tokens(call.name.to_string() + call.arguments.stringify())
}

///|
fn reasoning_tokens(reasoning : @posoco.Reasoning?) -> Int32 {
  match reasoning {
    Some(r) => estimate_tokens(r.content)
    None => 0
  }
}

///|
fn outcome_tokens(outcome : @posoco.ToolOutcome) -> Int32 {
  match outcome {
    Success(content~, ..) => estimate_tokens(content)
    SuccessWithAttachments(content~, attachments~, ..) => {
      let mut total = estimate_tokens(content)
      for block in attachments {
        match block {
          Text(t) => total += estimate_tokens(t)
          Image(..) => total += 256
        }
      }
      total
    }
    ToolReportedError(content~, ..) => estimate_tokens(content)
    RuntimeFailure(message~, ..) => estimate_tokens(message)
    NotExecuted(..) => 0
  }
}

///|
pub fn evict_old_tool_results(
  messages : Array[@posoco.Message],
  protect_user_turns~ : Int32 = 3,
) -> EvictResult {
  let turns = clamp_protected_turns(protect_user_turns)
  let boundary = protected_turn_start(messages, turns)
  let evicted_ids : Map[String, Unit] = Map([])
  let out : Array[@posoco.Message] = []
  let mut evicted_tool_calls = 0
  let mut evicted_tokens = 0
  for i, message in messages {
    if i >= boundary {
      out.push(message)
      continue
    }
    match message {
      AssistantMessage(content~, tool_calls~, reasoning~, finish_reason~) => {
        if tool_calls.length() == 0 {
          out.push(message)
          continue
        }
        for call in tool_calls {
          evicted_ids[call.call_id.to_string()] = ()
          evicted_tool_calls += 1
          evicted_tokens += tool_call_tokens(call)
        }
        evicted_tokens += reasoning_tokens(reasoning)
        if content.length() > 0 {
          out.push(
            @posoco.Message::AssistantMessage(
              content~,
              tool_calls=[],
              reasoning=None,
              finish_reason~,
            ),
          )
        }
      }
      ToolMessage(call_id~, outcome~, ..) =>
        if evicted_ids.contains(call_id.to_string()) {
          evicted_tokens += outcome_tokens(outcome)
        } else {
          out.push(message)
        }
      SystemMessage(..) | UserMessage(..) => out.push(message)
    }
  }
  EvictResult::{ messages: out, evicted_tool_calls, evicted_tokens, }
}

///|
fn estimate_message_tokens(message : @posoco.Message) -> Int32 {
  match message {
    SystemMessage(content~) => content_tokens(content)
    UserMessage(content~) => content_tokens(content)
    AssistantMessage(content~, tool_calls~, reasoning~, ..) => {
      let mut total = content_tokens(content)
      for call in tool_calls {
        total += tool_call_tokens(call)
      }
      total + reasoning_tokens(reasoning)
    }
    ToolMessage(outcome~, ..) => outcome_tokens(outcome)
  }
}

///|
pub fn estimate_transcript_tokens(messages : Array[@posoco.Message]) -> Int32 {
  let mut total = 0
  for message in messages {
    total += estimate_message_tokens(message)
  }
  total
}
