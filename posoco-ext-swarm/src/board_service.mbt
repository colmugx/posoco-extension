///|
/// Stateful persistent Swarm Board orchestration methods on `SwarmExtension`.
/// Reuses `SwarmStore`, `SwarmWorkspaceLeaseProvider`, `UiResources`, and the
/// orthogonal `SwarmSessionHost` doorbell seam.

///|
fn board_store_key(session_id : String) -> String {
  session_id + ":board"
}

///|
pub fn SwarmExtension::set_session_host(
  self : SwarmExtension,
  host : &SwarmSessionHost?,
) -> Unit {
  self.session_host = host
}

///|
pub fn SwarmExtension::set_on_board_changed(
  self : SwarmExtension,
  handler : ((SwarmBoardState) -> Unit)?,
) -> Unit {
  self.on_board_changed = handler
}

///|
pub fn SwarmExtension::active_board(self : SwarmExtension) -> SwarmBoardState? {
  self.board
}

///|
pub fn SwarmExtension::load_persisted_board(
  self : SwarmExtension,
  session_id : String,
) -> SwarmBoardState? {
  let raw = match self.store.load(board_store_key(session_id)) {
    Ok(Some(json)) => json
    _ => return None
  }
  match SwarmBoardState::from_json(raw) {
    Ok(state) => {
      self.board = Some(state)
      Some(state)
    }
    Err(_) => None
  }
}

///|
fn SwarmExtension::publish_board(
  self : SwarmExtension,
  state : SwarmBoardState,
) -> Unit {
  self.board = Some(state)
  if !self.session_id.is_empty() {
    ignore(self.store.save(board_store_key(self.session_id), state.to_json()))
  }
  match self.ui_resources {
    Some(res) =>
      match
        res.publish(
          draft=swarm_board_ui_resource_draft(state, session_id=self.session_id),
        ) {
        Ok(published) => self.board_resource_ref = Some(published.resource)
        Err(_) => ()
      }
    None => ()
  }
  match self.on_board_changed {
    Some(cb) => cb(state)
    None => ()
  }
}

///|
fn SwarmExtension::ensure_board(
  self : SwarmExtension,
  title~ : String = "Swarm",
) -> SwarmBoardState {
  match self.board {
    Some(b) if b.active => b
    _ => {
      self.next_run_seq += 1
      let swarm_id = "swarm-b-" + self.next_run_seq.to_string()
      let b = SwarmBoardState::new(
        swarm_id,
        self.session_id,
        title~,
        now_ms=@async.now(),
      )
      self.board = Some(b)
      b
    }
  }
}

///|
async fn SwarmExtension::deliver_doorbells(
  self : SwarmExtension,
  state : SwarmBoardState,
  post : SwarmBoardPost,
  recipients : Array[String],
) -> SwarmBoardState noraise {
  let host = match self.session_host {
    Some(h) => h
    None => return state
  }
  let members = state.members.copy()
  for target in recipients {
    if target == "you" {
      continue
    }
    let idx = find_member_index(state, target)
    if idx < 0 {
      continue
    }
    let m = members[idx]
    if m.state == SwarmMemberState::Killed {
      continue
    }
    let unread = pending_for(state, m.name)
    let msgs = if unread.is_empty() { [post] } else { unread }
    let text = wake_text(state, m.name, msgs)
    let dedupe = "swarm:" +
      state.swarm_id +
      ":" +
      m.name +
      ":" +
      post.seq.to_string()
    match host.deliver_to_member(state.swarm_id, m, text, dedupe) {
      Ok(_) => {
        let next_state = match m.state {
          Starting | Waiting | Stopped => SwarmMemberState::Working
          other => other
        }
        members[idx] = {
          ..m,
          woke_at: post.seq,
          last_read_seq: post.seq,
          state: next_state,
        }
      }
      Err(_) => ()
    }
  }
  { ..state, members, }
}

