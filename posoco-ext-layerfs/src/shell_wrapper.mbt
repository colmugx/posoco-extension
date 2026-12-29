///|
/// `LayerFsShellWrapper` — Posoco `ShellCommandWrapper` adapter executing bash
/// commands inside a persistent session-scoped LayerFS Workspace mount (Sandbox
/// or `--host`), refreshing when the underlying Branch moved (e.g. after `file
/// write`/`edit`) and auto-committing workspace changes back to the Branch
/// after every command while preserving the command's exit code.

///|
pub struct LayerFsShellWrapper {
  config : LayerFsConfig
  workspace_root : String
  branch_ref : Ref[String]
  resolved_binary : String
}

///|
pub fn LayerFsShellWrapper::new(
  config : LayerFsConfig,
  workspace_root~ : String,
  branch_ref~ : Ref[String],
  resolved_binary~ : String = "",
) -> LayerFsShellWrapper {
  let bin = if resolved_binary.trim().is_empty() {
    if config.binary.trim().is_empty() {
      "layerfs"
    } else {
      config.binary.trim().to_owned()
    }
  } else {
    resolved_binary.trim().to_owned()
  }
  { config, workspace_root, branch_ref, resolved_binary: bin, }
}

///|
fn shell_quote_single(raw : String) -> String {
  if raw.is_empty() {
    return "''"
  }
  "'" + raw.replace_all(old="'", new="'\"'\"'") + "'"
}

///|
fn extract_inner_shell_command(spec : @bash.ShellCommandSpec) -> String {
  if (
      spec.program == "/bin/sh" ||
      spec.program == "sh" ||
      spec.program == "/bin/bash" ||
      spec.program == "bash"
    ) &&
    spec.args.length() == 2 &&
    spec.args[0] == "-c" {
    return spec.args[1]
  }
  let parts : Array[String] = [shell_quote_single(spec.program)]
  for a in spec.args {
    parts.push(shell_quote_single(a))
  }
  parts.join(" ")
}

///|
pub impl @bash.ShellCommandWrapper for LayerFsShellWrapper with fn wrapper_name(
  _self : LayerFsShellWrapper,
) -> String {
  "layerfs"
}

///|
pub impl @bash.ShellCommandWrapper for LayerFsShellWrapper with fn wrap_command(
  self : LayerFsShellWrapper,
  spec : @bash.ShellCommandSpec,
) -> Result[@bash.ShellCommandSpec, String] {
  let proj_ref = layerfs_project_ref(self.config)
  if proj_ref.is_empty() {
    return Err(
      "layerfs shell wrapper requires a bound project (<store>/<project>)",
    )
  }
  let branch = self.branch_ref.val.trim().to_owned()
  if branch.is_empty() {
    return Err("layerfs shell wrapper requires an active session branch")
  }
  let caller = self.config.caller.trim().to_owned()
  if caller.is_empty() {
    return Err("layerfs shell wrapper requires a non-empty caller")
  }
  let bin = shell_quote_single(self.resolved_binary)
  let q_proj = shell_quote_single(proj_ref)
  let q_branch = shell_quote_single(branch)
  let q_caller = shell_quote_single(caller)
  let inner_cmd = shell_quote_single(extract_inner_shell_command(spec))

  let sandbox = self.config.sandbox.trim().to_owned()
  let mount_target_flag = if sandbox.is_empty() {
    "--host"
  } else {
    "--sandbox " + shell_quote_single(sandbox)
  }
  let ws_prefix = if sandbox.is_empty() { "host" } else { sandbox }
  let ws_name_expr = q_branch
  let ws_expr = shell_quote_single(ws_prefix + ":" + branch)

  let cwd_flag = match spec.cwd {
    Some(c) if !c.trim().is_empty() =>
      match map_host_path_to_layerfs(self.workspace_root, c) {
        Some(vpath) if vpath != "/" =>
          " --cwd " + shell_quote_single(vpath[1:].to_owned())
        _ => ""
      }
    _ => ""
  }

  let bin_init = if self.resolved_binary == "layerfs" {
    "lfs_bin=layerfs; if ! command -v layerfs >/dev/null 2>&1; then for c in \"$HOME/.local/bin/layerfs\" /opt/homebrew/bin/layerfs /usr/local/bin/layerfs \"$HOME/.cargo/bin/layerfs\"; do if [ -x \"$c\" ]; then lfs_bin=\"$c\"; break; fi; done; fi"
  } else {
    "lfs_bin=" + bin
  }
  let mount_cmd = "\"$lfs_bin\" workspace mount " +
    q_proj +
    " " +
    q_branch +
    " " +
    mount_target_flag +
    " --name \"$ws_name\" --caller \"$lfs_caller\" >/dev/null || exit $?; "
  let script = bin_init +
    "; lfs_caller=" +
    q_caller +
    "; ws_name=" +
    ws_name_expr +
    "; ws_ref=" +
    ws_expr +
    "; st=\"$(\"$lfs_bin\" workspace status \"$ws_ref\" --caller \"$lfs_caller\" --json 2>/dev/null || true)\"; " +
    "if [ -z \"$st\" ] || printf '%s' \"$st\" | grep -q '\"error\"'; then " +
    mount_cmd +
    "elif printf '%s' \"$st\" | grep -Eq '\"branch_moved\"[[:space:]]*:[[:space:]]*true'; then " +
    "\"$lfs_bin\" workspace unmount \"$ws_ref\" --discard --caller \"$lfs_caller\" >/dev/null 2>&1 || true; " +
    mount_cmd +
    "fi; " +
    "rc=0; \"$lfs_bin\" workspace exec \"$ws_ref\" " +
    inner_cmd +
    cwd_flag +
    " --caller \"$lfs_caller\" || rc=$?; " +
    "ch=\"$(\"$lfs_bin\" workspace changes \"$ws_ref\" --caller \"$lfs_caller\" --json 2>/dev/null || true)\"; " +
    "if printf '%s' \"$ch\" | grep -q '\"path\"'; then " +
    "\"$lfs_bin\" workspace commit \"$ws_ref\" -m \"bash\" --caller \"$lfs_caller\" >/dev/null 2>&1 || true; " +
    "fi; " +
    "exit $rc"
  Ok(@bash.ShellCommandSpec::for_sh(script))
}
