///|
/// Multi-stream VSync coordinator (`StreamHub`) reusable by any Posoco host
/// (Scena MyGo desktop, Cetas Bubble Tea TUI, or Web).

///|
priv struct ActiveStream {
  session_id : String
  turn_id : String
  kind : String
  pacer : StreamPacer
  blocks : BlockTracker
  mut last_phase : StreamPhase
  mut finished_blocks : Bool
}

///|
pub(all) struct StreamFrameDelta {
  session_id : String
  turn_id : String
  kind : String
  phase : StreamPhase
  delta : String
  backlog : Int32
  current_cps : Double
  render_stalls : Int32
  api_stalls : Int32
  blocks : Array[StreamBlockDelta]
}

///|
pub fn StreamFrameDelta::to_json(self : StreamFrameDelta) -> Json {
  let m : Map[String, Json] = Map::from_array([
    ("session_id", Json::string(self.session_id)),
    ("turn_id", Json::string(self.turn_id)),
    ("kind", Json::string(self.kind)),
    ("phase", Json::string(self.phase.as_string())),
    ("backlog", Json::number(self.backlog.to_double())),
    ("current_cps", Json::number(self.current_cps)),
    ("render_stalls", Json::number(self.render_stalls.to_double())),
    ("api_stalls", Json::number(self.api_stalls.to_double())),
  ])
  if !self.delta.is_empty() {
    m["delta"] = Json::string(self.delta)
  }
  if !self.blocks.is_empty() {
    m["blocks"] = Json::array(self.blocks.map(fn(b) { b.to_json() }))
  }
  Json::object(m)
}

///|
struct StreamHub {
  cfg : PacerConfig
  streams : Map[String, ActiveStream]
  order : Array[String]
}

///|
pub fn StreamHub::new(cfg~ : PacerConfig = PacerConfig::default()) -> StreamHub {
  { cfg, streams: Map::from_array([]), order: [], }
}

///|
fn stream_key(session_id : String, turn_id : String, kind : String) -> String {
  session_id + "|" + turn_id + "|" + kind
}

///|
fn StreamHub::get_or_create(
  self : StreamHub,
  session_id : String,
  turn_id : String,
  kind : String,
) -> ActiveStream {
  let key = stream_key(session_id, turn_id, kind)
  match self.streams.get(key) {
    Some(st) => st
    None => {
      let st : ActiveStream = {
        session_id,
        turn_id,
        kind,
        pacer: StreamPacer::new(cfg=self.cfg),
        blocks: BlockTracker::new(),
        last_phase: Idle,
        finished_blocks: false,
      }
      self.streams[key] = st
      self.order.push(key)
      st
    }
  }
}

///|
pub fn StreamHub::ingest(
  self : StreamHub,
  session_id : String,
  turn_id : String,
  kind : String,
  chunk : String,
  now_ms : Int64,
) -> Unit {
  if chunk.is_empty() {
    return
  }
  let st = self.get_or_create(session_id, turn_id, kind)
  st.finished_blocks = false
  st.pacer.ingest(chunk, now_ms)
}

///|
pub fn StreamHub::finish_stream(
  self : StreamHub,
  session_id : String,
  turn_id : String,
  kind : String,
  now_ms : Int64,
) -> Unit {
  let key = stream_key(session_id, turn_id, kind)
  match self.streams.get(key) {
    Some(st) => st.pacer.finish(now_ms)
    None => ()
  }
}

///|
pub fn StreamHub::finish_turn(
  self : StreamHub,
  session_id : String,
  turn_id : String,
  now_ms : Int64,
) -> Unit {
  for _, st in self.streams {
    if st.session_id == session_id && st.turn_id == turn_id {
      st.pacer.finish(now_ms)
    }
  }
}

///|
fn StreamHub::drain_stream_entry(
  self : StreamHub,
  key : String,
  st : ActiveStream,
) -> StreamFrameDelta? {
  ignore(self)
  let delta = st.pacer.flush_immediate()
  let block_deltas = if st.kind == "assistant" {
    let b = st.blocks.push(delta)
    for f in st.blocks.finish() {
      b.push(f)
    }
    b
  } else {
    []
  }
  st.finished_blocks = true
  let _ = key
  if !delta.is_empty() || !block_deltas.is_empty() || st.last_phase != Idle {
    Some({
      session_id: st.session_id,
      turn_id: st.turn_id,
      kind: st.kind,
      phase: Idle,
      delta,
      backlog: 0,
      current_cps: 0.0,
      render_stalls: st.pacer.render_stalls(),
      api_stalls: st.pacer.api_stalls(),
      blocks: block_deltas,
    })
  } else {
    None
  }
}

