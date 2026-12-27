///|
/// Native LayerFS v2 CLI adapter (`layerfs <family> <call> ... --caller <name> --json`).
/// Enforces `stdin=Empty` and `no_console_window=true` on every subprocess call so
/// Windows GUI hosts never flash console windows, and treats Exit Code 3 as
/// `outcome_unknown` requiring a state re-read before retrying.

///|
const LAYERFS_CLI_TIMEOUT_MS : Int32 = 15_000

///|
pub struct CliLayerFsBackend {
  timeout_ms : Int32
}

///|
pub fn CliLayerFsBackend::new(
  timeout_ms~ : Int32 = LAYERFS_CLI_TIMEOUT_MS,
) -> CliLayerFsBackend {
  { timeout_ms, }
}

///|
fn parse_json_object(raw : String) -> Map[String, Json]? {
  let trimmed = raw.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  match (@json.parse(trimmed) catch { _ => Json::null() }) {
    Json::Object(fields) => Some(fields)
    _ => None
  }
}

///|
fn json_str(
  fields : Map[String, Json],
  key : String,
  fallback : String,
) -> String {
  match fields.get(key) {
    Some(Json::String(s)) => s
    _ => fallback
  }
}

///|
fn json_bool(fields : Map[String, Json], key : String, fallback : Bool) -> Bool {
  match fields.get(key) {
    Some(Json::True) => true
    Some(Json::False) => false
    _ => fallback
  }
}

///|
fn json_int(
  fields : Map[String, Json],
  key : String,
  fallback : Int32,
) -> Int32 {
  match fields.get(key) {
    Some(Json::Number(n, ..)) => n.to_int()
    _ => fallback
  }
}

