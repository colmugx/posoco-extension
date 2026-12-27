///|
pub const TEAM_EXTENSION_ID : String = "posoco_ext_team"

///|
pub const TEAM_ROSTER_KEY : String = "roster"

///|
pub const TEAM_PROPOSAL_KEY_PREFIX : String = "recruit:"

///|
pub fn team_roster_kind() -> @posoco.UiResourceKind {
  @posoco.UiResourceKind::custom(
    namespace_=TEAM_EXTENSION_ID,
    name="roster",
    schema_version=1,
  )
}

///|
pub fn team_recruit_proposal_kind() -> @posoco.UiResourceKind {
  @posoco.UiResourceKind::custom(
    namespace_=TEAM_EXTENSION_ID,
    name="recruit_proposal",
    schema_version=1,
  )
}

///|
/// Execution backend for one team member.
/// `NativeSession` runs directly inside the host's Posoco runtime;
/// `AcpClient` reserves a clean seam for connecting to external ACP servers
/// (e.g., Codex) while the host retains tools and session persistence.
#derive(Eq, Debug)
pub(all) enum TeamBackend {
  NativeSession
  AcpClient(endpoint~ : String, agent_id~ : String)
}

///|
pub extend TeamBackend with Eq::{equal, not_equal}

///|
pub extend TeamBackend with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn TeamBackend::to_json(self : TeamBackend) -> Json {
  match self {
    NativeSession =>
      Json::object(Map::from_array([("kind", Json::string("native_session"))]))
    AcpClient(endpoint~, agent_id~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("acp_client")),
          ("endpoint", Json::string(endpoint)),
          ("agent_id", Json::string(agent_id)),
        ]),
      )
  }
}

///|
pub fn TeamBackend::from_json(raw : Json?) -> TeamBackend {
  match raw {
    Some(Json::Object(fields)) =>
      match fields.get("kind") {
        Some(Json::String("acp_client")) => {
          let endpoint = match fields.get("endpoint") {
            Some(Json::String(s)) => s
            _ => ""
          }
          let agent_id = match fields.get("agent_id") {
            Some(Json::String(s)) => s
            _ => ""
          }
          AcpClient(endpoint~, agent_id~)
        }
        _ => NativeSession
      }
    _ => NativeSession
  }
}

///|
#derive(Eq, Debug)
pub(all) enum MemberStatus {
  Idle
  Busy(task_summary~ : String, workspace~ : String?)
}

///|
pub extend MemberStatus with Eq::{equal, not_equal}

///|
pub extend MemberStatus with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn MemberStatus::to_json(self : MemberStatus) -> Json {
  match self {
    Idle => Json::object(Map::from_array([("kind", Json::string("idle"))]))
    Busy(task_summary~, workspace~) => {
      let fields : Array[(String, Json)] = [
        ("kind", Json::string("busy")),
        ("task_summary", Json::string(task_summary)),
      ]
      match workspace {
        Some(w) if !w.is_empty() => fields.push(("workspace", Json::string(w)))
        _ => ()
      }
      Json::object(Map::from_array(fields))
    }
  }
}

///|
/// One configurable team partner (Critter / 乐手 / こびと / Agile role).
#derive(Eq, Debug)
pub(all) struct TeamMember {
  id : String
  name : String
  avatar : String
  role_title : String
  personality : String
  system_prompt : String
  skills : Array[String]
  visible_workspaces : Array[String]
  model : String?
  effort : String?
  backend : TeamBackend
  status : MemberStatus
  metadata : Json?
  created_at_ms : Int64
  updated_at_ms : Int64
}

///|
pub extend TeamMember with Eq::{equal, not_equal}

///|
pub extend TeamMember with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn TeamMember::copy_detached(self : TeamMember) -> TeamMember {
  {
    ..self,
    skills: self.skills.copy(),
    visible_workspaces: self.visible_workspaces.copy(),
  }
}

///|
pub fn TeamMember::to_json(self : TeamMember) -> Json {
  let fields : Array[(String, Json)] = [
    ("id", Json::string(self.id)),
    ("name", Json::string(self.name)),
    ("avatar", Json::string(self.avatar)),
    ("role_title", Json::string(self.role_title)),
    ("personality", Json::string(self.personality)),
    ("system_prompt", Json::string(self.system_prompt)),
    ("skills", Json::array(self.skills.map(fn(s) { Json::string(s) }))),
    (
      "visible_workspaces",
      Json::array(self.visible_workspaces.map(fn(w) { Json::string(w) })),
    ),
    ("backend", self.backend.to_json()),
    ("status", self.status.to_json()),
    ("created_at_ms", Json::number(self.created_at_ms.to_double())),
    ("updated_at_ms", Json::number(self.updated_at_ms.to_double())),
  ]
  match self.model {
    Some(v) if !v.is_empty() => fields.push(("model", Json::string(v)))
    _ => ()
  }
  match self.effort {
    Some(v) if !v.is_empty() => fields.push(("effort", Json::string(v)))
    _ => ()
  }
  match self.metadata {
    Some(v) => fields.push(("metadata", v))
    None => ()
  }
  Json::object(Map::from_array(fields))
}

