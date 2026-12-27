///|
pub(open) trait TeamStore {
  fn load(Self) -> Result[TeamSnapshot, String]
  fn save(Self, TeamSnapshot) -> Result[Unit, String]
}

///|
struct MemoryTeamStore {
  mut snapshot : TeamSnapshot
}

///|
pub fn MemoryTeamStore::MemoryTeamStore() -> MemoryTeamStore {
  { snapshot: TeamSnapshot::empty(), }
}

///|
pub impl TeamStore for MemoryTeamStore with fn load(self : MemoryTeamStore) -> Result[
  TeamSnapshot,
  String,
] {
  Ok(self.snapshot.copy_detached())
}

///|
pub impl TeamStore for MemoryTeamStore with fn save(
  self : MemoryTeamStore,
  snapshot : TeamSnapshot,
) -> Result[Unit, String] {
  self.snapshot = snapshot.copy_detached()
  Ok(())
}

///|
pub(all) struct RecruitMemberInput {
  id : String?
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
  metadata : Json?
}

///|
pub fn RecruitMemberInput::new(
  name~ : String,
  avatar~ : String = "sparkles",
  role_title~ : String = "",
  personality~ : String = "",
  system_prompt~ : String = "",
  skills~ : Array[String] = [],
  visible_workspaces~ : Array[String] = ["*"],
  id? : String,
  model? : String,
  effort? : String,
  backend~ : TeamBackend = NativeSession,
  metadata? : Json,
) -> RecruitMemberInput {
  {
    id,
    name,
    avatar,
    role_title,
    personality,
    system_prompt,
    skills,
    visible_workspaces,
    model,
    effort,
    backend,
    metadata,
  }
}

///|
struct TeamService {
  store : &TeamStore
  now_ms : () -> Int64
  mut state : TeamSnapshot
  mut next_seq : Int64
  mut next_proposal_seq : Int64
  proposals : Map[String, RecruitProposal]
  listeners : Array[(Int32, (TeamSnapshot) -> Unit)]
  mut next_listener_id : Int32
}

///|
fn parse_member_seq(s : String) -> Int64 {
  let mut acc = 0L
  for ch in s {
    let code = ch.to_int()
    if code < 48 || code > 57 {
      return 0L
    }
    acc = acc * 10L + (code - 48).to_int64()
  }
  acc
}

///|
pub fn TeamService::new(
  store~ : &TeamStore = MemoryTeamStore::MemoryTeamStore(),
  now_ms~ : () -> Int64 = fn() { 0L },
) -> TeamService {
  let initial = match store.load() {
    Ok(s) => s
    Err(_) => TeamSnapshot::empty()
  }
  let mut seq = initial.members.length().to_int64()
  for m in initial.members {
    if m.id.has_prefix("member-") {
      let parsed = parse_member_seq(m.id[7:].to_owned())
      if parsed > seq {
        seq = parsed
      }
    }
  }
  {
    store,
    now_ms,
    state: initial,
    next_seq: seq,
    next_proposal_seq: 0L,
    proposals: Map::from_array([]),
    listeners: [],
    next_listener_id: 1,
  }
}

///|
pub fn TeamService::snapshot(self : TeamService) -> TeamSnapshot {
  self.state.copy_detached()
}

///|
pub fn TeamService::subscribe(
  self : TeamService,
  listener : (TeamSnapshot) -> Unit,
) -> Int32 {
  let id = self.next_listener_id
  self.next_listener_id += 1
  self.listeners.push((id, listener))
  id
}

///|
pub fn TeamService::unsubscribe(self : TeamService, id : Int32) -> Unit {
  let kept : Array[(Int32, (TeamSnapshot) -> Unit)] = []
  for pair in self.listeners {
    if pair.0 != id {
      kept.push(pair)
    }
  }
  self.listeners.clear()
  for pair in kept {
    self.listeners.push(pair)
  }
}

///|
fn TeamService::notify(self : TeamService) -> Unit {
  let snap = self.snapshot()
  for pair in self.listeners {
    (pair.1)(snap)
  }
}

///|
fn TeamService::commit(
  self : TeamService,
  members : Array[TeamMember],
) -> Result[TeamSnapshot, String] {
  let next : TeamSnapshot = { revision: self.state.revision + 1L, members, }
  match self.store.save(next) {
    Ok(_) => {
      self.state = next
      self.notify()
      Ok(self.snapshot())
    }
    Err(err) => Err(err)
  }
}

