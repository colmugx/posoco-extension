///|
// Wasm / wasm-gc fallback: compiles inert where terminal environment variables
// and direct tty stderr writes are not available.

#cfg(not(any(target="native", target="js")))
pub fn RexReporter::from_env(emit_osc7501~ : Bool = true) -> RexReporter? {
  ignore(emit_osc7501)
  None
}

///|
#cfg(not(any(target="native", target="js")))
pub fn RexReporter::detect(emit_osc7501~ : Bool = true) -> RexReporter? {
  ignore(emit_osc7501)
  None
}

///|
#cfg(not(any(target="native", target="js")))
fn rex_write_stderr(_sequence : String) -> Unit {
  ()
}
