///|
/// Incremental command-wrapping seam for `posoco-ext-bash`.
/// Allows hosts (`cetas`, `scena`) to wrap shell execution through `Fuwabox`
/// (`fuwabox-helper`) or a remote `Fuwapod` target while keeping existing
/// `ShellTools` cancellation (`EffectId`, `SIGTERM -> grace -> SIGKILL`,
/// `shell_child_settle`) completely intact.

///|
#derive(Debug, Eq)
pub(all) struct ShellCommandSpec {
  program : String
  args : Array[String]
  cwd : String?
}

///|
pub fn ShellCommandSpec::for_sh(
  command : String,
  cwd~ : String? = None,
) -> ShellCommandSpec {
  { program: "/bin/sh", args: ["-c", command], cwd, }
}

///|
/// Optional host-supplied wrapper transforming a raw shell invocation into a
/// sandboxed executable invocation (e.g. `fuwabox-helper --run --plan-json ...`).
/// Returning `Err(reason)` aborts execution fail-closed before spawning.
pub(open) trait ShellCommandWrapper {
  fn wrapper_name(Self) -> String
  fn wrap_command(Self, spec : ShellCommandSpec) -> Result[
    ShellCommandSpec,
    String,
  ]
}

///|
/// Default identity wrapper preserving direct host execution.
pub struct PassthroughCommandWrapper {}

///|
pub fn PassthroughCommandWrapper::new() -> PassthroughCommandWrapper {
  PassthroughCommandWrapper::{ }
}

///|
pub impl ShellCommandWrapper for PassthroughCommandWrapper with fn wrapper_name(
  _self : PassthroughCommandWrapper,
) -> String {
  "passthrough"
}

///|
pub impl ShellCommandWrapper for PassthroughCommandWrapper with fn wrap_command(
  _self : PassthroughCommandWrapper,
  spec : ShellCommandSpec,
) -> Result[ShellCommandSpec, String] {
  Ok(spec)
}

///|
/// Helper that applies an optional `ShellCommandWrapper` fail-closed.
pub fn resolve_wrapped_shell_command(
  spec : ShellCommandSpec,
  wrapper : &ShellCommandWrapper?,
) -> Result[ShellCommandSpec, String] {
  match wrapper {
    None => Ok(spec)
    Some(w) => w.wrap_command(spec)
  }
}
