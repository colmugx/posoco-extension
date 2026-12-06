///|
// Rex presence & block context extension for Posoco agents.
//
// Superlogical Rex (https://www.superlogical.com/rex/docs/automate/agent-skill)
// sets `REX_BLOCK` (and optionally `REX_SERVER`) in every terminal block it
// opens and tracks foreground agent lifecycle via the OSC 7501 Program Status
// Protocol (`\x1b]7501;state=...:app=cetas...\x1b\\`).
//
// When running inside a Rex terminal block (`REX_BLOCK` present and non-empty),
// `RexReporter` contributes:
// 1. `Observer` + `Lifecycle`: maps Posoco turn lifecycle events (`TurnStarted`,
//    `UserRequestStarted`, `UserRequestFinished`, `TurnCompleted`, `TurnFailed`,
//    `TurnCancelled`, `on_shutdown`) onto OSC 7501 status records (`working`,
//    `blocked` with `kind=permission|question|auth` + base64 `msg`, `done`,
//    `error` + base64 `msg`, `idle`, `clear`), so Rex (`rex events --json`,
//    `rex block inspect --json`, tab headers, session picker, notifications)
//    and external orchestrating agents (Claude Code, Antigravity, Codex)
//    observe live Cetas state.
// 2. `SystemPromptContributor`: injects a deterministic `<rex-environment>`
//    section carrying `REX_BLOCK`, `REX_SERVER`, and the `rex` CLI orchestration
//    contract so the agent knows its own block identity without spending a
//    startup tool call (matching `rex skill setup`'s session-start hook).

///|
pub(all) enum RexProgramState {
  Idle
  Working
  Blocked(kind~ : String, message~ : String)
  Done
  Error(message~ : String)
  Clear
}

///|
fn RexProgramState::wire_state(self : RexProgramState) -> String {
  match self {
    Idle => "idle"
    Working => "working"
    Blocked(..) => "blocked"
    Done => "done"
    Error(..) => "error"
    Clear => "clear"
  }
}

///|
#warnings("-struct_never_constructed")
priv struct RexConfig {
  block : String
  server : String
  bin : String
}

///|
pub struct RexReporter {
  block : String
  server : String
  bin : String
  app : String
  emit_osc7501 : Bool
  write : (String) -> Unit
}

///|
#warnings("-unused_value")
fn RexReporter::from_config(
  cfg : RexConfig,
  app~ : String = "cetas",
  emit_osc7501~ : Bool = true,
) -> RexReporter {
  {
    block: cfg.block,
    server: cfg.server,
    bin: cfg.bin,
    app,
    emit_osc7501,
    write: rex_write_stderr,
  }
}

///|
/// Shared presence gate for targets with environment access: `REX_BLOCK`
/// must be present and non-empty. `REX_SERVER` is optional metadata;
/// `REX_BIN_PATH` defaults to `"rex"` when absent or blank.
#cfg(any(target="native", target="js"))
fn rex_gate(
  block : String?,
  server : String?,
  bin : String?,
) -> RexConfig? {
  match block {
    Some(raw_block) => {
      let block = raw_block.trim().to_owned()
      if block == "" {
        return None
      }
      let server = match server {
        Some(raw_server) => raw_server.trim().to_owned()
        None => ""
      }
      let bin = match bin {
        Some(raw_bin) => {
          let trimmed = raw_bin.trim().to_owned()
          if trimmed == "" {
            "rex"
          } else {
            trimmed
          }
        }
        None => "rex"
      }
      Some({ block, server, bin, })
    }
    None => None
  }
}

///|
/// Map Posoco `UserRequestStarted.kind` onto the OSC 7501 `kind` vocabulary
/// (`permission | question | auth`).
pub fn classify_blocked_kind(raw_kind : String) -> String {
  match raw_kind {
    "confirm" | "permission" => "permission"
    "auth" | "secret" | "auth_prompt" => "auth"
    _ => "question"
  }
}

