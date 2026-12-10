///|
/// VSync-driven Jitter Buffer and adaptive stream pacer.
///
/// Decouples erratic LLM SSE arrival timing from the host display refresh rate
/// (60/120/240Hz DisplayLink in Scena MyGo, or 30/60Hz `tea.Tick` in Cetas
/// Bubble Tea) to prevent render stalls and chunk-by-chunk layout jumps.

///|
#derive(Eq, Debug)
pub(all) enum StreamPhase {
  Idle
  Waiting
  Rendering
  Flushing
}

///|
pub extend StreamPhase with Eq::{equal, not_equal}

///|
pub extend StreamPhase with Debug::{to_repr}

///|
pub fn StreamPhase::as_string(self : StreamPhase) -> String {
  match self {
    Idle => "idle"
    Waiting => "waiting"
    Rendering => "rendering"
    Flushing => "flushing"
  }
}

///|
pub(all) struct PacerConfig {
  min_cps : Double
  max_cps : Double
  default_cps : Double
  large_append : Int32
  flush_max_seconds : Double
  flush_speedup : Double
  min_flush_cps : Double
  max_flush_cps : Double
  stall_threshold_ms : Int64
  wait_timeout_ms : Int64
}

///|
pub fn PacerConfig::default() -> PacerConfig {
  {
    min_cps: 18.0,
    max_cps: 900.0,
    default_cps: 60.0,
    large_append: 1200,
    flush_max_seconds: 1.5,
    flush_speedup: 1.5,
    min_flush_cps: 24.0,
    max_flush_cps: 1000.0,
    stall_threshold_ms: 450L,
    wait_timeout_ms: 5000L,
  }
}

///|
struct ArrivalSample {
  ts_ms : Int64
  chars : Int32
}

///|
pub(all) struct PacerTickResult {
  delta : String
  phase : StreamPhase
  backlog : Int32
  current_cps : Double
  render_stalls : Int32
  api_stalls : Int32
}

///|
pub struct StreamPacer {
  priv cfg : PacerConfig
  priv mut target : String
  priv mut displayed_len : Int32
  priv mut streaming : Bool
  priv mut phase : StreamPhase
  priv mut last_frame_ms : Int64
  priv mut last_input_ms : Int64
  priv mut stream_start_ms : Int64
  priv mut stream_start_len : Int32
  priv mut max_gap_ms : Int64
  priv mut stall_count : Int32
  priv mut render_stalls : Int32
  priv mut was_rendering : Bool
  priv mut char_accum : Double
  priv mut current_cps : Double
  priv arrivals : Array[ArrivalSample]
}

///|
pub fn StreamPacer::new(
  cfg~ : PacerConfig = PacerConfig::default(),
) -> StreamPacer {
  {
    cfg,
    target: "",
    displayed_len: 0,
    streaming: false,
    phase: Idle,
    last_frame_ms: 0L,
    last_input_ms: 0L,
    stream_start_ms: 0L,
    stream_start_len: 0,
    max_gap_ms: 0L,
    stall_count: 0,
    render_stalls: 0,
    was_rendering: false,
    char_accum: 0.0,
    current_cps: 0.0,
    arrivals: [],
  }
}