///|
pub async fn SwarmExtension::board_add_member(
  self : SwarmExtension,
  name~ : String,
  brief~ : String,
  parent~ : String = "coordinator",
  group~ : String = "",
  channels~ : Array[String] = [],
  isolated~ : Bool = false,
  model_hint~ : String? = None,
) -> Result[SwarmMember, String] noraise {
  let clean_name = match normalize_member_name(name) {
    Ok(n) => n
    Err(err) => return Err(err)
  }
  let clean_brief = brief.trim().to_owned()
  if clean_brief.is_empty() {
    return Err("worker brief must not be empty")
  }
  let state = self.ensure_board()
  let existing = find_member_index(state, clean_name)
  if existing >= 0 && state.members[existing].state != SwarmMemberState::Killed {
    return Err("member '\{clean_name}' already exists on this board")
  }
  let lease : SwarmWorkspaceLease? = if isolated {
    match self.workspace_provider.acquire(state.swarm_id, clean_name, false) {
      Ok(l) => Some(l)
      Err(err) => return Err(err)
    }
  } else {
    match self.workspace_provider.acquire(state.swarm_id, clean_name, true) {
      Ok(l) => Some(l)
      Err(_) => None
    }
  }
  let isolated_cwd : String? = match lease {
    Some(l) if !l.read_only => Some(l.workspace_path)
    _ => None
  }
  let clean_parent = if parent.trim().is_empty() {
    "coordinator"
  } else {
    parent.trim().to_owned().to_lower()
  }
  let sys_prompt = worker_system_prompt(
    state.title,
    clean_name,
    clean_parent,
    clean_brief,
    isolated_cwd,
  )
  let member_sid = match self.session_host {
    Some(host) =>
      match
        host.spawn_member_session(
          state.swarm_id,
          clean_name,
          sys_prompt,
          lease,
          model_hint,
        ) {
        Ok(sid) => sid
        Err(err) => {
          match lease {
            Some(l) => ignore(self.workspace_provider.release(l))
            None => ()
          }
          return Err(err)
        }
      }
    None => state.swarm_id + ":" + clean_name
  }
  let now_ms = @async.now()
  let seq = state.next_seq
  let brief_post : SwarmBoardPost = {
    seq,
    from: clean_parent,
    to: [clean_name],
    all: false,
    channel: "",
    kind: SwarmPostKind::Brief,
    refs: parse_refs(clean_brief),
    text: "@\{clean_name} \{clean_brief}",
    created_at_ms: now_ms,
  }
  let norm_channels : Array[String] = []
  let board_channels = state.channels.copy()
  for ch in channels {
    let c = ch.trim().to_owned().to_lower()
    let stripped = if c.has_prefix("#") { c[1:].to_owned() } else { c }
    if !stripped.is_empty() {
      push_unique(norm_channels, stripped)
      push_unique(board_channels, stripped)
    }
  }
  let mbr : SwarmMember = {
    name: clean_name,
    role: SwarmMemberRole::Worker,
    parent: clean_parent,
    group: group.trim().to_owned().to_lower(),
    session_id: member_sid,
    channels: norm_channels,
    state: SwarmMemberState::Starting,
    done: false,
    brief_seq: seq,
    last_read_seq: 0,
    woke_at: 0,
    nudged_at: 0,
    answered_seq: 0,
    workspace: lease,
  }
  let members = state.members.copy()
  if existing >= 0 {
    members[existing] = mbr
  } else {
    members.push(mbr)
  }
  let posts = state.posts.copy()
  posts.push(brief_post)
  let updated : SwarmBoardState = {
    ..state,
    next_seq: seq + 1,
    channels: board_channels,
    members,
    posts,
    monitor: { ..state.monitor, last_activity_ms: now_ms, alert_count: 0, },
  }
  let delivered = self.deliver_doorbells(updated, brief_post, [clean_name])
  self.publish_board(delivered)
  let final_idx = find_member_index(delivered, clean_name)
  Ok(if final_idx >= 0 { delivered.members[final_idx] } else { mbr })
}

