///|
/// Reserved profile id: the one program-decided builtin preset meaning
/// "every deep-deferred extension". Manifest files may never claim it —
/// `all` is activated like any profile but is not authorable.
let reserved_profile_id : String = "all"

///|
/// A named intent package: which extensions, skills, MCP servers, and
/// operational instructions belong to one working mode.
///
/// - `id` doubles as the manifest file name stem and the activation
///   identity. It must be non-empty, contain no path separators, and must
///   not be the reserved id `all`.
/// - `description` is the one-sentence "when to activate" line the profile
///   menu shows; one content, two uses (menu + save flow).
/// - `exts` is the member extension id list, deduplicated preserving first
///   occurrence. An empty list is legal: a profile that activates no
///   deferred extension manuals.
/// - `skills` is the optional list of skill names whose instructions should
///   be disclosed with the profile activation in the same cache-write turn.
/// - `mcp_servers` is the optional list of MCP server names whose live tool
///   manuals/schemas should be disclosed on profile activation.
/// - `prompt` is the optional operational system-prompt body (e.g. Core
///   Mission, Critical Rules, Technical Deliverables, Workflow) injected
///   when the profile is activated.
/// - `category` groups related specialist profiles by division/domain.
/// - `user_invoked_only` hides the profile from the Turn-1 resident
///   `## Profiles` menu to preserve first-turn token economy while keeping
///   it activatable on demand.
/// - `layout_hint` is an optional host-defined visual stage layout preset
///   identifier (e.g. `"creator_studio"`, `"split_focus"`, `"default"`).
///   Terminal hosts ignore it; desktop hosts may morph their workspace layout
///   when the profile activates.
#derive(Eq, Debug)
pub(all) struct ProfileManifest {
  id : String
  name : String
  description : String
  exts : Array[String]
  skills : Array[String]
  mcp_servers : Array[String]
  prompt : String?
  category : String?
  user_invoked_only : Bool
  layout_hint : String?
}

///|
pub extend ProfileManifest with Eq::{not_equal, equal}

///|
pub extend ProfileManifest with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn ProfileManifest::ProfileManifest(
  id~ : String,
  name~ : String,
  description~ : String,
  exts~ : Array[String] = [],
  skills~ : Array[String] = [],
  mcp_servers~ : Array[String] = [],
  prompt~ : String? = None,
  category~ : String? = None,
  user_invoked_only~ : Bool = false,
  layout_hint~ : String? = None,
) -> ProfileManifest {
  {
    id,
    name,
    description,
    exts: dedupe_strings(exts),
    skills: dedupe_strings(skills),
    mcp_servers: dedupe_strings(mcp_servers),
    prompt: normalize_optional_text(prompt),
    category: normalize_optional_text(category),
    user_invoked_only,
    layout_hint: normalize_optional_text(layout_hint),
  }
}

///|
fn dedupe_strings(items : Array[String]) -> Array[String] {
  let out : Array[String] = []
  for item in items {
    if !item.is_empty() && !out.contains(item) {
      out.push(item)
    }
  }
  out
}

///|
fn normalize_optional_text(value : String?) -> String? {
  match value {
    Some(text) => if text.trim().is_empty() { None } else { Some(text) }
    None => None
  }
}

///|
fn parse_optional_string_array(
  fields : Map[String, Json],
  key : String,
) -> Result[Array[String], String] {
  let out : Array[String] = []
  match fields.get(key) {
    None | Some(Json::Null) => Ok(out)
    Some(Json::Array(items)) => {
      for item in items {
        match item {
          Json::String(s) =>
            if !s.is_empty() && !out.contains(s) {
              out.push(s)
            }
          _ =>
            return Err(
              "profile manifest field '\{key}' must contain only strings",
            )
        }
      }
      Ok(out)
    }
    Some(_) =>
      Err("profile manifest field '\{key}' must be an array of strings")
  }
}

///|
fn parse_optional_string(
  fields : Map[String, Json],
  key : String,
) -> Result[String?, String] {
  match fields.get(key) {
    None | Some(Json::Null) => Ok(None)
    Some(Json::String(s)) => Ok(normalize_optional_text(Some(s)))
    Some(_) => Err("profile manifest field '\{key}' must be a string")
  }
}

///|
fn parse_optional_bool(
  fields : Map[String, Json],
  key : String,
) -> Result[Bool, String] {
  match fields.get(key) {
    None | Some(Json::Null) => Ok(false)
    Some(Json::True) => Ok(true)
    Some(Json::False) => Ok(false)
    Some(_) => Err("profile manifest field '\{key}' must be a boolean")
  }
}

