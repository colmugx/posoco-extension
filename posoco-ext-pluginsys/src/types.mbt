///|
/// Host-agnostic data types and callback trait for `posoco-ext-pluginsys`.
///
/// P1 exposes sandboxed user plugins as Posoco `ToolProvider` (deferred behind
/// `LazyTools`) and `PipelineHook` (`before_tool`, narrow tail-only
/// `before_model`, `on_post_event`, `on_turn_begin`, `on_turn_end`).
/// P2 reserves `notify_observer` as a default no-op seam.

///|
pub const PLUGINSYS_TOOLS_EXT_ID : String = "posoco_ext_pluginsys_tools"

///|
pub const PLUGINSYS_HOOKS_EXT_ID : String = "posoco_ext_pluginsys_hooks"

///|
pub const DEFAULT_PLUGIN_TOOL_CATEGORY : String = "plugin_tool"

///|
/// Lifecycle stage subscribed by a user plugin hook.
#derive(Debug, Eq)
pub(all) enum PluginHookStage {
  BeforeTool
  BeforeModel
  OnPostEvent
  OnTurnBegin
  OnTurnEnd
}

///|
pub fn PluginHookStage::parse(raw : String) -> PluginHookStage? {
  match raw.trim().to_lower() {
    "before_tool" | "beforetool" => Some(BeforeTool)
    "before_model" | "beforemodel" => Some(BeforeModel)
    "on_post_event" | "onpostevent" | "post_event" => Some(OnPostEvent)
    "on_turn_begin" | "onturnbegin" | "turn_begin" => Some(OnTurnBegin)
    "on_turn_end" | "onturnend" | "turn_end" => Some(OnTurnEnd)
    _ => None
  }
}

///|
pub fn PluginHookStage::to_wire_name(self : PluginHookStage) -> String {
  match self {
    BeforeTool => "before_tool"
    BeforeModel => "before_model"
    OnPostEvent => "on_post_event"
    OnTurnBegin => "on_turn_begin"
    OnTurnEnd => "on_turn_end"
  }
}

///|
/// Metadata for one agent-callable tool contributed by an enabled plugin.
#derive(Debug, Eq)
pub(all) struct PluginToolSpec {
  plugin_id : String
  name : String
  description : String
  parameters : Json
  category : String
}

///|
/// Metadata for one `PipelineHook` subscription contributed by an enabled plugin.
#derive(Debug, Eq)
pub(all) struct PluginHookSpec {
  plugin_id : String
  stage : PluginHookStage
  tool_filter : Array[String]
  fail_closed : Bool
}

///|
/// Snapshot of all enabled plugin tools and hooks pushed by the host runtime.
#derive(Debug, Eq)
pub(all) struct PluginCatalog {
  tools : Array[PluginToolSpec]
  hooks : Array[PluginHookSpec]
}

///|
pub fn PluginCatalog::empty() -> PluginCatalog {
  { tools: [], hooks: [], }
}

///|
fn j_str(fields : Map[String, Json], key : String) -> String {
  match fields.get(key) {
    Some(Json::String(s)) => s.trim().to_owned()
    _ => ""
  }
}

///|
fn j_bool(fields : Map[String, Json], key : String, default_val : Bool) -> Bool {
  match fields.get(key) {
    Some(Json::True) => true
    Some(Json::False) => false
    _ => default_val
  }
}

///|
fn j_str_array(fields : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match fields.get(key) {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::String(s) => {
            let trimmed = s.trim().to_owned()
            if !trimmed.is_empty() {
              out.push(trimmed)
            }
          }
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn default_object_schema() -> Json {
  Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      ("properties", Json::object(Map::from_array([]))),
    ]),
  )
}

///|
pub fn PluginCatalog::from_json(json : Json) -> PluginCatalog {
  let root = match json {
    Json::Object(f) => f
    _ => return PluginCatalog::empty()
  }
  let tools : Array[PluginToolSpec] = []
  match root.get("tools") {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::Object(f) => {
            let plugin_id = j_str(f, "plugin_id")
            let name = j_str(f, "name")
            if !plugin_id.is_empty() && !name.is_empty() {
              let description = j_str(f, "description")
              let parameters = match f.get("parameters") {
                Some(Json::Object(_) as p) => p
                _ => default_object_schema()
              }
              let cat = j_str(f, "category")
              tools.push({
                plugin_id,
                name,
                description,
                parameters,
                category: if cat.is_empty() {
                  DEFAULT_PLUGIN_TOOL_CATEGORY
                } else {
                  cat
                },
              })
            }
          }
          _ => ()
        }
      }
    _ => ()
  }
  let hooks : Array[PluginHookSpec] = []
  match root.get("hooks") {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::Object(f) => {
            let plugin_id = j_str(f, "plugin_id")
            match PluginHookStage::parse(j_str(f, "stage")) {
              Some(stage) if !plugin_id.is_empty() =>
                hooks.push({
                  plugin_id,
                  stage,
                  tool_filter: j_str_array(f, "tool_filter"),
                  fail_closed: j_bool(f, "fail_closed", false),
                })
              _ => ()
            }
          }
          _ => ()
        }
      }
    _ => ()
  }
  { tools, hooks, }
}

///|
/// Result returned by `PluginSysHost::invoke_tool`.
#derive(Debug, Eq)
pub(all) struct PluginToolResult {
  content : String
  is_error : Bool
  structured : Json?
}

///|
/// Decision returned by `PluginSysHost::eval_before_tool`.
#derive(Debug, Eq)
pub(all) enum PluginHookDecision {
  Approve
  ApproveAfterConsent(scope~ : String)
  Reject(reason~ : String)
}

///|
/// Narrow tail-only result returned by `PluginSysHost::eval_before_model`.
/// Historical messages are never rewritten so prompt caches stay intact.
#derive(Debug, Eq)
pub(all) struct PluginBeforeModelResult {
  append_ephemeral_context : String?
  abort_reason : String?
}

///|
pub fn PluginBeforeModelResult::empty() -> PluginBeforeModelResult {
  { append_ephemeral_context: None, abort_reason: None, }
}

///|
/// Host bridge trait executing sandboxed user plugin tools and hooks.
pub(open) trait PluginSysHost {
  async fn invoke_tool(
    Self,
    plugin_id : String,
    tool_name : String,
    arguments : Json,
  ) -> Result[PluginToolResult, String] noraise
  async fn eval_before_tool(
    Self,
    plugin_id : String,
    tool_name : String,
    call_id : String,
    arguments : Json,
  ) -> Result[PluginHookDecision, String] noraise
  async fn eval_before_model(
    Self,
    plugin_id : String,
    last_user_text : String,
    message_count : Int32,
  ) -> Result[PluginBeforeModelResult, String] noraise
  async fn notify_post_event(
    Self,
    plugin_id : String,
    stage : String,
    payload : Json,
  ) -> Unit noraise
  async fn notify_turn(Self, plugin_id : String, phase : String) -> Unit noraise
  /// Reserved P2 seam for coarse-grained read-only observer events.
  fn notify_observer(
    Self,
    _plugin_id : String,
    _event : String,
    _payload : Json,
  ) -> Unit = _
}

///|
impl PluginSysHost with fn notify_observer(
  _self,
  _plugin_id : String,
  _event : String,
  _payload : Json,
) -> Unit {
  ()
}
