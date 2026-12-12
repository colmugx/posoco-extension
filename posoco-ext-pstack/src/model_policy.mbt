///|
/// Native Posoco model policy storage and host-supplied discovery tools for
/// PStack workflows (`$setup-pstack`), replacing Cursor's
/// `~/.cursor/rules/pstack-models.mdc` rule file with structured JSON backed
/// by `WorkspaceFs`.

///|
pub const PSTACK_MODEL_POLICY_VERSION : Int32 = 1

///|
pub const PSTACK_MODEL_INHERIT_PARENT : String = "inherit-parent"

///|
pub const PSTACK_MODEL_AUTO : String = "auto"

///|
/// One model slot exposed by the host runtime (direct provider router, Magpie
/// gateway, or another host-owned control plane).
pub(all) struct PstackModelOption {
  manager : String
  slot_id : String
  vendor : String
  family : String
  efforts : Array[String]
  default_effort : String?
}

///|
/// Serialize a model option for the `list_available_models` tool payload.
pub fn PstackModelOption::to_json(self : PstackModelOption) -> Json {
  let fields : Map[String, Json] = Map::from_array([
    ("manager", Json::string(self.manager)),
    ("slot_id", Json::string(self.slot_id)),
    ("vendor", Json::string(self.vendor)),
    ("family", Json::string(self.family)),
    ("efforts", Json::array(self.efforts.map(Json::string))),
  ])
  match self.default_effort {
    Some(eff) if !eff.trim().is_empty() =>
      fields["default_effort"] = Json::string(eff.trim().to_owned())
    _ => ()
  }
  Json::object(fields)
}

///|
/// Model and optional reasoning-effort selection bound to a single PStack role
/// (for example `planner`, `implementer`, `reviewer`, `researcher`).
pub(all) struct PstackRoleChoice {
  model : String
  effort : String?
  manager : String?
}

///|
/// Serialize one role policy entry.
pub fn PstackRoleChoice::to_json(self : PstackRoleChoice) -> Json {
  let fields : Map[String, Json] = Map::from_array([
    ("model", Json::string(self.model)),
  ])
  match self.effort {
    Some(eff) if !eff.is_empty() => fields["effort"] = Json::string(eff)
    _ => ()
  }
  match self.manager {
    Some(mgr) if !mgr.is_empty() => fields["manager"] = Json::string(mgr)
    _ => ()
  }
  Json::object(fields)
}

///|
/// Persisted schema for `pstack-models.json`.
pub(all) struct PstackModelPolicy {
  version : Int32
  default_manager : String?
  roles : Map[String, PstackRoleChoice]
}

///|
/// Return an empty v1 policy (every role falls back to host defaults).
pub fn PstackModelPolicy::default() -> PstackModelPolicy {
  { version: PSTACK_MODEL_POLICY_VERSION, default_manager: None, roles: {}, }
}

///|
/// Return true when no default manager or role override is recorded.
pub fn PstackModelPolicy::is_empty(self : PstackModelPolicy) -> Bool {
  self.default_manager is None && self.roles.is_empty()
}

///|
/// Default user-level persistence path `<home>/.posoco/pstack-models.json`.
pub fn default_policy_path(home : String) -> String {
  let trimmed = home.trim().to_owned()
  if trimmed.is_empty() {
    ".posoco/pstack-models.json"
  } else {
    asset_path(trimmed, ".posoco/pstack-models.json")
  }
}

///|
/// Normalize portable sentinel values (`inherit`, `parent`, `default`, empty ->
/// `inherit-parent`; `auto` -> `auto`) while leaving concrete host slot ids intact.
pub fn normalize_model_ref(raw : String) -> String {
  let trimmed = raw.trim().to_owned()
  match trimmed.to_lower() {
    "" | "inherit" | "inherit-parent" | "parent" | "default" =>
      PSTACK_MODEL_INHERIT_PARENT
    "auto" => PSTACK_MODEL_AUTO
    _ => trimmed
  }
}

///|
/// Normalize an optional reasoning effort token. Sentinel placeholders (`auto`,
/// `inherit`, `inherit-parent`, `default`, empty) map to `None` so callers omit
/// the field and defer to the slot or host default.
pub fn normalize_effort(raw : String) -> String? {
  let lowered = raw.trim().to_owned().to_lower()
  match lowered {
    "" | "auto" | "inherit" | "inherit-parent" | "default" => None
    _ => Some(lowered)
  }
}

///|
fn normalize_manager_opt(raw : String?) -> String? {
  match raw {
    Some(value) => {
      let trimmed = value.trim().to_owned()
      if trimmed.is_empty() {
        None
      } else {
        Some(trimmed)
      }
    }
    None => None
  }
}

