///|
pub const ROUTINE_EXTENSION_ID : String = "posoco_ext_routine"

///|
pub const ROUTINE_RESOURCE_KEY : String = "routines"

///|
pub const ROUTINE_SURFACE : String = "routine_page"

///|
pub fn routine_resource_kind() -> @posoco.UiResourceKind {
  @posoco.UiResourceKind::custom(
    namespace_=ROUTINE_EXTENSION_ID,
    name="routines",
    schema_version=1,
  )
}

///|
/// When a Routine fires. Designed for both everyday non-technical presets
/// (Daily / Weekly / Interval — Apple Shortcuts style) and technical triggers
/// (Cron / Event).
#derive(Eq, Debug)
pub(all) enum RoutineTrigger {
  Manual
  Interval(every_minutes~ : Int32)
  Daily(hour~ : Int32, minute~ : Int32)
  Weekly(weekday~ : Int32, hour~ : Int32, minute~ : Int32)
  Cron(expr~ : String)
  Event(event_kind~ : String)
}

///|
pub extend RoutineTrigger with Eq::{equal, not_equal}

///|
pub extend RoutineTrigger with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn RoutineTrigger::to_json(self : RoutineTrigger) -> Json {
  match self {
    Manual => Json::object(Map::from_array([("kind", Json::string("manual"))]))
    Interval(every_minutes~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("interval")),
          ("every_minutes", Json::number(every_minutes.to_double())),
        ]),
      )
    Daily(hour~, minute~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("daily")),
          ("hour", Json::number(hour.to_double())),
          ("minute", Json::number(minute.to_double())),
        ]),
      )
    Weekly(weekday~, hour~, minute~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("weekly")),
          ("weekday", Json::number(weekday.to_double())),
          ("hour", Json::number(hour.to_double())),
          ("minute", Json::number(minute.to_double())),
        ]),
      )
    Cron(expr~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("cron")),
          ("expr", Json::string(expr)),
        ]),
      )
    Event(event_kind~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("event")),
          ("event_kind", Json::string(event_kind)),
        ]),
      )
  }
}

