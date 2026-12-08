///|
// Native backend: reads REX_BLOCK / REX_SERVER / REX_BIN_PATH from @env
// and writes OSC 7501 sequences directly to stderr (fd 2) without spawning
// any subprocess.

#borrow(buf)
extern "C" fn ffi_write_stderr(buf : Bytes, len : Int32) -> Int32 = "rex_ffi_write_stderr"

///|
fn rex_write_stderr(sequence : String) -> Unit {
  let bytes = @utf8.encode(sequence)
  ignore(
    ffi_write_stderr(
      bytes,
      bytes.length().reinterpret_as_uint().reinterpret_as_int(),
    ),
  )
}

///|
/// Construct from the Rex environment without emitting an initial status
/// sequence; used by exit paths that must clear status after a startup fault.
pub fn RexReporter::from_env(emit_osc7501~ : Bool = true) -> RexReporter? {
  match
    rex_gate(
      @env.get_env_var("REX_BLOCK"),
      @env.get_env_var("REX_SERVER"),
      @env.get_env_var("REX_BIN_PATH"),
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