///|
fn json_opt_string(
  obj : Map[String, Json],
  key : String,
) -> Result[String?, String] {
  match obj.get(key) {
    None | Some(Json::Null) => Ok(None)
    Some(Json::String(s)) => Ok(Some(s))
    Some(_) => Err("field '" + key + "' must be a string")
  }
}

///|
fn parse_role_choice(
  role : String,
  value : Json,
) -> Result[PstackRoleChoice, String] {
  match value {
    Json::String(raw_model) =>
      Ok({ model: normalize_model_ref(raw_model), effort: None, manager: None, })
    Json::Object(fields) => {
      let raw_model = match json_opt_string(fields, "model") {
        Ok(Some(s)) => s
        Ok(None) => PSTACK_MODEL_INHERIT_PARENT
        Err(msg) => return Err("role '" + role + "': " + msg)
      }
      let effort = match json_opt_string(fields, "effort") {
        Ok(Some(s)) => normalize_effort(s)
        Ok(None) => None
        Err(msg) => return Err("role '" + role + "': " + msg)
      }
      let manager = match json_opt_string(fields, "manager") {
        Ok(opt) => normalize_manager_opt(opt)
        Err(msg) => return Err("role '" + role + "': " + msg)
      }
      Ok({ model: normalize_model_ref(raw_model), effort, manager, })
    }
    _ => Err("role '" + role + "' must be a string or object")
  }
}

///|
fn parse_policy_json(root : Json) -> Result[PstackModelPolicy, String] {
  guard root is Json::Object(fields) else {
    return Err("pstack model policy must be a JSON object")
  }
  let version : Int32 = match fields.get("version") {
    None | Some(Json::Null) => PSTACK_MODEL_POLICY_VERSION
    Some(Json::Number(n, ..)) => {
      let v = n.to_int()
      if v != PSTACK_MODEL_POLICY_VERSION {
        return Err("unsupported pstack model policy version: " + v.to_string())
      }
      v
    }
    Some(_) => return Err("field 'version' must be a number")
  }
  let default_manager = match json_opt_string(fields, "default_manager") {
    Ok(opt) => normalize_manager_opt(opt)
    Err(msg) => return Err(msg)
  }
  let roles : Map[String, PstackRoleChoice] = Map([])
  match fields.get("roles") {
    None | Some(Json::Null) => ()
    Some(Json::Object(raw_roles)) =>
      for role, value in raw_roles {
        let key = role.trim().to_owned().to_lower()
        if key.is_empty() {
          return Err("role name must not be empty")
        }
        match parse_role_choice(key, value) {
          Ok(choice) => roles[key] = choice
          Err(msg) => return Err(msg)
        }
      }
    Some(_) => return Err("field 'roles' must be an object")
  }
  Ok({ version, default_manager, roles, })
}

///|
/// Parse a serialized `pstack-models.json` payload.
pub fn PstackModelPolicy::parse(
  raw : String,
) -> Result[PstackModelPolicy, String] {
  let parsed = @json.parse(raw) catch {
    err => return Err("invalid pstack model policy JSON: " + err.to_string())
  }
  parse_policy_json(parsed)
}

///|
/// Convert a `PstackModelPolicy` into its canonical JSON object.
pub fn PstackModelPolicy::to_json(self : PstackModelPolicy) -> Json {
  let role_keys : Array[String] = []
  for key, _ in self.roles {
    role_keys.push(key)
  }
  role_keys.sort()
  let roles_obj : Map[String, Json] = Map([])
  for key in role_keys {
    if self.roles.get(key) is Some(choice) {
      roles_obj[key] = choice.to_json()
    }
  }
  let fields : Map[String, Json] = Map::from_array([
    ("version", Json::number(self.version.to_double())),
    ("roles", Json::object(roles_obj)),
  ])
  match self.default_manager {
    Some(mgr) if !mgr.is_empty() =>
      fields["default_manager"] = Json::string(mgr)
    _ => ()
  }
  Json::object(fields)
}

///|
/// Look up the normalized choice for a role name (case-insensitive).
pub fn PstackModelPolicy::resolve_role(
  self : PstackModelPolicy,
  role : String,
) -> PstackRoleChoice? {
  let key = role.trim().to_owned().to_lower()
  match self.roles.get(key) {
    Some(choice) =>
      Some({
        model: normalize_model_ref(choice.model),
        effort: match choice.effort {
          Some(eff) => normalize_effort(eff)
          None => None
        },
        manager: match choice.manager {
          Some(mgr) => Some(mgr)
          None => self.default_manager
        },
      })
    None => None
  }
}