///|
fn find_member_index(members : Array[TeamMember], id : String) -> Int32 {
  for i, m in members {
    if m.id == id {
      return i
    }
  }
  -1
}

///|
pub fn TeamService::recruit_member(
  self : TeamService,
  input : RecruitMemberInput,
) -> Result[TeamMember, String] {
  let name = input.name.trim().to_owned()
  if name.is_empty() {
    return Err("member name must not be empty")
  }
  let id = match input.id {
    Some(custom) if !custom.trim().is_empty() => custom.trim().to_owned()
    _ => {
      self.next_seq += 1L
      "member-" + self.next_seq.to_string()
    }
  }
  if find_member_index(self.state.members, id) >= 0 {
    return Err("member '\{id}' already exists")
  }
  let now = (self.now_ms)()
  let entry : TeamMember = {
    id,
    name,
    avatar: if input.avatar.trim().is_empty() {
      "sparkles"
    } else {
      input.avatar.trim().to_owned()
    },
    role_title: input.role_title.trim().to_owned(),
    personality: input.personality,
    system_prompt: input.system_prompt,
    skills: input.skills.copy(),
    visible_workspaces: input.visible_workspaces.copy(),
    model: input.model,
    effort: input.effort,
    backend: input.backend,
    status: Idle,
    metadata: input.metadata,
    created_at_ms: now,
    updated_at_ms: now,
  }
  let next = self.state.members.map(fn(m) { m.copy_detached() })
  next.push(entry)
  match self.commit(next) {
    Ok(_) => Ok(entry.copy_detached())
    Err(err) => Err(err)
  }
}

///|
pub fn TeamService::update_member(
  self : TeamService,
  id : String,
  fields : Map[String, Json],
) -> Result[TeamMember, String] {
  let idx = find_member_index(self.state.members, id)
  if idx < 0 {
    return Err("member '\{id}' not found")
  }
  let cur = self.state.members[idx]
  let name = match opt_str(fields, "name") {
    Some(v) => v
    None => cur.name
  }
  let updated : TeamMember = {
    id: cur.id,
    name,
    avatar: opt_str(fields, "avatar").unwrap_or(cur.avatar),
    role_title: match fields.get("role_title") {
      Some(Json::String(s)) => s.trim().to_owned()
      _ => cur.role_title
    },
    personality: match fields.get("personality") {
      Some(Json::String(s)) => s
      _ => cur.personality
    },
    system_prompt: match fields.get("system_prompt") {
      Some(Json::String(s)) => s
      _ => cur.system_prompt
    },
    skills: match fields.get("skills") {
      Some(_) => str_array(fields, "skills")
      None => cur.skills.copy()
    },
    visible_workspaces: match fields.get("visible_workspaces") {
      Some(_) => str_array(fields, "visible_workspaces")
      None => cur.visible_workspaces.copy()
    },
    model: match fields.get("model") {
      Some(Json::Null) | Some(Json::String("")) => None
      Some(Json::String(s)) => Some(s.trim().to_owned())
      _ => cur.model
    },
    effort: match fields.get("effort") {
      Some(Json::Null) | Some(Json::String("")) => None
      Some(Json::String(s)) => Some(s.trim().to_owned())
      _ => cur.effort
    },
    backend: match fields.get("backend") {
      Some(raw) => TeamBackend::from_json(Some(raw))
      None => cur.backend
    },
    status: cur.status,
    metadata: match fields.get("metadata") {
      Some(v) => Some(v)
      None => cur.metadata
    },
    created_at_ms: cur.created_at_ms,
    updated_at_ms: (self.now_ms)(),
  }
  let next = self.state.members.map(fn(m) { m.copy_detached() })
  next[idx] = updated
  match self.commit(next) {
    Ok(_) => Ok(updated.copy_detached())
    Err(err) => Err(err)
  }
}

///|
/// Update a team partner's live execution status (`Idle` / `Busy`) and notify
/// subscribers so the Roster UI reflects active delegated work in real time.
pub fn TeamService::set_member_status(
  self : TeamService,
  id : String,
  status : MemberStatus,
) -> Result[TeamMember, String] {
  let idx = find_member_index(self.state.members, id)
  if idx < 0 {
    return Err("member '\{id}' not found")
  }
  let cur = self.state.members[idx]
  let updated : TeamMember = { ..cur, status, updated_at_ms: (self.now_ms)(), }
  let next = self.state.members.map(fn(m) { m.copy_detached() })
  next[idx] = updated
  match self.commit(next) {
    Ok(_) => Ok(updated.copy_detached())
    Err(err) => Err(err)
  }
}

