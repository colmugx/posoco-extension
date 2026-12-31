///|
/// Real bounded-concurrency Swarm execution engine, cooperative cancellation,
/// budget circuit breaking, and bidirectional `UiAction` settlement handlers.

///|
priv struct ActiveRunControl {
  mut cancelled : Bool
  cancelled_workers : Map[String, Bool]
  mut budget_tripped : String?
  mut total_tokens : Int32
  running_worker_ids : Map[String, Bool]
}

///|
fn ActiveRunControl::new() -> ActiveRunControl {
  {
    cancelled: false,
    cancelled_workers: Map::from_array([]),
    budget_tripped: None,
    total_tokens: 0,
    running_worker_ids: Map::from_array([]),
  }
}

///|
async fn SwarmExtension::confirm_batch(
  self : SwarmExtension,
  prompt : String,
) -> Result[Unit, String] noraise {
  if !self.budget.require_ui_confirmation {
    return Ok(())
  }
  match self.confirm_override {
    Some(f) =>
      match f(prompt) {
        Ok(true) => return Ok(())
        Ok(false) => return Err("User declined Swarm action: " + prompt)
        Err(err) => return Err(err)
      }
    None => ()
  }
  match self.ui {
    None =>
      Err(
        "UiPort confirmation required for write-mode Swarm action, but no UiPort is attached",
      )
    Some(ui) => {
      let resp = ui.request(@posoco.UiRequest::Confirm(prompt~)) catch {
        _ =>
          return Err(
            "UiPort confirmation cancelled or unsupported in current host",
          )
      }
      match resp {
        @posoco.UiResponse::Yes => Ok(())
        _ => Err("User declined Swarm action: " + prompt)
      }
    }
  }
}

///|
async fn SwarmExtension::release_all_leases(
  self : SwarmExtension,
  workers : Array[SwarmWorkerRecord],
  skip_worker_id? : String,
) -> Unit noraise {
  for w in workers {
    match skip_worker_id {
      Some(skip) if w.worker_id == skip => continue
      _ => ()
    }
    match w.workspace {
      Some(lease) => ignore(self.workspace_provider.release(lease))
      None => ()
    }
  }
}

///|
async fn SwarmExtension::cancel_other_running(
  self : SwarmExtension,
  run_id : String,
  ctrl : ActiveRunControl,
  except_worker_id : String,
) -> Unit noraise {
  let targets : Array[String] = []
  for wid, _ in ctrl.running_worker_ids {
    if wid != except_worker_id {
      targets.push(wid)
    }
  }
  for wid in targets {
    ctrl.cancelled_workers[wid] = true
    self.runner.cancel_worker(run_id, wid)
  }
}

///|
fn SwarmExtension::request_settlement_wakeup(
  self : SwarmExtension,
  snap : SwarmRunSnapshot,
) -> Unit {
  if self.session_id.is_empty() {
    return
  }
  let wp = match self.wakeup {
    Some(w) => w
    None => return
  }
  let next_hint = if snap.status == SwarmRunStatus::AwaitingSelection {
    "\n\nSummarize the worker outcomes concisely and guide the user to review and deliver (or select winner / discard) from the Swarm card."
  } else {
    "\n\nSynthesize the distilled worker outcomes concisely for the user."
  }
  let note = "Swarm run \{snap.run_id} settled with status=\{snap.status.as_word()}.\n\{snap.reduced_summary}\{next_hint}"
  ignore(wp.request(session=self.session_id, tag="swarm:" + snap.run_id, note~))
}

