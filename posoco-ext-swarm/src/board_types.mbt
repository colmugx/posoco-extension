///|
/// Core types, JSON codecs, and orthogonal host trait (`SwarmSessionHost`)
/// for the persistent Board + P2P `@mention` Doorbell Swarm protocol.
/// Zero Scena coupling — reusable across any Posoco host.

///|
pub const SWARM_BOARD_KEY : String = "swarm_board"

///|
pub const SWARM_BOARD_KIND_NAME : String = "board"

///|
pub const SWARM_STALL_QUIET_MS : Int64 = 180000L

///|
pub const SWARM_STALL_REPEAT_MS : Int64 = 600000L

///|
pub const SWARM_STALL_MAX_ALERTS : Int32 = 3

///|
pub const SWARM_MAX_WAKE_POSTS : Int32 = 8

///|
#derive(Debug, Eq)
pub(all) enum SwarmMemberRole {
  Coordinator
  Worker
}

///|
pub fn SwarmMemberRole::as_word(self : SwarmMemberRole) -> String {
  match self {
    Coordinator => "coordinator"
    Worker => "worker"
  }
}

///|
pub fn SwarmMemberRole::parse(raw : String) -> SwarmMemberRole {
  match raw.trim().to_owned().to_lower() {
    "coordinator" => Coordinator
    _ => Worker
  }
}

///|
#derive(Debug, Eq)
pub(all) enum SwarmMemberState {
  Starting
  Working
  Waiting
  Blocked
  Stopped
  Killed
}

///|
pub fn SwarmMemberState::as_word(self : SwarmMemberState) -> String {
  match self {
    Starting => "starting"
    Working => "working"
    Waiting => "waiting"
    Blocked => "blocked"
    Stopped => "stopped"
    Killed => "killed"
  }
}

///|
pub fn SwarmMemberState::parse(raw : String) -> SwarmMemberState {
  match raw.trim().to_owned().to_lower() {
    "starting" => Starting
    "working" => Working
    "waiting" => Waiting
    "blocked" => Blocked
    "killed" => Killed
    _ => Stopped
  }
}

///|
#derive(Debug, Eq)
pub(all) enum SwarmPostKind {
  Brief
  Done
  Stall
  Nudge
  System
  Chat
}

///|
pub fn SwarmPostKind::as_word(self : SwarmPostKind) -> String {
  match self {
    Brief => "brief"
    Done => "done"
    Stall => "stall"
    Nudge => "nudge"
    System => "system"
    Chat => "chat"
  }
}

