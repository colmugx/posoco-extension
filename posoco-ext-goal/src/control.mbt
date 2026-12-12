///|
/// Persistence, interactive `/goal` CommandPort, mid-flight steering, and
/// Posoco `UiResourceDraft` projection for `posoco-ext-goal`.

///|
/// Host-supplied persistence seam so active/paused/blocked/stopped goals survive
/// process restarts cleanly (e.g., HawDB in Scena, JSON file in CLI hosts).
pub(open) trait GoalStore {
  fn save(Self, session_id : String, snapshot : Json) -> Result[Unit, String]
  fn load(Self, session_id : String) -> Result[Json?, String]
  fn delete(Self, session_id : String) -> Result[Unit, String]
}

///|
/// Default in-memory `GoalStore` for standalone hosts and tests.
pub struct MemoryGoalStore {
  priv entries : Map[String, Json]
}

///|
pub fn MemoryGoalStore::new() -> MemoryGoalStore {
  { entries: Map::from_array([]), }
}

///|
pub impl GoalStore for MemoryGoalStore with fn save(
  self : MemoryGoalStore,
  session_id : String,
  snapshot : Json,
) -> Result[Unit, String] {
  self.entries[session_id] = snapshot
  Ok(())
}

///|
pub impl GoalStore for MemoryGoalStore with fn load(
  self : MemoryGoalStore,
  session_id : String,
) -> Result[Json?, String] {
  Ok(self.entries.get(session_id))
}

///|
pub impl GoalStore for MemoryGoalStore with fn delete(
  self : MemoryGoalStore,
  session_id : String,
) -> Result[Unit, String] {
  self.entries.remove(session_id)
  Ok(())
}

///|
pub extend MemoryGoalStore with GoalStore::{save, load, delete}

///|
/// Attach a durable `GoalStore` for automatic per-turn checkpoint persistence.
pub fn GoalRunner::set_store(self : GoalRunner, store : &GoalStore) -> Unit {
  self.store = Some(store)
}

///|
/// Register an optional host abort hook called immediately when `stop()` is
/// requested while a turn is in flight.
pub fn GoalRunner::set_abort_hook(
  self : GoalRunner,
  on_abort : () -> Unit,
) -> Unit {
  self.on_abort = Some(on_abort)
}

///|
/// Configure verification behavior when no external `GoalVerifier` is attached.
pub fn GoalRunner::set_verification_policy(
  self : GoalRunner,
  policy : GoalVerificationPolicy,
) -> Unit {
  self.options.verification_policy = policy
}

///|
fn GoalRunner::persist_checkpoint(self : GoalRunner) -> Unit {
  match (self.store, self.active_session_id) {
    (Some(store), Some(sid)) =>
      match self.checkpoint_internal(allow_in_loop=true) {
        Ok(snap) => ignore(store.save(sid, snap))
        Err(_) => ()
      }
    _ => ()
  }
}

///|
fn GoalRunner::delete_persisted_checkpoint(self : GoalRunner) -> Unit {
  match (self.store, self.active_session_id) {
    (Some(store), Some(sid)) => ignore(store.delete(sid))
    _ => ()
  }
}

///|
/// Restore a previously persisted goal snapshot for `session_id` from the
/// attached `GoalStore` into an `Idle` runner.
pub fn GoalRunner::load_persisted(
  self : GoalRunner,
  session_id : String,
) -> Result[Bool, String] {
  match self.store {
    None => Ok(false)
    Some(store) =>
      match store.load(session_id) {
        Err(e) => Err(e)
        Ok(None) => Ok(false)
        Ok(Some(snap)) =>
          match self.restore_any_checkpoint(snap) {
            Ok(_) => Ok(true)
            Err(e) => Err(e)
          }
      }
  }
}

///|
/// Queue user steering guidance to be delivered on the very next working turn
/// without resetting the goal or losing prior progress.
pub fn GoalRunner::steer(self : GoalRunner, note : String) -> Unit {
  let trimmed = note.trim().to_owned()
  if !trimmed.is_empty() {
    self.pending_steering.push(trimmed)
  }
}

///|
/// Immediately stop an active or paused goal, invoking any host abort hook so
/// an in-flight turn can be cancelled without waiting for full completion.
pub fn GoalRunner::stop(self : GoalRunner) -> Unit {
  match self.status {
    Idle | Completed => ()
    _ => {
      self.status = Stopped
      match self.on_abort {
        Some(abort_fn) => abort_fn()
        None => ()
      }
      self.persist_checkpoint()
    }
  }
}