///|
pub async fn SwarmExtension::board_post(
  self : SwarmExtension,
  from~ : String = "coordinator",
  text~ : String,
  to~ : Array[String] = [],
  channel~ : String = "",
  kind~ : SwarmPostKind = SwarmPostKind::Chat,
) -> Result[SwarmBoardPost, String] noraise {
  let clean_text = text.trim().to_owned()
  if clean_text.is_empty() {
    return Err("board post text must not be empty")
  }
  let clean_from = if from.trim().is_empty() {
    "coordinator"
  } else {
    from.trim().to_owned().to_lower()
  }
  let clean_channel = {
    let c = channel.trim().to_owned().to_lower()
    if c.has_prefix("#") {
      c[1:].to_owned()
    } else {
      c
    }
  }
  let state = self.ensure_board()
  let (recipients, is_all) = resolve_recipients(
    state,
    clean_from,
    clean_text,
    explicit_to=to,
    channel=clean_channel,
  )
  let eff_kind = if is_done_post(clean_text) && kind == SwarmPostKind::Chat {
    SwarmPostKind::Done
  } else {
    kind
  }
  let now_ms = @async.now()
  let seq = state.next_seq
  let post : SwarmBoardPost = {
    seq,
    from: clean_from,
    to: recipients,
    all: is_all,
    channel: clean_channel,
    kind: eff_kind,
    refs: parse_refs(clean_text),
    text: clean_text,
    created_at_ms: now_ms,
  }
  let members = state.members.copy()
  let sender_idx = find_member_index(state, clean_from)
  if sender_idx >= 0 {
    let m = members[sender_idx]
    let next_done = m.done || eff_kind == SwarmPostKind::Done
    let next_state = if eff_kind == SwarmPostKind::Done &&
      m.role == SwarmMemberRole::Worker {
      SwarmMemberState::Stopped
    } else if m.role == SwarmMemberRole::Worker &&
      m.state == SwarmMemberState::Working {
      SwarmMemberState::Waiting
    } else {
      m.state
    }
    members[sender_idx] = {
      ..m,
      done: next_done,
      state: next_state,
      last_read_seq: seq,
    }
  }
  if clean_from == "you" || clean_from == "coordinator" {
    let c_idx = find_member_index(state, "coordinator")
    if c_idx >= 0 {
      members[c_idx] = { ..members[c_idx], answered_seq: seq, }
    }
  }
  let board_channels = state.channels.copy()
  if !clean_channel.is_empty() {
    push_unique(board_channels, clean_channel)
  }
  let posts = state.posts.copy()
  posts.push(post)
  let next_state : SwarmBoardState = {
    ..state,
    next_seq: seq + 1,
    channels: board_channels,
    members,
    posts,
    monitor: { ..state.monitor, last_activity_ms: now_ms, alert_count: 0, },
  }
  let delivered = self.deliver_doorbells(next_state, post, recipients)
  self.publish_board(delivered)
  Ok(post)
}

///|
pub fn SwarmExtension::board_read(
  self : SwarmExtension,
  since_seq~ : Int32 = 0,
  limit~ : Int32 = 30,
  channel~ : String = "",
) -> Array[SwarmBoardPost] {
  let state = match self.board {
    Some(b) => b
    None => return []
  }
  let clean_channel = {
    let c = channel.trim().to_owned().to_lower()
    if c.has_prefix("#") {
      c[1:].to_owned()
    } else {
      c
    }
  }
  let filtered : Array[SwarmBoardPost] = []
  for p in state.posts {
    if p.seq <= since_seq {
      continue
    }
    if !clean_channel.is_empty() && p.channel != clean_channel {
      continue
    }
    filtered.push(p)
  }
  let cap = if limit <= 0 { 30 } else { limit }
  if filtered.length() <= cap {
    filtered
  } else {
    let out : Array[SwarmBoardPost] = []
    let start = filtered.length() - cap
    for i = start; i < filtered.length(); i = i + 1 {
      out.push(filtered[i])
    }
    out
  }
}

///|
pub fn SwarmExtension::board_set_title(
  self : SwarmExtension,
  title : String,
) -> Result[SwarmBoardState, String] {
  let clean = title.trim().to_owned()
  if clean.is_empty() {
    return Err("board title must not be empty")
  }
  let state = self.ensure_board(title=clean)
  let updated : SwarmBoardState = { ..state, title: clean, }
  self.publish_board(updated)
  Ok(updated)
}

