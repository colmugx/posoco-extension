///|
/// Translates `posoco-ext-workspace` `WorkspacePolicy` into Fuwabox's
/// fail-closed five-dimension capability plan JSON (`SandboxPlan` wire schema).

///|
#derive(Debug, Eq)
pub(all) enum FuwaboxPathAccess {
  ReadOnly
  ReadWrite
  Hidden
}

///|
#derive(Debug, Eq)
pub(all) struct FuwaboxPathRule {
  path : String
  access : FuwaboxPathAccess
}

///|
#derive(Debug, Eq)
pub(all) struct FuwaboxShellPlan {
  backend : String
  program : String
  args : Array[String]
  cwd : String
  network_allow_all : Bool
  rules : Array[FuwaboxPathRule]
  env : Array[(String, String)]
  broker_socket : String?
}

///|
fn clean_abs_root(path : String) -> Result[String, String] {
  let trimmed = path.trim().to_owned()
  if trimmed.is_empty() || !trimmed.has_prefix("/") {
    return Err("fail-closed: workspace root must be an absolute path: " + path)
  }
  if trimmed.contains("/../") || trimmed.has_suffix("/..") || trimmed == ".." {
    return Err("fail-closed: workspace root contains unsafe '..' segment")
  }
  Ok(trimmed)
}

///|
fn resolve_cwd_within_root(
  root : String,
  cwd : String?,
) -> Result[String, String] {
  match cwd {
    None => Ok(root)
    Some(raw) => {
      let clean = match clean_abs_root(raw) {
        Ok(c) => c
        Err(e) => return Err(e)
      }
      if clean == root || clean.has_prefix(root + "/") {
        Ok(clean)
      } else {
        Err("fail-closed: cwd escapes workspace root: " + clean)
      }
    }
  }
}

///|
/// Build a hardened Fuwabox shell plan from a Posoco `WorkspacePolicy`.
/// Defaults:
/// - Baseline `/` ReadOnly
/// - Workspace `root` ReadWrite
/// - `<root>/.git` re-hardened ReadOnly
/// - `<root>/.env` Hidden
/// - `tmp_dir` ReadWrite
/// - Network Deny, empty env except explicitly provided synthetic `env`
pub fn plan_from_workspace_policy(
  ws : @workspace.WorkspacePolicy,
  program : String,
  args : Array[String],
  backend~ : String = "linux_bwrap",
  cwd~ : String? = None,
  tmp_dir~ : String = "/tmp",
  network_allow_all~ : Bool = false,
  env~ : Array[(String, String)] = [("PATH", "/usr/local/bin:/usr/bin:/bin")],
  extra_hidden_paths~ : Array[String] = [],
  broker_socket~ : String? = None,
) -> Result[FuwaboxShellPlan, String] {
  let root = match clean_abs_root(ws.root) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  let resolved_cwd = match resolve_cwd_within_root(root, cwd) {
    Ok(c) => c
    Err(e) => return Err(e)
  }
  let clean_prog = program.trim().to_owned()
  if clean_prog.is_empty() {
    return Err("fail-closed: command program must be non-empty")
  }
  let rules : Array[FuwaboxPathRule] = [
    { path: root, access: ReadWrite, },
    { path: root + "/.git", access: ReadOnly, },
    { path: root + "/.env", access: Hidden, },
    { path: tmp_dir, access: ReadWrite, },
  ]
  for hidden in extra_hidden_paths {
    match clean_abs_root(hidden) {
      Ok(h) => rules.push({ path: h, access: Hidden, })
      Err(e) => return Err(e)
    }
  }
  Ok({
    backend,
    program: clean_prog,
    args,
    cwd: resolved_cwd,
    network_allow_all,
    rules,
    env,
    broker_socket,
  })
}

///|
pub fn FuwaboxShellPlan::to_plan_json(self : FuwaboxShellPlan) -> Json {
  let rule_items = self.rules.map(fn(r) {
    let acc = match r.access {
      ReadOnly => "ro"
      ReadWrite => "rw"
      Hidden => "hidden"
    }
    Json::object(
      Map::from_array([
        ("path", Json::string(r.path)),
        ("access", Json::string(acc)),
      ]),
    )
  })
  let env_items = self.env.map(fn(pair) {
    Json::object(
      Map::from_array([
        ("name", Json::string(pair.0)),
        ("value", Json::string(pair.1)),
      ]),
    )
  })
  let broker_json = match self.broker_socket {
    Some(s) => Json::string(s)
    None => Json::null()
  }
  Json::object(
    Map::from_array([
      ("backend", Json::string(self.backend)),
      ("program", Json::string(self.program)),
      ("args", Json::array(self.args.map(fn(a) { Json::string(a) }))),
      ("cwd", Json::string(self.cwd)),
      (
        "network",
        Json::string(if self.network_allow_all { "allow_all" } else { "deny" }),
      ),
      ("filesystem_rules", Json::array(rule_items)),
      ("env", Json::array(env_items)),
      ("broker_socket", broker_json),
    ]),
  )
}
