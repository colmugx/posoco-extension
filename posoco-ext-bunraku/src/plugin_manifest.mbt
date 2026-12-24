///|
/// Bunraku plugin manifest schema aligned with `colmugx/elyra`'s `wit/tool.wit`
/// and `wit/channel.wit` capability model so plugins authored for Elyra, Cetas,
/// or Scena share one declarative manifest across Wasm, JS (`moejs`), and Lua.

///|
#derive(Debug, Eq)
pub(all) enum PluginKind {
  Tool
  Channel
}

///|
#derive(Debug, Eq)
pub(all) struct PluginPermissions {
  workspace_read_roots : Array[String]
  workspace_write_roots : Array[String]
  http_allow_hosts : Array[String]
  io_command_aliases : Array[String]
  channel_allowed_paths : Array[String]
  channel_allow_polling : Bool
  allowed_host_tools : Array[String]
}

///|
pub fn PluginPermissions::none() -> PluginPermissions {
  {
    workspace_read_roots: [],
    workspace_write_roots: [],
    http_allow_hosts: [],
    io_command_aliases: [],
    channel_allowed_paths: [],
    channel_allow_polling: false,
    allowed_host_tools: [],
  }
}

///|
pub fn PluginPermissions::is_high_risk(self : PluginPermissions) -> Bool {
  !self.io_command_aliases.is_empty() || !self.workspace_write_roots.is_empty()
}

///|
#derive(Debug, Eq)
pub(all) struct PluginManifest {
  plugin_id : String
  version : String
  kind : PluginKind
  guest_kind : GuestKind
  description : String
  entry_ref : String
  export_name : String
  wit_world : String?
  permissions : PluginPermissions
}

///|
fn pm_str(fields : Map[String, Json], key : String) -> String {
  match fields.get(key) {
    Some(Json::String(s)) => s.trim().to_owned()
    _ => ""
  }
}

///|
fn pm_str_array(fields : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match fields.get(key) {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::String(s) if !s.trim().is_empty() =>
            out.push(s.trim().to_owned())
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn pm_bool(fields : Map[String, Json], key : String) -> Bool {
  match fields.get(key) {
    Some(Json::True) => true
    _ => false
  }
}

///|
fn decode_permissions(perm_json : Json) -> PluginPermissions {
  let fields = match perm_json {
    Json::Object(f) => f
    _ => return PluginPermissions::none()
  }
  let workspace_read_roots = match fields.get("workspace_read") {
    Some(Json::Object(ws)) if pm_bool(ws, "enabled") =>
      pm_str_array(ws, "allowed_roots")
    _ => []
  }
  let workspace_write_roots = match fields.get("workspace_write") {
    Some(Json::Object(ws)) if pm_bool(ws, "enabled") =>
      pm_str_array(ws, "allowed_roots")
    _ => []
  }
  let http_allow_hosts : Array[String] = []
  match fields.get("http") {
    Some(Json::Object(http)) if pm_bool(http, "enabled") =>
      match http.get("allow") {
        Some(Json::Array(rules)) =>
          for r in rules {
            match r {
              Json::Object(rm) => {
                let h = pm_str(rm, "host")
                if !h.is_empty() {
                  http_allow_hosts.push(h)
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  let io_command_aliases : Array[String] = []
  match fields.get("io") {
    Some(Json::Object(io)) if pm_bool(io, "enabled") =>
      match io.get("commands") {
        Some(Json::Array(cmds)) =>
          for c in cmds {
            match c {
              Json::Object(cm) => {
                let a = pm_str(cm, "alias")
                if !a.is_empty() {
                  io_command_aliases.push(a)
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  let (channel_allowed_paths, channel_allow_polling) = match
    fields.get("channel") {
    Some(Json::Object(ch)) =>
      (pm_str_array(ch, "allowed_paths"), pm_bool(ch, "allow_polling"))
    _ => ([], false)
  }
  let allowed_host_tools = pm_str_array(fields, "allowed_host_tools")
  {
    workspace_read_roots,
    workspace_write_roots,
    http_allow_hosts,
    io_command_aliases,
    channel_allowed_paths,
    channel_allow_polling,
    allowed_host_tools,
  }
}

///|
/// Decode a plugin capability manifest JSON (compatible with `colmugx/elyra`'s
/// `capability.json` for `tool` and `channel` plugins, plus JS/Lua entries).
pub fn decode_plugin_manifest(json : Json) -> Result[PluginManifest, String] {
  let root = match json {
    Json::Object(f) => f
    _ => return Err("plugin manifest must be a JSON object")
  }
  let kind = match pm_str(root, "type") {
    "tool" | "" => PluginKind::Tool
    "channel" => PluginKind::Channel
    other =>
      return Err(
        "plugin manifest type must be 'tool' or 'channel', got: " + other,
      )
  }
  let plugin_id = {
    let pid = pm_str(root, "plugin_id")
    if !pid.is_empty() {
      pid
    } else {
      pm_str(root, "tool_id")
    }
  }
  if plugin_id.is_empty() {
    return Err("plugin manifest requires non-empty plugin_id or tool_id")
  }
  let version = {
    let v = pm_str(root, "version")
    if v.is_empty() {
      "0.1.0"
    } else {
      v
    }
  }
  let description = pm_str(root, "description")
  let permissions = match root.get("permissions") {
    Some(p) => decode_permissions(p)
    None => PluginPermissions::none()
  }
  let (guest_kind, entry_ref, export_name, wit_world) = match
    root.get("entry") {
    Some(Json::Object(entry)) =>
      match entry.get("wasm") {
        Some(Json::Object(w)) => {
          let cref = pm_str(w, "component_ref")
          let ename = {
            let e = pm_str(w, "export_name")
            if e.is_empty() {
              "execute"
            } else {
              e
            }
          }
          let world = {
            let ww = pm_str(w, "wit_world")
            if ww.is_empty() {
              None
            } else {
              Some(ww)
            }
          }
          (GuestKind::Wasm, cref, ename, world)
        }
        _ =>
          match entry.get("js") {
            Some(Json::Object(j)) => {
              let script_ref = pm_str(j, "script_ref")
              let ename = {
                let e = pm_str(j, "export_name")
                if e.is_empty() {
                  "execute"
                } else {
                  e
                }
              }
              (GuestKind::Js, script_ref, ename, None)
            }
            _ =>
              match entry.get("lua") {
                Some(Json::Object(l)) => {
                  let script_ref = pm_str(l, "script_ref")
                  let ename = {
                    let e = pm_str(l, "export_name")
                    if e.is_empty() {
                      "execute"
                    } else {
                      e
                    }
                  }
                  (GuestKind::Lua, script_ref, ename, None)
                }
                _ =>
                  return Err(
                    "plugin manifest entry must declare wasm, js, or lua",
                  )
              }
          }
      }
    _ => return Err("plugin manifest missing 'entry' object")
  }
  if entry_ref.is_empty() {
    return Err("plugin manifest entry missing component_ref or script_ref")
  }
  Ok({
    plugin_id,
    version,
    kind,
    guest_kind,
    description,
    entry_ref,
    export_name,
    wit_world,
    permissions,
  })
}
