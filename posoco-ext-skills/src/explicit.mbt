///|
/// explicit.mbt — harness-level explicit skill activation. A `$name` mention
/// (or CJK IME `¥name` / `￥name`) of a discovered skill name outside Markdown
/// code blocks/spans in the turn's user input activates that skill before any
/// model call: this hook injects the SKILL.md instructions as a trust-graded
/// context envelope ahead of the user message, produced by the same guarded
/// activation path the model-facing tool uses. Unknown `$tokens` are inert
/// text. One prompt may mention several skills; each is injected once, in
/// first-appearance order.

///|
/// Opening tags of the envelopes this hook injects. Doubles as the idempotency
/// marker so hook re-execution never double-injects either activations or
/// activation error notices.
const SKILL_ACTIVATION_ENVELOPE_PREFIX = "<posoco-context type=\"skill_activation\""

///|
const SKILL_ACTIVATION_ERROR_ENVELOPE_PREFIX = "<posoco-context type=\"skill_activation_error\""

///|
const LEGACY_SKILL_ACTIVATION_ENVELOPE_PREFIX = "<cetas-context type=\"skill_activation\""

///|
const LEGACY_SKILL_ACTIVATION_ERROR_ENVELOPE_PREFIX = "<cetas-context type=\"skill_activation_error\""

///|
fn is_explicit_trigger_char(ch : Char) -> Bool {
  ch == '$' || ch == '¥' || ch == '￥'
}

///|
fn is_ascii_ident_char(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '_'
}

///|
/// Disallow mid-identifier `$` (e.g. `foo$skill`) and doubled prefixes
/// (`$$skill`), while keeping whitespace, punctuation, and non-ASCII text
/// (e.g. `帮我用$skill`) valid trigger boundaries.
fn is_explicit_prefix_boundary(prev : Char?) -> Bool {
  match prev {
    None => true
    Some(ch) => !is_ascii_ident_char(ch) && !is_explicit_trigger_char(ch)
  }
}

///|
fn is_skill_name_char(ch : Char) -> Bool {
  is_ascii_ident_char(ch) || ch == '-' || ch == '.' || ch == ':'
}

///|
fn trim_trailing_mention_punct(raw : String) -> String {
  let mut end = raw.length()
  while end > 0 {
    let ch = raw[end - 1].to_int()
    if ch == '.' || ch == ':' {
      end = end - 1
    } else {
      break
    }
  }
  raw[:end].to_owned()
}

///|
fn Skills::resolve_mention_name(self : Skills, raw : String) -> String? {
  if raw.is_empty() {
    return None
  }
  if self.catalog.find(raw) is Some(_) {
    return Some(raw)
  }
  let trimmed = trim_trailing_mention_punct(raw)
  if !trimmed.is_empty() &&
    trimmed != raw &&
    self.catalog.find(trimmed) is Some(_) {
    Some(trimmed)
  } else {
    None
  }
}

///|
/// Detect a Markdown fenced code block delimiter at `line_start` (allowing up
/// to 3 leading ASCII spaces). Returns `(fence_char, fence_len, next_index)`.
fn match_fence_at(
  chars : Array[Char],
  line_start : Int32,
) -> (Char, Int32, Int32)? {
  let len = chars.length()
  let mut i = line_start
  let mut spaces = 0
  while i < len && chars[i] == ' ' && spaces < 3 {
    i = i + 1
    spaces = spaces + 1
  }
  if i >= len || (chars[i] != '`' && chars[i] != '~') {
    return None
  }
  let ch = chars[i]
  let mut count = 0
  while i < len && chars[i] == ch {
    i = i + 1
    count = count + 1
  }
  if count >= 3 {
    Some((ch, count, i))
  } else {
    None
  }
}

///|
fn is_fence_close_rest(chars : Array[Char], start : Int32) -> (Bool, Int32) {
  let len = chars.length()
  let mut i = start
  let mut only_ws = true
  while i < len && chars[i] != '\n' {
    if chars[i] != ' ' && chars[i] != '\t' && chars[i] != '\r' {
      only_ws = false
    }
    i = i + 1
  }
  let next = if i < len && chars[i] == '\n' { i + 1 } else { i }
  (only_ws, next)
}