///|
pub fn TeamService::remove_member(
  self : TeamService,
  id : String,
) -> Result[Unit, String] {
  let idx = find_member_index(self.state.members, id)
  if idx < 0 {
    return Err("member '\{id}' not found")
  }
  let next : Array[TeamMember] = []
  for m in self.state.members {
    if m.id != id {
      next.push(m.copy_detached())
    }
  }
  self.commit(next).map(fn(_) { () })
}

///|
pub fn TeamService::propose_recruit(
  self : TeamService,
  headline~ : String,
  reason~ : String,
  candidate~ : RecruitMemberInput,
) -> Result[RecruitProposal, String] {
  let name = candidate.name.trim().to_owned()
  if name.is_empty() {
    return Err("candidate name must not be empty")
  }
  self.next_proposal_seq += 1L
  let proposal_id = "proposal-" + self.next_proposal_seq.to_string()
  let now = (self.now_ms)()
  let preview : TeamMember = {
    id: candidate.id.unwrap_or(""),
    name,
    avatar: candidate.avatar,
    role_title: candidate.role_title,
    personality: candidate.personality,
    system_prompt: candidate.system_prompt,
    skills: candidate.skills.copy(),
    visible_workspaces: candidate.visible_workspaces.copy(),
    model: candidate.model,
    effort: candidate.effort,
    backend: candidate.backend,
    status: Idle,
    metadata: candidate.metadata,
    created_at_ms: now,
    updated_at_ms: now,
  }
  let proposal : RecruitProposal = {
    proposal_id,
    headline: headline.trim().to_owned(),
    reason: reason.trim().to_owned(),
    candidate: preview,
    status: "pending",
  }
  self.proposals[proposal_id] = proposal
  Ok(proposal)
}

///|
pub fn TeamService::accept_proposal(
  self : TeamService,
  proposal_id : String,
  overrides~ : Map[String, Json]? = None,
) -> Result[TeamMember, String] {
  let proposal = match self.proposals.get(proposal_id) {
    Some(p) => p
    None => return Err("recruit proposal '\{proposal_id}' not found")
  }
  if proposal.status != "pending" {
    return Err(
      "recruit proposal '\{proposal_id}' is already \{proposal.status}",
    )
  }
  let c = proposal.candidate
  let input = match overrides {
    Some(f) =>
      RecruitMemberInput::{
        id: opt_str(f, "id"),
        name: opt_str(f, "name").unwrap_or(c.name),
        avatar: opt_str(f, "avatar").unwrap_or(c.avatar),
        role_title: opt_str(f, "role_title").unwrap_or(c.role_title),
        personality: match f.get("personality") {
          Some(Json::String(s)) => s
          _ => c.personality
        },
        system_prompt: match f.get("system_prompt") {
          Some(Json::String(s)) => s
          _ => c.system_prompt
        },
        skills: match f.get("skills") {
          Some(_) => str_array(f, "skills")
          None => c.skills.copy()
        },
        visible_workspaces: match f.get("visible_workspaces") {
          Some(_) => str_array(f, "visible_workspaces")
          None => c.visible_workspaces.copy()
        },
        model: match opt_str(f, "model") {
          Some(v) => Some(v)
          None => c.model
        },
        effort: match opt_str(f, "effort") {
          Some(v) => Some(v)
          None => c.effort
        },
        backend: match f.get("backend") {
          Some(raw) => TeamBackend::from_json(Some(raw))
          None => c.backend
        },
        metadata: match f.get("metadata") {
          Some(v) => Some(v)
          None => c.metadata
        },
      }
    None =>
      RecruitMemberInput::{
        id: if c.id.is_empty() {
          None
        } else {
          Some(c.id)
        },
        name: c.name,
        avatar: c.avatar,
        role_title: c.role_title,
        personality: c.personality,
        system_prompt: c.system_prompt,
        skills: c.skills.copy(),
        visible_workspaces: c.visible_workspaces.copy(),
        model: c.model,
        effort: c.effort,
        backend: c.backend,
        metadata: c.metadata,
      }
  }
  match self.recruit_member(input) {
    Ok(recruited) => {
      self.proposals[proposal_id] = { ..proposal, status: "accepted", }
      Ok(recruited)
    }
    Err(err) => Err(err)
  }
}

///|
pub fn TeamService::dismiss_proposal(
  self : TeamService,
  proposal_id : String,
) -> Bool {
  match self.proposals.get(proposal_id) {
    Some(proposal) if proposal.status == "pending" => {
      self.proposals[proposal_id] = { ..proposal, status: "dismissed", }
      true
    }
    _ => false
  }
}

