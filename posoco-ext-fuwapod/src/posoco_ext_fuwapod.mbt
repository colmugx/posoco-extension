///|
/// posoco-ext-fuwapod — location-agnostic persistent compute node extension.
/// Hosts (`cetas`, `scena`, or community Posoco apps) supply any `FuwapodBackend`
/// backed by `colmugx/fuwapod` and mount this extension independently or under
/// a deferred tool catalog.

///|
pub const EXTENSION_ID : String = "posoco_ext_fuwapod"

///|
#derive(Debug, Eq)
pub(all) enum PodLifecycleState {
  Provisioning
  Running
  NeedsHuman(kind~ : String, detail~ : String)
  Suspended
  Stopped
  Failed(String)
}

///|
pub fn PodLifecycleState::status_word(self : PodLifecycleState) -> String {
  match self {
    Provisioning => "provisioning"
    Running => "running"
    NeedsHuman(..) => "needs_human"
    Suspended => "suspended"
    Stopped => "stopped"
    Failed(_) => "failed"
  }
}

///|
#derive(Debug, Eq)
pub(all) struct PodDisplayDescriptor {
  kind : String
  target_id : String
  width : Int32
  height : Int32
}

///|
#derive(Debug, Eq)
pub(all) struct PodSnapshot {
  node_uri : String
  trust_domain : String
  state : PodLifecycleState
  enforce_fuwabox : Bool
  displays : Array[PodDisplayDescriptor]
  cdp_endpoint : String?
}

///|
#derive(Debug, Eq)
pub(all) struct PodExecOutput {
  exit_code : Int32
  stdout : String
  stderr : String
}

///|
/// Host-supplied backend contract implemented on top of `colmugx/fuwapod`
/// (`PodDaemon`, `PodRegistry`, or Scena's Go `pod_host/`).
pub(open) trait FuwapodBackend {
  async fn snapshot(Self) -> Result[PodSnapshot, String] noraise
  async fn exec(Self, program : String, args : Array[String], cwd : String?) -> Result[
    PodExecOutput,
    String,
  ] noraise
  async fn read_file(Self, path : String) -> Result[String, String] noraise
  async fn write_file(Self, path : String, content : String) -> Result[
    Unit,
    String,
  ] noraise
  async fn request_takeover(Self, kind : String, detail : String) -> Result[
    PodSnapshot,
    String,
  ] noraise
}

///|
pub struct FuwapodExtension {
  backend : &FuwapodBackend
  session_id : String
}

///|
pub fn FuwapodExtension::new(
  backend : &FuwapodBackend,
  session_id~ : String = "",
) -> FuwapodExtension {
  { backend, session_id, }
}

///|
/// Build a semantic Posoco `UiResourceDraft` (`posoco_ext_fuwapod:pod@1`) so
/// terminal hosts (Cetas) and desktop hosts (Scena + Band Mode) render live
/// Pod status and one-click human takeover surfaces natively.
pub fn pod_ui_resource_draft(
  snap : PodSnapshot,
  session_id~ : String = "",
) -> @posoco.UiResourceDraft {
  let scope = if session_id.trim().is_empty() {
    @posoco.UiResourceScope::AgentScope
  } else {
    @posoco.UiResourceScope::SessionScope(id=session_id)
  }
  let actions : Array[@posoco.UiActionSpec] = []
  let (takeover_kind, takeover_detail, title) = match snap.state {
    NeedsHuman(kind~, detail~) => {
      actions.push({
        id: "open_mirror",
        label: "Open Pod Screen",
        payload: @posoco.UiActionPayloadKind::NoPayload,
      })
      actions.push({
        id: "hand_back",
        label: "Hand Back to Agent",
        payload: @posoco.UiActionPayloadKind::NoPayload,
      })
      (kind, detail, "Pod Needs Human (" + kind + ")")
    }
    Running => {
      actions.push({
        id: "open_mirror",
        label: "Inspect Screen",
        payload: @posoco.UiActionPayloadKind::NoPayload,
      })
      actions.push({
        id: "suspend",
        label: "Suspend Pod",
        payload: @posoco.UiActionPayloadKind::NoPayload,
      })
      ("", "", "Fuwapod (" + snap.trust_domain + ")")
    }
    Suspended => {
      actions.push({
        id: "resume",
        label: "Resume Pod",
        payload: @posoco.UiActionPayloadKind::NoPayload,
      })
      ("", "", "Fuwapod Suspended (" + snap.trust_domain + ")")
    }
    _ => ("", "", "Fuwapod (" + snap.state.status_word() + ")")
  }
  let display_rows = snap.displays.map(fn(d) {
    Json::object(
      Map::from_array([
        ("kind", Json::string(d.kind)),
        ("target_id", Json::string(d.target_id)),
        ("width", Json::number(d.width.to_double())),
        ("height", Json::number(d.height.to_double())),
      ]),
    )
  })
  let cdp_json = match snap.cdp_endpoint {
    Some(ep) => Json::string(ep)
    None => Json::null()
  }
  @posoco.UiResourceDraft::new(
    key="fuwapod_status",
    kind=@posoco.UiResourceKind::custom(
      namespace_=EXTENSION_ID,
      name="pod",
      schema_version=1,
    ),
    scope~,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title~,
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("pod_card")),
          ("node_uri", Json::string(snap.node_uri)),
          ("trust_domain", Json::string(snap.trust_domain)),
          ("state", Json::string(snap.state.status_word())),
          ("enforce_fuwabox", Json::boolean(snap.enforce_fuwabox)),
          ("takeover_kind", Json::string(takeover_kind)),
          ("takeover_detail", Json::string(takeover_detail)),
          ("displays", Json::array(display_rows)),
          ("cdp_endpoint", cdp_json),
        ]),
      ),
    ),
    actions~,
  )
}