///|
/// Clean and bound status messages before UTF-8 base64 encoding.
/// OSC 7501 forbids control characters (`< 0x20`, `0x7f`, `0x80..0x9f`) and
/// caps decoded `msg` at 2048 UTF-8 bytes; we bound to 200 characters so
/// terminal status pills stay concise and never split a codepoint.
pub fn sanitize_status_message(text : String) -> String {
  let chars : Array[Char] = []
  let mut last_space = true
  let mut truncated = false
  for ch in text {
    let code = ch.to_int()
    let is_ctrl = code < 0x20 || code == 0x7f || (code >= 0x80 && code <= 0x9f)
    let normalized = if is_ctrl || ch == '\n' || ch == '\r' || ch == '\t' {
      ' '
    } else {
      ch
    }
    if normalized == ' ' {
      if !last_space {
        if chars.length() >= 200 {
          truncated = true
          break
        }
        chars.push(' ')
        last_space = true
      }
    } else {
      if chars.length() >= 200 {
        truncated = true
        break
      }
      chars.push(normalized)
      last_space = false
    }
  }
  while chars.length() > 0 && chars[chars.length() - 1] == ' ' {
    ignore(chars.pop())
  }
  let cleaned = String::from_array(chars)
  if truncated && cleaned != "" {
    cleaned + "…"
  } else {
    cleaned
  }
}

