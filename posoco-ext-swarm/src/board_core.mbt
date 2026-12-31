///|
/// Pure, zero-I/O board routing, mention parsing, watchdog checks, prompt
/// builders, and `posoco_ext_swarm:board@1` `UiResourceDraft` projection.

///|
fn is_lower_alnum(ch : UInt16) -> Bool {
  (ch >= 'a'.to_int().to_uint16() && ch <= 'z'.to_int().to_uint16()) ||
  (ch >= '0'.to_int().to_uint16() && ch <= '9'.to_int().to_uint16())
}

///|
fn is_name_char(ch : UInt16) -> Bool {
  is_lower_alnum(ch) ||
  ch == '-'.to_int().to_uint16() ||
  ch == '_'.to_int().to_uint16()
}

///|
fn is_token_word_char(ch : UInt16) -> Bool {
  (ch >= 'a'.to_int().to_uint16() && ch <= 'z'.to_int().to_uint16()) ||
  (ch >= 'A'.to_int().to_uint16() && ch <= 'Z'.to_int().to_uint16()) ||
  (ch >= '0'.to_int().to_uint16() && ch <= '9'.to_int().to_uint16()) ||
  ch == '_'.to_int().to_uint16() ||
  ch == '.'.to_int().to_uint16()
}

///|
fn is_digit(ch : UInt16) -> Bool {
  ch >= '0'.to_int().to_uint16() && ch <= '9'.to_int().to_uint16()
}

///|
fn push_unique(arr : Array[String], value : String) -> Unit {
  if !value.is_empty() && !arr.contains(value) {
    arr.push(value)
  }
}

///|
/// Validate and normalize a worker name: lowercase `[a-z0-9_-]`, 1..24 chars,
/// starts with `[a-z0-9]`, rejecting reserved names (`all`, `you`, `coordinator`).
pub fn normalize_member_name(raw : String) -> Result[String, String] {
  let clean = raw.trim().to_owned().to_lower()
  if clean.is_empty() {
    return Err("member name must not be empty")
  }
  if clean.length() > 24 {
    return Err("member name '\{clean}' exceeds 24 characters")
  }
  if clean == "all" || clean == "you" || clean == "coordinator" {
    return Err("member name '\{clean}' is reserved")
  }
  if !is_lower_alnum(clean[0]) {
    return Err("member name '\{clean}' must start with a letter or digit")
  }
  for i = 0; i < clean.length(); i = i + 1 {
    if !is_name_char(clean[i]) {
      return Err("member name '\{clean}' contains invalid character")
    }
  }
  Ok(clean)
}

///|
/// Extract `@name`, `@#channel`, `@all`, and `@you` mentions from free text
/// while ignoring email-like tokens (`foo@bar.com`).
pub fn parse_mentions(text : String) -> Array[String] {
  let lower = text.to_lower()
  let out : Array[String] = []
  let len = lower.length()
  let mut i = 0
  while i < len {
    if lower[i] == '@'.to_int().to_uint16() {
      if i > 0 && is_token_word_char(lower[i - 1]) {
        i += 1
        continue
      }
      let start = i + 1
      if start >= len {
        break
      }
      let mut j = start
      if lower[j] == '#'.to_int().to_uint16() {
        j += 1
        let ch_start = j
        while j < len && is_name_char(lower[j]) {
          j += 1
        }
        if j > ch_start {
          push_unique(out, lower[start:j].to_owned())
        }
        i = j
        continue
      }
      while j < len && is_name_char(lower[j]) {
        j += 1
      }
      if j > start {
        push_unique(out, lower[start:j].to_owned())
      }
      i = j
    } else {
      i += 1
    }
  }
  out
}

///|
/// Extract numeric `#seq` references from post text.
pub fn parse_refs(text : String) -> Array[Int32] {
  let out : Array[Int32] = []
  let len = text.length()
  let mut i = 0
  while i < len {
    if text[i] == '#'.to_int().to_uint16() {
      if i > 0 && is_token_word_char(text[i - 1]) {
        i += 1
        continue
      }
      let start = i + 1
      let mut j = start
      let mut acc = 0
      while j < len && is_digit(text[j]) {
        acc = acc * 10 + (text[j].to_int() - '0'.to_int())
        j += 1
      }
      if j > start && acc > 0 && !out.contains(acc) {
        out.push(acc)
      }
      i = j
    } else {
      i += 1
    }
  }
  out
}

