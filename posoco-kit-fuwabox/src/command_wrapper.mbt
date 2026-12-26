///|
/// Concrete `@bash.ShellCommandWrapper` implementations bridging Posoco's
/// `ShellTools` to `fuwabox-helper` in fail-closed mode.

///|
/// Wraps every `ShellCommandSpec` into a `fuwabox-helper` invocation governed
/// by a `WorkspacePolicy` and probed helper capabilities.
pub struct FuwaboxCommandWrapper {
  helper_exe : String
  probe : HelperProbeState
  workspace : @workspace.WorkspacePolicy
  tmp_dir : String
  network_allow_all : Bool
  env : Array[(String, String)]
  extra_hidden_paths : Array[String]
  broker_socket : String?
  allow_experimental : Bool
}

///|
pub fn FuwaboxCommandWrapper::new(
  helper_exe~ : String,
  probe~ : HelperProbeState,
  workspace~ : @workspace.WorkspacePolicy,
  tmp_dir~ : String = "/tmp",
  network_allow_all~ : Bool = false,
  env~ : Array[(String, String)] = [("PATH", "/usr/local/bin:/usr/bin:/bin")],
  extra_hidden_paths~ : Array[String] = [],
  broker_socket~ : String? = None,
  allow_experimental~ : Bool = false,
) -> FuwaboxCommandWrapper {
  {
    helper_exe,
    probe,
    workspace,
    tmp_dir,
    network_allow_all,
    env,
    extra_hidden_paths,
    broker_socket,
    allow_experimental,
  }
}

///|
pub impl @bash.ShellCommandWrapper for FuwaboxCommandWrapper with fn wrapper_name(
  _self : FuwaboxCommandWrapper,
) -> String {
  "fuwabox"
}

///|
pub impl @bash.ShellCommandWrapper for FuwaboxCommandWrapper with fn wrap_command(
  self : FuwaboxCommandWrapper,
  spec : @bash.ShellCommandSpec,
) -> Result[@bash.ShellCommandSpec, String] {
  let plan = match
    plan_from_workspace_policy(
      self.workspace,
      spec.program,
      spec.args,
      backend=self.probe.backend,
      cwd=spec.cwd,
      tmp_dir=self.tmp_dir,
      network_allow_all=self.network_allow_all,
      env=self.env,
      extra_hidden_paths=self.extra_hidden_paths,
      broker_socket=self.broker_socket,
    ) {
    Ok(p) => p
    Err(err) => return Err(err)
  }
  let (exe, argv) = match
    wrap_for_fuwabox_helper(
      self.helper_exe,
      self.probe,
      plan,
      allow_experimental=self.allow_experimental,
    ) {
    Ok(pair) => pair
    Err(err) => return Err(err)
  }
  // `fuwabox-helper` enters `plan.cwd` inside the sandbox itself; do not pass
  // an unvalidated host cwd to the outer spawner.
  Ok({ program: exe, args: argv, cwd: None, })
}

///|
pub extend FuwaboxCommandWrapper with @bash.ShellCommandWrapper::{
  wrapper_name,
  wrap_command,
}

///|
/// Always-rejecting `ShellCommandWrapper` used when a host requires sandboxed
/// command execution (fail-closed) but `fuwabox-helper` is missing or failed
/// its substrate probe.
pub struct FailClosedCommandWrapper {
  reason : String
}

///|
pub fn FailClosedCommandWrapper::new(
  reason : String,
) -> FailClosedCommandWrapper {
  { reason, }
}

///|
pub impl @bash.ShellCommandWrapper for FailClosedCommandWrapper with fn wrapper_name(
  _self : FailClosedCommandWrapper,
) -> String {
  "fuwabox-fail-closed"
}

///|
pub impl @bash.ShellCommandWrapper for FailClosedCommandWrapper with fn wrap_command(
  self : FailClosedCommandWrapper,
  _spec : @bash.ShellCommandSpec,
) -> Result[@bash.ShellCommandSpec, String] {
  Err("fail-closed: " + self.reason)
}