///|
fn clamp_double(v : Double, lo : Double, hi : Double) -> Double {
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
/// Aligns a UTF-16 code-unit end offset so slices never split a surrogate pair
/// (emoji / supplementary planes). MoonBit `String` is UTF-16 indexed.
pub fn align_slice_end(text : String, end : Int32) -> Int32 {
  let len = text.length()
  if end <= 0 {
    return 0
  }
  if end >= len {
    return len
  }
  let prev = text.code_unit_at(end - 1).to_int()
  let next = text.code_unit_at(end).to_int()
  if prev >= 0xD800 && prev <= 0xDBFF && next >= 0xDC00 && next <= 0xDFFF {
    return end + 1
  }
  end
}

///|
pub fn StreamPacer::phase(self : StreamPacer) -> StreamPhase {
  self.phase
}

///|
pub fn StreamPacer::backlog(self : StreamPacer) -> Int32 {
  let b = self.target.length() - self.displayed_len
  if b < 0 {
    0
  } else {
    b
  }
}

///|
pub fn StreamPacer::is_active(self : StreamPacer) -> Bool {
  self.streaming || self.backlog() > 0 || self.phase != Idle
}

///|
pub fn StreamPacer::target_text(self : StreamPacer) -> String {
  self.target
}

///|
pub fn StreamPacer::displayed_len(self : StreamPacer) -> Int32 {
  self.displayed_len
}

///|
pub fn StreamPacer::render_stalls(self : StreamPacer) -> Int32 {
  self.render_stalls
}

///|
pub fn StreamPacer::api_stalls(self : StreamPacer) -> Int32 {
  self.stall_count
}

///|
/// Ingest one upstream SSE text delta into the staging buffer without touching
/// the committed display pointer.
pub fn StreamPacer::ingest(
  self : StreamPacer,
  chunk : String,
  now_ms : Int64,
) -> Unit {
  if chunk.is_empty() {
    return
  }
  if !self.streaming {
    self.streaming = true
    if self.stream_start_ms == 0L {
      self.stream_start_ms = now_ms
      self.stream_start_len = self.displayed_len
    }
  }
  if self.last_input_ms > 0L && now_ms > self.last_input_ms {
    let gap = now_ms - self.last_input_ms
    if gap > self.max_gap_ms {
      self.max_gap_ms = gap
    }
    if gap >= self.cfg.stall_threshold_ms {
      self.stall_count += 1
    }
  }
  self.last_input_ms = now_ms
  self.target = self.target + chunk
  self.arrivals.push({ ts_ms: now_ms, chars: chunk.length(), })
  // Keep a bounded sliding window (last 24 samples / 4 seconds).
  while self.arrivals.length() > 24 {
    ignore(self.arrivals.remove(0))
  }
  while self.arrivals.length() > 2 && now_ms - self.arrivals[0].ts_ms > 4000L {
    ignore(self.arrivals.remove(0))
  }
  if self.phase == Idle {
    self.phase = Waiting
  }
}

///|
/// Marks upstream SSE generation finished; remaining backlog enters `Flushing`.
pub fn StreamPacer::finish(self : StreamPacer, _now_ms : Int64) -> Unit {
  self.streaming = false
  if self.backlog() > 0 {
    self.phase = Flushing
  } else {
    self.phase = Idle
    self.current_cps = 0.0
    self.last_frame_ms = 0L
  }
}

///|
/// Immediately releases all buffered characters (for instant flush / tests).
pub fn StreamPacer::flush_immediate(self : StreamPacer) -> String {
  self.streaming = false
  self.phase = Idle
  self.current_cps = 0.0
  self.char_accum = 0.0
  self.last_frame_ms = 0L
  let total = self.target.length()
  if self.displayed_len >= total {
    return ""
  }
  let delta = self.target[self.displayed_len:total].to_owned()
  self.displayed_len = total
  delta
}

///|
fn StreamPacer::recent_arrival_cps(
  self : StreamPacer,
  now_ms : Int64,
) -> Double {
  if self.arrivals.length() < 2 {
    return self.cfg.default_cps
  }
  let window_ms = now_ms - self.arrivals[0].ts_ms
  if window_ms <= 50L {
    return self.cfg.default_cps
  }
  let mut sum = 0
  for sample in self.arrivals {
    sum += sample.chars
  }
  sum.to_double() * 1000.0 / window_ms.to_double()
}

///|
/// Advance the pacer by one VSync frame timestamp (`now_ms`) and return ONLY
/// the newly released slice for this frame.
pub fn StreamPacer::tick(self : StreamPacer, now_ms : Int64) -> PacerTickResult {
  let total = self.target.length()
  let cur = self.displayed_len
  let backlog = if total > cur { total - cur } else { 0 }

  if backlog == 0 {
    if !self.streaming {
      self.phase = Idle
      self.current_cps = 0.0
      self.last_frame_ms = 0L
    } else {
      if self.was_rendering {
        self.render_stalls += 1
        self.was_rendering = false
      }
      self.phase = Waiting
      self.current_cps = 0.0
      self.last_frame_ms = now_ms
    }
    return {
      delta: "",
      phase: self.phase,
      backlog: 0,
      current_cps: self.current_cps,
      render_stalls: self.render_stalls,
      api_stalls: self.stall_count,
    }
  }

  let dt_s = if self.last_frame_ms <= 0L || now_ms <= self.last_frame_ms {
    0.016
  } else {
    clamp_double(
      (now_ms - self.last_frame_ms).to_double() / 1000.0,
      0.001,
      0.05,
    )
  }
  self.last_frame_ms = now_ms

  // Phase 1: Gentle catch-up flush once upstream stream has completed.
  if !self.streaming {
    self.phase = Flushing
    let recent = self.recent_arrival_cps(now_ms)
    let natural_cps = if recent * self.cfg.flush_speedup >
      self.cfg.min_flush_cps {
      recent * self.cfg.flush_speedup
    } else {
      self.cfg.min_flush_cps
    }
    let catchup_cps = backlog.to_double() / self.cfg.flush_max_seconds
    let raw_cps = if natural_cps > catchup_cps {
      natural_cps
    } else {
      catchup_cps
    }
    let cps = clamp_double(
      raw_cps,
      self.cfg.min_flush_cps,
      self.cfg.max_flush_cps,
    )
    self.current_cps = cps
    self.char_accum += cps * dt_s
    let mut step = self.char_accum.to_int()
    if step > backlog {
      step = backlog
    }
    if step < 1 {
      return {
        delta: "",
        phase: Flushing,
        backlog,
        current_cps: cps,
        render_stalls: self.render_stalls,
        api_stalls: self.stall_count,
      }
    }
    self.char_accum -= step.to_double()
    let next_end = align_slice_end(self.target, cur + step)
    let delta = self.target[cur:next_end].to_owned()
    self.displayed_len = next_end
    let rem = total - next_end
    if rem <= 0 {
      self.phase = Idle
      self.current_cps = 0.0
      self.last_frame_ms = 0L
    }
    return {
      delta,
      phase: self.phase,
      backlog: if rem > 0 {
        rem
      } else {
        0
      },
      current_cps: self.current_cps,
      render_stalls: self.render_stalls,
      api_stalls: self.stall_count,
    }
  }

  // Phase 2: Cold-start initial buffering so first render doesn't immediately stall.
  let never_rendered = cur <= self.stream_start_len
  let elapsed_ms = if self.stream_start_ms > 0L && now_ms > self.stream_start_ms {
    now_ms - self.stream_start_ms
  } else {
    0L
  }
  let gap_factor = {
    let g = self.max_gap_ms.to_double() * 2.0 / 1000.0
    if g > 1.0 {
      g
    } else {
      1.0
    }
  }
  let min_initial_buf = {
    let computed = (self.cfg.min_cps * 2.0 * gap_factor).to_int()
    if computed > 48 {
      computed
    } else {
      48
    }
  }
  if never_rendered &&
    elapsed_ms < self.cfg.wait_timeout_ms &&
    backlog < min_initial_buf {
    self.phase = Waiting
    self.current_cps = 0.0
    return {
      delta: "",
      phase: Waiting,
      backlog,
      current_cps: 0.0,
      render_stalls: self.render_stalls,
      api_stalls: self.stall_count,
    }
  }

  // Phase 3: Adaptive anti-starvation rendering rate.
  let arrival_cps = if self.arrivals.length() >= 2 {
    self.recent_arrival_cps(now_ms)
  } else {
    self.cfg.min_cps
  }
  let chars_received = total - self.stream_start_len
  let effective_cps = if elapsed_ms > 1000L && chars_received > 10 {
    chars_received.to_double() * 1000.0 / elapsed_ms.to_double()
  } else {
    arrival_cps
  }
  let max_gap_s = {
    let g = self.max_gap_ms.to_double() / 1000.0
    if g > 0.5 {
      g
    } else {
      0.5
    }
  }
  let safety = 1.5 + self.stall_count.to_double() * 0.2
  let safe_cps = backlog.to_double() / (max_gap_s * safety)
  let arrival_cap = if arrival_cps < effective_cps {
    arrival_cps
  } else {
    effective_cps
  }
  let target_cps = if safe_cps < arrival_cap { safe_cps } else { arrival_cap }
  let cps = clamp_double(target_cps, self.cfg.min_cps, self.cfg.max_cps)
  self.phase = Rendering
  self.current_cps = cps
  self.was_rendering = true

  self.char_accum += cps * dt_s
  let mut step = self.char_accum.to_int()
  if step > backlog {
    step = backlog
  }
  if step < 1 {
    return {
      delta: "",
      phase: Rendering,
      backlog,
      current_cps: cps,
      render_stalls: self.render_stalls,
      api_stalls: self.stall_count,
    }
  }
  self.char_accum -= step.to_double()
  let next_end = align_slice_end(self.target, cur + step)
  let delta = self.target[cur:next_end].to_owned()
  self.displayed_len = next_end
  let rem = total - next_end
  {
    delta,
    phase: Rendering,
    backlog: if rem > 0 {
      rem
    } else {
      0
    },
    current_cps: cps,
    render_stalls: self.render_stalls,
    api_stalls: self.stall_count,
  }
}