///|
fn find_member_index(state : SwarmBoardState, name : String) -> Int32 {
  let clean = name.trim().to_owned().to_lower()
  for i = 0; i < state.members.length(); i = i + 1 {
    if state.members[i].name == clean {
      return i
    }
  }
  -1
}

///|
/// Resolve recipients for a board post across direct `@member`, `@group`
/// (exact `group` match or `<group>-` prefix), `@#channel` subscribers,
/// `@all`, and `@you`, excluding `from` and `Killed` members.
pub fn resolve_recipients(
  state : SwarmBoardState,
  from : String,
  text : String,
  explicit_to~ : Array[String] = [],
  channel~ : String = "",
) -> (Array[String], Bool) {
  let sender = from.trim().to_owned().to_lower()
  let tokens : Array[String] = []
  for t in explicit_to {
    let clean = t.trim().to_owned().to_lower()
    if !clean.is_empty() {
      push_unique(tokens, clean)
    }
  }
  for t in parse_mentions(text) {
    push_unique(tokens, t)
  }
  let clean_channel = channel.trim().to_owned().to_lower()
  let norm_channel = if clean_channel.has_prefix("#") {
    clean_channel[1:].to_owned()
  } else {
    clean_channel
  }
  if !norm_channel.is_empty() {
    push_unique(tokens, "#" + norm_channel)
  }

  let recipients : Array[String] = []
  let mut is_all = false
  for tok in tokens {
    if tok == "all" {
      is_all = true
      for m in state.members {
        if m.name != sender && m.state != SwarmMemberState::Killed {
          push_unique(recipients, m.name)
        }
      }
      continue
    }
    if tok == "you" {
      if sender != "you" {
        push_unique(recipients, "you")
      }
      continue
    }
    if tok.has_prefix("#") {
      let ch = tok[1:].to_owned()
      for m in state.members {
        if m.name != sender &&
          m.state != SwarmMemberState::Killed &&
          m.channels.contains(ch) {
          push_unique(recipients, m.name)
        }
      }
      continue
    }
    let idx = find_member_index(state, tok)
    if idx >= 0 {
      let m = state.members[idx]
      if m.name != sender && m.state != SwarmMemberState::Killed {
        push_unique(recipients, m.name)
      }
      continue
    }
    let group_prefix = tok + "-"
    for m in state.members {
      if m.name != sender &&
        m.state != SwarmMemberState::Killed &&
        (m.group == tok || m.name.has_prefix(group_prefix)) {
        push_unique(recipients, m.name)
      }
    }
  }
  (recipients, is_all)
}

///|
pub fn is_done_post(text : String) -> Bool {
  text.to_lower().contains("[done]")
}

///|
pub fn is_swarm_done(state : SwarmBoardState) -> Bool {
  let mut worker_count = 0
  for m in state.members {
    if m.role == SwarmMemberRole::Worker && m.state != SwarmMemberState::Killed {
      worker_count += 1
      if !m.done {
        return false
      }
    }
  }
  worker_count > 0
}

///|
pub fn pending_for(
  state : SwarmBoardState,
  member_name : String,
) -> Array[SwarmBoardPost] {
  let idx = find_member_index(state, member_name)
  if idx < 0 {
    return []
  }
  let m = state.members[idx]
  if m.state == SwarmMemberState::Killed {
    return []
  }
  let out : Array[SwarmBoardPost] = []
  for p in state.posts {
    if p.seq <= m.last_read_seq || p.from == m.name {
      continue
    }
    let in_channel = !p.channel.is_empty() && m.channels.contains(p.channel)
    if p.all || p.to.contains(m.name) || in_channel {
      out.push(p)
    }
  }
  out
}

///|
pub fn compute_edges(state : SwarmBoardState) -> Array[SwarmEdge] {
  let edges : Array[SwarmEdge] = []
  for p in state.posts {
    for target in p.to {
      let mut found = -1
      for i = 0; i < edges.length(); i = i + 1 {
        if edges[i].from == p.from && edges[i].to == target {
          found = i
          break
        }
      }
      if found >= 0 {
        let cur = edges[found]
        edges[found] = {
          ..cur,
          count: cur.count + 1,
          last_seq: if p.seq > cur.last_seq {
            p.seq
          } else {
            cur.last_seq
          },
        }
      } else {
        edges.push({ from: p.from, to: target, count: 1, last_seq: p.seq, })
      }
    }
  }
  edges
}