///|
fn opt_str(fields : Map[String, Json], key : String) -> String? {
  match fields.get(key) {
    Some(Json::String(s)) => {
      let trimmed = s.trim().to_owned()
      if trimmed.is_empty() {
        None
      } else {
        Some(trimmed)
      }
    }
    _ => None
  }
}

///|
fn str_array(fields : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match fields.get(key) {
    Some(Json::Array(items)) =>
      for item in items {
        if item is Json::String(s) {
          let trimmed = s.trim().to_owned()
          if !trimmed.is_empty() && !out.contains(trimmed) {
            out.push(trimmed)
          }
        }
      }
    _ => ()
  }
  out
}

///|
pub fn TeamMember::from_json(raw : Json) -> Result[TeamMember, String] {
  guard raw is Json::Object(fields) else {
    return Err("team member must be a JSON object")
  }
  let id = match opt_str(fields, "id") {
    Some(v) => v
    None => return Err("team member missing 'id'")
  }
  let name = match opt_str(fields, "name") {
    Some(v) => v
    None => return Err("team member missing 'name'")
  }
  let avatar = opt_str(fields, "avatar").unwrap_or("sparkles")
  let role_title = opt_str(fields, "role_title").unwrap_or("")
  let personality = match fields.get("personality") {
    Some(Json::String(s)) => s
    _ => ""
  }
  let system_prompt = match fields.get("system_prompt") {
    Some(Json::String(s)) => s
    _ => ""
  }
  let created_at_ms = match fields.get("created_at_ms") {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => 0L
  }
  let updated_at_ms = match fields.get("updated_at_ms") {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => created_at_ms
  }
  Ok({
    id,
    name,
    avatar,
    role_title,
    personality,
    system_prompt,
    skills: str_array(fields, "skills"),
    visible_workspaces: str_array(fields, "visible_workspaces"),
    model: opt_str(fields, "model"),
    effort: opt_str(fields, "effort"),
    backend: TeamBackend::from_json(fields.get("backend")),
    status: Idle,
    metadata: fields.get("metadata"),
    created_at_ms,
    updated_at_ms,
  })
}

///|
/// Auto-recruit suggestion surfaced as a persistent Transcript Card.
/// `status` transitions `"pending"` -> `"accepted"` | `"dismissed"` so the card
/// stays visible in the transcript with a settled status line.
#derive(Eq, Debug)
pub(all) struct RecruitProposal {
  proposal_id : String
  headline : String
  reason : String
  candidate : TeamMember
  status : String
}

///|
pub extend RecruitProposal with Eq::{equal, not_equal}

///|
pub extend RecruitProposal with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn RecruitProposal::to_card_body_json(self : RecruitProposal) -> Json {
  Json::object(
    Map::from_array([
      ("surface", Json::string("transcript_card")),
      ("proposal_id", Json::string(self.proposal_id)),
      ("headline", Json::string(self.headline)),
      ("reason", Json::string(self.reason)),
      ("status", Json::string(self.status)),
      ("candidate", self.candidate.to_json()),
    ]),
  )
}

///|
#derive(Eq, Debug)
pub(all) struct TeamSnapshot {
  revision : Int64
  members : Array[TeamMember]
}

///|
pub extend TeamSnapshot with Eq::{equal, not_equal}

///|
pub extend TeamSnapshot with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn TeamSnapshot::empty() -> TeamSnapshot {
  { revision: 0L, members: [], }
}

///|
pub fn TeamSnapshot::copy_detached(self : TeamSnapshot) -> TeamSnapshot {
  {
    revision: self.revision,
    members: self.members.map(fn(m) { m.copy_detached() }),
  }
}

///|
pub fn TeamSnapshot::to_roster_body_json(self : TeamSnapshot) -> Json {
  Json::object(
    Map::from_array([
      ("surface", Json::string("roster")),
      ("revision", Json::number(self.revision.to_double())),
      ("members", Json::array(self.members.map(fn(m) { m.to_json() }))),
    ]),
  )
}