///|
fn parse_str_list(fields : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match fields.get(key) {
    Some(Json::Array(arr)) =>
      for item in arr {
        match item {
          Json::String(s) if !s.trim().is_empty() => out.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn parse_branch_status(raw : String) -> SwarmBranchStatus {
  match raw.trim().to_owned().to_lower() {
    "awaiting_review" | "review" => SwarmBranchStatus::AwaitingReview
    "delivered" | "published" => SwarmBranchStatus::Delivered
    "discarded" | "deleted" => SwarmBranchStatus::Discarded
    "uncertain" | "outcome_unknown" => SwarmBranchStatus::Uncertain
    _ => SwarmBranchStatus::Active
  }
}

///|
async fn CliLayerFsBackend::run_cli(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  family : String,
  call : String,
  args : Array[String],
  caller_override? : String,
) -> Result[LayerFsCliOutput, String] noraise {
  let argv = match
    build_layerfs_argv(config, family, call, args, caller_override?) {
    Ok(v) => v
    Err(err) => return Err(err)
  }
  let bin = if config.binary.trim().is_empty() {
    "layerfs"
  } else {
    config.binary.trim().to_owned()
  }
  let started = @async.now()
  let timeout_ms = if self.timeout_ms > 0 {
    self.timeout_ms
  } else {
    LAYERFS_CLI_TIMEOUT_MS
  }
  let res : Result[@process.ProcessResult?, Error] = Ok(
    @async.with_timeout_opt(timeout_ms, async fn() {
      @process.run(
        bin,
        argv,
        stdin=Empty,
        stdout=Collect,
        stderr=Collect,
        no_console_window=true,
      )
    }),
  ) catch {
    err => Err(err)
  }
  let duration_ms = @async.now() - started
  match res {
    Err(err) => Err("failed to spawn '\{bin}': " + err.to_string())
    Ok(None) =>
      Err("layerfs command '\{family} \{call}' timed out after \{timeout_ms}ms")
    Ok(Some(proc)) => {
      let stdout = proc.stdout_text() catch { _ => "" }
      let stderr = proc.stderr_text() catch { _ => "" }
      if proc.exit_code == EXIT_CODE_OUTCOME_UNKNOWN {
        return Err(
          "layerfs exit code 3 (outcome_unknown) on '\{family} \{call}': re-read state with status/list before retrying",
        )
      }
      Ok({ exit_code: proc.exit_code, stdout, stderr, duration_ms, })
    }
  }
}

///|
fn cli_error_detail(out : LayerFsCliOutput, fallback : String) -> String {
  let err = out.stderr.trim().to_owned()
  if !err.is_empty() {
    return err
  }
  let std = out.stdout.trim().to_owned()
  if !std.is_empty() {
    return std
  }
  fallback
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn doctor(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
) -> Result[LayerFsDoctorReport, String] {
  let out = match self.run_cli(config, "home", "doctor", []) {
    Ok(o) => o
    Err(err) =>
      return Ok({
        installed: false,
        version: "",
        machine_ready: false,
        store_ready: false,
        host_repo_clean: false,
        warnings: [err],
      })
  }
  let warnings : Array[String] = []
  let mut version = ""
  let mut machine_ready = out.exit_code == 0
  let mut store_ready = false
  let mut host_repo_clean = true
  match parse_json_object(out.stdout) {
    Some(fields) => {
      version = json_str(fields, "version", "")
      machine_ready = json_bool(fields, "machine_ready", out.exit_code == 0)
      store_ready = json_bool(fields, "store_ready", false)
      host_repo_clean = json_bool(fields, "host_repo_clean", true)
      for w in parse_str_list(fields, "warnings") {
        warnings.push(w)
      }
    }
    None =>
      if out.exit_code != 0 {
        warnings.push(cli_error_detail(out, "layerfs home doctor failed"))
      }
  }
  if !config.store.trim().is_empty() && machine_ready {
    match
      self.run_cli(config, "store", "doctor", [config.store.trim().to_owned()]) {
      Ok(s_out) =>
        match parse_json_object(s_out.stdout) {
          Some(sf) => {
            store_ready = json_bool(sf, "ready", s_out.exit_code == 0)
            for w in parse_str_list(sf, "warnings") {
              warnings.push(w)
            }
          }
          None => {
            store_ready = s_out.exit_code == 0
            if !store_ready {
              warnings.push(
                cli_error_detail(s_out, "layerfs store doctor failed"),
              )
            }
          }
        }
      Err(err) => {
        store_ready = false
        warnings.push(err)
      }
    }
  }
  Ok({
    installed: true,
    version,
    machine_ready,
    store_ready,
    host_repo_clean,
    warnings,
  })
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn workspace_snapshot(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
) -> Result[LayerFsWorkspaceSnapshot, String] {
  let args : Array[String] = []
  if !config.project.trim().is_empty() {
    args.push("--project")
    args.push(config.project.trim().to_owned())
  }
  let out = match self.run_cli(config, "workspace", "status", args) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs workspace status failed"))
  }
  let workspaces : Array[LayerFsWorkspaceEntry] = []
  let mut orphan_count = 0
  match parse_json_object(out.stdout) {
    Some(fields) => {
      orphan_count = json_int(fields, "orphan_count", 0)
      match fields.get("workspaces") {
        Some(Json::Array(arr)) =>
          for item in arr {
            match item {
              Json::Object(wf) =>
                workspaces.push({
                  branch: json_str(wf, "branch", ""),
                  workspace_path: json_str(wf, "workspace_path", ""),
                  caller: json_str(wf, "caller", ""),
                  mounted: json_bool(wf, "mounted", true),
                  dirty_files: json_int(wf, "dirty_files", 0),
                  head_commit: json_str(wf, "head_commit", ""),
                })
              _ => ()
            }
          }
        _ => ()
      }
    }
    None => ()
  }
  Ok({
    project: config.project,
    machine: config.machine,
    store: config.store,
    base_branch: config.base_branch,
    doctor: LayerFsDoctorReport::unknown(),
    workspaces,
    orphan_count,
  })
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn fork_branch(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  parent_branch : String,
  agent_id : String,
  role : String,
  caller : String,
) -> Result[SwarmBranchRecord, String] {
  let fork_args : Array[String] = []
  if !config.project.trim().is_empty() {
    fork_args.push(config.project.trim().to_owned())
  }
  fork_args.push(branch)
  fork_args.push(parent_branch)
  let fork_out = match
    self.run_cli(config, "branch", "fork", fork_args, caller_override=caller) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if fork_out.exit_code != 0 {
    return Err(cli_error_detail(fork_out, "layerfs branch fork failed"))
  }
  let mut workspace_path = ""
  let mut head_commit = ""
  match parse_json_object(fork_out.stdout) {
    Some(f) => {
      workspace_path = json_str(f, "workspace_path", "")
      head_commit = json_str(f, "head_commit", "")
    }
    None => ()
  }
  let mount_args : Array[String] = ["--branch", branch]
  if !config.machine.trim().is_empty() {
    mount_args.push("--sandbox")
    mount_args.push(config.machine.trim().to_owned())
  }
  if !config.project.trim().is_empty() {
    mount_args.push("--project")
    mount_args.push(config.project.trim().to_owned())
  }
  match
    self.run_cli(
      config,
      "workspace",
      "mount",
      mount_args,
      caller_override=caller,
    ) {
    Ok(m_out) if m_out.exit_code == 0 =>
      match parse_json_object(m_out.stdout) {
        Some(mf) => {
          let p = json_str(mf, "workspace_path", "")
          if !p.is_empty() {
            workspace_path = p
          }
        }
        None => ()
      }
    Ok(m_out) =>
      return Err(cli_error_detail(m_out, "layerfs workspace mount failed"))
    Err(err) => return Err(err)
  }
  Ok({
    branch,
    parent_branch,
    agent_id,
    role,
    workspace_path,
    caller,
    status: SwarmBranchStatus::Active,
    files_changed: 0,
    insertions: 0,
    deletions: 0,
    head_commit,
    summary: "",
  })
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn list_branches(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
) -> Result[Array[SwarmBranchRecord], String] {
  let args : Array[String] = []
  if !config.project.trim().is_empty() {
    args.push("--project")
    args.push(config.project.trim().to_owned())
  }
  let out = match self.run_cli(config, "branch", "list", args) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch list failed"))
  }
  let items : Array[SwarmBranchRecord] = []
  match parse_json_object(out.stdout) {
    Some(fields) =>
      match fields.get("branches") {
        Some(Json::Array(arr)) =>
          for item in arr {
            match item {
              Json::Object(bf) =>
                items.push({
                  branch: json_str(bf, "branch", ""),
                  parent_branch: json_str(
                    bf,
                    "parent_branch",
                    config.base_branch,
                  ),
                  agent_id: json_str(bf, "agent_id", ""),
                  role: json_str(bf, "role", ""),
                  workspace_path: json_str(bf, "workspace_path", ""),
                  caller: json_str(bf, "caller", ""),
                  status: parse_branch_status(json_str(bf, "status", "active")),
                  files_changed: json_int(bf, "files_changed", 0),
                  insertions: json_int(bf, "insertions", 0),
                  deletions: json_int(bf, "deletions", 0),
                  head_commit: json_str(bf, "head_commit", ""),
                  summary: json_str(bf, "summary", ""),
                })
              _ => ()
            }
          }
        _ => ()
      }
    None => ()
  }
  Ok(items)
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn commit_workspace(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  message : String,
  caller : String,
) -> Result[TurnCheckpoint, String] {
  let out = match
    self.run_cli(
      config,
      "workspace",
      "commit",
      ["--branch", branch, "-m", message],
      caller_override=caller,
    ) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs workspace commit failed"))
  }
  let commit_id = match parse_json_object(out.stdout) {
    Some(f) => json_str(f, "commit_id", json_str(f, "commit", ""))
    None => ""
  }
  Ok({
    turn_index: 0,
    branch,
    commit_id,
    label: message,
    created_at_ms: @async.now(),
  })
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn diff_branch(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  base_branch : String,
) -> Result[LayerFsBranchDiff, String] {
  let out = match
    self.run_cli(config, "branch", "diff", [branch, base_branch]) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch diff failed"))
  }
  match parse_json_object(out.stdout) {
    Some(f) =>
      Ok({
        branch,
        base_branch,
        files_changed: json_int(f, "files_changed", 0),
        insertions: json_int(f, "insertions", 0),
        deletions: json_int(f, "deletions", 0),
        patch_summary: json_str(f, "summary", out.stdout.trim().to_owned()),
        files: parse_str_list(f, "files"),
      })
    None =>
      Ok({
        branch,
        base_branch,
        files_changed: 0,
        insertions: 0,
        deletions: 0,
        patch_summary: out.stdout.trim().to_owned(),
        files: [],
      })
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn exec_in_workspace(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  program : String,
  args : Array[String],
  caller : String,
) -> Result[LayerFsCliOutput, String] {
  if is_force_flag_blocked(args) {
    return Err(
      "refusing '--force' / '-f' in layerfs workspace exec: safety policy forbids forced mutations",
    )
  }
  let argv : Array[String] = ["--branch", branch, "--", program]
  for a in args {
    argv.push(a)
  }
  self.run_cli(config, "workspace", "exec", argv, caller_override=caller)
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn deliver_branch(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  target_branch : String,
  caller : String,
) -> Result[String, String] {
  let args : Array[String] = [branch]
  if !target_branch.trim().is_empty() {
    args.push("--target")
    args.push(target_branch.trim().to_owned())
  }
  let out = match
    self.run_cli(config, "branch", "publish", args, caller_override=caller) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch publish failed"))
  }
  Ok("Published '\{branch}' -> '\{target_branch}'")
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn discard_branch(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  caller : String,
) -> Result[Unit, String] {
  ignore(
    self.run_cli(
      config,
      "workspace",
      "unmount",
      ["--branch", branch],
      caller_override=caller,
    ),
  )
  let out = match
    self.run_cli(config, "branch", "delete", [branch], caller_override=caller) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch delete failed"))
  }
  Ok(())
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn rewind_to_checkpoint(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  commit_id : String,
  caller : String,
) -> Result[Unit, String] {
  let out = match
    self.run_cli(
      config,
      "branch",
      "rewind",
      [branch, commit_id],
      caller_override=caller,
    ) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch rewind failed"))
  }
  Ok(())
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn unmount_workspace(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  caller : String,
) -> Result[Unit, String] {
  let out = match
    self.run_cli(
      config,
      "workspace",
      "unmount",
      ["--branch", branch],
      caller_override=caller,
    ) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs workspace unmount failed"))
  }
  Ok(())
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn cleanup_orphans(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  caller_prefix : String,
) -> Result[Int32, String] {
  let snap = match LayerFsBackend::workspace_snapshot(self, config) {
    Ok(s) => s
    Err(err) => return Err(err)
  }
  let mut cleaned = 0
  for ws in snap.workspaces {
    if !caller_prefix.is_empty() && ws.caller.has_prefix(caller_prefix) {
      match
        LayerFsBackend::unmount_workspace(self, config, ws.branch, ws.caller) {
        Ok(_) => cleaned += 1
        Err(_) => ()
      }
    }
  }
  Ok(cleaned)
}