///|
pub fn SwarmExtension::board_set_plan(
  self : SwarmExtension,
  goal : String,
  steps : Array[String],
) -> Result[SwarmBoardState, String] {
  let state = self.ensure_board()
  let clean_steps : Array[String] = []
  for s in steps {
    let t = s.trim().to_owned()
    if !t.is_empty() {
      clean_steps.push(t)
    }
  }
  let updated : SwarmBoardState = {
    ..state,
    plan: Some({
      goal: goal.trim().to_owned(),
      steps: clean_steps,
      updated_at_ms: @async.now(),
    }),
  }
  self.publish_board(updated)
  Ok(updated)
}

///|
pub fn SwarmExtension::board_set_channel(
  self : SwarmExtension,
  member_name : String,
  channel : String,
  join~ : Bool = true,
) -> Result[SwarmBoardState, String] {
  let state = match self.board {
    Some(b) => b
    None => return Err("no active Swarm board")
  }
  let idx = find_member_index(state, member_name)
  if idx < 0 {
    return Err("member '\{member_name}' not found")
  }
  let c = channel.trim().to_owned().to_lower()
  let clean_ch = if c.has_prefix("#") { c[1:].to_owned() } else { c }
  if clean_ch.is_empty() {
    return Err("channel name must not be empty")
  }
  let m = state.members[idx]
  let next_ch : Array[String] = []
  for existing in m.channels {
    if existing != clean_ch {
      next_ch.push(existing)
    }
  }
  if join {
    next_ch.push(clean_ch)
  }
  let members = state.members.copy()
  members[idx] = { ..m, channels: next_ch, }
  let board_channels = state.channels.copy()
  if join {
    push_unique(board_channels, clean_ch)
  }
  let updated : SwarmBoardState = {
    ..state,
    channels: board_channels,
    members,
  }
  self.publish_board(updated)
  Ok(updated)
}

///|
pub async fn SwarmExtension::board_kill_member(
  self : SwarmExtension,
  actor~ : String = "coordinator",
  target~ : String,
) -> Result[SwarmBoardState, String] noraise {
  let state = match self.board {
    Some(b) => b
    None => return Err("no active Swarm board")
  }
  let idx = find_member_index(state, target)
  if idx < 0 {
    return Err("member '\{target}' not found")
  }
  let m = state.members[idx]
  if !may_manage(state, actor, m.name) {
    return Err("actor '\{actor}' is not authorized to kill '\{m.name}'")
  }
  match self.session_host {
    Some(host) => {
      host.cancel_member(state.swarm_id, m)
      host.retire_member(state.swarm_id, m)
    }
    None => ()
  }
  match m.workspace {
    Some(lease) => ignore(self.workspace_provider.release(lease))
    None => ()
  }
  let members = state.members.copy()
  members[idx] = { ..m, state: SwarmMemberState::Killed, workspace: None, }
  let now_ms = @async.now()
  let seq = state.next_seq
  let posts = state.posts.copy()
  posts.push({
    seq,
    from: "system",
    to: [],
    all: false,
    channel: "",
    kind: SwarmPostKind::System,
    refs: [],
    text: "member '\{m.name}' killed by \{actor}",
    created_at_ms: now_ms,
  })
  let updated : SwarmBoardState = {
    ..state,
    next_seq: seq + 1,
    members,
    posts,
    monitor: { ..state.monitor, last_activity_ms: now_ms, },
  }
  self.publish_board(updated)
  Ok(updated)
}

///|
async fn SwarmExtension::release_board_leases(
  self : SwarmExtension,
  state : SwarmBoardState,
) -> Unit noraise {
  for m in state.members {
    match self.session_host {
      Some(host) if m.role == SwarmMemberRole::Worker => {
        host.cancel_member(state.swarm_id, m)
        host.retire_member(state.swarm_id, m)
      }
      _ => ()
    }
    match m.workspace {
      Some(lease) => ignore(self.workspace_provider.release(lease))
      None => ()
    }
  }
}