///|
/// Validate role entries against the host's currently available model catalog.
/// When `available` is empty, only structural normalization is enforced so
/// headless setups can still save portable `inherit-parent` / `auto` policies.
pub fn validate_model_policy(
  policy : PstackModelPolicy,
  available : Array[PstackModelOption],
) -> Result[Unit, String] {
  let role_keys : Array[String] = []
  for key, _ in policy.roles {
    role_keys.push(key)
  }
  role_keys.sort()
  for role in role_keys {
    let choice = match policy.roles.get(role) {
      Some(c) => c
      None => continue
    }
    if choice.model == PSTACK_MODEL_INHERIT_PARENT ||
      choice.model == PSTACK_MODEL_AUTO {
      continue
    }
    if available.is_empty() {
      continue
    }
    let mut matched : PstackModelOption? = None
    for opt in available {
      if opt.slot_id == choice.model {
        match choice.manager {
          Some(mgr) if !mgr.is_empty() && opt.manager != mgr => continue
          _ => {
            matched = Some(opt)
            break
          }
        }
      }
    }
    match matched {
      None =>
        return Err(
          "role '" +
          role +
          "' references unknown host model slot '" +
          choice.model +
          "'",
        )
      Some(opt) =>
        match choice.effort {
          Some(eff) if !opt.efforts.is_empty() => {
            let mut effort_ok = false
            for allowed in opt.efforts {
              if allowed.to_lower() == eff {
                effort_ok = true
                break
              }
            }
            if !effort_ok {
              return Err(
                "role '" +
                role +
                "' effort '" +
                eff +
                "' is not supported by slot '" +
                opt.slot_id +
                "'",
              )
            }
          }
          _ => ()
        }
    }
  }
  Ok(())
}

///|
/// Format active per-role choices as a concise system-prompt section so every
/// turn respects the persisted policy without Cursor `.mdc` rule injection.
pub fn PstackModelPolicy::render_prompt_section(
  self : PstackModelPolicy,
) -> String {
  if self.is_empty() {
    return ""
  }
  let buf = StringBuilder()
  buf.write_string("## PStack Model Policy\n")
  buf.write_string(
    "When launching `subagent` calls for PStack roles, follow these host-configured overrides (omit `model` for `inherit-parent` or `auto` so the host default applies):\n",
  )
  match self.default_manager {
    Some(mgr) => buf.write_string("- default_manager: `" + mgr + "`\n")
    None => ()
  }
  let role_keys : Array[String] = []
  for key, _ in self.roles {
    role_keys.push(key)
  }
  role_keys.sort()
  for role in role_keys {
    if self.roles.get(role) is Some(choice) {
      buf.write_string("- `" + role + "`: model=`" + choice.model + "`")
      match choice.effort {
        Some(eff) => buf.write_string(", effort=`" + eff + "`")
        None => ()
      }
      match choice.manager {
        Some(mgr) => buf.write_string(", manager=`" + mgr + "`")
        None => ()
      }
      buf.write_char('\n')
    }
  }
  buf.to_string()
}

///|
fn parent_dir_of(path : String) -> String {
  let mut last_slash : Int32 = -1
  let mut idx : Int32 = 0
  for ch in path {
    if ch == '/' {
      last_slash = idx
    }
    idx += 1
  }
  if last_slash <= 0 {
    ""
  } else {
    path[:last_slash].to_owned()
  }
}

///|
/// Read `pstack-models.json` when present; returns `Ok(None)` if absent.
pub async fn load_model_policy(
  fs : &@workspace.WorkspaceFs,
  path : String,
) -> Result[PstackModelPolicy?, String] noraise {
  if path.trim().is_empty() {
    return Err("pstack model policy path must not be empty")
  }
  let exists = fs.exists(path) catch { _ => false }
  if !exists {
    return Ok(None)
  }
  let raw = fs.read_file(path) catch {
    err => return Err("failed to read pstack model policy: " + err.to_string())
  }
  match PstackModelPolicy::parse(raw) {
    Ok(policy) => Ok(Some(policy))
    Err(msg) => Err(msg)
  }
}

///|
/// Persist `pstack-models.json` atomically through `WorkspaceFs`.
pub async fn save_model_policy(
  fs : &@workspace.WorkspaceFs,
  path : String,
  policy : PstackModelPolicy,
) -> Result[Unit, String] noraise {
  if path.trim().is_empty() {
    return Err("pstack model policy path must not be empty")
  }
  let dir = parent_dir_of(path)
  if !dir.is_empty() {
    fs.mkdir(dir, recursive=true) catch {
      err =>
        return Err(
          "failed to create pstack model policy directory: " + err.to_string(),
        )
    }
  }
  let serialized = policy.to_json().stringify() + "\n"
  fs.write_file_atomic(path, serialized) catch {
    err => return Err("failed to save pstack model policy: " + err.to_string())
  }
  Ok(())
}