///|
/// Parse a profile manifest from JSON. The value must be an object with
/// string fields `id` / `name` / `description` and a string array `exts`;
/// optional fields `skills` (string array), `mcp_servers` or `mcp` (string
/// array), `prompt` (string), `category` (string), and `user_invoked_only`
/// (boolean) are also validated when present.
pub fn parse_profile_manifest(value : Json) -> Result[ProfileManifest, String] {
  let fields = match value {
    Json::Object(fields) => fields
    _ => return Err("profile manifest must be a JSON object")
  }
  let id = match fields.get("id") {
    Some(Json::String(id)) =>
      if id.length() == 0 {
        return Err("profile manifest field 'id' must be non-empty")
      } else if id.contains("/") || id.contains("\\") {
        return Err(
          "profile manifest id '\{id}' must not contain path separators",
        )
      } else if id == reserved_profile_id {
        return Err("profile manifest id '\{id}' is reserved")
      } else {
        id
      }
    Some(_) => return Err("profile manifest field 'id' must be a string")
    None => return Err("profile manifest is missing field 'id'")
  }
  let name = match fields.get("name") {
    Some(Json::String(name)) =>
      if name.length() == 0 {
        return Err("profile manifest field 'name' must be non-empty")
      } else {
        name
      }
    Some(_) => return Err("profile manifest field 'name' must be a string")
    None => return Err("profile manifest is missing field 'name'")
  }
  let description = match fields.get("description") {
    Some(Json::String(description)) =>
      if description.length() == 0 {
        return Err("profile manifest field 'description' must be non-empty")
      } else {
        description
      }
    Some(_) =>
      return Err("profile manifest field 'description' must be a string")
    None => return Err("profile manifest is missing field 'description'")
  }
  let exts : Array[String] = []
  match fields.get("exts") {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::String(ext) => if !exts.contains(ext) { exts.push(ext) }
          _ =>
            return Err(
              "profile manifest field 'exts' must contain only strings",
            )
        }
      }
    Some(_) =>
      return Err("profile manifest field 'exts' must be an array of strings")
    None => return Err("profile manifest is missing field 'exts'")
  }
  let skills = match parse_optional_string_array(fields, "skills") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let mcp_servers = if fields.contains("mcp_servers") {
    match parse_optional_string_array(fields, "mcp_servers") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
  } else {
    match parse_optional_string_array(fields, "mcp") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
  }
  let prompt = match parse_optional_string(fields, "prompt") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let category = match parse_optional_string(fields, "category") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let user_invoked_only = match
    parse_optional_bool(fields, "user_invoked_only") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let layout_hint = match parse_optional_string(fields, "layout_hint") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  Ok({
    id,
    name,
    description,
    exts,
    skills,
    mcp_servers,
    prompt,
    category,
    user_invoked_only,
    layout_hint,
  })
}

///|
/// Serialize back to the manifest JSON shape. The host persists exactly this
/// through the `ProfileStore` seam and `parse_profile_manifest` reads it
/// back — the two functions share one file format. Optional fields are
/// omitted when empty/default so minimal manifests keep their exact 4-field
/// wire format.
pub fn ProfileManifest::to_json(self : ProfileManifest) -> Json {
  let pairs : Array[(String, Json)] = [
    ("id", Json::string(self.id)),
    ("name", Json::string(self.name)),
    ("description", Json::string(self.description)),
    ("exts", Json::array(self.exts.map(fn(ext) { Json::string(ext) }))),
  ]
  if !self.skills.is_empty() {
    pairs.push(
      ("skills", Json::array(self.skills.map(fn(s) { Json::string(s) }))),
    )
  }
  if !self.mcp_servers.is_empty() {
    pairs.push(
      (
        "mcp_servers",
        Json::array(self.mcp_servers.map(fn(m) { Json::string(m) })),
      ),
    )
  }
  match self.prompt {
    Some(p) if !p.trim().is_empty() => pairs.push(("prompt", Json::string(p)))
    _ => ()
  }
  match self.category {
    Some(c) if !c.trim().is_empty() => pairs.push(("category", Json::string(c)))
    _ => ()
  }
  if self.user_invoked_only {
    pairs.push(("user_invoked_only", Json::boolean(true)))
  }
  match self.layout_hint {
    Some(hint) if !hint.trim().is_empty() =>
      pairs.push(("layout_hint", Json::string(hint)))
    _ => ()
  }
  Json::object(Map::from_array(pairs))
}