///|
pub fn TeamService::get_proposal(
  self : TeamService,
  proposal_id : String,
) -> RecruitProposal? {
  self.proposals.get(proposal_id)
}

///|
pub fn TeamService::roster_ui_draft(
  self : TeamService,
) -> @posoco.UiResourceDraft {
  @posoco.UiResourceDraft::new(
    key=TEAM_ROSTER_KEY,
    kind=team_roster_kind(),
    scope=@posoco.UiResourceScope::AgentScope,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="Team",
    body=@posoco.UiResourceBody::Custom(self.snapshot().to_roster_body_json()),
    actions=[
      { id: "member.recruit", label: "Recruit", payload: JsonPayload, },
      { id: "member.update", label: "Update", payload: JsonPayload, },
      { id: "member.remove", label: "Remove", payload: JsonPayload, },
    ],
  )
}

///|
pub fn proposal_ui_draft(proposal : RecruitProposal) -> @posoco.UiResourceDraft {
  let actions : Array[@posoco.UiActionSpec] = if proposal.status == "pending" {
    [
      { id: "proposal.accept", label: "Recruit", payload: JsonPayload, },
      { id: "proposal.dismiss", label: "Dismiss", payload: JsonPayload, },
    ]
  } else {
    []
  }
  @posoco.UiResourceDraft::new(
    key=TEAM_PROPOSAL_KEY_PREFIX + proposal.proposal_id,
    kind=team_recruit_proposal_kind(),
    scope=@posoco.UiResourceScope::AgentScope,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title=proposal.headline,
    body=@posoco.UiResourceBody::Custom(proposal.to_card_body_json()),
    actions~,
  )
}

///|
pub fn TeamService::apply_ui_action(
  self : TeamService,
  action : String,
  payload : Json?,
) -> Result[RecruitProposal?, String] {
  let fields = match payload {
    Some(Json::Object(f)) => f
    _ => Map::from_array([])
  }
  match action {
    "member.recruit" => {
      let name = match opt_str(fields, "name") {
        Some(v) => v
        None => return Err("member.recruit requires 'name'")
      }
      let input : RecruitMemberInput = {
        id: opt_str(fields, "id"),
        name,
        avatar: opt_str(fields, "avatar").unwrap_or("sparkles"),
        role_title: opt_str(fields, "role_title").unwrap_or(""),
        personality: match fields.get("personality") {
          Some(Json::String(s)) => s
          _ => ""
        },
        system_prompt: match fields.get("system_prompt") {
          Some(Json::String(s)) => s
          _ => ""
        },
        skills: str_array(fields, "skills"),
        visible_workspaces: match fields.get("visible_workspaces") {
          Some(_) => str_array(fields, "visible_workspaces")
          None => ["*"]
        },
        model: opt_str(fields, "model"),
        effort: opt_str(fields, "effort"),
        backend: TeamBackend::from_json(fields.get("backend")),
        metadata: fields.get("metadata"),
      }
      self.recruit_member(input).map(fn(_) { None })
    }
    "member.update" => {
      let id = match opt_str(fields, "id") {
        Some(v) => v
        None => return Err("member.update requires 'id'")
      }
      self.update_member(id, fields).map(fn(_) { None })
    }
    "member.remove" => {
      let id = match opt_str(fields, "id") {
        Some(v) => v
        None => return Err("member.remove requires 'id'")
      }
      self.remove_member(id).map(fn(_) { None })
    }
    "proposal.accept" => {
      let proposal_id = match opt_str(fields, "proposal_id") {
        Some(v) => v
        None => return Err("proposal.accept requires 'proposal_id'")
      }
      match self.accept_proposal(proposal_id, overrides=Some(fields)) {
        Ok(_) => Ok(self.get_proposal(proposal_id))
        Err(err) => Err(err)
      }
    }
    "proposal.dismiss" => {
      let proposal_id = match opt_str(fields, "proposal_id") {
        Some(v) => v
        None => return Err("proposal.dismiss requires 'proposal_id'")
      }
      match self.get_proposal(proposal_id) {
        Some(_) => {
          ignore(self.dismiss_proposal(proposal_id))
          Ok(self.get_proposal(proposal_id))
        }
        None => Err("recruit proposal '\{proposal_id}' not found")
      }
    }
    other => Err("unknown team action '\{other}'")
  }
}