///|
/// If an inline backtick run of length `tick_len` ending right before `start`
/// has a matching run of the exact same length before EOF or a blank line,
/// return the index immediately past the closing backticks.
fn find_inline_code_end(
  chars : Array[Char],
  start : Int32,
  tick_len : Int32,
) -> Int32? {
  let len = chars.length()
  let mut i = start
  while i < len {
    if chars[i] == '\n' && i + 1 < len && chars[i + 1] == '\n' {
      return None
    }
    if chars[i] == '`' {
      let mut run = 0
      while i < len && chars[i] == '`' {
        i = i + 1
        run = run + 1
      }
      if run == tick_len {
        return Some(i)
      }
    } else {
      i = i + 1
    }
  }
  None
}

///|
/// Ordered, de-duplicated catalog names mentioned as `$name` (or `¥name` /
/// `￥name`) tokens in `text`, skipping Markdown fenced code blocks and matched
/// inline code spans. A mention matches only an exact catalog name, so shell
/// text (`$PATH`, `awk '$1'`) and currency amounts (`¥100`) stay inert.
fn Skills::scan_explicit_mentions(
  self : Skills,
  text : String,
) -> Array[String] {
  let found : Array[String] = []
  if self.catalog.skills.is_empty() {
    return found
  }
  let chars : Array[Char] = []
  for ch in text {
    chars.push(ch)
  }
  let len = chars.length()
  let mut i = 0
  let mut at_line_start = true
  let mut fence_char : Char? = None
  let mut fence_len = 0
  while i < len {
    if at_line_start {
      match fence_char {
        Some(fc) => {
          match match_fence_at(chars, i) {
            Some((ch, count, after)) if ch == fc && count >= fence_len => {
              let (closed, next) = is_fence_close_rest(chars, after)
              if closed {
                fence_char = None
                fence_len = 0
              }
              i = next
              at_line_start = true
              continue
            }
            _ => ()
          }
          while i < len && chars[i] != '\n' {
            i = i + 1
          }
          if i < len {
            i = i + 1
          }
          at_line_start = true
          continue
        }
        None =>
          match match_fence_at(chars, i) {
            Some((ch, count, after)) => {
              // Backtick info strings cannot contain backticks in CommonMark;
              // fall through to inline-code parsing for lines like ```foo```.
              let mut info_has_tick = false
              let mut line_end = after
              while line_end < len && chars[line_end] != '\n' {
                if ch == '`' && chars[line_end] == '`' {
                  info_has_tick = true
                }
                line_end = line_end + 1
              }
              if !info_has_tick {
                fence_char = Some(ch)
                fence_len = count
                i = if line_end < len { line_end + 1 } else { line_end }
                at_line_start = true
                continue
              }
            }
            None => ()
          }
      }
    }
    let ch = chars[i]
    if ch == '`' {
      let mut tick_len = 0
      while i + tick_len < len && chars[i + tick_len] == '`' {
        tick_len = tick_len + 1
      }
      match find_inline_code_end(chars, i + tick_len, tick_len) {
        Some(close_end) => {
          at_line_start = close_end > 0 && chars[close_end - 1] == '\n'
          i = close_end
          continue
        }
        None => {
          i = i + tick_len
          at_line_start = false
          continue
        }
      }
    }
    let prev : Char? = if i > 0 { Some(chars[i - 1]) } else { None }
    if is_explicit_trigger_char(ch) && is_explicit_prefix_boundary(prev) {
      let mut j = i + 1
      let token = StringBuilder()
      while j < len && is_skill_name_char(chars[j]) {
        token.write_char(chars[j])
        j = j + 1
      }
      match self.resolve_mention_name(token.to_string()) {
        Some(name) =>
          if !found.contains(name) {
            found.push(name)
          }
        None => ()
      }
      at_line_start = false
      i = j
      continue
    }
    at_line_start = ch == '\n'
    i = i + 1
  }
  found
}

///|
fn is_activation_envelope_line(line : String) -> Bool {
  line.has_prefix(SKILL_ACTIVATION_ENVELOPE_PREFIX) ||
  line.has_prefix(SKILL_ACTIVATION_ERROR_ENVELOPE_PREFIX) ||
  line.has_prefix(LEGACY_SKILL_ACTIVATION_ENVELOPE_PREFIX) ||
  line.has_prefix(LEGACY_SKILL_ACTIVATION_ERROR_ENVELOPE_PREFIX)
}

///|
fn is_activation_envelope_text(text : String) -> Bool {
  is_activation_envelope_line(text)
}

