///|
/// Pure `UiResourceDraft` projection for `posoco-ext-swarm` (`posoco_ext_swarm:run@1`).

///|
fn opt_str_json(value : String?) -> Json {
  match value {
    Some(s) => Json::string(s)
    None => Json::null()
  }
}

///|
fn opt_bool_json(value : Bool?) -> Json {
  match value {
    Some(v) => Json::boolean(v)
    None => Json::null()
  }
}

///|
fn swarm_scope(session_id : String) -> @posoco.UiResourceScope {
  let clean = session_id.trim().to_owned()
  if clean.is_empty() {
    @posoco.UiResourceScope::AgentScope
  } else {
    @posoco.UiResourceScope::SessionScope(id=clean)
  }
}

///|
fn worker_record_to_json(w : SwarmWorkerRecord) -> Json {
  let ws_json = match w.workspace {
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
  let diff_json = match w.diff {
    Some(d) =>
      Json::object({
        "files_changed": Json::number(d.files_changed.to_double()),
        "insertions": Json::number(d.insertions.to_double()),
        "deletions": Json::number(d.deletions.to_double()),
        "summary": Json::string(d.summary),
        "changed_files": Json::array(d.changed_files.map(Json::string)),
      })
    None => Json::null()
  }
  Json::object({
    "worker_id": Json::string(w.worker_id),
    "shard_key": Json::string(w.shard_key),
    "label": Json::string(w.label),
    "model_hint": opt_str_json(w.model_hint),
    "session_id": opt_str_json(w.session_id),
    "status": Json::string(w.status.as_word()),
    "workspace": ws_json,
    "summary": Json::string(w.summary),
    "tokens_used": Json::number(w.tokens_used.to_double()),
    "duration_ms": Json::number(w.duration_ms.to_double()),
    "passed_checks": opt_bool_json(w.passed_checks),
    "diff": diff_json,
    "error": opt_str_json(w.error),
  })
}

///|
fn action_spec(id : String, label : String) -> @posoco.UiActionSpec {
  @posoco.UiActionSpec::{
    id,
    label,
    payload: @posoco.UiActionPayloadKind::JsonPayload,
  }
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
  let mut has_retryable = false
  for w in snap.workers {
    match w.status {
      Succeeded | Selected => succeeded += 1
      Failed => {
        failed += 1
        has_retryable = true
      }
      Cancelled => has_retryable = true
      Running => running += 1
      _ => ()
    }
  }
  let actions : Array[@posoco.UiActionSpec] = match snap.status {
    Running =>
      [
        action_spec("swarm.cancel", "Cancel Swarm"),
        action_spec("swarm.worker.stop", "Stop Worker"),
      ]
    AwaitingSelection =>
      match snap.strategy {
        MapReduce =>
          [
            action_spec("swarm.deliver", "Deliver All"),
            action_spec("swarm.discard", "Discard All"),
          ]
        _ =>
          [
            action_spec("swarm.winner.select", "Select Winner"),
            action_spec("swarm.deliver", "Deliver Selected"),
            action_spec("swarm.discard", "Discard All"),
          ]
      }
    Completed | Cancelled | Failed => [action_spec("swarm.clear", "Dismiss")]
    Planned => [action_spec("swarm.cancel", "Cancel Swarm")]
  }
  if has_retryable && snap.status != SwarmRunStatus::Running {
    actions.push(action_spec("swarm.worker.retry", "Retry Worker"))
  }
  let overlapping_files = compute_overlapping_files(snap.workers)
  let progress_json = Json::object({
    "total": Json::number(snap.workers.length().to_double()),
    "succeeded": Json::number(succeeded.to_double()),
    "failed": Json::number(failed.to_double()),
    "running": Json::number(running.to_double()),
    "critical_path_ms": Json::number(snap.critical_path_ms.to_double()),
    "total_tokens": Json::number(snap.total_tokens.to_double()),
    "max_total_tokens": Json::number(snap.budget.max_total_tokens.to_double()),
  })
  let title = "Swarm [\{snap.strategy.as_word()}] — \{snap.status.as_word()} (\{succeeded}/\{snap.workers.length()})"
  @posoco.UiResourceDraft::new(
    key=SWARM_ACTIVE_KEY,
    kind=@posoco.UiResourceKind::custom(
      namespace_=EXTENSION_ID,
      name=SWARM_RESOURCE_KIND_NAME,
      schema_version=1,
    ),
    scope=swarm_scope(session_id),
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title~,
    body=@posoco.UiResourceBody::Custom(
      Json::object({
        "surface": Json::string("swarm_run"),
        "run_id": Json::string(snap.run_id),
        "goal": Json::string(snap.goal),
        "strategy": Json::string(snap.strategy.as_word()),
        "isolation": Json::string(snap.isolation.as_word()),
        "status": Json::string(snap.status.as_word()),
        "progress": progress_json,
        "selected_worker_id": opt_str_json(snap.selected_worker_id),
        "reduced_summary": Json::string(snap.reduced_summary),
        "error": opt_str_json(snap.error),
        "overlapping_files": Json::array(overlapping_files.map(Json::string)),
        "workers": Json::array(snap.workers.map(worker_record_to_json)),
      }),
    ),
    actions~,
  )
}