///|
pub async fn SwarmExtension::board_end(
  self : SwarmExtension,
) -> Result[SwarmBoardState, String] noraise {
  let state = match self.board {
    Some(b) => b
    None => return Err("no active Swarm board")
  }
  self.release_board_leases(state)
  let members = state.members.map(fn(m) {
    if m.role == SwarmMemberRole::Worker && m.state != SwarmMemberState::Killed {
      { ..m, state: SwarmMemberState::Stopped, workspace: None, }
    } else {
      m
    }
  })
  let updated : SwarmBoardState = { ..state, active: false, members, }
  self.publish_board(updated)
  Ok(updated)
}

///|
pub async fn SwarmExtension::board_clear(self : SwarmExtension) -> Unit noraise {
  match self.board {
    Some(state) => self.release_board_leases(state)
    None => ()
  }
  self.board = None
  match (self.ui_resources, self.board_resource_ref) {
    (Some(res), Some(r)) => ignore(res.remove(resource=r))
    _ => ()
  }
  self.board_resource_ref = None
  if !self.session_id.is_empty() {
    ignore(self.store.delete(board_store_key(self.session_id)))
  }
}

///|
pub async fn SwarmExtension::board_on_member_turn_end(
  self : SwarmExtension,
  member_name : String,
) -> Unit noraise {
  let state = match self.board {
    Some(b) if b.active => b
    _ => return
  }
  let (next_state, nudge_opt) = check_nudge_needed(state, member_name)
  match nudge_opt {
    None => ()
    Some(nudge) => {
      self.publish_board(next_state)
      let idx = find_member_index(next_state, member_name)
      match (self.session_host, idx >= 0) {
        (Some(host), true) => {
          let m = next_state.members[idx]
          ignore(
            host.deliver_to_member(
              next_state.swarm_id,
              m,
              nudge,
              "swarm-nudge:" +
              next_state.swarm_id +
              ":" +
              m.name +
              ":" +
              m.woke_at.to_string(),
            ),
          )
        }
        _ => ()
      }
    }
  }
}

///|
pub async fn SwarmExtension::board_stall_tick(
  self : SwarmExtension,
  now_ms : Int64,
) -> Unit noraise {
  let state = match self.board {
    Some(b) if b.active => b
    _ => return
  }
  let (next_state, stall_post) = stall_tick(state, now_ms)
  match stall_post {
    None => ()
    Some(post) => {
      let delivered = self.deliver_doorbells(next_state, post, ["coordinator"])
      self.publish_board(delivered)
    }
  }
}

///|
async fn SwarmExtension::apply_board_ui_action(
  self : SwarmExtension,
  action : String,
  fields : Map[String, Json],
) -> Result[Unit, String] noraise {
  match action {
    "swarm.post" => {
      let from = opt_str(fields, "from").unwrap_or("you")
      let text = match opt_str(fields, "text") {
        Some(t) => t
        None => return Err("swarm.post requires 'text'")
      }
      let to = json_str_array(fields.get("to"))
      let channel = opt_str(fields, "channel").unwrap_or("")
      match self.board_post(from~, text~, to~, channel~) {
        Ok(_) => Ok(())
        Err(err) => Err(err)
      }
    }
    "swarm.kill" => {
      let target = match opt_str(fields, "name") {
        Some(t) => t
        None =>
          match opt_str(fields, "target") {
            Some(t) => t
            None => return Err("swarm.kill requires 'name'")
          }
      }
      let actor = opt_str(fields, "actor").unwrap_or("you")
      match self.board_kill_member(actor~, target~) {
        Ok(_) => Ok(())
        Err(err) => Err(err)
      }
    }
    "swarm.end" =>
      match self.board_end() {
        Ok(_) => Ok(())
        Err(err) => Err(err)
      }
    "swarm.board.clear" => {
      self.board_clear()
      Ok(())
    }
    other => Err("unknown swarm board ui action '\{other}'")
  }
}
