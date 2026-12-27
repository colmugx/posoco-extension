///|
/// Pure `UiResourceDraft` projection for `posoco-ext-swarm`.
/// Emits `posoco_ext_swarm:run@1` so Cetas (TUI) renders a single compact HUD
/// and Scena (Desktop GUI + Band Mode) renders expandable Swarm lanes & diff
/// selection controls over the same semantic payload.

///|
fn swarm_scope(session_id : String) -> @posoco.UiResourceScope {
  if session_id.trim().is_empty() {
    @posoco.UiResourceScope::AgentScope
  } else {
    @posoco.UiResourceScope::SessionScope(id=session_id.trim().to_owned())
  }
}

///|
fn worker_record_to_json(w : SwarmWorkerRecord) -> Json {
  let ws_json = match w.workspace {
    Some(l) =>
      Json::object(
        Map::from_array([
          ("lease_id", Json::string(l.lease_id)),
          ("provider", Json::string(l.provider)),
          ("workspace_path", Json::string(l.workspace_path)),
          (
            "branch",
            match l.branch {
              Some(b) => Json::string(b)
              None => Json::null()
            },
          ),
          ("read_only", Json::boolean(l.read_only)),
        ]),
      )
    None => Json::null()
  }
  let diff_json = match w.diff {
    Some(d) =>
      Json::object(
        Map::from_array([
          ("files_changed", Json::number(d.files_changed.to_double())),
          ("insertions", Json::number(d.insertions.to_double())),
          ("deletions", Json::number(d.deletions.to_double())),
          ("summary", Json::string(d.summary)),
        ]),
      )
    None => Json::null()
  }
  let checks_json = match w.passed_checks {
    Some(v) => Json::boolean(v)
    None => Json::null()
  }
  let err_json = match w.error {
    Some(e) => Json::string(e)
    None => Json::null()
  }
  let model_json = match w.model_hint {
    Some(m) => Json::string(m)
    None => Json::null()
  }
  Json::object(
    Map::from_array([
      ("worker_id", Json::string(w.worker_id)),
      ("shard_key", Json::string(w.shard_key)),
      ("label", Json::string(w.label)),
      ("model_hint", model_json),
      ("status", Json::string(w.status.as_word())),
      ("workspace", ws_json),
      ("summary", Json::string(w.summary)),
      ("tokens_used", Json::number(w.tokens_used.to_double())),
      ("duration_ms", Json::number(w.duration_ms.to_double())),
      ("passed_checks", checks_json),
      ("diff", diff_json),
      ("error", err_json),
    ]),
  )
}

///|
/// Build `posoco_ext_swarm:run@1` for an active or settled Swarm run.
pub fn swarm_run_ui_resource_draft(
  snap : SwarmRunSnapshot,
  session_id~ : String = "",
) -> @posoco.UiResourceDraft {
  let mut succeeded = 0
  let mut failed = 0
  let mut running = 0
  for w in snap.workers {
    match w.status {
      Succeeded | Selected => succeeded += 1
      Failed => failed += 1
      Running => running += 1
      _ => ()
    }
  }
  let actions : Array[@posoco.UiActionSpec] = match snap.status {
    Running =>
      [
        @posoco.UiActionSpec::{
          id: "swarm.cancel",
          label: "Cancel Swarm",
          payload: @posoco.UiActionPayloadKind::JsonPayload,
        },
        @posoco.UiActionSpec::{
          id: "swarm.worker.stop",
          label: "Stop Worker",
          payload: @posoco.UiActionPayloadKind::JsonPayload,
        },
      ]
    AwaitingSelection =>
      [
        @posoco.UiActionSpec::{
          id: "swarm.winner.select",
          label: "Select Winner",
          payload: @posoco.UiActionPayloadKind::JsonPayload,
        },
        @posoco.UiActionSpec::{
          id: "swarm.deliver",
          label: "Deliver Selected",
          payload: @posoco.UiActionPayloadKind::JsonPayload,
        },
        @posoco.UiActionSpec::{
          id: "swarm.discard",
          label: "Discard All",
          payload: @posoco.UiActionPayloadKind::JsonPayload,
        },
      ]
    _ => ([] : Array[@posoco.UiActionSpec])
  }
  let worker_rows = snap.workers.map(worker_record_to_json)
  let selected_json = match snap.selected_worker_id {
    Some(id) => Json::string(id)
    None => Json::null()
  }
  let err_json = match snap.error {
    Some(e) => Json::string(e)
    None => Json::null()
  }
  let progress_json = Json::object(
    Map::from_array([
      ("total", Json::number(snap.workers.length().to_double())),
      ("succeeded", Json::number(succeeded.to_double())),
      ("failed", Json::number(failed.to_double())),
      ("running", Json::number(running.to_double())),
      ("critical_path_ms", Json::number(snap.critical_path_ms.to_double())),
      ("total_tokens", Json::number(snap.total_tokens.to_double())),
      ("max_total_tokens", Json::number(snap.budget.max_total_tokens.to_double())),
    ]),
  )
  let title = "Swarm [\{snap.strategy.as_word()}] — \{snap.status.as_word()} (\{succeeded}/\{snap.workers.length()})"
  @posoco.UiResourceDraft::new(
    key=SWARM_ACTIVE_KEY,
    kind=@posoco.UiResourceKind::custom(
      namespace_=EXTENSION_ID,
      name="run",
      schema_version=1,
    ),
    scope=swarm_scope(session_id),
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title~,
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("swarm_run")),
          ("run_id", Json::string(snap.run_id)),
          ("goal", Json::string(snap.goal)),
          ("strategy", Json::string(snap.strategy.as_word())),
          ("isolation", Json::string(snap.isolation.as_word())),
          ("status", Json::string(snap.status.as_word())),
          ("progress", progress_json),
          ("selected_worker_id", selected_json),
          ("reduced_summary", Json::string(snap.reduced_summary)),
          ("error", err_json),
          ("workers", Json::array(worker_rows)),
        ]),
      ),
    ),
    actions~,
  )
}