///|
fn clamp_int(v : Int32, lo : Int32, hi : Int32) -> Int32 {
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
fn json_int(
  fields : Map[String, Json],
  key : String,
  fallback : Int32,
) -> Int32 {
  match fields.get(key) {
    Some(Json::Number(n, ..)) => n.to_int()
    _ => fallback
  }
}

///|
fn json_opt_str(fields : Map[String, Json], key : String) -> String? {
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
pub fn RoutineTrigger::from_json(raw : Json?) -> RoutineTrigger {
  match raw {
    Some(Json::Object(fields)) =>
      match json_opt_str(fields, "kind").unwrap_or("manual").to_lower() {
        "interval" => {
          let mins = clamp_int(json_int(fields, "every_minutes", 60), 1, 10080)
          Interval(every_minutes=mins)
        }
        "daily" =>
          Daily(
            hour=clamp_int(json_int(fields, "hour", 9), 0, 23),
            minute=clamp_int(json_int(fields, "minute", 0), 0, 59),
          )
        "weekly" =>
          Weekly(
            weekday=clamp_int(json_int(fields, "weekday", 1), 0, 6),
            hour=clamp_int(json_int(fields, "hour", 9), 0, 23),
            minute=clamp_int(json_int(fields, "minute", 0), 0, 59),
          )
        "cron" => {
          let expr = json_opt_str(fields, "expr").unwrap_or("")
          if expr.is_empty() {
            Manual
          } else {
            Cron(expr~)
          }
        }
        "event" => {
          let ek = json_opt_str(fields, "event_kind").unwrap_or("")
          if ek.is_empty() {
            Manual
          } else {
            Event(event_kind=ek)
          }
        }
        _ => Manual
      }
    _ => Manual
  }
}

///|
/// Parse a lightweight 5-field cron expression (`min hour dom mon dow`) into a
/// simple minute interval or daily/weekly schedule where possible, falling back
/// to hourly polling for complex expressions.
fn parse_simple_uint(s : String) -> Int32? {
  let trimmed = s.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  let mut acc = 0
  for ch in trimmed {
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10 + (ch.to_int() - '0'.to_int())
  }
  Some(acc)
}

///|
/// Compute the next UTC epoch millisecond timestamp strictly after `now_ms`.
/// Because this always advances strictly beyond `now_ms`, laptop sleep/wake
/// naturally coalesces missed periodic ticks into a single run.
pub fn compute_next_run_ms(trigger : RoutineTrigger, now_ms : Int64) -> Int64? {
  let minute_ms = 60_000L
  let day_ms = 86_400_000L
  match trigger {
    Manual | Event(_) => None
    Interval(every_minutes~) => {
      let step = clamp_int(every_minutes, 1, 10080).to_int64() * minute_ms
      Some((now_ms / step + 1L) * step)
    }
    Daily(hour~, minute~) => {
      let h = clamp_int(hour, 0, 23).to_int64()
      let m = clamp_int(minute, 0, 59).to_int64()
      let offset = (h * 60L + m) * minute_ms
      let day_start = now_ms / day_ms * day_ms
      let candidate = day_start + offset
      if candidate > now_ms {
        Some(candidate)
      } else {
        Some(candidate + day_ms)
      }
    }
    Weekly(weekday~, hour~, minute~) => {
      let target_dow = clamp_int(weekday, 0, 6).to_int64()
      let h = clamp_int(hour, 0, 23).to_int64()
      let m = clamp_int(minute, 0, 59).to_int64()
      let offset = (h * 60L + m) * minute_ms
      let days_since_epoch = now_ms / day_ms
      // 1970-01-01 was Thursday (dow = 4 where Sunday = 0).
      let cur_dow = (days_since_epoch + 4L) % 7L
      let mut delta_days = (target_dow - cur_dow + 7L) % 7L
      let mut candidate = (days_since_epoch + delta_days) * day_ms + offset
      if candidate <= now_ms {
        delta_days = delta_days + 7L
        candidate = (days_since_epoch + delta_days) * day_ms + offset
      }
      Some(candidate)
    }
    Cron(expr~) => {
      let parts : Array[String] = []
      for seg in expr.trim().split(" ") {
        let s = seg.to_owned().trim().to_owned()
        if !s.is_empty() {
          parts.push(s)
        }
      }
      if parts.length() >= 5 {
        let min_f = parts[0]
        let hour_f = parts[1]
        let dow_f = parts[4]
        if min_f.has_prefix("*/") {
          match parse_simple_uint(min_f[2:].to_owned()) {
            Some(step) if step >= 1 =>
              return compute_next_run_ms(Interval(every_minutes=step), now_ms)
            _ => ()
          }
        }
        match (parse_simple_uint(min_f), parse_simple_uint(hour_f)) {
          (Some(m), Some(h)) =>
            match parse_simple_uint(dow_f) {
              Some(dow) =>
                return compute_next_run_ms(
                  Weekly(weekday=dow % 7, hour=h, minute=m),
                  now_ms,
                )
              None =>
                return compute_next_run_ms(Daily(hour=h, minute=m), now_ms)
            }
          _ => ()
        }
      }
      compute_next_run_ms(Interval(every_minutes=60), now_ms)
    }
  }
}

///|
#derive(Eq, Debug)
pub(all) enum ReportPolicy {
  SilentIfNoop
  AlwaysReport
}

///|
pub extend ReportPolicy with Eq::{equal, not_equal}

///|
pub extend ReportPolicy with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub impl Show for ReportPolicy with fn to_string(self : ReportPolicy) -> String {
  match self {
    SilentIfNoop => "silent_if_noop"
    AlwaysReport => "always_report"
  }
}

///|
pub extend ReportPolicy with Show::{output, to_string}

///|
pub fn ReportPolicy::parse(raw : String) -> ReportPolicy {
  match raw.trim().to_lower() {
    "always_report" | "always" | "notify" => AlwaysReport
    _ => SilentIfNoop
  }
}

///|
/// One saved automation (Routine) owned by `posoco-ext-routine`.
#derive(Eq, Debug)
pub(all) struct Routine {
  id : String
  name : String
  description : String
  enabled : Bool
  trigger : RoutineTrigger
  target_member_id : String?
  workspace : String?
  workflow_id : String?
  instruction : String
  report_policy : ReportPolicy
  run_via_guide : Bool
  next_run_at_ms : Int64?
  last_run_at_ms : Int64?
  last_status : String
  last_session_id : String?
  last_summary : String
  created_at_ms : Int64
  updated_at_ms : Int64
}

///|
pub extend Routine with Eq::{equal, not_equal}

///|
pub extend Routine with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn Routine::to_json(self : Routine) -> Json {
  let fields : Array[(String, Json)] = [
    ("id", Json::string(self.id)),
    ("name", Json::string(self.name)),
    ("description", Json::string(self.description)),
    ("enabled", Json::boolean(self.enabled)),
    ("trigger", self.trigger.to_json()),
    ("instruction", Json::string(self.instruction)),
    ("report_policy", Json::string(self.report_policy.to_string())),
    ("run_via_guide", Json::boolean(self.run_via_guide)),
    ("last_status", Json::string(self.last_status)),
    ("last_summary", Json::string(self.last_summary)),
    ("created_at_ms", Json::number(self.created_at_ms.to_double())),
    ("updated_at_ms", Json::number(self.updated_at_ms.to_double())),
  ]
  match self.target_member_id {
    Some(v) if !v.is_empty() =>
      fields.push(("target_member_id", Json::string(v)))
    _ => ()
  }
  match self.workspace {
    Some(v) if !v.is_empty() => fields.push(("workspace", Json::string(v)))
    _ => ()
  }
  match self.workflow_id {
    Some(v) if !v.is_empty() => fields.push(("workflow_id", Json::string(v)))
    _ => ()
  }
  match self.next_run_at_ms {
    Some(ts) => fields.push(("next_run_at_ms", Json::number(ts.to_double())))
    None => ()
  }
  match self.last_run_at_ms {
    Some(ts) => fields.push(("last_run_at_ms", Json::number(ts.to_double())))
    None => ()
  }
  match self.last_session_id {
    Some(v) if !v.is_empty() =>
      fields.push(("last_session_id", Json::string(v)))
    _ => ()
  }
  Json::object(Map::from_array(fields))
}

///|
pub fn Routine::from_json(raw : Json) -> Result[Routine, String] {
  guard raw is Json::Object(fields) else {
    return Err("routine must be a JSON object")
  }
  let id = match json_opt_str(fields, "id") {
    Some(v) => v
    None => return Err("routine missing 'id'")
  }
  let name = match json_opt_str(fields, "name") {
    Some(v) => v
    None => return Err("routine missing 'name'")
  }
  let enabled = match fields.get("enabled") {
    Some(Json::False) => false
    _ => true
  }
  let opt_i64 = fn(k : String) -> Int64? {
    match fields.get(k) {
      Some(Json::Number(n, ..)) => Some(n.to_int64())
      _ => None
    }
  }
  let created_at_ms = opt_i64("created_at_ms").unwrap_or(0L)
  Ok({
    id,
    name,
    description: json_opt_str(fields, "description").unwrap_or(""),
    enabled,
    trigger: RoutineTrigger::from_json(fields.get("trigger")),
    target_member_id: json_opt_str(fields, "target_member_id"),
    workspace: json_opt_str(fields, "workspace"),
    workflow_id: json_opt_str(fields, "workflow_id"),
    instruction: json_opt_str(fields, "instruction").unwrap_or(""),
    report_policy: ReportPolicy::parse(
      json_opt_str(fields, "report_policy").unwrap_or("always_report"),
    ),
    run_via_guide: match fields.get("run_via_guide") {
      Some(Json::True) => true
      _ => false
    },
    next_run_at_ms: opt_i64("next_run_at_ms"),
    last_run_at_ms: opt_i64("last_run_at_ms"),
    last_status: json_opt_str(fields, "last_status").unwrap_or("idle"),
    last_session_id: json_opt_str(fields, "last_session_id"),
    last_summary: json_opt_str(fields, "last_summary").unwrap_or(""),
    created_at_ms,
    updated_at_ms: opt_i64("updated_at_ms").unwrap_or(created_at_ms),
  })
}

///|
#derive(Eq, Debug)
pub(all) struct RoutineRun {
  run_id : String
  routine_id : String
  routine_name : String
  session_id : String
  status : String
  summary : String
  started_at_ms : Int64
  finished_at_ms : Int64?
}

///|
pub extend RoutineRun with Eq::{equal, not_equal}

///|
pub extend RoutineRun with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn RoutineRun::to_json(self : RoutineRun) -> Json {
  let fields : Array[(String, Json)] = [
    ("run_id", Json::string(self.run_id)),
    ("routine_id", Json::string(self.routine_id)),
    ("routine_name", Json::string(self.routine_name)),
    ("session_id", Json::string(self.session_id)),
    ("status", Json::string(self.status)),
    ("summary", Json::string(self.summary)),
    ("started_at_ms", Json::number(self.started_at_ms.to_double())),
  ]
  match self.finished_at_ms {
    Some(ts) => fields.push(("finished_at_ms", Json::number(ts.to_double())))
    None => ()
  }
  Json::object(Map::from_array(fields))
}

///|
pub fn RoutineRun::from_json(raw : Json) -> Result[RoutineRun, String] {
  guard raw is Json::Object(fields) else {
    return Err("routine run must be a JSON object")
  }
  let run_id = match json_opt_str(fields, "run_id") {
    Some(v) => v
    None => return Err("routine run missing 'run_id'")
  }
  let routine_id = json_opt_str(fields, "routine_id").unwrap_or("")
  let started_at_ms = match fields.get("started_at_ms") {
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => 0L
  }
  let finished_at_ms = match fields.get("finished_at_ms") {
    Some(Json::Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
  Ok({
    run_id,
    routine_id,
    routine_name: json_opt_str(fields, "routine_name").unwrap_or(""),
    session_id: json_opt_str(fields, "session_id").unwrap_or(""),
    status: json_opt_str(fields, "status").unwrap_or("ok"),
    summary: json_opt_str(fields, "summary").unwrap_or(""),
    started_at_ms,
    finished_at_ms,
  })
}

///|
#derive(Eq, Debug)
pub(all) struct RoutineSnapshot {
  revision : Int64
  routines : Array[Routine]
  runs : Array[RoutineRun]
}

///|
pub extend RoutineSnapshot with Eq::{equal, not_equal}

///|
pub extend RoutineSnapshot with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn RoutineSnapshot::empty() -> RoutineSnapshot {
  { revision: 0L, routines: [], runs: [], }
}

///|
pub fn RoutineSnapshot::copy_detached(
  self : RoutineSnapshot,
) -> RoutineSnapshot {
  {
    revision: self.revision,
    routines: self.routines.copy(),
    runs: self.runs.copy(),
  }
}

///|
pub fn RoutineSnapshot::enabled_count(self : RoutineSnapshot) -> Int32 {
  let mut count = 0
  for r in self.routines {
    if r.enabled {
      count += 1
    }
  }
  count
}

///|
pub fn RoutineSnapshot::to_resource_body_json(self : RoutineSnapshot) -> Json {
  Json::object(
    Map::from_array([
      ("surface", Json::string(ROUTINE_SURFACE)),
      ("revision", Json::number(self.revision.to_double())),
      ("enabled_count", Json::number(self.enabled_count().to_double())),
      ("routines", Json::array(self.routines.map(fn(r) { r.to_json() }))),
      ("runs", Json::array(self.runs.map(fn(run) { run.to_json() }))),
    ]),
  )
}
