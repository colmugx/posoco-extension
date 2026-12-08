///|
/// Session usage attribution for `/profile save`: an Observer that counts
/// successful tool executions per session. A deferred tool executes as its own
/// child call, so `ToolCallSucceeded` already names the real tool — the gateway
/// envelope (`tool_execute`) is never an attributable name and cannot
/// double-count.
///
/// Also records on-demand skill activations (`activate_skill`) and MCP server
/// tool calls (`<server>__<tool>`) per session so `/profile save` captures
/// skills, MCP servers, and extensions together.

///|
fn extract_skill_arg(arguments : Json) -> String? {
  match arguments {
    Json::Object(fields) =>
      match fields.get("name") {
        Some(Json::String(s)) if !s.trim().is_empty() =>
          Some(s.trim().to_owned())
        _ => None
      }
    _ => None
  }
}

///|
fn extract_mcp_server_prefix(tool_name : String) -> String? {
  match tool_name.find("__") {
    Some(idx) if idx > 0 => Some(tool_name[:idx].to_owned())
    _ => None
  }
}

///|
/// Watch committed tool results. Only successful executions count (failed,
/// rejected, and abandoned calls never attribute usage), only tools present
/// in the static attribution table count for extension usage, and everything
/// is keyed by session: a long-lived Agent serves many sessions, and an
/// unscoped bucket would corrupt every save — out-of-run diagnostics carrying
/// no scope are skipped.
pub impl @posoco.Observer for Profiles with fn on_event(
  self : Profiles,
  scope : @posoco.EventScope?,
  event : @posoco.TurnEvent,
) -> Unit {
  match event {
    @posoco.TurnEvent::ToolCallSucceeded(call~, ..) => {
      let session_id = match scope {
        Some(s) => s.session_id.to_string()
        None => return
      }
      let name = call.name.to_string()
      if name == "activate_skill" {
        match extract_skill_arg(call.arguments) {
          Some(skill_name) => {
            let list = match self.skill_usage.get(session_id) {
              Some(arr) => arr
              None => {
                let arr : Array[String] = []
                self.skill_usage[session_id] = arr
                arr
              }
            }
            if !list.contains(skill_name) {
              list.push(skill_name)
            }
          }
          None => ()
        }
      }
      match extract_mcp_server_prefix(name) {
        Some(server_name) =>
          match self.attribution.get(name) {
            Some("posoco_ext_mcp") | None => {
              let list = match self.mcp_usage.get(session_id) {
                Some(arr) => arr
                None => {
                  let arr : Array[String] = []
                  self.mcp_usage[session_id] = arr
                  arr
                }
              }
              if !list.contains(server_name) {
                list.push(server_name)
              }
            }
            _ => ()
          }
        None => ()
      }
      if self.attribution.contains(name) {
        let per_session = match self.usage.get(session_id) {
          Some(map) => map
          None => {
            let map : Map[String, Int32] = Map::from_array([])
            self.usage[session_id] = map
            map
          }
        }
        per_session[name] = match per_session.get(name) {
          Some(n) => n + 1
          None => 1
        }
      }
    }
    _ => ()
  }
}

///|
/// Aggregated ext usage for one session — the summarizer input for
/// `/profile save`. Counts are folded from tool names to ext ids through
/// the attribution table (tools with no owner are dropped), sorted by
/// count descending with ext id as the deterministic tie-break.
pub fn Profiles::session_usage(
  self : Profiles,
  session_id : String,
) -> Array[(String, Int32)] {
  let per_ext : Map[String, Int32] = Map::from_array([])
  match self.usage.get(session_id) {
    Some(tools) =>
      for name, count in tools {
        match self.attribution.get(name) {
          Some(ext_id) =>
            per_ext[ext_id] = match per_ext.get(ext_id) {
              Some(n) => n + count
              None => count
            }
          None => ()
        }
      }
    None => ()
  }
  let pairs : Array[(String, Int32)] = []
  for ext_id, count in per_ext {
    pairs.push((ext_id, count))
  }
  pairs.sort_by(fn(a, b) {
    if a.1 != b.1 {
      b.1 - a.1
    } else if a.0 < b.0 {
      -1
    } else if a.0 > b.0 {
      1
    } else {
      0
    }
  })
  pairs
}

///|
/// Activated skill names observed in `session_id` in first-activation order.
pub fn Profiles::session_skill_usage(
  self : Profiles,
  session_id : String,
) -> Array[String] {
  match self.skill_usage.get(session_id) {
    Some(skills) => skills.copy()
    None => []
  }
}

///|
/// MCP server names observed via `<server>__<tool>` executions in `session_id`.
pub fn Profiles::session_mcp_usage(
  self : Profiles,
  session_id : String,
) -> Array[String] {
  match self.mcp_usage.get(session_id) {
    Some(servers) => servers.copy()
    None => []
  }
}