///|
fn opt_str(fields : Map[String, Json], key : String) -> String? {
  match fields.get(key) {
    Some(Json::String(s)) if !s.trim().is_empty() => Some(s.trim().to_owned())
    _ => None
  }
}

///|
fn str_array(fields : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match fields.get(key) {
    Some(Json::Array(items)) =>
      for item in items {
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
fn pod_tool_defs() -> Array[@posoco.ToolDef] {
  let status_schema = Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      ("properties", Json::object(Map::from_array([]))),
    ]),
  )
  let exec_schema = Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      (
        "properties",
        Json::object(
          Map::from_array([
            (
              "program",
              Json::object(
                Map::from_array([
                  ("type", Json::string("string")),
                  (
                    "description",
                    Json::string("Executable to run inside the Pod."),
                  ),
                ]),
              ),
            ),
            (
              "args",
              Json::object(
                Map::from_array([
                  ("type", Json::string("array")),
                  (
                    "items",
                    Json::object(
                      Map::from_array([("type", Json::string("string"))]),
                    ),
                  ),
                ]),
              ),
            ),
            (
              "cwd",
              Json::object(
                Map::from_array([
                  ("type", Json::string("string")),
                  (
                    "description",
                    Json::string("Optional working directory inside the Pod."),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
      ("required", Json::array([Json::string("program")])),
    ]),
  )
  let files_schema = Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      (
        "properties",
        Json::object(
          Map::from_array([
            (
              "op",
              Json::object(
                Map::from_array([
                  ("type", Json::string("string")),
                  ("description", Json::string("Operation: 'read' or 'write'.")),
                ]),
              ),
            ),
            (
              "path",
              Json::object(
                Map::from_array([
                  ("type", Json::string("string")),
                  (
                    "description",
                    Json::string("Absolute path inside the Pod workspace."),
                  ),
                ]),
              ),
            ),
            (
              "content",
              Json::object(
                Map::from_array([
                  ("type", Json::string("string")),
                  (
                    "description",
                    Json::string("File content when op is 'write'."),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
      ("required", Json::array([Json::string("op"), Json::string("path")])),
    ]),
  )
  let takeover_schema = Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      (
        "properties",
        Json::object(
          Map::from_array([
            (
              "kind",
              Json::object(
                Map::from_array([
                  ("type", Json::string("string")),
                  (
                    "description",
                    Json::string(
                      "Reason category: login_required, two_factor_auth, captcha, or manual_review.",
                    ),
                  ),
                ]),
              ),
            ),
            (
              "detail",
              Json::object(
                Map::from_array([
                  ("type", Json::string("string")),
                  (
                    "description",
                    Json::string(
                      "Short human-facing explanation of what is needed.",
                    ),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
      ("required", Json::array([Json::string("kind"), Json::string("detail")])),
    ]),
  )
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("pod_status"),
      description="Inspect the active Fuwapod persistent compute node state, trust domain, live display streams, and isolated browser CDP endpoint.",
      input_schema=status_schema,
      owner=@posoco.OwnerId::unchecked(EXTENSION_ID),
      policy=@posoco.ExecutionPolicy::Parallel,
      provenance=Some(EXTENSION_ID),
    ),
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("pod_exec"),
      description="Execute a command inside the persistent Fuwapod compute node (protected by inner Fuwabox sandboxing).",
      input_schema=exec_schema,
      owner=@posoco.OwnerId::unchecked(EXTENSION_ID),
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some(EXTENSION_ID),
    ),
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("pod_files"),
      description="Read or write files inside the persistent Fuwapod workspace.",
      input_schema=files_schema,
      owner=@posoco.OwnerId::unchecked(EXTENSION_ID),
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some(EXTENSION_ID),
    ),
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("pod_request_takeover"),
      description="Pause agent execution in the Fuwapod and ask the human user to take over the Pod screen (e.g. for CAPTCHA, 2FA, or OAuth login).",
      input_schema=takeover_schema,
      owner=@posoco.OwnerId::unchecked(EXTENSION_ID),
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some(EXTENSION_ID),
    ),
  ]
}

///|
pub impl @posoco.ToolProvider for FuwapodExtension with fn list_tools(
  _self : FuwapodExtension,
) -> Array[@posoco.ToolDef] {
  pod_tool_defs()
}

///|
pub impl @posoco.ToolProvider for FuwapodExtension with fn execute(
  self : FuwapodExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let tool_name = ctx.name.to_string()
  let fields = match ctx.arguments {
    Json::Object(f) => f
    _ => Map::from_array([])
  }
  match tool_name {
    "pod_status" =>
      match self.backend.snapshot() {
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        Ok(snap) => {
          let meta = Json::object(
            Map::from_array([
              ("node_uri", Json::string(snap.node_uri)),
              ("trust_domain", Json::string(snap.trust_domain)),
              ("state", Json::string(snap.state.status_word())),
              ("enforce_fuwabox", Json::boolean(snap.enforce_fuwabox)),
              ("displays", Json::number(snap.displays.length().to_double())),
            ]),
          )
          @posoco.ToolOutcome::Success(
            content="Pod \{snap.node_uri} [domain=\{snap.trust_domain}] is \{snap.state.status_word()} (fuwabox=\{snap.enforce_fuwabox}).",
            structured=Some(meta),
          )
        }
      }
    "pod_exec" => {
      let program = match opt_str(fields, "program") {
        Some(p) => p
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="pod_exec requires a non-empty 'program'",
            structured=None,
          )
      }
      let args = str_array(fields, "args")
      let cwd = opt_str(fields, "cwd")
      match self.backend.exec(program, args, cwd) {
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        Ok(out) => {
          let meta = Json::object(
            Map::from_array([
              ("exit_code", Json::number(out.exit_code.to_double())),
              ("stdout", Json::string(out.stdout)),
              ("stderr", Json::string(out.stderr)),
            ]),
          )
          let summary = "exit_code=\{out.exit_code}\n\{out.stdout}"
          @posoco.ToolOutcome::Success(content=summary, structured=Some(meta))
        }
      }
    }
    "pod_files" => {
      let op = match opt_str(fields, "op") {
        Some(o) => o
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="pod_files requires 'op' ('read' or 'write')",
            structured=None,
          )
      }
      let path = match opt_str(fields, "path") {
        Some(p) => p
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="pod_files requires 'path'",
            structured=None,
          )
      }
      match op {
        "read" =>
          match self.backend.read_file(path) {
            Err(err) =>
              @posoco.ToolOutcome::ToolReportedError(
                content=err,
                structured=None,
              )
            Ok(text) =>
              @posoco.ToolOutcome::Success(content=text, structured=None)
          }
        "write" => {
          let content = match fields.get("content") {
            Some(Json::String(c)) => c
            _ =>
              return @posoco.ToolOutcome::ToolReportedError(
                content="pod_files write requires string 'content'",
                structured=None,
              )
          }
          match self.backend.write_file(path, content) {
            Err(err) =>
              @posoco.ToolOutcome::ToolReportedError(
                content=err,
                structured=None,
              )
            Ok(_) =>
              @posoco.ToolOutcome::Success(
                content="Wrote \{content.length()} chars to \{path}.",
                structured=None,
              )
          }
        }
        other =>
          @posoco.ToolOutcome::ToolReportedError(
            content="unsupported pod_files op: " + other,
            structured=None,
          )
      }
    }
    "pod_request_takeover" => {
      let kind = opt_str(fields, "kind").unwrap_or("manual_review")
      let detail = match opt_str(fields, "detail") {
        Some(d) => d
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="pod_request_takeover requires a non-empty 'detail'",
            structured=None,
          )
      }
      match self.backend.request_takeover(kind, detail) {
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(content=err, structured=None)
        Ok(snap) => {
          let meta = Json::object(
            Map::from_array([
              ("node_uri", Json::string(snap.node_uri)),
              ("state", Json::string(snap.state.status_word())),
              ("kind", Json::string(kind)),
              ("detail", Json::string(detail)),
            ]),
          )
          @posoco.ToolOutcome::Success(
            content="Human takeover requested on \{snap.node_uri} (\{kind}): \{detail}",
            structured=Some(meta),
          )
        }
      }
    }
    _ => raise @posoco.RuntimeError::UnknownTool(tool_name)
  }
}

///|
pub impl @posoco.Extension for FuwapodExtension with fn extension_id(
  _self : FuwapodExtension,
) -> String {
  EXTENSION_ID
}

///|
pub impl @posoco.Extension for FuwapodExtension with fn manifest(
  self : FuwapodExtension,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(id=EXTENSION_ID, tools=[self])
}

///|
pub extend FuwapodExtension with @posoco.ToolProvider::{list_tools, execute}

///|
pub extend FuwapodExtension with @posoco.Extension::{extension_id, manifest}