///|
pub fn open_asks(state : SwarmBoardState) -> Array[SwarmAsk] {
  let coord_idx = find_member_index(state, "coordinator")
  let answered_seq = if coord_idx >= 0 {
    state.members[coord_idx].answered_seq
  } else {
    0
  }
  let out : Array[SwarmAsk] = []
  for p in state.posts {
    if p.seq <= answered_seq || p.from == "you" || p.from == "coordinator" {
      continue
    }
    if p.to.contains("you") {
      out.push({ seq: p.seq, from: p.from, to: p.to, text: p.text, })
    }
  }
  out
}

///|
pub fn may_manage(
  state : SwarmBoardState,
  actor : String,
  target : String,
) -> Bool {
  let clean_actor = actor.trim().to_owned().to_lower()
  let clean_target = target.trim().to_owned().to_lower()
  if clean_actor == "coordinator" || clean_actor == "you" {
    return clean_target != "coordinator" && clean_target != "you"
  }
  if clean_actor.is_empty() || clean_actor == clean_target {
    return false
  }
  let mut cur = clean_target
  let mut depth = 0
  while !cur.is_empty() && depth < 32 {
    let idx = find_member_index(state, cur)
    if idx < 0 {
      return false
    }
    let parent = state.members[idx].parent
    if parent == clean_actor {
      return true
    }
    cur = parent
    depth += 1
  }
  false
}

///|
pub fn stall_tick(
  state : SwarmBoardState,
  now_ms : Int64,
) -> (SwarmBoardState, SwarmBoardPost?) {
  if !state.active || state.monitor.alert_count >= SWARM_STALL_MAX_ALERTS {
    return (state, None)
  }
  let pending_workers : Array[String] = []
  for m in state.members {
    if m.role == SwarmMemberRole::Worker &&
      m.state != SwarmMemberState::Killed &&
      !m.done {
      pending_workers.push(m.name)
    }
  }
  if pending_workers.is_empty() {
    return (state, None)
  }
  if now_ms - state.monitor.last_activity_ms < SWARM_STALL_QUIET_MS {
    return (state, None)
  }
  if state.monitor.alert_count > 0 &&
    now_ms - state.monitor.last_alert_ms < SWARM_STALL_REPEAT_MS {
    return (state, None)
  }
  let seq = state.next_seq
  let post : SwarmBoardPost = {
    seq,
    from: "system",
    to: ["coordinator"],
    all: false,
    channel: "",
    kind: SwarmPostKind::Stall,
    refs: [],
    text: "[stall] @coordinator no board activity for 3m+; waiting on: " +
    pending_workers.join(", "),
    created_at_ms: now_ms,
  }
  let posts = state.posts.copy()
  posts.push(post)
  let next_state : SwarmBoardState = {
    ..state,
    next_seq: seq + 1,
    posts,
    monitor: {
      ..state.monitor,
      last_alert_ms: now_ms,
      alert_count: state.monitor.alert_count + 1,
    },
  }
  (next_state, Some(post))
}

///|
pub fn check_nudge_needed(
  state : SwarmBoardState,
  member_name : String,
) -> (SwarmBoardState, String?) {
  let idx = find_member_index(state, member_name)
  if idx < 0 {
    return (state, None)
  }
  let m = state.members[idx]
  if m.role != SwarmMemberRole::Worker ||
    m.state == SwarmMemberState::Killed ||
    m.done ||
    m.woke_at <= 0 ||
    m.nudged_at == m.woke_at {
    return (state, None)
  }
  for p in state.posts {
    if p.from == m.name && p.seq > m.woke_at {
      return (state, None)
    }
  }
  let members = state.members.copy()
  members[idx] = { ..m, nudged_at: m.woke_at, }
  let nudge = "[swarm nudge] You finished a turn without posting to the board after #\{m.woke_at}. Post your progress or `@coordinator [done] ...` so the swarm can continue."
  ({ ..state, members, }, Some(nudge))
}

///|
pub fn wake_text(
  state : SwarmBoardState,
  member_name : String,
  unread : Array[SwarmBoardPost],
) -> String {
  if unread.is_empty() {
    return ""
  }
  let buf = StringBuilder()
  buf.write_string(
    "[swarm board '\{state.title}' — messages for @\{member_name}]\n",
  )
  let total = unread.length()
  let start = if total > SWARM_MAX_WAKE_POSTS {
    buf.write_string(
      "(showing latest \{SWARM_MAX_WAKE_POSTS} of \{total} unread; call swarm action='read' for full history)\n",
    )
    total - SWARM_MAX_WAKE_POSTS
  } else {
    0
  }
  for i = start; i < total; i = i + 1 {
    let p = unread[i]
    let chan_tag = if p.channel.is_empty() { "" } else { " #" + p.channel }
    buf.write_string("#\{p.seq} \{p.from}\{chan_tag}: \{p.text}\n")
  }
  buf.write_string(
    "Reply using swarm(action='post', from='\{member_name}', text='...') with @mentions. Include '[done]' when your assignment is finished.",
  )
  buf.to_string()
}