///|
pub extend FailClosedCommandWrapper with @bash.ShellCommandWrapper::{
  wrapper_name,
  wrap_command,
}

///|
/// Host-level policy for enabling Fuwabox command sandboxing.
/// - `Disabled`: do not wrap commands (legacy host execution).
/// - `Auto`: wrap commands when `fuwabox-helper --probe` reports `run_enabled=true`
///   (or `allow_experimental=true`); otherwise return `None`.
/// - `Required`: fail-closed — always return a wrapper; if `fuwabox-helper` is
///   missing or probe fails, return `FailClosedCommandWrapper`.
#derive(Debug, Eq)
pub(all) enum FuwaboxSandboxMode {
  Disabled
  Auto
  Required
}

///|
pub fn parse_sandbox_mode(raw : String?) -> FuwaboxSandboxMode {
  match raw {
    None => Auto
    Some(text) =>
      match text.trim().to_lower().to_owned() {
        "" | "auto" => Auto
        "required" | "enforce" | "strict" | "on" | "true" | "1" => Required
        "off" | "disabled" | "false" | "0" => Disabled
        _ => Required
      }
  }
}

///|
/// Resolve a `@bash.ShellCommandWrapper` for a host (`cetas`, `scena`) from
/// `WorkspacePolicy`, sandbox mode, and optional `helper_exe` path (falling
/// back to `FUWABOX_HELPER` env var, a bundled sibling `fuwabox-helper`, and
/// finally `"fuwabox-helper"` on PATH).
pub async fn resolve_fuwabox_wrapper(
  workspace~ : @workspace.WorkspacePolicy,
  mode~ : FuwaboxSandboxMode = Auto,
  helper_exe~ : String? = None,
  tmp_dir~ : String = "/tmp",
  network_allow_all~ : Bool = false,
  env~ : Array[(String, String)] = [("PATH", "/usr/local/bin:/usr/bin:/bin")],
  extra_hidden_paths~ : Array[String] = [],
  broker_socket~ : String? = None,
  allow_experimental~ : Bool = false,
) -> &@bash.ShellCommandWrapper? {
  if mode == Disabled {
    return None
  }
  let candidates : Array[String] = []
  match helper_exe {
    Some(p) if !p.trim().is_empty() => candidates.push(p.trim().to_owned())
    _ =>
      match @env.get_env_vars().get("FUWABOX_HELPER") {
        Some(p) if !p.trim().is_empty() => candidates.push(p.trim().to_owned())
        _ => {
          match discover_sibling_fuwabox_helper() {
            Some(sibling) => candidates.push(sibling)
            None => ()
          }
          candidates.push("fuwabox-helper")
        }
      }
  }
  let mut resolved_exe = candidates[candidates.length() - 1]
  let mut probe_result : Result[HelperProbeState, String] = Err(
    "fuwabox-helper not found",
  )
  for candidate in candidates {
    resolved_exe = candidate
    probe_result = probe_fuwabox_helper(candidate)
    if probe_result is Ok(_) {
      break
    }
  }
  match probe_result {
    Ok(probe) =>
      if probe.run_enabled || allow_experimental {
        Some(
          FuwaboxCommandWrapper::new(
            helper_exe=resolved_exe,
            probe~,
            workspace~,
            tmp_dir~,
            network_allow_all~,
            env~,
            extra_hidden_paths~,
            broker_socket~,
            allow_experimental~,
          )
          as &@bash.ShellCommandWrapper,
        )
      } else {
        match mode {
          Required =>
            Some(
              FailClosedCommandWrapper::new(
                "fuwabox-helper execution disabled (" + probe.reason + ")",
              )
              as &@bash.ShellCommandWrapper,
            )
          Auto | Disabled => None
        }
      }
    Err(err) =>
      match mode {
        Required =>
          Some(FailClosedCommandWrapper::new(err) as &@bash.ShellCommandWrapper)
        Auto | Disabled => None
      }
  }
}