///|
async fn SwarmExtension::execute_run_body(
  self : SwarmExtension,
  run_id : String,
  clean_goal : String,
  strategy : SwarmStrategy,
  shards : Array[SwarmShardSpec],
  effective_write : Bool,
  base_snap : SwarmRunSnapshot,
  workers : Array[SwarmWorkerRecord],
  ctrl : ActiveRunControl,
  notify_wakeup : Bool,
) -> SwarmRunSnapshot noraise {
  let max_conc = if self.budget.max_concurrency > 0 {
    self.budget.max_concurrency
  } else {
    1
  }
  let sem = @async.Semaphore(max_conc)
  let started_ms = @async.now()
  let publish_progress = fn() {
    if ctrl.cancelled {
      return
    }
    self.publish_run({
      ..base_snap,
      workers: workers.copy(),
      total_tokens: ctrl.total_tokens,
      error: ctrl.budget_tripped,
    })
  }

  ignore(
    @async.with_task_group(fn(group) {
      for j in 0..<shards.length() {
        let shard = shards[j]
        let idx = j
        group.spawn_bg(async fn() {
          sem.acquire()
          defer sem.release()
          let wid = workers[idx].worker_id
          if ctrl.cancelled ||
            ctrl.budget_tripped is Some(_) ||
            ctrl.cancelled_workers.contains(wid) {
            workers[idx] = {
              ..workers[idx],
              status: SwarmWorkerStatus::Cancelled,
            }
            publish_progress()
            return
          }
          let elapsed = @async.now() - started_ms
          if self.budget.max_wall_ms > 0L && elapsed >= self.budget.max_wall_ms {
            if ctrl.budget_tripped is None {
              ctrl.budget_tripped = Some(
                "Swarm wall-time budget exceeded (\{elapsed}ms >= \{self.budget.max_wall_ms}ms)",
              )
            }
            workers[idx] = {
              ..workers[idx],
              status: SwarmWorkerStatus::Cancelled,
            }
            publish_progress()
            return
          }
          let lease = match
            self.workspace_provider.acquire(run_id, wid, !effective_write) {
            Ok(l) => l
            Err(err) => {
              workers[idx] = {
                ..workers[idx],
                status: SwarmWorkerStatus::Failed,
                error: Some(err),
              }
              publish_progress()
              return
            }
          }
          if ctrl.cancelled || ctrl.cancelled_workers.contains(wid) {
            ignore(self.workspace_provider.release(lease))
            workers[idx] = {
              ..workers[idx],
              workspace: Some(lease),
              status: SwarmWorkerStatus::Cancelled,
            }
            publish_progress()
            return
          }
          ctrl.running_worker_ids[wid] = true
          workers[idx] = {
            ..workers[idx],
            status: SwarmWorkerStatus::Running,
            workspace: Some(lease),
          }
          publish_progress()

          let req : SwarmWorkerRequest = {
            run_id,
            worker_id: wid,
            shard_key: shard.shard_key,
            label: shard.label,
            prompt: shard.prompt,
            model_hint: shard.model_hint,
            read_only: !effective_write,
            workspace: Some(lease),
          }
          let w_start = @async.now()
          let remaining = self.budget.max_wall_ms - (w_start - started_ms)
          let worker_res : Result[SwarmWorkerOutput, String]? = if self.budget.max_wall_ms >
            0L {
            if remaining <= 0L {
              None
            } else {
              @async.with_timeout_opt(remaining.to_int(), async fn() {
                self.runner.run_worker(req)
              })
            }
          } else {
            Some(self.runner.run_worker(req))
          }
          ctrl.running_worker_ids.remove(wid)

          match worker_res {
            None => {
              self.runner.cancel_worker(run_id, wid)
              if ctrl.budget_tripped is None {
                ctrl.budget_tripped = Some(
                  "Swarm wall-time budget exceeded (\{self.budget.max_wall_ms}ms)",
                )
              }
              workers[idx] = {
                ..workers[idx],
                status: SwarmWorkerStatus::Cancelled,
                duration_ms: @async.now() - w_start,
              }
              self.cancel_other_running(run_id, ctrl, wid)
            }
            Some(_) if ctrl.cancelled || ctrl.cancelled_workers.contains(wid) =>
              workers[idx] = {
                ..workers[idx],
                status: SwarmWorkerStatus::Cancelled,
                duration_ms: @async.now() - w_start,
              }
            Some(Ok(out)) => {
              let measured = @async.now() - w_start
              let dur = if out.duration_ms > 0L {
                out.duration_ms
              } else {
                measured
              }
              ctrl.total_tokens += out.tokens_used
              workers[idx] = {
                ..workers[idx],
                status: SwarmWorkerStatus::Succeeded,
                session_id: out.session_id,
                summary: out.summary,
                tokens_used: out.tokens_used,
                duration_ms: dur,
                passed_checks: out.passed_checks,
                diff: out.diff,
              }
              if ctrl.total_tokens > self.budget.max_total_tokens &&
                ctrl.budget_tripped is None {
                ctrl.budget_tripped = Some(
                  "Swarm token budget exceeded (\{ctrl.total_tokens} > \{self.budget.max_total_tokens})",
                )
                self.cancel_other_running(run_id, ctrl, wid)
              }
            }
            Some(Err(err)) =>
              workers[idx] = {
                ..workers[idx],
                status: SwarmWorkerStatus::Failed,
                duration_ms: @async.now() - w_start,
                error: Some(err),
              }
          }
          publish_progress()
        })
      }
    }),
  ) catch {
    _ => ()
  }

  self.active_controls.remove(run_id)

  // Ensure no worker ever remains stuck in Queued or Running.
  let mut max_worker_ms = 0L
  let mut any_succeeded = false
  for i in 0..<workers.length() {
    let w = workers[i]
    if w.duration_ms > max_worker_ms {
      max_worker_ms = w.duration_ms
    }
    match w.status {
      Queued | Running =>
        workers[i] = { ..w, status: SwarmWorkerStatus::Cancelled, }
      Succeeded | Selected => any_succeeded = true
      _ => ()
    }
  }

  let wall_elapsed = @async.now() - started_ms
  let critical_path_ms = if wall_elapsed > 0L {
    wall_elapsed
  } else {
    max_worker_ms
  }

  let final_status = if ctrl.cancelled {
    SwarmRunStatus::Cancelled
  } else if !any_succeeded {
    SwarmRunStatus::Failed
  } else if effective_write {
    SwarmRunStatus::AwaitingSelection
  } else {
    SwarmRunStatus::Completed
  }

  if ctrl.cancelled || !effective_write || !any_succeeded {
    self.release_all_leases(workers)
  }

  let selected_worker_id = if final_status == SwarmRunStatus::AwaitingSelection &&
    strategy == SwarmStrategy::BestOfN {
    select_default_winner(workers)
  } else {
    None
  }
  let reduced = reduce_swarm_outputs(strategy, clean_goal, workers)
  let final_snap : SwarmRunSnapshot = {
    ..base_snap,
    status: final_status,
    workers: workers.copy(),
    critical_path_ms,
    total_tokens: ctrl.total_tokens,
    selected_worker_id,
    reduced_summary: reduced,
    error: ctrl.budget_tripped,
  }
  self.publish_run(final_snap)
  self.persist_active()
  if notify_wakeup {
    self.request_settlement_wakeup(final_snap)
  }
  final_snap
}