///|
pub fn worker_system_prompt(
  swarm_title : String,
  member_name : String,
  parent : String,
  brief : String,
  isolated_cwd : String?,
) -> String {
  let ws_note = match isolated_cwd {
    Some(path) =>
      "Your isolated writable workspace is: \{path}. Keep edits scoped to your assignment."
    None => "You share the repository in read-only mode. Do not edit files."
  }
  "You are Swarm worker '\{member_name}' on board '\{swarm_title}' (parent: \{parent}).\n" +
  "Brief: \{brief}\n" +
  ws_note +
  "\nCommunicate via swarm(action='post', from='\{member_name}', text='...') using @name, @#channel, @all, or @you. Include '[done]' in your final post."
}

///|
/// Build `posoco_ext_swarm:board@1` `UiResourceDraft` for the desktop Swarm card.
pub fn swarm_board_ui_resource_draft(
  state : SwarmBoardState,
  session_id~ : String = "",
) -> @posoco.UiResourceDraft {
  let mut active_workers = 0
  let mut done_workers = 0
  for m in state.members {
    if m.role == SwarmMemberRole::Worker && m.state != SwarmMemberState::Killed {
      active_workers += 1
      if m.done {
        done_workers += 1
      }
    }
  }
  let post_start = if state.posts.length() > 60 {
    state.posts.length() - 60
  } else {
    0
  }
  let recent_posts : Array[Json] = []
  for i = post_start; i < state.posts.length(); i = i + 1 {
    recent_posts.push(state.posts[i].to_json())
  }
  let edges = compute_edges(state).map(fn(e) {
    Json::object({
      "from": Json::string(e.from),
      "to": Json::string(e.to),
      "count": Json::number(e.count.to_double()),
      "last_seq": Json::number(e.last_seq.to_double()),
    })
  })
  let asks = open_asks(state).map(fn(a) {
    Json::object({
      "seq": Json::number(a.seq.to_double()),
      "from": Json::string(a.from),
      "to": Json::array(a.to.map(Json::string)),
      "text": Json::string(a.text),
    })
  })
  let plan_json = match state.plan {
    Some(p) =>
      Json::object({
        "goal": Json::string(p.goal),
        "steps": Json::array(p.steps.map(Json::string)),
        "updated_at_ms": Json::number(p.updated_at_ms.to_double()),
      })
    None => Json::null()
  }
  let actions : Array[@posoco.UiActionSpec] = if state.active {
    [
      action_spec("swarm.post", "Post"),
      action_spec("swarm.kill", "Kill"),
      action_spec("swarm.end", "Stop"),
    ]
  } else {
    [action_spec("swarm.board.clear", "Dismiss")]
  }
  @posoco.UiResourceDraft::new(
    key=SWARM_BOARD_KEY,
    kind=@posoco.UiResourceKind::custom(
      namespace_=EXTENSION_ID,
      name=SWARM_BOARD_KIND_NAME,
      schema_version=1,
    ),
    scope=swarm_scope(session_id),
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title=state.title,
    body=@posoco.UiResourceBody::Custom(
      Json::object({
        "surface": Json::string("swarm_board"),
        "swarm_id": Json::string(state.swarm_id),
        "title": Json::string(state.title),
        "active": Json::boolean(state.active),
        "created_at_ms": Json::number(state.created_at_ms.to_double()),
        "channels": Json::array(state.channels.map(Json::string)),
        "plan": plan_json,
        "members": Json::array(state.members.map(fn(m) { m.to_json() })),
        "posts": Json::array(recent_posts),
        "edges": Json::array(edges),
        "asks": Json::array(asks),
        "counts": Json::object({
          "members": Json::number(state.members.length().to_double()),
          "active_workers": Json::number(active_workers.to_double()),
          "done_workers": Json::number(done_workers.to_double()),
          "posts": Json::number(state.posts.length().to_double()),
        }),
      }),
    ),
    actions~,
  )
}