///|
/// Standard RFC 4648 Base64 encoding for UTF-8 strings.
pub fn base64_encode_utf8(text : String) -> String {
  let bytes = @utf8.encode(text)
  let alphabet : FixedArray[Char] = [
    'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O',
    'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', 'a', 'b', 'c', 'd',
    'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p', 'q', 'r', 's',
    't', 'u', 'v', 'w', 'x', 'y', 'z', '0', '1', '2', '3', '4', '5', '6', '7',
    '8', '9', '+', '/',
  ]
  let out : Array[Char] = []
  let len = bytes.length()
  let mut i = 0
  while i + 2 < len {
    let b0 = bytes[i].to_int()
    let b1 = bytes[i + 1].to_int()
    let b2 = bytes[i + 2].to_int()
    out.push(alphabet[(b0 >> 2) & 0x3f])
    out.push(alphabet[((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0f)])
    out.push(alphabet[((b1 & 0x0f) << 2) | ((b2 >> 6) & 0x03)])
    out.push(alphabet[b2 & 0x3f])
    i += 3
  }
  let rem = len - i
  if rem == 1 {
    let b0 = bytes[i].to_int()
    out.push(alphabet[(b0 >> 2) & 0x3f])
    out.push(alphabet[(b0 & 0x03) << 4])
    out.push('=')
    out.push('=')
  } else if rem == 2 {
    let b0 = bytes[i].to_int()
    let b1 = bytes[i + 1].to_int()
    out.push(alphabet[(b0 >> 2) & 0x3f])
    out.push(alphabet[((b0 & 0x03) << 4) | ((b1 >> 4) & 0x0f)])
    out.push(alphabet[(b1 & 0x0f) << 2])
    out.push('=')
  }
  String::from_array(out)
}

///|
/// Format an OSC 7501 Program Status Protocol escape sequence:
/// `ESC ] 7501 ; state=<state>[:app=<app>][:kind=<kind>][:msg=<base64>] ESC \`
pub fn format_osc7501(state : RexProgramState, app~ : String = "cetas") -> String {
  match state {
    Clear => "\u{1b}]7501;state=clear\u{1b}\\"
    _ => {
      let pairs : Array[String] = ["state=" + state.wire_state()]
      if app != "" {
        pairs.push("app=" + app)
      }
      match state {
        Blocked(kind~, message~) => {
          let resolved_kind = classify_blocked_kind(kind)
          pairs.push("kind=" + resolved_kind)
          let cleaned = sanitize_status_message(message)
          if cleaned != "" {
            pairs.push("msg=" + base64_encode_utf8(cleaned))
          }
        }
        Error(message~) => {
          let cleaned = sanitize_status_message(message)
          if cleaned != "" {
            pairs.push("msg=" + base64_encode_utf8(cleaned))
          }
        }
        Idle | Working | Done | Clear => ()
      }
      "\u{1b}]7501;" + pairs.join(":") + "\u{1b}\\"
    }
  }
}

///|
pub fn RexReporter::emit(self : RexReporter, state : RexProgramState) -> Unit {
  if !self.emit_osc7501 {
    return
  }
  (self.write)(format_osc7501(state, app=self.app))
}

///|
/// Clear the program status record on exit paths that never reach Agent
/// shutdown (e.g. startup/composition failure after detection).
pub fn RexReporter::release(self : RexReporter) -> Unit {
  self.emit(Clear)
}

///|
pub impl @posoco.Observer for RexReporter with fn on_event(
  self,
  _scope : @posoco.EventScope?,
  event : @posoco.TurnEvent,
) -> Unit {
  match event {
    @posoco.TurnEvent::TurnStarted => self.emit(Working)
    @posoco.TurnEvent::UserRequestStarted(kind~, prompt~) =>
      self.emit(Blocked(kind~, message=prompt))
    @posoco.TurnEvent::UserRequestFinished(..) => self.emit(Working)
    @posoco.TurnEvent::TurnCompleted => self.emit(Done)
    @posoco.TurnEvent::TurnFailed(reason) => self.emit(Error(message=reason))
    @posoco.TurnEvent::TurnCancelled => self.emit(Idle)
    _ => ()
  }
}

///|
pub impl @posoco.Lifecycle for RexReporter with fn on_shutdown(self) -> Unit {
  self.release()
}

///|
pub extend RexReporter with @posoco.Lifecycle::{on_compose, on_start}

///|
/// Inject the Rex block identity and orchestration guide into the system
/// prompt when running inside a Rex terminal block (`REX_BLOCK` present).
/// Mirrors the session-start context `rex skill setup` provides to Claude Code
/// and Codex without requiring a startup tool call.
pub impl @posoco.SystemPromptContributor for RexReporter with fn system_prompt(
  self : RexReporter,
) -> String {
  let server_attr = if self.server == "" {
    ""
  } else {
    " server=\"" + self.server + "\""
  }
  let lines : Array[String] = [
    "<rex-environment block=\"\{self.block}\"\{server_attr} cli=\"\{self.bin}\">",
    "You are running inside a Superlogical Rex terminal block (REX_BLOCK=\{self.block}).",
    "- Never close, restart, or send input to your own block (\{self.block}).",
    "- Inspect your current Rex session/window/block topology with `\{self.bin} whoami --json` or `\{self.bin} ls --json`, and read the full Rex automation guide on demand with `\{self.bin} skill show`.",
    "- When orchestrating neighboring terminal blocks or delegating parallel work to Cetas or other agents (Claude Code, Antigravity, Codex):",
    "  * Launch an interactive Cetas TUI in a split pane with an initial task: `\{self.bin} split --split right --focus=false --json -- cetas \"<task>\"` (or resume a session with `cetas --session <id> \"<task>\"`).",
    "  * Run a one-shot headless Cetas worker and wait for completion: `\{self.bin} run --split below --focus=false --wait --json -- cetas run --yolo -- \"<task>\"`.",
    "  * Send follow-up prompts to a running block atomically: `\{self.bin} send -b <target-block> --submit \"<follow-up>\"`.",
    "  * Check a block's live OSC 7501 program status (`idle`, `working`, `blocked`, `done`, `error`): `\{self.bin} block inspect <target-block> --json`.",
    "  * Read a block's screen output: `\{self.bin} capture -b <target-block> --trim --unwrap`.",
    "</rex-environment>",
  ]
  lines.join("\n")
}
