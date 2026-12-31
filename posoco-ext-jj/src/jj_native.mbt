///|
/// Native backend for `posoco-ext-jj`: probes `jj` across PATH and common
/// install prefixes with a process-level cache, and detects `.jj` / `.git`
/// repository markers via pure filesystem stat (zero subprocesses).

///|
let cached_jj_probe : Ref[JjProbeResult?] = { val: None, }

///|
/// Clear the cached `jj` binary probe result (used by tests or manual refresh).
pub fn reset_jj_probe_cache() -> Unit {
  cached_jj_probe.val = None
}

///|
fn jj_binary_candidates() -> Array[String] {
  let out : Array[String] = ["jj", "/opt/homebrew/bin/jj", "/usr/local/bin/jj"]
  match @env.get_env_var("HOME") {
    Some(home) if !home.is_empty() => out.push(home + "/.cargo/bin/jj")
    _ => ()
  }
  out
}

///|
/// Probe whether a real `jj` executable is installed locally. Result is cached
/// for the process lifetime unless `force=true`.
pub async fn probe_jj_binary(force~ : Bool = false) -> JjProbeResult noraise {
  if !force {
    match cached_jj_probe.val {
      Some(cached) => return cached
      None => ()
    }
  }
  for candidate in jj_binary_candidates() {
    let result = @process.run(
      candidate,
      ["--version"],
      stdin=Empty,
      stdout=Collect,
      stderr=Discard,
      no_console_window=true,
    ) catch {
      _ => continue
    }
    if result.exit_code != 0 {
      continue
    }
    let stdout = result.stdout_text() catch { _ => continue }
    match parse_jj_version_banner(stdout) {
      Some(version) => {
        let found : JjProbeResult = {
          installed: true,
          binary: candidate,
          version,
        }
        cached_jj_probe.val = Some(found)
        return found
      }
      None => continue
    }
  }
  let missing = JjProbeResult::not_found()
  cached_jj_probe.val = Some(missing)
  missing
}

///|
fn path_parent(path : String) -> String {
  let mut p = path
  while p.length() > 1 && (p.has_suffix("/") || p.has_suffix("\\")) {
    p = p[:p.length() - 1].to_owned()
  }
  let mut last_sep = -1
  for i = 0; i < p.length(); i = i + 1 {
    let ch = p[i]
    if ch == '/'.to_int().to_uint16() || ch == '\\'.to_int().to_uint16() {
      last_sep = i
    }
  }
  if last_sep < 0 {
    return ""
  }
  if last_sep == 0 {
    return "/"
  }
  p[:last_sep].to_owned()
}

///|
fn join_child(dir : String, name : String) -> String {
  if dir == "/" {
    "/" + name
  } else if dir.has_suffix("/") || dir.has_suffix("\\") {
    dir + name
  } else {
    dir + "/" + name
  }
}

///|
/// Detect whether `cwd` belongs to a `jj`, `colocated` (`jj` + `git`),
/// `git`-only, or non-VCS directory by walking parents with pure stat checks.
pub fn detect_repo_kind(cwd : String) -> JjRepoKind {
  let mut cur = cwd.trim().to_owned()
  if cur.is_empty() {
    return JjRepoKind::None
  }
  while cur.length() > 1 && (cur.has_suffix("/") || cur.has_suffix("\\")) {
    cur = cur[:cur.length() - 1].to_owned()
  }
  let mut depth = 0
  while !cur.is_empty() && depth < 64 {
    let has_jj = @xfs.path_exists(join_child(cur, ".jj"))
    let has_git = @xfs.path_exists(join_child(cur, ".git"))
    if has_jj && has_git {
      return JjRepoKind::Colocated
    }
    if has_jj {
      return JjRepoKind::Jj
    }
    if has_git {
      return JjRepoKind::GitOnly
    }
    let parent = path_parent(cur)
    if parent.is_empty() || parent == cur {
      break
    }
    cur = parent
    depth += 1
  }
  JjRepoKind::None
}

///|
/// Initialize Jujutsu in colocated mode inside an existing Git-only repository.
pub async fn init_colocated_jj(
  cwd : String,
) -> Result[JjProbeResult, String] noraise {
  let probe = probe_jj_binary()
  if !probe.installed {
    return Err("jj executable is not installed")
  }
  match detect_repo_kind(cwd) {
    Colocated | Jj => return Ok(probe)
    None => return Err("target directory is not a Git repository")
    GitOnly => ()
  }
  let result = @process.run(
    probe.binary,
    ["git", "init", "--colocate"],
    cwd~,
    stdin=Empty,
    stdout=Collect,
    stderr=Collect,
    no_console_window=true,
  ) catch {
    err =>
      return Err("failed to run jj git init --colocate: " + err.to_string())
  }
  if result.exit_code != 0 {
    let stderr = result.stderr_text() catch { _ => "" }
    let detail = stderr.trim().to_owned()
    if detail.is_empty() {
      return Err(
        "jj git init --colocate exited with " + result.exit_code.to_string(),
      )
    }
    return Err(detail)
  }
  Ok(probe)
}

///|
/// Factory gate modeled after `posoco-ext-rex`: returns `Some(JjExtension)`
/// ONLY when `enabled=true`, a real `jj` binary is found, AND `cwd` is a `jj`
/// or colocated repository. Otherwise returns `None` with zero prompt bloat.
pub async fn JjExtension::detect(
  cwd~ : String,
  enabled~ : Bool = true,
) -> JjExtension? noraise {
  if !enabled {
    return None
  }
  let probe = probe_jj_binary()
  if !probe.installed {
    return None
  }
  let kind = detect_repo_kind(cwd)
  match kind {
    Jj | Colocated =>
      Some(JjExtension::from_detected(probe.binary, probe.version, kind))
    GitOnly | None => None
  }
}