///|
/// Execute an ephemeral Swarm run with real bounded concurrency (`Semaphore` +
/// `TaskGroup`), cooperative cancellation, wall-time/token circuit breaking,
/// and proper lease cleanup. When `background=true` and `bg_group` is supplied,
/// spawns onto `bg_group`, returns the initial `Running` snapshot immediately,
/// and triggers `WakeupPort::request` when the run settles.
pub async fn SwarmExtension::start_run(
  self : SwarmExtension,
  goal : String,
  strategy : SwarmStrategy,
  shards : Array[SwarmShardSpec],
  write_mode~ : Bool = false,
  background~ : Bool = false,
) -> Result[SwarmRunSnapshot, String] noraise {
  let clean_goal = goal.trim().to_owned()
  if clean_goal.is_empty() {
    return Err("Swarm run requires a non-empty goal")
  }
  if shards.is_empty() {
    return Err("Swarm run requires at least one shard/candidate")
  }
  if shards.length() > self.budget.max_workers {
    return Err(
      "Swarm shard count (\{shards.length()}) exceeds budget.max_workers (\{self.budget.max_workers})",
    )
  }
  let effective_write = match strategy {
    ReviewPanel => false
    BestOfN => true
    MapReduce => write_mode
  }
  let isolation = if effective_write {
    SwarmIsolationMode::IsolatedWorkspace
  } else {
    SwarmIsolationMode::SharedReadOnly
  }
  if effective_write {
    let prompt = "Launch \{strategy.as_word()} Swarm with \{shards.length()} isolated worker(s) via '\{self.workspace_provider.provider_name()}' (max_tokens=\{self.budget.max_total_tokens}) for: \{clean_goal}?"
    match self.confirm_batch(prompt) {
      Err(err) => return Err(err)
      Ok(_) => ()
    }
  }

  self.next_run_seq += 1
  let run_id = "swarm-" + self.next_run_seq.to_string()
  self.shard_specs[run_id] = shards.copy()
  let workers : Array[SwarmWorkerRecord] = []
  for i in 0..<shards.length() {
    let s = shards[i]
    workers.push({
      worker_id: "w" + (i + 1).to_string(),
      shard_key: s.shard_key,
      label: s.label,
      model_hint: s.model_hint,
      session_id: None,
      status: SwarmWorkerStatus::Queued,
      workspace: None,
      summary: "",
      tokens_used: 0,
      duration_ms: 0L,
      passed_checks: None,
      diff: None,
      error: None,
    })
  }

  let ctrl = ActiveRunControl::new()
  self.active_controls[run_id] = ctrl

  let base_snap : SwarmRunSnapshot = {
    run_id,
    goal: clean_goal,
    strategy,
    isolation,
    status: SwarmRunStatus::Running,
    budget: self.budget,
    workers,
    critical_path_ms: 0L,
    total_tokens: 0,
    selected_worker_id: None,
    reduced_summary: "",
    error: None,
  }
  self.publish_run(base_snap)
  self.persist_active()

  if background {
    match self.bg_group {
      Some(group) => {
        let shards_copy = shards.copy()
        group.spawn_bg(async fn() {
          ignore(
            self.execute_run_body(
              run_id, clean_goal, strategy, shards_copy, effective_write, base_snap,
              workers, ctrl, true,
            ),
          )
        })
        return Ok(base_snap)
      }
      None => ()
    }
  }

  let final_snap = self.execute_run_body(
    run_id, clean_goal, strategy, shards, effective_write, base_snap, workers, ctrl,
    false,
  )
  Ok(final_snap)
}