///|
/// Optional host wiring enabling native model discovery and persistence tools
/// (`list_available_models` and `save_pstack_model_policy`) plus automatic
/// system-prompt injection of the saved per-role policy.
pub(all) struct PstackModelPolicyConfig {
  fs : &@workspace.WorkspaceFs
  policy_path : String
  list_models : () -> Array[PstackModelOption]
}

///|
priv struct PstackModelPolicyTools {
  config : PstackModelPolicyConfig
  active : Ref[PstackModelPolicy]
}

///|
priv struct PstackModelPolicyPrompt {
  active : Ref[PstackModelPolicy]
}

///|
impl @posoco.SystemPromptContributor for PstackModelPolicyPrompt with fn system_prompt(
  self : PstackModelPolicyPrompt,
) -> String {
  self.active.val.render_prompt_section()
}

///|
fn list_models_tool_schema() -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      ("properties", Json::object({})),
    ]),
  )
}

///|
fn save_policy_tool_schema() -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      (
        "properties",
        Json::object(
          Map::from_array([
            (
              "default_manager",
              Json::object(
                Map::from_array([
                  ("type", Json::string("string")),
                  (
                    "description",
                    Json::string(
                      "Optional default host model manager id (e.g. providers or magpie)",
                    ),
                  ),
                ]),
              ),
            ),
            (
              "roles",
              Json::object(
                Map::from_array([
                  ("type", Json::string("object")),
                  (
                    "description",
                    Json::string(
                      "Map of PStack role name to {model, effort?, manager?} or a model slot string. Use 'inherit-parent' or 'auto' to defer to host defaults.",
                    ),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
      ("required", Json::array([Json::string("roles")])),
    ]),
  )
}

///|
impl @posoco.ToolProvider for PstackModelPolicyTools with fn list_tools(
  _self : PstackModelPolicyTools,
) -> Array[@posoco.ToolDef] {
  let owner = @posoco.OwnerId::unchecked("posoco_ext_pstack")
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("list_available_models"),
      description="List model slots currently configured in the Posoco host along with their manager, vendor, family, and supported reasoning efforts.",
      input_schema=list_models_tool_schema(),
      owner~,
      policy=@posoco.ExecutionPolicy::Parallel,
      provenance=Some("posoco_ext_pstack"),
    ),
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("save_pstack_model_policy"),
      description="Validate and atomically persist PStack per-role model and reasoning effort overrides to the host's native pstack-models.json policy file, updating the active session immediately.",
      input_schema=save_policy_tool_schema(),
      owner~,
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some("posoco_ext_pstack"),
    ),
  ]
}

///|
impl @posoco.ToolProvider for PstackModelPolicyTools with fn execute(
  self : PstackModelPolicyTools,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  match ctx.name.to_string() {
    "list_available_models" => {
      let models = (self.config.list_models)()
      let payload = Json::object(
        Map::from_array([
          ("policy_path", Json::string(self.config.policy_path)),
          ("current_policy", self.active.val.to_json()),
          ("models", Json::array(models.map(PstackModelOption::to_json))),
        ]),
      )
      @posoco.ToolOutcome::Success(
        content=payload.stringify(),
        structured=Some(payload),
      )
    }
    "save_pstack_model_policy" => {
      let policy = match parse_policy_json(ctx.arguments) {
        Ok(p) => p
        Err(msg) =>
          return @posoco.ToolOutcome::ToolReportedError(
            content=msg,
            structured=None,
          )
      }
      let available = (self.config.list_models)()
      match validate_model_policy(policy, available) {
        Ok(_) => ()
        Err(msg) =>
          return @posoco.ToolOutcome::ToolReportedError(
            content=msg,
            structured=None,
          )
      }
      match save_model_policy(self.config.fs, self.config.policy_path, policy) {
        Ok(_) => {
          self.active.val = policy
          let payload = Json::object(
            Map::from_array([
              ("saved", Json::boolean(true)),
              ("policy_path", Json::string(self.config.policy_path)),
              ("policy", policy.to_json()),
            ]),
          )
          @posoco.ToolOutcome::Success(
            content=payload.stringify(),
            structured=Some(payload),
          )
        }
        Err(msg) =>
          @posoco.ToolOutcome::ToolReportedError(content=msg, structured=None)
      }
    }
    other => raise @posoco.RuntimeError::UnknownTool(other)
  }
}