///|
/// Build a Posoco `UiResourceDraft` (`posoco_ext_goal:status@1`) so desktop and
/// terminal hosts render live goal progress, Definition-of-Done plan items, and
/// Pause/Resume/Stop controls without hardcoding domain logic.
pub fn GoalRunner::ui_resource_draft(
  self : GoalRunner,
) -> @posoco.UiResourceDraft {
  let items : Array[Json] = self.plan.items.map(fn(item) {
    Json::object(
      Map::from_array([
        ("title", Json::string(item.title)),
        ("status", Json::string(item.status.to_string())),
      ]),
    )
  })
  let fields : Array[(String, Json)] = [
    ("surface", Json::string("transcript_card")),
    ("goal", Json::string(self.options.goal_condition)),
    ("status", Json::string(self.status.to_string())),
    ("turn", Json::number(self.current_turn.to_double())),
    ("max_turns", Json::number(self.options.budget.max_turns.to_double())),
    ("tokens", Json::number(self.usage.total_tokens.to_double())),
    ("verifier_rounds", Json::number(self.verifier_rounds.to_double())),
    ("plan", Json::array(items)),
  ]
  match self.last_stall_reason {
    Some(r) => fields.push(("stall_reason", Json::string(r)))
    None => ()
  }
  let actions : Array[@posoco.UiActionSpec] = match self.status {
    Running =>
      [
        {
          id: "pause",
          label: "Pause",
          payload: @posoco.UiActionPayloadKind::NoPayload,
        },
        {
          id: "stop",
          label: "Stop",
          payload: @posoco.UiActionPayloadKind::NoPayload,
        },
      ]
    Paused | Stopped | Blocked(_) | BudgetExhausted | Failed(_) =>
      [
        {
          id: "resume",
          label: "Resume",
          payload: @posoco.UiActionPayloadKind::NoPayload,
        },
        {
          id: "clear",
          label: "Clear",
          payload: @posoco.UiActionPayloadKind::NoPayload,
        },
      ]
    Idle | Completed => []
  }
  let scope = match self.active_session_id {
    Some(sid) if !sid.is_empty() =>
      @posoco.UiResourceScope::SessionScope(id=sid)
    _ => @posoco.UiResourceScope::AgentScope
  }
  @posoco.UiResourceDraft::new(
    key="goal_status",
    kind=@posoco.UiResourceKind::custom(
      namespace_="posoco_ext_goal",
      name="status",
      schema_version=1,
    ),
    scope~,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="Goal",
    body=@posoco.UiResourceBody::Custom(Json::object(Map::from_array(fields))),
    actions~,
  )
}

///|
/// Zero-token `CommandPort` exposing `/goal status|pause|resume|stop|steer|clear`.
pub impl @posoco.CommandPort for GoalRunner with fn commands(_self : GoalRunner) -> Array[
  @posoco.CommandDef,
] {
  [
    @posoco.CommandDef::{
      id: "goal",
      label: "Goal",
      description: "Inspect or control an active goal (status | pause | resume [note] | stop | steer <note> | clear).",
      category: "automation",
      ctype: @posoco.CommandType::Action,
      params: [
        @posoco.CommandParam::{
          name: "input",
          label: "Goal command",
          description: "Subcommand and optional argument.",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: None,
          choices: None,
          positional: true,
        },
      ],
      aliases: [],
      shortcut: None,
      icon: None,
      visible: true,
      metadata: None,
    },
  ]
}

///|
fn goal_command_input(args : Json) -> String {
  match args {
    Json::String(s) => s.trim().to_owned()
    Json::Object(fields) =>
      match fields.get("input") {
        Some(Json::String(s)) => s.trim().to_owned()
        _ =>
          match fields.get("_positional") {
            Some(Json::String(s)) => s.trim().to_owned()
            _ => ""
          }
      }
    _ => ""
  }
}

///|
fn split_first_word(raw : String) -> (String, String) {
  let trimmed = raw.trim().to_owned()
  match trimmed.find(" ") {
    Some(idx) =>
      (trimmed[:idx].to_owned().to_lower(), trimmed[idx + 1:].trim().to_owned())
    None => (trimmed.to_lower(), "")
  }
}

///|
pub impl @posoco.CommandPort for GoalRunner with fn invoke(
  self : GoalRunner,
  name : String,
  args : Json,
) -> @posoco.CommandOutcome {
  if name != "goal" {
    return @posoco.CommandOutcome::Failure(reason="unknown command: " + name)
  }
  let (sub, rest) = split_first_word(goal_command_input(args))
  match sub {
    "" | "status" => {
      let summary = "Goal [\{self.status}]: \{self.options.goal_condition} (turn \{self.current_turn}/\{self.options.budget.max_turns}, tokens \{self.usage.total_tokens})"
      @posoco.CommandOutcome::Success(
        feedback=summary,
        structured=None,
        ui_hint=None,
      )
    }
    "pause" => {
      self.pause()
      @posoco.CommandOutcome::Success(
        feedback="Goal paused (status=\{self.status}).",
        structured=None,
        ui_hint=None,
      )
    }
    "stop" | "cancel" => {
      self.stop()
      @posoco.CommandOutcome::Success(
        feedback="Goal stopped (status=\{self.status}).",
        structured=None,
        ui_hint=None,
      )
    }
    "steer" =>
      if rest.is_empty() {
        @posoco.CommandOutcome::Failure(reason="usage: /goal steer <guidance>")
      } else {
        self.steer(rest)
        @posoco.CommandOutcome::Success(
          feedback="Queued steering guidance for the next goal turn.",
          structured=None,
          ui_hint=None,
        )
      }
    "resume" => {
      if !rest.is_empty() {
        self.steer(rest)
      }
      self.resume_goal(
        extra_turns=if self.status == BudgetExhausted { 5 } else { 0 },
      )
      @posoco.CommandOutcome::Success(
        feedback="Goal ready to resume (status=\{self.status}).",
        structured=None,
        ui_hint=None,
      )
    }
    "clear" => {
      self.clear()
      @posoco.CommandOutcome::Success(
        feedback="Goal cleared.",
        structured=None,
        ui_hint=None,
      )
    }
    _ =>
      @posoco.CommandOutcome::Failure(
        reason="unknown /goal subcommand: \{sub} (expected status | pause | resume | stop | steer | clear)",
      )
  }
}

///|
pub extend GoalRunner with @posoco.CommandPort::{commands, invoke}
