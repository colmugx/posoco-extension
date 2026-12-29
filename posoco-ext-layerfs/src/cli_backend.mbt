///|
/// Native LayerFS v2.0.1 CLI adapter (`layerfs <family> <call> ... --caller <name> --json`).
/// Enforces `stdin=Empty` and `no_console_window=true` on every subprocess call so
/// Windows GUI hosts never flash console windows, auto-detects common user install
/// paths when no explicit binary path is configured, and treats Exit Code 3 as
/// `outcome_unknown` requiring a state re-read before retrying.

///|
const LAYERFS_CLI_TIMEOUT_MS : Int32 = 15_000

///|
const LAYERFS_VERSION_TIMEOUT_MS : Int32 = 5_000

///|
const LAYERFS_STORE_CREATE_TIMEOUT_MS : Int32 = 30_000

///|
const LAYERFS_SANDBOX_CREATE_TIMEOUT_MS : Int32 = 60_000

///|
const LAYERFS_MACHINE_START_TIMEOUT_MS : Int32 = 60_000

///|
const LAYERFS_PROJECT_IO_TIMEOUT_MS : Int32 = 300_000

///|
let layerfs_tmp_seq : Ref[Int32] = { val: 0, }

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
fn push_unique_candidate(out : Array[String], cand : String) -> Unit {
  let clean = cand.trim().to_owned()
  if clean.is_empty() {
    return
  }
  for existing in out {
    if existing == clean {
      return
    }
  }
  out.push(clean)
}

///|
/// Return ordered candidate binary paths to probe for `layerfs`.
/// When `configured` is an explicit non-default path (anything other than `""`
/// or `"layerfs"`), only that path is checked.
pub fn CliLayerFsBackend::candidate_binaries(
  configured : String,
) -> Array[String] {
  let clean = configured.trim().to_owned()
  if !clean.is_empty() && clean != "layerfs" {
    return [clean]
  }
  let out : Array[String] = []
  push_unique_candidate(out, "layerfs")
  match @env.get_env_vars().get("HOME") {
    Some(home) if !home.trim().is_empty() =>
      push_unique_candidate(out, home.trim().to_owned() + "/.local/bin/layerfs")
    _ => ()
  }
  push_unique_candidate(out, "/opt/homebrew/bin/layerfs")
  push_unique_candidate(out, "/usr/local/bin/layerfs")
  match @env.get_env_vars().get("HOME") {
    Some(home) if !home.trim().is_empty() =>
      push_unique_candidate(out, home.trim().to_owned() + "/.cargo/bin/layerfs")
    _ => ()
  }
  out
}

///|
fn parse_layerfs_version(stdout : String) -> String {
  let trimmed = stdout.trim().to_owned()
  if trimmed.has_prefix("layerfs ") {
    trimmed[8:].to_owned().trim().to_owned()
  } else {
    trimmed
  }
}

