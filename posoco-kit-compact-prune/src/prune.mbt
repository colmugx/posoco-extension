///|
pub fn estimate_tokens(text : String) -> Int32 {
  (text.length() + 3) / 4
}

///|
#derive(Eq)
pub(all) enum PruneAction {
  Pruned
  Noop
}

///|
#derive(Eq)
pub(all) struct PruneResult {
  messages : Array[@posoco.Message]
  pruned_tokens : Int32
  pruned_count : Int32
  action : PruneAction
}

///|
fn copy_messages(messages : Array[@posoco.Message]) -> Array[@posoco.Message] {
  let out : Array[@posoco.Message] = []
  for message in messages {
    out.push(message)
  }
  out
}

///|
fn recent_two_turn_start(messages : Array[@posoco.Message]) -> Int32 {
  let mut seen = 0
  for i = messages.length() - 1; i >= 0; i = i - 1 {
    match messages[i] {
      @posoco.Message::UserMessage(..) => {
        seen += 1
        if seen == 2 {
          return i
        }
      }
      _ => ()
    }
  }
  0
}

///|
fn completed_tool_output(message : @posoco.Message) -> (String, String)? {
  match message {
    ToolMessage(tool_name~, outcome~, ..) =>
      match outcome {
        Success(content~, ..) => Some((tool_name.to_string(), content))
        _ => None
      }
    _ => None
  }
}

///|
pub fn prune_tool_outputs(
  messages : Array[@posoco.Message],
  protect_tokens~ : Int32 = 40000,
  min_gain~ : Int32 = 20000,
  placeholder~ : String = "[Old tool result content cleared]",
  protected_tools~ : Array[String] = [],
) -> PruneResult {
  let protected_from = recent_two_turn_start(messages)
  let mut spent = 0
  let prunable : Array[(Int32, Int32)] = []
  for i = messages.length() - 1; i >= 0; i = i - 1 {
    if i < protected_from {
      match completed_tool_output(messages[i]) {
        Some((name, content)) =>
          if !protected_tools.contains(name) {
            let tokens = estimate_tokens(content)
            spent += tokens
            if spent > protect_tokens {
              prunable.push((i, tokens))
            }
          }
        None => ()
      }
    }
  }
  let gain = prunable.fold(init=0, fn(total, entry) { total + entry.1 })
  if gain <= min_gain {
    PruneResult::{
      messages: copy_messages(messages),
      pruned_tokens: 0,
      pruned_count: 0,
      action: Noop,
    }
  } else {
    let targets : Map[Int32, Int32] = Map::from_array(prunable)
    let out : Array[@posoco.Message] = []
    let mut cleared_tokens = 0
    let mut cleared_count = 0
    for i, message in messages {
      match targets.get(i) {
        Some(tokens) =>
          match message {
            ToolMessage(call_id~, tool_name~, ..) => {
              out.push(
                @posoco.Message::ToolMessage(
                  call_id~,
                  tool_name~,
                  outcome=@posoco.ToolOutcome::Success(
                    content=placeholder,
                    structured=None,
                  ),
                ),
              )
              cleared_tokens += tokens
              cleared_count += 1
            }
            _ => out.push(message)
          }
        None => out.push(message)
      }
    }
    PruneResult::{
      messages: out,
      pruned_tokens: cleared_tokens,
      pruned_count: cleared_count,
      action: Pruned,
    }
  }
}
