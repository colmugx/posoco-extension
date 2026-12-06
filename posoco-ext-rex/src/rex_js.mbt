///|
// JS backend: reads process.env and writes OSC 7501 sequences directly to
// process.stderr without spawning any child process.

extern "js" fn node_env_get(name : String) -> String =
  #| (name) => process.env[name] ?? ""

///|
extern "js" fn node_write_stderr(sequence : String) -> Unit =
  #| (sequence) => {
  #|   try {
  #|     if (typeof process !== "undefined" && process.stderr && typeof process.stderr.write === "function") {
  #|       process.stderr.write(sequence)
  #|     }
  #|   } catch (_) {}
  #| }

///|
fn rex_env(name : String) -> String? {
  let raw = node_env_get(name)
  if raw == "" {
    None
  } else {
    Some(raw)
  }
}

///|
fn rex_write_stderr(sequence : String) -> Unit {
  node_write_stderr(sequence)
}

///|
pub fn RexReporter::from_env(emit_osc7501~ : Bool = true) -> RexReporter? {
  match
    rex_gate(
      rex_env("REX_BLOCK"),
      rex_env("REX_SERVER"),
      rex_env("REX_BIN_PATH"),
    ) {
    Some(cfg) => Some(RexReporter::from_config(cfg, emit_osc7501~))
    None => None
  }
}

///|
pub fn RexReporter::detect(emit_osc7501~ : Bool = true) -> RexReporter? {
  let reporter = match RexReporter::from_env(emit_osc7501~) {
    Some(reporter) => reporter
    None => return None
  }
  reporter.emit(Idle)
  Some(reporter)
}