///|
/// Immediately drain a single stream (`session_id`, `turn_id`, `kind`), leaving
/// sibling streams (such as an active assistant answer) untouched.
pub fn StreamHub::flush_stream_immediate(
  self : StreamHub,
  session_id : String,
  turn_id : String,
  kind : String,
) -> Array[StreamFrameDelta] {
  let out : Array[StreamFrameDelta] = []
  let key = stream_key(session_id, turn_id, kind)
  match self.streams.get(key) {
    Some(st) => {
      match self.drain_stream_entry(key, st) {
        Some(frame) => out.push(frame)
        None => ()
      }
      self.streams.remove(key)
      self.prune_order()
    }
    None => ()
  }
  out
}

///|
/// Immediately drain every buffered stream belonging to `session_id` without
/// disturbing other sessions.
pub fn StreamHub::flush_session_immediate(
  self : StreamHub,
  session_id : String,
) -> Array[StreamFrameDelta] {
  let out : Array[StreamFrameDelta] = []
  let remove_keys : Array[String] = []
  for key in self.order {
    match self.streams.get(key) {
      Some(st) if st.session_id == session_id => {
        match self.drain_stream_entry(key, st) {
          Some(frame) => out.push(frame)
          None => ()
        }
        remove_keys.push(key)
      }
      _ => ()
    }
  }
  if !remove_keys.is_empty() {
    for k in remove_keys {
      self.streams.remove(k)
    }
    self.prune_order()
  }
  out
}

///|
/// Immediately drain all buffered text for a turn (used when closing or in
/// instant/test settlement).
pub fn StreamHub::flush_turn_immediate(
  self : StreamHub,
  session_id : String,
  turn_id : String,
) -> Array[StreamFrameDelta] {
  let out : Array[StreamFrameDelta] = []
  let remove_keys : Array[String] = []
  for key in self.order {
    match self.streams.get(key) {
      Some(st) if st.session_id == session_id && st.turn_id == turn_id => {
        match self.drain_stream_entry(key, st) {
          Some(frame) => out.push(frame)
          None => ()
        }
        remove_keys.push(key)
      }
      _ => ()
    }
  }
  for k in remove_keys {
    self.streams.remove(k)
  }
  self.prune_order()
  out
}

///|
pub fn StreamHub::has_active(self : StreamHub) -> Bool {
  for _, st in self.streams {
    if st.pacer.is_active() {
      return true
    }
  }
  false
}

///|
pub fn StreamHub::has_active_for_session(
  self : StreamHub,
  session_id : String,
) -> Bool {
  for _, st in self.streams {
    if st.session_id == session_id && st.pacer.is_active() {
      return true
    }
  }
  false
}

///|
fn StreamHub::prune_order(self : StreamHub) -> Unit {
  let kept : Array[String] = []
  for k in self.order {
    if self.streams.contains(k) {
      kept.push(k)
    }
  }
  self.order.clear()
  for k in kept {
    self.order.push(k)
  }
}

///|
/// Advance all active streams by one VSync timestamp (`now_ms`) and emit ONLY
/// streams with newly released deltas, block patches, or phase transitions.
pub fn StreamHub::tick(
  self : StreamHub,
  now_ms : Int64,
) -> Array[StreamFrameDelta] {
  let out : Array[StreamFrameDelta] = []
  let done_keys : Array[String] = []
  for key in self.order {
    match self.streams.get(key) {
      None => ()
      Some(st) => {
        let res = st.pacer.tick(now_ms)
        let block_deltas : Array[StreamBlockDelta] = if st.kind == "assistant" {
          let b = st.blocks.push(res.delta)
          if res.phase == Idle && !st.finished_blocks {
            st.finished_blocks = true
            for f in st.blocks.finish() {
              b.push(f)
            }
          }
          b
        } else {
          []
        }
        let phase_changed = res.phase != st.last_phase
        st.last_phase = res.phase
        if !res.delta.is_empty() || !block_deltas.is_empty() || phase_changed {
          out.push({
            session_id: st.session_id,
            turn_id: st.turn_id,
            kind: st.kind,
            phase: res.phase,
            delta: res.delta,
            backlog: res.backlog,
            current_cps: res.current_cps,
            render_stalls: res.render_stalls,
            api_stalls: res.api_stalls,
            blocks: block_deltas,
          })
        }
        if res.phase == Idle && !st.pacer.is_active() {
          done_keys.push(key)
        }
      }
    }
  }
  if !done_keys.is_empty() {
    for k in done_keys {
      self.streams.remove(k)
    }
    self.prune_order()
  }
  out
}