///|
/// Collect skill names recorded in opening `source="skill:<name>"` attributes
/// of an injected activation envelope message. Only top-level envelope opening
/// lines are inspected so body payloads cannot spoof prior activation.
fn record_injected_skill_names(text : String, out : Map[String, Unit]) -> Unit {
  let marker = "source=\"skill:"
  for raw_line in text.split("\n") {
    let line = raw_line.to_owned()
    if !is_activation_envelope_line(line) {
      continue
    }
    match line.find(marker) {
      Some(idx) => {
        let rest = line[idx + marker.length():].to_owned()
        match rest.find("\"") {
          Some(end) if end > 0 => out.set(rest[:end].to_owned(), ())
          _ => ()
        }
      }
      None => ()
    }
  }
}

///|
/// Envelope body for one explicit activation. Success carries the exact
/// model-facing activation content; every failure path is surfaced in a
/// harness-voice error envelope instead of being dropped.
fn Skills::activation_envelope(
  self : Skills,
  name : String,
  outcome : @posoco.ToolOutcome,
) -> String {
  let scope = match self.catalog.find(name) {
    Some(skill) => scope_label(skill.scope)
    None => ""
  }
  match outcome {
    @posoco.ToolOutcome::Success(content~, ..) =>
      @devkit.posoco_envelope(
        kind="skill_activation",
        trust=false,
        source="skill:" + name,
        attrs=[("invocation", "explicit"), ("scope", scope)],
        content~,
      )
    @posoco.ToolOutcome::ToolReportedError(content~, ..) =>
      @devkit.posoco_envelope(
        kind="skill_activation_error",
        trust=true,
        source="skill:" + name,
        attrs=[("invocation", "explicit")],
        content="Skill '" +
          name +
          "' was mentioned explicitly but could not be activated: " +
          content,
      )
    _ =>
      @devkit.posoco_envelope(
        kind="skill_activation_error",
        trust=true,
        source="skill:" + name,
        attrs=[("invocation", "explicit")],
        content="Skill '" +
          name +
          "' was mentioned explicitly but activation did not complete.",
      )
  }
}

///|
/// Harness-level explicit activation. Fires when the transcript's trailing
/// user-message run (the turn input, plus any queued user messages or user-role
/// envelopes appended after it) mentions discovered skills that have not
/// already been injected in that run: one message carrying the new activation
/// envelopes is inserted ahead of that run, leaving the user's text untouched.
/// Per-model-step dispatch is safe — steps after tool execution end on a
/// ToolMessage, not the user input.
impl @posoco.PipelineHook for Skills with fn before_model(
  self : Skills,
  messages : Array[@posoco.Message],
) -> Array[@posoco.Message] {
  let mut start = messages.length()
  while start > 0 {
    match messages[start - 1] {
      @posoco.Message::UserMessage(..) => start = start - 1
      _ => break
    }
  }
  if start == messages.length() {
    return messages
  }
  let already_injected : Map[String, Unit] = Map([])
  let text_all = StringBuilder()
  for i in start..<messages.length() {
    match messages[i] {
      @posoco.Message::UserMessage(content~) =>
        for block in content {
          match block {
            @posoco.Content::Text(text) =>
              if is_activation_envelope_text(text) {
                record_injected_skill_names(text, already_injected)
              } else {
                text_all.write_string(text)
                text_all.write_string("\n")
              }
            _ => ()
          }
        }
      _ => ()
    }
  }
  let names = self
    .scan_explicit_mentions(text_all.to_string())
    .filter(fn(name) { !already_injected.contains(name) })
  if names.is_empty() {
    return messages
  }
  let envelopes = StringBuilder()
  let activated : Array[String] = []
  for name in names {
    let outcome = self.activate(name)
    match outcome {
      @posoco.ToolOutcome::Success(..) => activated.push(name)
      _ => ()
    }
    envelopes.write_string(self.activation_envelope(name, outcome))
    envelopes.write_string("\n\n")
  }
  // Harness voice, outside the escaped envelopes: the model must not
  // re-activate skills whose instructions this message already carries.
  if !activated.is_empty() {
    envelopes.write_string("(Skill")
    if activated.length() > 1 {
      envelopes.write_string("s")
    }
    envelopes.write_string(
      " " +
      activated.join(", ") +
      " above were activated by the `$name` mentions in this request; their instructions are already loaded, so do not call " +
      self.config.activate_tool_name +
      " for them again.)\n",
    )
  }
  let injected = @posoco.Message::UserMessage(content=[
    @posoco.Content::Text(envelopes.to_string()),
  ])
  let rewritten : Array[@posoco.Message] = []
  for i in 0..<messages.length() {
    if i == start {
      rewritten.push(injected)
    }
    rewritten.push(messages[i])
  }
  rewritten
}

///|
pub extend Skills with @posoco.PipelineHook::{before_model}
