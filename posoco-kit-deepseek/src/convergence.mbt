///|
/// Convergence guidance for a tool-call loop.
///
/// The instruction is appended as one request-local user message at the very end of
/// the outgoing request — never spliced into the middle. Appending keeps the
/// conversation prefix byte-identical, so the server's cached KV prefix is
/// still reusable for this turn; rewriting history would invalidate it.

///|
/// Fold consecutive ASCII digit runs into `#` and normalize bash `cmd`/`command`
/// aliases so incremental slice loops (e.g. `sed -n '20,40p' foo.py`,
/// `sed -n '40,60p' foo.py`) collapse to one template fingerprint.
fn normalize_call_template(call : @posoco.ToolCall) -> String {
  let raw = call.name.to_string() + "\n" + call.arguments.stringify()
  let unified = if call.name.to_string() == "bash" {
    raw.replace_all(old="\"cmd\":", new="\"command\":")
  } else {
    raw
  }
  let buf = StringBuilder()
  let mut in_digits = false
  for ch in unified {
    if ch >= '0' && ch <= '9' {
      if !in_digits {
        buf.write_char('#')
        in_digits = true
      }
    } else {
      in_digits = false
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
/// Detect a tool-call cycle only within the current user turn:
/// 1. Exact streak: three consecutive identical single-tool calls with identical
///    tool outcomes (preserves ordinary retries when fresh evidence arrives).
/// 2. Template spin: within the current user turn, a call in the latest
///    assistant step matches a digit-normalized template (across single or
///    parallel batches) that has already been invoked at least 8 times — e.g.
///    re-reading the same file in tiny `sed -n` windows over and over.
pub fn repeated_tool_calls(messages : Array[@posoco.Message]) -> Bool {
  // 1. Exact consecutive single-call + identical-outcome streak (>= 3).
  let mut previous = ""
  let mut previous_result : @posoco.ToolOutcome? = None
  let mut streak = 0
  for i = messages.length() - 1; i >= 0; i = i - 1 {
    match messages[i] {
      @posoco.Message::UserMessage(..) => break
      @posoco.Message::AssistantMessage(tool_calls~, ..) => {
        if tool_calls.length() != 1 {
          break
        }
        let call = tool_calls[0]
        let fingerprint = call.name.to_string() +
          "\n" +
          call.arguments.stringify()
        if previous == "" || previous == fingerprint {
          previous = fingerprint
          streak += 1
          if streak >= 3 {
            return true
          }
        } else {
          break
        }
      }
      @posoco.Message::ToolMessage(outcome~, ..) =>
        match previous_result {
          Some(last) => if last != outcome { break }
          None => previous_result = Some(outcome)
        }
      @posoco.Message::SystemMessage(..) => ()
    }
  }
  // 2. Digit-normalized template spin across single or parallel calls (>= 8 in turn).
  let mut turn_start = 0
  for i = messages.length() - 1; i >= 0; i = i - 1 {
    if messages[i] is @posoco.Message::UserMessage(..) {
      turn_start = i + 1
      break
    }
  }
  let latest_templates : Map[String, Bool] = Map::from_array([])
  for i = messages.length() - 1; i >= turn_start; i = i - 1 {
    match messages[i] {
      @posoco.Message::AssistantMessage(tool_calls~, ..) => {
        for call in tool_calls {
          latest_templates[normalize_call_template(call)] = true
        }
        break
      }
      _ => ()
    }
  }
  if latest_templates.is_empty() {
    return false
  }
  let counts : Map[String, Int32] = Map::from_array([])
  for i = turn_start; i < messages.length(); i = i + 1 {
    match messages[i] {
      @posoco.Message::AssistantMessage(tool_calls~, ..) =>
        for call in tool_calls {
          let tpl = normalize_call_template(call)
          if latest_templates.contains(tpl) {
            let next = counts.get(tpl).unwrap_or(0) + 1
            if next >= 8 {
              return true
            }
            counts[tpl] = next
          }
        }
      _ => ()
    }
  }
  false
}

///|
/// Deliberately does not claim the last tool result succeeded or forbid
/// necessary retries. Ask for an evidence-based decision and an alternative.
pub fn convergence_instruction() -> String {
  "The same tool call or slicing pattern has been repeated many times in the current user turn. Before calling it again, stop incremental re-reading or retrying: synthesize the evidence you already collected, switch to a single broader read/command if anything is genuinely missing, or provide the best supported answer now. Do not invent tool results."
}