///|
async fn CliLayerFsBackend::resolve_binary(
  _self : CliLayerFsBackend,
  configured : String,
) -> Result[(String, String), String] noraise {
  let candidates = CliLayerFsBackend::candidate_binaries(configured)
  let mut last_err = ""
  for cand in candidates {
    let res : Result[@process.ProcessResult?, Error] = Ok(
      @async.with_timeout_opt(LAYERFS_VERSION_TIMEOUT_MS, async fn() {
        @process.run(
          cand,
          ["--version"],
          stdin=Empty,
          stdout=Collect,
          stderr=Collect,
          no_console_window=true,
        )
      }),
    ) catch {
      err => Err(err)
    }
    match res {
      Ok(Some(proc)) if proc.exit_code == 0 => {
        let stdout = proc.stdout_text() catch { _ => "" }
        return Ok((cand, parse_layerfs_version(stdout)))
      }
      Ok(Some(proc)) => {
        let stderr = proc.stderr_text() catch { _ => "" }
        last_err = if stderr.trim().is_empty() {
          "'\{cand} --version' exited with code \{proc.exit_code}"
        } else {
          stderr.trim().to_owned()
        }
      }
      Ok(None) =>
        last_err = "'\{cand} --version' timed out after \{LAYERFS_VERSION_TIMEOUT_MS}ms"
      Err(err) => last_err = "failed to spawn '\{cand}': " + err.to_string()
    }
  }
  if last_err.is_empty() {
    Err("layerfs CLI not found")
  } else {
    Err(last_err)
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
  timeout_override_ms? : Int32,
  binary_override? : String,
) -> Result[LayerFsCliOutput, String] noraise {
  let argv = match
    build_layerfs_argv(config, family, call, args, caller_override?) {
    Ok(v) => v
    Err(err) => return Err(err)
  }
  let bin = match binary_override {
    Some(b) if !b.trim().is_empty() => b.trim().to_owned()
    _ => {
      let raw = config.binary.trim().to_owned()
      if !raw.is_empty() && raw != "layerfs" {
        raw
      } else {
        match self.resolve_binary(raw) {
          Ok((resolved, _)) => resolved
          Err(err) => return Err(err)
        }
      }
    }
  }
  let started = @async.now()
  let timeout_ms = match timeout_override_ms {
    Some(ms) if ms > 0 => ms
    _ =>
      if self.timeout_ms > 0 {
        self.timeout_ms
      } else {
        LAYERFS_CLI_TIMEOUT_MS
      }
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
fn looks_like_uninitialized_home(raw : String) -> Bool {
  let lower = raw.to_lower()
  lower.contains("home init") ||
  lower.contains("not initialized") ||
  lower.contains("no such home") ||
  lower.contains("layerfs.json")
}

///|
fn parse_machines_array(
  fields : Map[String, Json],
  key : String,
) -> Array[LayerFsMachineInfo] {
  let out : Array[LayerFsMachineInfo] = []
  match fields.get(key) {
    Some(Json::Array(arr)) =>
      for item in arr {
        match item {
          Json::Object(mf) => {
            let name = json_str(mf, "machine", json_str(mf, "name", ""))
            if name.trim().is_empty() {
              continue
            }
            let platform = json_str(mf, "platform", "")
            let state = json_str(mf, "state", "ready")
            let status = json_str(
              mf,
              "status",
              if state == "ready" {
                "ok"
              } else {
                state
              },
            )
            let message = json_str(mf, "message", "")
            out.push({ name, platform, state, status, message, })
          }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn parse_stores_array(fields : Map[String, Json]) -> Array[LayerFsStoreInfo] {
  let out : Array[LayerFsStoreInfo] = []
  match fields.get("items") {
    Some(Json::Array(arr)) =>
      for item in arr {
        match item {
          Json::Object(sf) => {
            let name = json_str(sf, "store", json_str(sf, "name", ""))
            if name.trim().is_empty() {
              continue
            }
            out.push({
              name,
              engine: json_str(sf, "engine", ""),
              machine: json_str(sf, "machine", ""),
            })
          }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn parse_sandboxes_array(
  fields : Map[String, Json],
) -> Array[LayerFsSandboxInfo] {
  let out : Array[LayerFsSandboxInfo] = []
  match fields.get("items") {
    Some(Json::Array(arr)) =>
      for item in arr {
        match item {
          Json::Object(sf) => {
            let name = json_str(sf, "sandbox", json_str(sf, "name", ""))
            if name.trim().is_empty() {
              continue
            }
            out.push({
              name,
              machine: json_str(sf, "machine", ""),
              state: json_str(sf, "state", ""),
              platform: json_str(sf, "platform", ""),
            })
          }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn parse_projects_array(
  fields : Map[String, Json],
) -> Array[LayerFsProjectInfo] {
  let out : Array[LayerFsProjectInfo] = []
  match fields.get("items") {
    Some(Json::Array(arr)) =>
      for item in arr {
        match item {
          Json::Object(pf) => {
            let name = json_str(pf, "project", json_str(pf, "name", ""))
            if name.trim().is_empty() {
              continue
            }
            let store = match pf.get("store") {
              Some(Json::String(s)) if !s.trim().is_empty() => s
              _ =>
                match name.find("/") {
                  Some(idx) => name[:idx].to_owned()
                  None => ""
                }
            }
            out.push({
              name,
              store,
              head_commit: json_str(pf, "head", json_str(pf, "commit", "")),
            })
          }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn shell_quote_posix(raw : String) -> String {
  if raw.is_empty() {
    return "''"
  }
  let mut simple = true
  for ch in raw {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '-' ||
      ch == '_' ||
      ch == '.' ||
      ch == '/' ||
      ch == ':' ||
      ch == '=' ||
      ch == '@' ||
      ch == '+'
    if !ok {
      simple = false
      break
    }
  }
  if simple {
    return raw
  }
  "'" + raw.replace_all(old="'", new="'\"'\"'") + "'"
}

///|
fn build_exec_command_line(program : String, args : Array[String]) -> String {
  let parts : Array[String] = [shell_quote_posix(program)]
  for a in args {
    parts.push(shell_quote_posix(a))
  }
  parts.join(" ")
}

///|

///|
fn looks_like_not_found(raw : String) -> Bool {
  let lower = raw.to_lower()
  lower.contains("notfound") ||
  lower.contains("not found") ||
  lower.contains("does not exist") ||
  lower.contains("no such")
}

///|
/// Distinguish a missing file/path inside a valid branch from a missing
/// branch, project, or store. Missing container errors must NOT be flattened
/// to `Ok(None)` in `file_stat`, or `read`/`glob`/`grep` misreport files as absent.
fn looks_like_path_not_found(raw : String) -> Bool {
  let lower = raw.to_lower()
  if lower.contains("no branch") ||
    lower.contains("no project") ||
    lower.contains("no store") ||
    (
      lower.contains("branch ") &&
      (lower.contains("does not exist") || lower.contains("not found"))
    ) ||
    (
      lower.contains("project ") &&
      (lower.contains("does not exist") || lower.contains("not found"))
    ) ||
    (
      lower.contains("store ") &&
      (lower.contains("does not exist") || lower.contains("not found"))
    ) {
    return false
  }
  looks_like_not_found(raw)
}

///|
/// Warn when the selected Store lives on a non-host Machine (e.g. apple-container
/// or docker VM) while no Sandbox is configured (`--host` mode), since LayerFS
/// refuses `--host` Workspace mounts against remote-machine Stores.
fn check_store_sandbox_compatibility(
  machines : Array[LayerFsMachineInfo],
  stores : Array[LayerFsStoreInfo],
  store_name : String,
  sandbox_name : String,
) -> String? {
  let clean_store = store_name.trim().to_owned()
  let clean_sandbox = sandbox_name.trim().to_owned()
  if clean_store.is_empty() || !clean_sandbox.is_empty() {
    return None
  }
  let mut store_machine = ""
  for st in stores {
    if st.name == clean_store {
      store_machine = st.machine.trim().to_owned()
      break
    }
  }
  if store_machine.is_empty() {
    return None
  }
  let mut host_hint = "<host-machine>"
  for m in machines {
    if m.platform.to_lower() == "host" && !m.name.trim().is_empty() {
      host_hint = m.name.trim().to_owned()
      break
    }
  }
  for m in machines {
    if m.name == store_machine {
      let plat = m.platform.trim().to_owned()
      if !plat.is_empty() && plat.to_lower() != "host" {
        return Some(
          "Store '\{clean_store}' is on machine '\{store_machine}' (\{plat}), which requires a Sandbox for Workspace mounts. Create/select a Sandbox on '\{store_machine}', or move the store to host: `layerfs store move \{clean_store} \{host_hint}`.",
        )
      }
      break
    }
  }
  None
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn branch_head(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
) -> Result[String, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs branch get requires a project (<store>/<project>)")
  }
  let out = match self.run_cli(config, "branch", "get", [proj_ref, branch]) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch get failed"))
  }
  match parse_json_object(out.stdout) {
    Some(fields) => {
      let c = json_str(fields, "commit", "")
      if c.is_empty() {
        Err("layerfs branch get returned no commit id")
      } else {
        Ok(c)
      }
    }
    None => Err("layerfs branch get returned invalid JSON")
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn fork_branch_at(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  commit_id : String,
  caller : String,
) -> Result[String, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs branch fork requires a project (<store>/<project>)")
  }
  let args : Array[String] = [proj_ref, branch]
  if !commit_id.trim().is_empty() {
    args.push("--at")
    args.push(commit_id.trim().to_owned())
  }
  let out = match
    self.run_cli(config, "branch", "fork", args, caller_override=caller) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch fork failed"))
  }
  match parse_json_object(out.stdout) {
    Some(fields) => Ok(json_str(fields, "commit", commit_id))
    None => Ok(commit_id)
  }
}

///|
fn looks_like_special_file_refusal(detail : String) -> Bool {
  let lower = detail.to_lower()
  lower.contains("a socket, fifo or device file") ||
  lower.contains("init takes regular files, directories and symbolic links")
}

///|
fn strip_trailing_slashes(path : String) -> String {
  let mut out = path.trim().to_owned()
  while out.length() > 1 && out.has_suffix("/") {
    out = out[:out.length() - 1].to_owned()
  }
  out
}

///|
async fn cleanup_staging_dir(staging_dir : String) -> Unit noraise {
  if staging_dir.trim().is_empty() {
    return
  }
  let _ = @process.run(
    "rm",
    ["-rf", staging_dir],
    stdin=Empty,
    stdout=Collect,
    stderr=Collect,
    no_console_window=true,
  ) catch {
    _ => return
  }
}

///|
async fn stage_folder_without_special_files(
  source_dir : String,
  timeout_ms : Int32,
) -> Result[String, String] noraise {
  let src_base = strip_trailing_slashes(source_dir)
  if src_base.is_empty() {
    return Err("source folder path is empty")
  }
  layerfs_tmp_seq.val += 1
  let staging_dir = "/tmp/posoco_lfs_init_\{@async.now()}_\{layerfs_tmp_seq.val}"
  @fs.mkdir(staging_dir, permission=0o755) catch {
    err => return Err("failed to create staging dir: " + err.to_string())
  }
  let res : Result[@process.ProcessResult?, Error] = Ok(
    @async.with_timeout_opt(timeout_ms, async fn() {
      @process.run(
        "rsync",
        ["-rlpt", "--link-dest=" + src_base, src_base + "/", staging_dir + "/"],
        stdin=Empty,
        stdout=Collect,
        stderr=Collect,
        no_console_window=true,
      )
    }),
  ) catch {
    err => Err(err)
  }
  match res {
    Ok(Some(proc)) if proc.exit_code == 0 => Ok(staging_dir)
    Ok(Some(proc)) => {
      let stderr = proc.stderr_text() catch { _ => "" }
      let stdout = proc.stdout_text() catch { _ => "" }
      cleanup_staging_dir(staging_dir)
      let detail = if !stderr.trim().is_empty() {
        stderr.trim().to_owned()
      } else if !stdout.trim().is_empty() {
        stdout.trim().to_owned()
      } else {
        "rsync exited with code \{proc.exit_code}"
      }
      Err(detail)
    }
    Ok(None) => {
      cleanup_staging_dir(staging_dir)
      Err("rsync timed out after \{timeout_ms}ms")
    }
    Err(err) => {
      cleanup_staging_dir(staging_dir)
      Err("failed to spawn 'rsync': " + err.to_string())
    }
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn init_project(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  project_ref : String,
  folder : String,
) -> Result[String, String] {
  let clean_ref = project_ref.trim().to_owned()
  let clean_dir = folder.trim().to_owned()
  if clean_ref.is_empty() || !clean_ref.contains("/") {
    return Err("project init requires '<store>/<project>'")
  }
  if clean_dir.is_empty() {
    return Err("project init requires an absolute folder path")
  }
  match
    self.run_cli(
      config,
      "project",
      "init",
      [clean_ref, clean_dir],
      timeout_override_ms=LAYERFS_PROJECT_IO_TIMEOUT_MS,
    ) {
    Ok(out) if out.exit_code == 0 =>
      match parse_json_object(out.stdout) {
        Some(f) => Ok(json_str(f, "commit", ""))
        None => Ok("")
      }
    Ok(out) => {
      let detail = cli_error_detail(out, "layerfs project init failed")
      if !looks_like_special_file_refusal(detail) {
        return Err(detail)
      }
      let staging_dir = match
        stage_folder_without_special_files(
          clean_dir,
          LAYERFS_PROJECT_IO_TIMEOUT_MS,
        ) {
        Ok(dir) => dir
        Err(stage_err) =>
          return Err(
            "\{detail} (automatic staging without special files also failed: \{stage_err})",
          )
      }
      let staged_res = match
        self.run_cli(
          config,
          "project",
          "init",
          [clean_ref, staging_dir],
          timeout_override_ms=LAYERFS_PROJECT_IO_TIMEOUT_MS,
        ) {
        Ok(staged_out) if staged_out.exit_code == 0 =>
          match parse_json_object(staged_out.stdout) {
            Some(f) => Ok(json_str(f, "commit", ""))
            None => Ok("")
          }
        Ok(staged_out) =>
          Err(cli_error_detail(staged_out, "layerfs project init failed"))
        Err(err) => Err(err)
      }
      cleanup_staging_dir(staging_dir)
      staged_res
    }
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn export_project(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  project_ref : String,
  branch : String,
  destination : String,
) -> Result[String, String] {
  LayerFsBackend::export_project_at(
    self, config, project_ref, branch, "", "", destination,
  )
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn export_project_at(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  project_ref : String,
  branch : String,
  commit_id : String,
  vpath : String,
  destination : String,
) -> Result[String, String] {
  let clean_ref = project_ref.trim().to_owned()
  let clean_dest = destination.trim().to_owned()
  if clean_ref.is_empty() {
    return Err("project export requires '<store>/<project>'")
  }
  if clean_dest.is_empty() {
    return Err("project export requires a destination folder")
  }
  let args : Array[String] = [clean_ref, clean_dest]
  if !branch.trim().is_empty() {
    args.push("--branch")
    args.push(branch.trim().to_owned())
  }
  if !commit_id.trim().is_empty() {
    args.push("--at")
    args.push(commit_id.trim().to_owned())
  }
  if !vpath.trim().is_empty() && vpath.trim() != "/" {
    args.push("--path")
    args.push(vpath.trim().to_owned())
  }
  match
    self.run_cli(
      config,
      "project",
      "export",
      args,
      timeout_override_ms=LAYERFS_PROJECT_IO_TIMEOUT_MS,
    ) {
    Ok(out) if out.exit_code == 0 => Ok(clean_dest)
    Ok(out) => Err(cli_error_detail(out, "layerfs project export failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn file_stat(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[LayerFsFileStat?, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs file stat requires a project (<store>/<project>)")
  }
  let out = match
    self.run_cli(config, "file", "stat", [proj_ref, branch, vpath]) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    let detail = cli_error_detail(out, "layerfs file stat failed")
    if looks_like_path_not_found(detail) {
      return Ok(None)
    }
    return Err(detail)
  }
  match parse_json_object(out.stdout) {
    Some(fields) => {
      let size = match fields.get("size") {
        Some(Json::Number(n, ..)) => n.to_int64()
        _ => 0L
      }
      Ok(
        Some({
          kind: json_str(fields, "type", json_str(fields, "kind", "file")),
          size,
          mode: json_str(fields, "mode", ""),
        }),
      )
    }
    None => Err("layerfs file stat returned invalid JSON")
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn file_read(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[String, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs file read requires a project (<store>/<project>)")
  }
  let buf = StringBuilder()
  let mut line = 1
  let mut pinned_commit = ""
  for _page in 0..<256 {
    let args : Array[String] = [
      proj_ref,
      branch,
      vpath,
      "--line",
      line.to_string(),
    ]
    if !pinned_commit.is_empty() {
      args.push("--at")
      args.push(pinned_commit)
    }
    let out = match self.run_cli(config, "file", "read", args) {
      Ok(o) => o
      Err(err) => return Err(err)
    }
    if out.exit_code != 0 {
      return Err(cli_error_detail(out, "layerfs file read failed"))
    }
    match parse_json_object(out.stdout) {
      Some(fields) => {
        if json_bool(fields, "binary", false) {
          return Err("binary file cannot be decoded as text: " + vpath)
        }
        if pinned_commit.is_empty() {
          pinned_commit = json_str(fields, "commit", "")
        }
        buf.write_string(json_str(fields, "text", ""))
        match fields.get("next_line") {
          Some(Json::Number(n, ..)) => {
            let next = n.to_int()
            if next <= line {
              break
            }
            line = next
          }
          _ => break
        }
      }
      None => return Err("layerfs file read returned invalid JSON")
    }
  }
  Ok(buf.to_string())
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn file_write(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  vpath : String,
  content : String,
  message : String,
) -> Result[String, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs file write requires a project (<store>/<project>)")
  }
  layerfs_tmp_seq.val += 1
  let tmp = "/tmp/scena_lfs_w_\{@async.now()}_\{layerfs_tmp_seq.val}.tmp"
  @fs.write_text(tmp, content, create_mode=CreateOrTruncate, permission=0o600) catch {
    err =>
      return Err(
        "failed to stage temp file for layerfs write: " + err.to_string(),
      )
  }
  let res = self.run_cli(config, "file", "write", [
    proj_ref, branch, vpath, "--from", tmp, "-m", message,
  ])
  @fs.remove(tmp) catch {
    _ => ()
  }
  match res {
    Ok(out) if out.exit_code == 0 =>
      match parse_json_object(out.stdout) {
        Some(f) => Ok(json_str(f, "commit", ""))
        None => Ok("")
      }
    Ok(out) => Err(cli_error_detail(out, "layerfs file write failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn file_list(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[Array[LayerFsDirEntry], String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs file list requires a project (<store>/<project>)")
  }
  let out_items : Array[LayerFsDirEntry] = []
  let mut cursor = ""
  for _page in 0..<64 {
    let args : Array[String] = [proj_ref, branch, vpath, "--limit", "1000"]
    if !cursor.is_empty() {
      args.push("--cursor")
      args.push(cursor)
    }
    let out = match self.run_cli(config, "file", "list", args) {
      Ok(o) => o
      Err(err) => return Err(err)
    }
    if out.exit_code != 0 {
      return Err(cli_error_detail(out, "layerfs file list failed"))
    }
    match parse_json_object(out.stdout) {
      Some(fields) => {
        match fields.get("items") {
          Some(Json::Array(arr)) =>
            for item in arr {
              match item {
                Json::Object(ef) => {
                  let raw_name = json_str(ef, "name", json_str(ef, "path", ""))
                  let name = match raw_name.rev_find("/") {
                    Some(idx) => raw_name[idx + 1:].to_owned()
                    None => raw_name
                  }
                  if name.is_empty() {
                    continue
                  }
                  out_items.push({
                    name,
                    kind: json_str(ef, "type", json_str(ef, "kind", "file")),
                  })
                }
                _ => ()
              }
            }
          _ => ()
        }
        let next_cursor = json_str(fields, "next_cursor", "")
        if next_cursor.is_empty() {
          break
        }
        cursor = next_cursor
      }
      None => return Err("layerfs file list returned invalid JSON")
    }
  }
  Ok(out_items)
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn file_rm(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[Unit, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs file rm requires a project (<store>/<project>)")
  }
  match
    self.run_cli(config, "file", "rm", [
      proj_ref,
      branch,
      vpath,
      "--recursive",
      "-m",
      "rm " + vpath,
    ]) {
    Ok(out) if out.exit_code == 0 => Ok(())
    Ok(out) => Err(cli_error_detail(out, "layerfs file rm failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn file_mv(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  from_vpath : String,
  to_vpath : String,
) -> Result[Unit, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs file mv requires a project (<store>/<project>)")
  }
  match
    self.run_cli(config, "file", "mv", [
      proj_ref,
      branch,
      from_vpath,
      to_vpath,
      "-m",
      "mv " + from_vpath,
    ]) {
    Ok(out) if out.exit_code == 0 => Ok(())
    Ok(out) => Err(cli_error_detail(out, "layerfs file mv failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn file_mkdir(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  vpath : String,
) -> Result[Unit, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs file mkdir requires a project (<store>/<project>)")
  }
  match
    self.run_cli(config, "file", "mkdir", [
      proj_ref,
      branch,
      vpath,
      "-m",
      "mkdir " + vpath,
    ]) {
    Ok(out) if out.exit_code == 0 => Ok(())
    Ok(out) => Err(cli_error_detail(out, "layerfs file mkdir failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn discover(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
) -> Result[LayerFsDiscoveryReport, String] {
  let (resolved_binary, version) = match self.resolve_binary(config.binary) {
    Ok(pair) => pair
    Err(err) =>
      return Ok({ ..LayerFsDiscoveryReport::empty(), warnings: [err], })
  }
  let warnings : Array[String] = []
  let mut home_initialized = true
  let mut machines : Array[LayerFsMachineInfo] = []
  match
    self.run_cli(
      config,
      "home",
      "doctor",
      ["--detail"],
      binary_override=resolved_binary,
    ) {
    Ok(out) =>
      match parse_json_object(out.stdout) {
        Some(fields) => {
          machines = parse_machines_array(fields, "machines")
          let err_text = json_str(fields, "message", "") + " " + out.stderr
          if json_str(fields, "error", "") != "" &&
            looks_like_uninitialized_home(err_text) {
            home_initialized = false
          }
          if out.exit_code != 0 && machines.is_empty() {
            let detail = cli_error_detail(out, "layerfs home doctor failed")
            if looks_like_uninitialized_home(detail) {
              home_initialized = false
            } else {
              warnings.push(detail)
            }
          }
        }
        None => {
          let detail = cli_error_detail(out, "layerfs home doctor failed")
          if out.exit_code != 0 {
            if looks_like_uninitialized_home(detail) {
              home_initialized = false
            } else {
              warnings.push(detail)
            }
          }
        }
      }
    Err(err) => warnings.push(err)
  }
  if home_initialized && machines.is_empty() {
    match
      self.run_cli(
        config,
        "machine",
        "list",
        ["--with", "live"],
        binary_override=resolved_binary,
      ) {
      Ok(m_out) if m_out.exit_code == 0 =>
        match parse_json_object(m_out.stdout) {
          Some(fields) => machines = parse_machines_array(fields, "items")
          None => ()
        }
      Ok(m_out) => {
        let detail = cli_error_detail(m_out, "layerfs machine list failed")
        if looks_like_uninitialized_home(detail) {
          home_initialized = false
        } else {
          warnings.push(detail)
        }
      }
      Err(err) => warnings.push(err)
    }
  }
  let mut stores : Array[LayerFsStoreInfo] = []
  let mut sandboxes : Array[LayerFsSandboxInfo] = []
  let mut projects : Array[LayerFsProjectInfo] = []
  if home_initialized {
    match
      self.run_cli(config, "store", "list", [], binary_override=resolved_binary) {
      Ok(s_out) if s_out.exit_code == 0 =>
        match parse_json_object(s_out.stdout) {
          Some(fields) => stores = parse_stores_array(fields)
          None => ()
        }
      Ok(s_out) =>
        warnings.push(cli_error_detail(s_out, "layerfs store list failed"))
      Err(err) => warnings.push(err)
    }
    match
      self.run_cli(
        config,
        "sandbox",
        "list",
        [],
        binary_override=resolved_binary,
      ) {
      Ok(sb_out) if sb_out.exit_code == 0 =>
        match parse_json_object(sb_out.stdout) {
          Some(fields) => sandboxes = parse_sandboxes_array(fields)
          None => ()
        }
      Ok(sb_out) =>
        warnings.push(cli_error_detail(sb_out, "layerfs sandbox list failed"))
      Err(err) => warnings.push(err)
    }
    match
      self.run_cli(
        config,
        "project",
        "list",
        [],
        binary_override=resolved_binary,
      ) {
      Ok(p_out) if p_out.exit_code == 0 =>
        match parse_json_object(p_out.stdout) {
          Some(fields) => projects = parse_projects_array(fields)
          None => ()
        }
      Ok(p_out) =>
        warnings.push(cli_error_detail(p_out, "layerfs project list failed"))
      Err(err) => warnings.push(err)
    }
  }
  Ok({
    installed: true,
    resolved_binary,
    version,
    home_initialized,
    machines,
    stores,
    sandboxes,
    projects,
    warnings,
  })
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn create_store(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  name : String,
  machine : String,
) -> Result[String, String] {
  let clean_name = match validate_layerfs_identifier(name) {
    Ok(v) => v
    Err(err) => return Err(err)
  }
  let args : Array[String] = [clean_name]
  let raw_machine = machine.trim().to_owned()
  if !raw_machine.is_empty() {
    match validate_layerfs_identifier(raw_machine) {
      Ok(m) => {
        args.push("--machine")
        args.push(m)
      }
      Err(err) => return Err(err)
    }
  }
  match
    self.run_cli(
      config,
      "store",
      "create",
      args,
      timeout_override_ms=LAYERFS_STORE_CREATE_TIMEOUT_MS,
    ) {
    Ok(out) if out.exit_code == 0 => Ok(clean_name)
    Ok(out) => Err(cli_error_detail(out, "layerfs store create failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn create_sandbox(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  name : String,
  machine : String,
) -> Result[String, String] {
  let clean_name = match validate_layerfs_identifier(name) {
    Ok(v) => v
    Err(err) => return Err(err)
  }
  let args : Array[String] = [clean_name]
  let raw_machine = machine.trim().to_owned()
  if !raw_machine.is_empty() {
    match validate_layerfs_identifier(raw_machine) {
      Ok(m) => {
        args.push("--machine")
        args.push(m)
      }
      Err(err) => return Err(err)
    }
  }
  match
    self.run_cli(
      config,
      "sandbox",
      "create",
      args,
      timeout_override_ms=LAYERFS_SANDBOX_CREATE_TIMEOUT_MS,
    ) {
    Ok(out) if out.exit_code == 0 => Ok(clean_name)
    Ok(out) => Err(cli_error_detail(out, "layerfs sandbox create failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn start_machine(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  machine : String,
) -> Result[String, String] {
  let clean_machine = match validate_layerfs_identifier(machine) {
    Ok(v) => v
    Err(err) => return Err(err)
  }
  match
    self.run_cli(
      config,
      "machine",
      "start",
      [clean_machine],
      timeout_override_ms=LAYERFS_MACHINE_START_TIMEOUT_MS,
    ) {
    Ok(out) if out.exit_code == 0 => Ok(clean_machine)
    Ok(out) => Err(cli_error_detail(out, "layerfs machine start failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn init_home(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
) -> Result[String, String] {
  match self.run_cli(config, "home", "init", []) {
    Ok(out) if out.exit_code == 0 => Ok("initialized")
    Ok(out) => Err(cli_error_detail(out, "layerfs home init failed"))
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn doctor(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
) -> Result[LayerFsDoctorReport, String] {
  let disc = match LayerFsBackend::discover(self, config) {
    Ok(r) => r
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
  if !disc.installed {
    return Ok({
      installed: false,
      version: "",
      machine_ready: false,
      store_ready: false,
      host_repo_clean: false,
      warnings: disc.warnings,
    })
  }
  let warnings : Array[String] = disc.warnings.copy()
  if !disc.home_initialized {
    warnings.push(
      "LayerFS home is not initialized yet. Run `layerfs home init`.",
    )
    return Ok({
      installed: true,
      version: disc.version,
      machine_ready: false,
      store_ready: false,
      host_repo_clean: true,
      warnings,
    })
  }
  let target_machine = config.machine.trim().to_owned()
  let mut machine_ready = false
  if target_machine.is_empty() {
    for m in disc.machines {
      if m.state == "ready" || m.status == "ok" {
        machine_ready = true
        break
      }
    }
    if !machine_ready {
      warnings.push("No ready LayerFS machine found")
    }
  } else {
    let mut found = false
    for m in disc.machines {
      if m.name == target_machine {
        found = true
        if m.state == "ready" || m.status == "ok" {
          machine_ready = true
        } else {
          let extra = if m.message.is_empty() { m.state } else { m.message }
          warnings.push("Machine '\{target_machine}' is not ready: \{extra}")
        }
        break
      }
    }
    if !found {
      warnings.push("Machine '\{target_machine}' was not found")
    }
  }
  let target_store = config.store.trim().to_owned()
  let mut store_ready = false
  if target_store.is_empty() {
    warnings.push("No LayerFS store selected")
  } else {
    match
      self.run_cli(
        config,
        "store",
        "doctor",
        [target_store],
        binary_override=disc.resolved_binary,
      ) {
      Ok(s_out) =>
        match parse_json_object(s_out.stdout) {
          Some(sf) => {
            store_ready = json_bool(
              sf,
              "ok",
              json_str(sf, "status", "") == "ok" && s_out.exit_code == 0,
            )
            if !store_ready {
              let msg = json_str(
                sf,
                "message",
                cli_error_detail(s_out, "layerfs store doctor failed"),
              )
              warnings.push(msg)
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
  let target_sandbox = config.sandbox.trim().to_owned()
  match
    check_store_sandbox_compatibility(
      disc.machines,
      disc.stores,
      target_store,
      target_sandbox,
    ) {
    Some(msg) => {
      store_ready = false
      warnings.push(msg)
    }
    None => ()
  }
  if !target_sandbox.is_empty() {
    match
      self.run_cli(
        config,
        "sandbox",
        "doctor",
        [target_sandbox],
        binary_override=disc.resolved_binary,
      ) {
      Ok(sb_out) =>
        match parse_json_object(sb_out.stdout) {
          Some(sbf) => {
            let ok = json_bool(
              sbf,
              "ok",
              json_str(sbf, "status", "") == "ok" && sb_out.exit_code == 0,
            )
            if !ok {
              warnings.push(
                json_str(
                  sbf,
                  "message",
                  cli_error_detail(sb_out, "layerfs sandbox doctor failed"),
                ),
              )
            }
          }
          None =>
            if sb_out.exit_code != 0 {
              warnings.push(
                cli_error_detail(sb_out, "layerfs sandbox doctor failed"),
              )
            }
        }
      Err(err) => warnings.push(err)
    }
  }
  Ok({
    installed: true,
    version: disc.version,
    machine_ready,
    store_ready,
    host_repo_clean: true,
    warnings,
  })
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn workspace_snapshot(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
) -> Result[LayerFsWorkspaceSnapshot, String] {
  let args : Array[String] = []
  let proj_ref = layerfs_project_ref(config)
  if !proj_ref.is_empty() && proj_ref.contains("/") {
    args.push("--project")
    args.push(proj_ref)
  }
  let sb = config.sandbox.trim().to_owned()
  if !sb.is_empty() {
    args.push("--sandbox")
    args.push(sb)
  }
  let out = match self.run_cli(config, "workspace", "list", args) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs workspace list failed"))
  }
  let workspaces : Array[LayerFsWorkspaceEntry] = []
  let mut orphan_count = 0
  match parse_json_object(out.stdout) {
    Some(fields) => {
      orphan_count = json_int(fields, "orphan_count", 0)
      let arr_opt = match fields.get("items") {
        Some(v) => Some(v)
        None => fields.get("workspaces")
      }
      match arr_opt {
        Some(Json::Array(arr)) =>
          for item in arr {
            match item {
              Json::Object(wf) =>
                workspaces.push({
                  branch: json_str(wf, "branch", json_str(wf, "workspace", "")),
                  workspace_path: json_str(
                    wf,
                    "path",
                    json_str(wf, "workspace_path", ""),
                  ),
                  caller: json_str(wf, "caller", ""),
                  mounted: json_bool(wf, "mounted", true),
                  dirty_files: json_int(wf, "dirty_files", 0),
                  head_commit: json_str(
                    wf,
                    "commit",
                    json_str(wf, "head_commit", ""),
                  ),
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
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs branch fork requires a project (<store>/<project>)")
  }
  let fork_args : Array[String] = [proj_ref, branch]
  if !parent_branch.trim().is_empty() {
    fork_args.push(parent_branch.trim().to_owned())
  }
  let fork_out = match
    self.run_cli(config, "branch", "fork", fork_args, caller_override=caller) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if fork_out.exit_code != 0 {
    return Err(cli_error_detail(fork_out, "layerfs branch fork failed"))
  }
  let mut head_commit = ""
  match parse_json_object(fork_out.stdout) {
    Some(f) =>
      head_commit = json_str(f, "commit", json_str(f, "head_commit", ""))
    None => ()
  }
  let mount_args : Array[String] = [proj_ref, branch]
  let clean_sandbox = config.sandbox.trim().to_owned()
  if !clean_sandbox.is_empty() {
    mount_args.push("--sandbox")
    mount_args.push(clean_sandbox)
  } else {
    mount_args.push("--host")
  }
  let mut workspace_path = ""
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
          workspace_path = json_str(
            mf,
            "path",
            json_str(mf, "workspace_path", ""),
          )
          if head_commit.is_empty() {
            head_commit = json_str(mf, "commit", "")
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
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Ok([])
  }
  let out = match self.run_cli(config, "branch", "list", [proj_ref]) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch list failed"))
  }
  let items : Array[SwarmBranchRecord] = []
  match parse_json_object(out.stdout) {
    Some(fields) => {
      let arr_opt = match fields.get("items") {
        Some(v) => Some(v)
        None => fields.get("branches")
      }
      match arr_opt {
        Some(Json::Array(arr)) =>
          for item in arr {
            match item {
              Json::Object(bf) =>
                items.push({
                  branch: json_str(bf, "branch", json_str(bf, "name", "")),
                  parent_branch: json_str(
                    bf,
                    "parent_branch",
                    json_str(
                      bf,
                      "forked_from",
                      json_str(bf, "base", config.base_branch),
                    ),
                  ),
                  agent_id: json_str(bf, "agent_id", ""),
                  role: json_str(bf, "role", ""),
                  workspace_path: json_str(bf, "workspace_path", ""),
                  caller: json_str(bf, "caller", ""),
                  status: parse_branch_status(json_str(bf, "status", "active")),
                  files_changed: json_int(bf, "files_changed", 0),
                  insertions: json_int(bf, "insertions", 0),
                  deletions: json_int(bf, "deletions", 0),
                  head_commit: json_str(
                    bf,
                    "commit",
                    json_str(bf, "head_commit", ""),
                  ),
                  summary: json_str(bf, "summary", ""),
                })
              _ => ()
            }
          }
        _ => ()
      }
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
  let ws_ref = layerfs_workspace_ref(config, branch)
  let out = match
    self.run_cli(
      config,
      "workspace",
      "commit",
      [ws_ref, "-m", message],
      caller_override=caller,
    ) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs workspace commit failed"))
  }
  let commit_id = match parse_json_object(out.stdout) {
    Some(f) => json_str(f, "commit", json_str(f, "commit_id", ""))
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
/// `commit diff --with patch` answers each file with a flat `hunks` list of
/// `{op, text}` lines (`op` is `" "`, `"-"` or `"+"`); there is no `patch`
/// string and no `insertions`/`deletions`/`files_changed` summary in the JSON.
fn parse_diff_hunks(df : Map[String, Json]) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  match df.get("hunks") {
    Some(Json::Array(arr)) =>
      for h in arr {
        match h {
          Json::Object(hf) => {
            let op = json_str(hf, "op", " ")
            let text = json_str(hf, "text", "")
            out.push((op, text))
          }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn count_hunk_lines(hunks : Array[(String, String)]) -> (Int32, Int32) {
  let mut ins = 0
  let mut del = 0
  for h in hunks {
    match h.0 {
      "+" => ins += 1
      "-" => del += 1
      _ => ()
    }
  }
  (ins, del)
}

///|
/// Render hunks back into the unified-diff text the workbench viewer colors.
/// Files the CLI left without hunks carry the reason (`no_text`) or the flag
/// (`hunks_omitted`) instead of an empty diff.
fn render_diff_patch(
  path : String,
  hunks : Array[(String, String)],
  no_text : String,
  hunks_omitted : Bool,
) -> String {
  if !hunks.is_empty() {
    let lines : Array[String] = ["--- a" + path, "+++ b" + path, "@@"]
    for h in hunks {
      lines.push(h.0 + h.1)
    }
    return lines.join("\n")
  }
  if hunks_omitted {
    return "diff too large to include"
  }
  if !no_text.is_empty() {
    return "no text diff (" + no_text + ")"
  }
  ""
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn list_commits(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  limit : Int32,
) -> Result[(Array[LayerFsCommitEntry], String), String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs commit list requires a project (<store>/<project>)")
  }
  let eff_limit = if limit > 0 { limit } else { 30 }
  let out = match
    self.run_cli(config, "commit", "list", [
      proj_ref,
      branch.trim().to_owned(),
      "--limit",
      eff_limit.to_string(),
    ]) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs commit list failed"))
  }
  let items : Array[LayerFsCommitEntry] = []
  let mut forked_from = ""
  match parse_json_object(out.stdout) {
    Some(fields) => {
      forked_from = json_str(fields, "forked_from", "")
      match fields.get("items") {
        Some(Json::Array(arr)) =>
          for item in arr {
            match item {
              Json::Object(cf) =>
                items.push({
                  commit_id: json_str(
                    cf,
                    "commit",
                    json_str(cf, "id", json_str(cf, "commit_id", "")),
                  ),
                  message: json_str(cf, "message", ""),
                  caller: json_str(cf, "caller", ""),
                  created_at: json_str(cf, "created_at", ""),
                  parent: json_str(cf, "parent", ""),
                })
              _ => ()
            }
          }
        _ => ()
      }
    }
    None => ()
  }
  Ok((items, forked_from))
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn detailed_diff(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  target_ref : String,
  from_ref : String,
  path : String,
) -> Result[LayerFsDetailedDiff, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs commit diff requires a project (<store>/<project>)")
  }
  let args : Array[String] = [proj_ref, target_ref.trim().to_owned()]
  if !from_ref.trim().is_empty() {
    args.push("--from")
    args.push(from_ref.trim().to_owned())
  }
  if !path.trim().is_empty() {
    args.push("--path")
    args.push(path.trim().to_owned())
  }
  args.push("--with")
  args.push("patch")
  let out = match self.run_cli(config, "commit", "diff", args) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs commit diff failed"))
  }
  let items : Array[LayerFsDiffItem] = []
  let patch_parts : Array[String] = []
  let mut total_ins = 0
  let mut total_del = 0
  match parse_json_object(out.stdout) {
    Some(f) => {
      match f.get("items") {
        Some(Json::Array(arr)) =>
          for item in arr {
            match item {
              Json::Object(df) => {
                let p = json_str(df, "path", "")
                let kind = json_str(
                  df,
                  "change",
                  json_str(df, "kind", json_str(df, "status", "modified")),
                )
                let hunks = parse_diff_hunks(df)
                let patch = render_diff_patch(
                  p,
                  hunks,
                  json_str(df, "no_text", ""),
                  json_bool(df, "hunks_omitted", false),
                )
                let (ins, del) = count_hunk_lines(hunks)
                total_ins += ins
                total_del += del
                if !hunks.is_empty() {
                  patch_parts.push(patch)
                }
                if !p.is_empty() {
                  items.push({
                    path: p,
                    kind,
                    insertions: ins,
                    deletions: del,
                    patch,
                  })
                }
              }
              Json::String(s) if !s.is_empty() =>
                items.push({
                  path: s,
                  kind: "modified",
                  insertions: 0,
                  deletions: 0,
                  patch: "",
                })
              _ => ()
            }
          }
        _ => ()
      }
      let unified_patch = patch_parts.join("\n")
      Ok({
        ref_name: target_ref,
        from_ref,
        files_changed: items.length(),
        insertions: total_ins,
        deletions: total_del,
        items,
        unified_patch,
      })
    }
    None =>
      Ok({
        ref_name: target_ref,
        from_ref,
        files_changed: 0,
        insertions: 0,
        deletions: 0,
        items: [],
        unified_patch: out.stdout.trim().to_owned(),
      })
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn workspace_changes(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
) -> Result[Array[LayerFsWorkspaceChange], String] {
  let ws_ref = layerfs_workspace_ref(config, branch)
  let out = match self.run_cli(config, "workspace", "changes", [ws_ref]) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs workspace changes failed"))
  }
  let items : Array[LayerFsWorkspaceChange] = []
  match parse_json_object(out.stdout) {
    Some(f) =>
      match f.get("items") {
        Some(Json::Array(arr)) =>
          for item in arr {
            match item {
              Json::Object(df) => {
                let p = json_str(df, "path", "")
                if !p.is_empty() {
                  items.push({
                    path: p,
                    kind: json_str(
                      df,
                      "kind",
                      json_str(df, "status", json_str(df, "change", "modified")),
                    ),
                  })
                }
              }
              Json::String(s) if !s.is_empty() =>
                items.push({ path: s, kind: "modified", })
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
pub impl LayerFsBackend for CliLayerFsBackend with fn diff_branch(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  base_branch : String,
) -> Result[LayerFsBranchDiff, String] {
  match LayerFsBackend::detailed_diff(self, config, branch, base_branch, "") {
    Ok(d) =>
      Ok({
        branch,
        base_branch,
        files_changed: d.files_changed,
        insertions: d.insertions,
        deletions: d.deletions,
        patch_summary: if d.unified_patch.is_empty() {
          d.items.map(fn(it) { it.path }).join(", ")
        } else {
          d.unified_patch
        },
        files: d.items.map(fn(it) { it.path }),
      })
    Err(err) => Err(err)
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
  let ws_ref = layerfs_workspace_ref(config, branch)
  let cmd_line = build_exec_command_line(program, args)
  self.run_cli(
    config,
    "workspace",
    "exec",
    [ws_ref, cmd_line],
    caller_override=caller,
  )
}

///|
fn parse_json_str_array(
  fields : Map[String, Json],
  key : String,
) -> Array[String] {
  let out : Array[String] = []
  match fields.get(key) {
    Some(Json::Array(arr)) =>
      for item in arr {
        match item {
          Json::String(s) => out.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn merge_branch(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  from_branch : String,
  message : String,
  caller : String,
) -> Result[LayerFsMergeResult, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs branch merge requires a project (<store>/<project>)")
  }
  let clean_branch = branch.trim().to_owned()
  let clean_from = from_branch.trim().to_owned()
  if clean_branch.is_empty() || clean_from.is_empty() {
    return Err("layerfs branch merge requires both target and source branches")
  }
  let args : Array[String] = [proj_ref, clean_branch, clean_from]
  let clean_msg = message.trim().to_owned()
  if !clean_msg.is_empty() {
    args.push("-m")
    args.push(clean_msg)
  }
  let out = match
    self.run_cli(config, "branch", "merge", args, caller_override=caller) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code == 0 {
    match parse_json_object(out.stdout) {
      Some(fields) =>
        return Ok({
          ok: true,
          commit_id: json_str(fields, "commit", ""),
          fast_forward: json_bool(fields, "fast_forward", false),
          unchanged: json_bool(fields, "unchanged", false),
          conflicts: [],
          message: "Merged '\{clean_from}' into '\{clean_branch}'",
        })
      None =>
        return Ok({
          ok: true,
          commit_id: "",
          fast_forward: false,
          unchanged: false,
          conflicts: [],
          message: "Merged '\{clean_from}' into '\{clean_branch}'",
        })
    }
  }
  // Structured conflict response from LayerFS 2.0.1 CLI (stderr or stdout).
  let err_json = match parse_json_object(out.stderr) {
    Some(f) => Some(f)
    None => parse_json_object(out.stdout)
  }
  match err_json {
    Some(fields) if json_str(fields, "error", "") == "Conflict" => {
      let conflicts = parse_json_str_array(fields, "conflicts")
      let msg = json_str(
        fields,
        "message",
        "Merge conflict between '\{clean_branch}' and '\{clean_from}'",
      )
      Ok({
        ok: false,
        commit_id: json_str(fields, "commit", ""),
        fast_forward: false,
        unchanged: false,
        conflicts,
        message: msg,
      })
    }
    _ => Err(cli_error_detail(out, "layerfs branch merge failed"))
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn deliver_branch(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  target_branch : String,
  caller : String,
) -> Result[String, String] {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs branch publish requires a project (<store>/<project>)")
  }
  let out = match
    self.run_cli(
      config,
      "branch",
      "publish",
      [proj_ref, branch],
      caller_override=caller,
    ) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    let err_json = match parse_json_object(out.stderr) {
      Some(f) => Some(f)
      None => parse_json_object(out.stdout)
    }
    match err_json {
      Some(fields) if json_str(fields, "error", "") == "Conflict" => {
        let msg = json_str(
          fields,
          "message",
          "Publishing '\{branch}' conflicts with '\{target_branch}'",
        )
        return Err("Conflict: " + msg)
      }
      _ => return Err(cli_error_detail(out, "layerfs branch publish failed"))
    }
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
  let ws_ref = layerfs_workspace_ref(config, branch)
  ignore(
    self.run_cli(
      config,
      "workspace",
      "unmount",
      [ws_ref, "--discard"],
      caller_override=caller,
    ),
  )
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("layerfs branch remove requires a project (<store>/<project>)")
  }
  let out = match
    self.run_cli(
      config,
      "branch",
      "remove",
      [proj_ref, branch],
      caller_override=caller,
    ) {
    Ok(o) => o
    Err(err) => return Err(err)
  }
  if out.exit_code != 0 {
    return Err(cli_error_detail(out, "layerfs branch remove failed"))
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
) -> Result[String, String] {
  let clean_branch = branch.trim().to_owned()
  let clean_commit = commit_id.trim().to_owned()
  if clean_branch.is_empty() {
    return Err("layerfs rewind requires a branch name")
  }
  if clean_commit.is_empty() {
    return Err("layerfs rewind requires a commit id")
  }
  layerfs_tmp_seq.val += 1
  let new_branch = clean_branch + ".r" + layerfs_tmp_seq.val.to_string()
  match
    LayerFsBackend::fork_branch_at(
      self, config, new_branch, clean_commit, caller,
    ) {
    Ok(_) => Ok(new_branch)
    Err(err) => Err(err)
  }
}

///|
pub impl LayerFsBackend for CliLayerFsBackend with fn unmount_workspace(
  self : CliLayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  caller : String,
) -> Result[Unit, String] {
  let ws_ref = layerfs_workspace_ref(config, branch)
  let out = match
    self.run_cli(
      config,
      "workspace",
      "unmount",
      [ws_ref],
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