///|
pub fn SwarmPostKind::parse(raw : String) -> SwarmPostKind {
  match raw.trim().to_owned().to_lower() {
    "brief" => Brief
    "done" => Done
    "stall" => Stall
    "nudge" => Nudge
    "system" => System
    _ => Chat
  }
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmBoardPost {
  seq : Int32
  from : String
  to : Array[String]
  all : Bool
  channel : String
  kind : SwarmPostKind
  refs : Array[Int32]
  text : String
  created_at_ms : Int64
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmMember {
  name : String
  role : SwarmMemberRole
  parent : String
  group : String
  session_id : String
  channels : Array[String]
  state : SwarmMemberState
  done : Bool
  brief_seq : Int32
  last_read_seq : Int32
  woke_at : Int32
  nudged_at : Int32
  answered_seq : Int32
  workspace : SwarmWorkspaceLease?
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmPlan {
  goal : String
  steps : Array[String]
  updated_at_ms : Int64
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmMonitorState {
  last_activity_ms : Int64
  last_alert_ms : Int64
  alert_count : Int32
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmEdge {
  from : String
  to : String
  count : Int32
  last_seq : Int32
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmAsk {
  seq : Int32
  from : String
  to : Array[String]
  text : String
}

///|
#derive(Debug, Eq)
pub(all) struct SwarmBoardState {
  swarm_id : String
  coordinator_session_id : String
  title : String
  active : Bool
  created_at_ms : Int64
  next_seq : Int32
  channels : Array[String]
  members : Array[SwarmMember]
  posts : Array[SwarmBoardPost]
  plan : SwarmPlan?
  monitor : SwarmMonitorState
}

///|
/// Orthogonal host contract for managing persistent Swarm member sessions
/// and P2P `@mention` doorbell delivery (e.g. Scena's `SessionBus`).
pub(open) trait SwarmSessionHost {
  async fn spawn_member_session(
    Self,
    swarm_id : String,
    member_name : String,
    system_prompt : String,
    workspace : SwarmWorkspaceLease?,
    model_hint : String?,
  ) -> Result[String, String] noraise
  async fn deliver_to_member(
    Self,
    swarm_id : String,
    mbr : SwarmMember,
    message : String,
    dedupe_key : String,
  ) -> Result[Unit, String] noraise
  async fn cancel_member(Self, swarm_id : String, mbr : SwarmMember) -> Unit noraise
  async fn retire_member(Self, swarm_id : String, mbr : SwarmMember) -> Unit noraise
}

///|
fn json_str_array(raw : Json?) -> Array[String] {
  let out : Array[String] = []
  match raw {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::String(s) if !s.trim().is_empty() => out.push(s.trim().to_owned())
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn json_int_array(raw : Json?) -> Array[Int32] {
  let out : Array[Int32] = []
  match raw {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::Number(n, ..) => out.push(n.to_int())
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn lease_to_json(lease : SwarmWorkspaceLease?) -> Json {
  match lease {
    Some(l) =>
      Json::object({
        "lease_id": Json::string(l.lease_id),
        "provider": Json::string(l.provider),
        "workspace_path": Json::string(l.workspace_path),
        "branch": opt_str_json(l.branch),
        "read_only": Json::boolean(l.read_only),
      })
    None => Json::null()
  }
}

///|
fn lease_from_json(raw : Json?) -> SwarmWorkspaceLease? {
  match raw {
    Some(Json::Object(lf)) =>
      Some({
        lease_id: opt_str_field(lf, "lease_id").unwrap_or(""),
        provider: opt_str_field(lf, "provider").unwrap_or(""),
        workspace_path: opt_str_field(lf, "workspace_path").unwrap_or(""),
        branch: opt_str_field(lf, "branch"),
        read_only: opt_bool(lf, "read_only", true),
      })
    _ => None
  }
}

///|
pub fn SwarmBoardPost::to_json(self : SwarmBoardPost) -> Json {
  Json::object({
    "seq": Json::number(self.seq.to_double()),
    "from": Json::string(self.from),
    "to": Json::array(self.to.map(Json::string)),
    "all": Json::boolean(self.all),
    "channel": Json::string(self.channel),
    "kind": Json::string(self.kind.as_word()),
    "refs": Json::array(
      self.refs.map(fn(r) { Json::number(r.to_double()) }),
    ),
    "text": Json::string(self.text),
    "created_at_ms": Json::number(self.created_at_ms.to_double()),
  })
}

///|
pub fn SwarmBoardPost::from_json(raw : Json) -> Result[SwarmBoardPost, String] {
  let f = match raw {
    Json::Object(o) => o
    _ => return Err("board post must be a JSON object")
  }
  Ok({
    seq: int_field(f, "seq", 0),
    from: opt_str_field(f, "from").unwrap_or(""),
    to: json_str_array(f.get("to")),
    all: opt_bool(f, "all", false),
    channel: opt_str_field(f, "channel").unwrap_or(""),
    kind: opt_str_field(f, "kind")
    .map(SwarmPostKind::parse)
    .unwrap_or(SwarmPostKind::Chat),
    refs: json_int_array(f.get("refs")),
    text: opt_str_field(f, "text").unwrap_or(""),
    created_at_ms: int64_field(f, "created_at_ms", 0L),
  })
}

///|
pub fn SwarmMember::to_json(self : SwarmMember) -> Json {
  Json::object({
    "name": Json::string(self.name),
    "role": Json::string(self.role.as_word()),
    "parent": Json::string(self.parent),
    "group": Json::string(self.group),
    "session_id": Json::string(self.session_id),
    "channels": Json::array(self.channels.map(Json::string)),
    "state": Json::string(self.state.as_word()),
    "done": Json::boolean(self.done),
    "brief_seq": Json::number(self.brief_seq.to_double()),
    "last_read_seq": Json::number(self.last_read_seq.to_double()),
    "woke_at": Json::number(self.woke_at.to_double()),
    "nudged_at": Json::number(self.nudged_at.to_double()),
    "answered_seq": Json::number(self.answered_seq.to_double()),
    "workspace": lease_to_json(self.workspace),
  })
}

///|
pub fn SwarmMember::from_json(raw : Json) -> Result[SwarmMember, String] {
  let f = match raw {
    Json::Object(o) => o
    _ => return Err("board member must be a JSON object")
  }
  let name = match opt_str_field(f, "name") {
    Some(n) => n
    None => return Err("board member missing name")
  }
  Ok({
    name,
    role: opt_str_field(f, "role")
    .map(SwarmMemberRole::parse)
    .unwrap_or(SwarmMemberRole::Worker),
    parent: opt_str_field(f, "parent").unwrap_or(""),
    group: opt_str_field(f, "group").unwrap_or(""),
    session_id: opt_str_field(f, "session_id").unwrap_or(""),
    channels: json_str_array(f.get("channels")),
    state: opt_str_field(f, "state")
    .map(SwarmMemberState::parse)
    .unwrap_or(SwarmMemberState::Waiting),
    done: opt_bool(f, "done", false),
    brief_seq: int_field(f, "brief_seq", 0),
    last_read_seq: int_field(f, "last_read_seq", 0),
    woke_at: int_field(f, "woke_at", 0),
    nudged_at: int_field(f, "nudged_at", 0),
    answered_seq: int_field(f, "answered_seq", 0),
    workspace: lease_from_json(f.get("workspace")),
  })
}

///|
pub fn SwarmBoardState::new(
  swarm_id : String,
  coordinator_session_id : String,
  title~ : String = "Swarm",
  now_ms~ : Int64 = 0L,
) -> SwarmBoardState {
  let coord : SwarmMember = {
    name: "coordinator",
    role: SwarmMemberRole::Coordinator,
    parent: "",
    group: "",
    session_id: coordinator_session_id,
    channels: [],
    state: SwarmMemberState::Working,
    done: false,
    brief_seq: 0,
    last_read_seq: 0,
    woke_at: 0,
    nudged_at: 0,
    answered_seq: 0,
    workspace: None,
  }
  {
    swarm_id,
    coordinator_session_id,
    title: if title.trim().is_empty() { "Swarm" } else { title.trim().to_owned() },
    active: true,
    created_at_ms: now_ms,
    next_seq: 1,
    channels: [],
    members: [coord],
    posts: [],
    plan: None,
    monitor: {
      last_activity_ms: now_ms,
      last_alert_ms: 0L,
      alert_count: 0,
    },
  }
}

///|
pub fn SwarmBoardState::to_json(self : SwarmBoardState) -> Json {
  let plan_json = match self.plan {
    Some(p) =>
      Json::object({
        "goal": Json::string(p.goal),
        "steps": Json::array(p.steps.map(Json::string)),
        "updated_at_ms": Json::number(p.updated_at_ms.to_double()),
      })
    None => Json::null()
  }
  Json::object({
    "swarm_id": Json::string(self.swarm_id),
    "coordinator_session_id": Json::string(self.coordinator_session_id),
    "title": Json::string(self.title),
    "active": Json::boolean(self.active),
    "created_at_ms": Json::number(self.created_at_ms.to_double()),
    "next_seq": Json::number(self.next_seq.to_double()),
    "channels": Json::array(self.channels.map(Json::string)),
    "members": Json::array(self.members.map(fn(m) { m.to_json() })),
    "posts": Json::array(self.posts.map(fn(p) { p.to_json() })),
    "plan": plan_json,
    "monitor": Json::object({
      "last_activity_ms": Json::number(
        self.monitor.last_activity_ms.to_double(),
      ),
      "last_alert_ms": Json::number(self.monitor.last_alert_ms.to_double()),
      "alert_count": Json::number(self.monitor.alert_count.to_double()),
    }),
  })
}

///|
pub fn SwarmBoardState::from_json(
  raw : Json,
) -> Result[SwarmBoardState, String] {
  let f = match raw {
    Json::Object(o) => o
    _ => return Err("swarm board must be a JSON object")
  }
  let swarm_id = match opt_str_field(f, "swarm_id") {
    Some(v) => v
    None => return Err("swarm board missing swarm_id")
  }
  let members : Array[SwarmMember] = []
  match f.get("members") {
    Some(Json::Array(items)) =>
      for item in items {
        match SwarmMember::from_json(item) {
          Ok(m) => members.push(m)
          Err(_) => ()
        }
      }
    _ => ()
  }
  let posts : Array[SwarmBoardPost] = []
  match f.get("posts") {
    Some(Json::Array(items)) =>
      for item in items {
        match SwarmBoardPost::from_json(item) {
          Ok(p) => posts.push(p)
          Err(_) => ()
        }
      }
    _ => ()
  }
  let plan : SwarmPlan? = match f.get("plan") {
    Some(Json::Object(pf)) =>
      Some({
        goal: opt_str_field(pf, "goal").unwrap_or(""),
        steps: json_str_array(pf.get("steps")),
        updated_at_ms: int64_field(pf, "updated_at_ms", 0L),
      })
    _ => None
  }
  let monitor : SwarmMonitorState = match f.get("monitor") {
    Some(Json::Object(mf)) =>
      {
        last_activity_ms: int64_field(mf, "last_activity_ms", 0L),
        last_alert_ms: int64_field(mf, "last_alert_ms", 0L),
        alert_count: int_field(mf, "alert_count", 0),
      }
    _ => { last_activity_ms: 0L, last_alert_ms: 0L, alert_count: 0, }
  }
  let mut max_seq = 0
  for p in posts {
    if p.seq > max_seq {
      max_seq = p.seq
    }
  }
  let raw_next = int_field(f, "next_seq", max_seq + 1)
  let next_seq = if raw_next <= max_seq { max_seq + 1 } else { raw_next }
  Ok({
    swarm_id,
    coordinator_session_id: opt_str_field(f, "coordinator_session_id").unwrap_or(
      "",
    ),
    title: opt_str_field(f, "title").unwrap_or("Swarm"),
    active: opt_bool(f, "active", false),
    created_at_ms: int64_field(f, "created_at_ms", 0L),
    next_seq,
    channels: json_str_array(f.get("channels")),
    members,
    posts,
    plan,
    monitor,
  })
}