///|
fn SwarmExtension::resolve_run_id(
  self : SwarmExtension,
  fields : Map[String, Json],
) -> Result[String, String] {
  match opt_str(fields, "run_id") {
    Some(id) => Ok(id)
    None =>
      match self.active_run_id {
        Some(id) => Ok(id)
        None => Err("no active Swarm run")
      }
  }
}

///|
/// Handle bidirectional `UiHost` `ui_resource_action` invocations.
pub async fn SwarmExtension::apply_ui_action(
  self : SwarmExtension,
  action : String,
  payload : Json?,
) -> Result[Unit, String] noraise {
  let fields = match payload {
    Some(Json::Object(f)) => f
    _ => Map::from_array([])
  }
  match action {
    "swarm.post" | "swarm.kill" | "swarm.end" | "swarm.board.clear" =>
      return self.apply_board_ui_action(action, fields)
    _ => ()
  }
  let run_id = match self.resolve_run_id(fields) {
    Ok(id) => id
    Err(err) => return Err(err)
  }
  let snap = match self.runs.get(run_id) {
    Some(s) => s
    None => return Err("Swarm run '\{run_id}' not found")
  }
  match action {
    "swarm.winner.select" => {
      let worker_id = match opt_str(fields, "worker_id") {
        Some(w) => w
        None => return Err("swarm.winner.select requires 'worker_id'")
      }
      let mut found = false
      for w in snap.workers {
        if w.worker_id == worker_id && w.status == SwarmWorkerStatus::Succeeded {
          found = true
        }
      }
      if !found {
        return Err("succeeded worker '\{worker_id}' not found in '\{run_id}'")
      }
      self.publish_run({ ..snap, selected_worker_id: Some(worker_id), })
      self.persist_active()
      Ok(())
    }
    "swarm.deliver" => {
      let explicit_wid = opt_str(fields, "worker_id")
      if snap.strategy == SwarmStrategy::MapReduce && explicit_wid is None {
        let targets : Array[SwarmWorkerRecord] = []
        for w in snap.workers {
          if w.status == SwarmWorkerStatus::Succeeded && w.workspace is Some(_) {
            targets.push(w)
          }
        }
        if targets.is_empty() {
          return Err(
            "no succeeded Swarm shards with workspace leases to deliver",
          )
        }
        match
          self.confirm_batch(
            "Deliver \{targets.length()} completed Swarm shard(s) from run '\{run_id}'?",
          ) {
          Err(err) => return Err(err)
          Ok(_) => ()
        }
        let delivered_ids : Map[String, Bool] = Map::from_array([])
        let details : Array[String] = []
        for t in targets {
          match t.workspace {
            Some(lease) =>
              match self.workspace_provider.deliver(lease) {
                Err(err) =>
                  return Err("failed delivering shard '\{t.worker_id}': " + err)
                Ok(detail) => {
                  delivered_ids[t.worker_id] = true
                  details.push(t.worker_id + ": " + detail)
                }
              }
            None => ()
          }
        }
        self.release_all_leases(snap.workers)
        let updated_workers = snap.workers.map(fn(w) {
          if delivered_ids.contains(w.worker_id) {
            { ..w, status: SwarmWorkerStatus::Selected, }
          } else {
            w
          }
        })
        let suffix = "\nDelivered (\{delivered_ids.length()}): " +
          details.join("; ")
        self.publish_run({
          ..snap,
          status: SwarmRunStatus::Completed,
          workers: updated_workers,
          reduced_summary: snap.reduced_summary + suffix,
        })
        self.persist_active()
        return Ok(())
      }

      let target_wid = match explicit_wid {
        Some(w) => w
        None =>
          match snap.selected_worker_id {
            Some(w) => w
            None =>
              return Err(
                "swarm.deliver requires 'worker_id' or a pre-selected winner",
              )
          }
      }
      let mut winner_lease : SwarmWorkspaceLease? = None
      for w in snap.workers {
        if w.worker_id == target_wid {
          winner_lease = w.workspace
        }
      }
      let lease = match winner_lease {
        Some(l) => l
        None =>
          return Err("worker '\{target_wid}' has no workspace lease to deliver")
      }
      match
        self.confirm_batch(
          "Deliver winning Swarm worker '\{target_wid}' from run '\{run_id}' and discard all other candidates?",
        ) {
        Err(err) => return Err(err)
        Ok(_) => ()
      }
      match self.workspace_provider.deliver(lease) {
        Err(err) => Err(err)
        Ok(detail) => {
          self.release_all_leases(snap.workers)
          let updated_workers = snap.workers.map(fn(w) {
            if w.worker_id == target_wid {
              { ..w, status: SwarmWorkerStatus::Selected, }
            } else if w.status == SwarmWorkerStatus::Succeeded {
              { ..w, status: SwarmWorkerStatus::Discarded, }
            } else {
              w
            }
          })
          self.publish_run({
            ..snap,
            status: SwarmRunStatus::Completed,
            selected_worker_id: Some(target_wid),
            workers: updated_workers,
            reduced_summary: snap.reduced_summary + "\nDelivered: " + detail,
          })
          self.persist_active()
          Ok(())
        }
      }
    }
    "swarm.discard" | "swarm.cancel" => {
      match self.active_controls.get(run_id) {
        Some(ctrl) => ctrl.cancelled = true
        None => ()
      }
      for w in snap.workers {
        if w.status == SwarmWorkerStatus::Running {
          self.runner.cancel_worker(run_id, w.worker_id)
        }
      }
      if !self.active_controls.contains(run_id) {
        self.release_all_leases(snap.workers)
      }
      let updated_workers = snap.workers.map(fn(w) {
        match w.status {
          Running | Queued => { ..w, status: SwarmWorkerStatus::Cancelled, }
          Succeeded => { ..w, status: SwarmWorkerStatus::Discarded, }
          _ => w
        }
      })
      self.publish_run({
        ..snap,
        status: SwarmRunStatus::Cancelled,
        workers: updated_workers,
      })
      self.persist_active()
      Ok(())
    }
    "swarm.worker.stop" => {
      let worker_id = match opt_str(fields, "worker_id") {
        Some(w) => w
        None => return Err("swarm.worker.stop requires 'worker_id'")
      }
      match self.active_controls.get(run_id) {
        Some(ctrl) => ctrl.cancelled_workers[worker_id] = true
        None => ()
      }
      self.runner.cancel_worker(run_id, worker_id)
      let updated_workers = snap.workers.map(fn(w) {
        if w.worker_id == worker_id {
          { ..w, status: SwarmWorkerStatus::Cancelled, }
        } else {
          w
        }
      })
      self.publish_run({ ..snap, workers: updated_workers, })
      Ok(())
    }
    "swarm.worker.retry" => {
      let worker_id = match opt_str(fields, "worker_id") {
        Some(w) => w
        None => return Err("swarm.worker.retry requires 'worker_id'")
      }
      let mut target_idx = -1
      for i in 0..<snap.workers.length() {
        if snap.workers[i].worker_id == worker_id {
          target_idx = i
          break
        }
      }
      if target_idx < 0 {
        return Err("worker '\{worker_id}' not found in '\{run_id}'")
      }
      let prev_worker = snap.workers[target_idx]
      match prev_worker.status {
        Failed | Cancelled => ()
        _ =>
          return Err(
            "worker '\{worker_id}' is not retryable (status=\{prev_worker.status.as_word()})",
          )
      }
      let shard_spec : SwarmShardSpec = match self.shard_specs.get(run_id) {
        Some(specs) if target_idx < specs.length() => specs[target_idx]
        _ =>
          {
            shard_key: prev_worker.shard_key,
            label: prev_worker.label,
            prompt: prev_worker.label,
            model_hint: prev_worker.model_hint,
            dimension: None,
          }
      }
      match prev_worker.workspace {
        Some(old_lease) => ignore(self.workspace_provider.release(old_lease))
        None => ()
      }
      let effective_write = snap.isolation ==
        SwarmIsolationMode::IsolatedWorkspace
      let retrying_workers = snap.workers.copy()
      retrying_workers[target_idx] = {
        ..prev_worker,
        status: SwarmWorkerStatus::Running,
        workspace: None,
        summary: "",
        tokens_used: 0,
        duration_ms: 0L,
        passed_checks: None,
        diff: None,
        error: None,
      }
      self.publish_run({
        ..snap,
        status: SwarmRunStatus::Running,
        workers: retrying_workers,
        error: None,
      })
      self.persist_active()

      let run_retry = async fn(notify_wakeup : Bool) noraise {
        let lease_res = self.workspace_provider.acquire(
          run_id,
          worker_id,
          !effective_write,
        )
        let w_start = @async.now()
        let updated_worker : SwarmWorkerRecord = match lease_res {
          Err(err) =>
            {
              ..retrying_workers[target_idx],
              status: SwarmWorkerStatus::Failed,
              error: Some(err),
            }
          Ok(lease) => {
            let req : SwarmWorkerRequest = {
              run_id,
              worker_id,
              shard_key: shard_spec.shard_key,
              label: shard_spec.label,
              prompt: shard_spec.prompt,
              model_hint: shard_spec.model_hint,
              read_only: !effective_write,
              workspace: Some(lease),
            }
            match self.runner.run_worker(req) {
              Ok(out) => {
                let measured = @async.now() - w_start
                let dur = if out.duration_ms > 0L {
                  out.duration_ms
                } else {
                  measured
                }
                {
                  ..retrying_workers[target_idx],
                  status: SwarmWorkerStatus::Succeeded,
                  workspace: Some(lease),
                  session_id: out.session_id,
                  summary: out.summary,
                  tokens_used: out.tokens_used,
                  duration_ms: dur,
                  passed_checks: out.passed_checks,
                  diff: out.diff,
                  error: None,
                }
              }
              Err(err) => {
                ignore(self.workspace_provider.release(lease))
                {
                  ..retrying_workers[target_idx],
                  status: SwarmWorkerStatus::Failed,
                  workspace: None,
                  duration_ms: @async.now() - w_start,
                  error: Some(err),
                }
              }
            }
          }
        }
        let cur = match self.runs.get(run_id) {
          Some(c) => c
          None => return
        }
        let next_workers = cur.workers.copy()
        if target_idx < next_workers.length() {
          next_workers[target_idx] = updated_worker
        }
        let mut total_tokens = 0
        let mut any_succeeded = false
        let mut any_running = false
        for w in next_workers {
          total_tokens += w.tokens_used
          match w.status {
            Succeeded | Selected => any_succeeded = true
            Running | Queued => any_running = true
            _ => ()
          }
        }
        let next_status = if any_running {
          SwarmRunStatus::Running
        } else if !any_succeeded {
          SwarmRunStatus::Failed
        } else if effective_write {
          SwarmRunStatus::AwaitingSelection
        } else {
          SwarmRunStatus::Completed
        }
        let selected_worker_id = if next_status ==
          SwarmRunStatus::AwaitingSelection &&
          cur.strategy == SwarmStrategy::BestOfN {
          select_default_winner(next_workers)
        } else {
          cur.selected_worker_id
        }
        let reduced = reduce_swarm_outputs(cur.strategy, cur.goal, next_workers)
        let settled : SwarmRunSnapshot = {
          ..cur,
          status: next_status,
          workers: next_workers,
          total_tokens,
          selected_worker_id,
          reduced_summary: reduced,
        }
        self.publish_run(settled)
        self.persist_active()
        if notify_wakeup && !any_running {
          self.request_settlement_wakeup(settled)
        }
      }

      match self.bg_group {
        Some(group) => group.spawn_bg(async fn() { run_retry(true) })
        None => run_retry(false)
      }
      Ok(())
    }
    "swarm.clear" => {
      match self.active_controls.get(run_id) {
        Some(ctrl) => {
          ctrl.cancelled = true
          for w in snap.workers {
            if w.status == SwarmWorkerStatus::Running {
              self.runner.cancel_worker(run_id, w.worker_id)
            }
          }
        }
        None => self.release_all_leases(snap.workers)
      }
      self.runs.remove(run_id)
      if self.active_run_id == Some(run_id) {
        self.active_run_id = None
      }
      match (self.ui_resources, self.active_resource_ref) {
        (Some(res), Some(r)) => ignore(res.remove(resource=r))
        _ => ()
      }
      self.active_resource_ref = None
      if !self.session_id.is_empty() {
        ignore(self.store.delete(self.session_id))
      }
      Ok(())
    }
    other => Err("unknown swarm ui action '\{other}'")
  }
}
