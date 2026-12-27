///|
#cfg(target="native")
extern "C" fn posoco_bash_kill_tree(pid : Int32, sig : Int32) -> Int32 = "posoco_bash_kill_tree"

///|
#cfg(not(target="native"))
fn posoco_bash_kill_tree(_pid : Int32, _sig : Int32) -> Int32 {
  0
}

///|
fn kill_process_tree_sigterm(pid : Int32) -> Unit {
  if pid > 1 {
    ignore(posoco_bash_kill_tree(pid, 15))
  }
}

///|
fn kill_process_tree_sigkill(pid : Int32) -> Unit {
  if pid > 1 {
    ignore(posoco_bash_kill_tree(pid, 9))
  }
}

///|
/// Descendants may hold inherited pipe handles after the direct child exits.
const BASH_DRAIN_GRACE_MS = 1_000

///|
/// Native child handle. Teardown escalation (signal → grace → hard kill)
/// lives in the spawn's `graceful_cancel` handler, which the local task
/// group runs when the effect task is cancelled; `ShellTools::cancel` only
/// needs to trigger the same handler and wait out the grace period.
struct ShellChildHandle {
  proc : @process.Process
  mut exited : Bool
}

///|
fn shell_child_interrupt(handle : ShellChildHandle) -> Unit {
  // Signal descendants first so grandchildren spawned inside a shell or
  // macOS sandbox-exec (which has no PID namespace) do not outlive the parent.
  kill_process_tree_sigterm(handle.proc.pid)
  handle.proc.cancel()
}

///|
async fn shell_child_await_exit(
  handle : ShellChildHandle,
  timeout_ms : Int32,
) -> Bool {
  let outcome : Int32? = @async.with_timeout_opt(timeout_ms, async fn() {
    handle.proc.wait() catch {
      _ => -1
    }
  })
  match outcome {
    Some(_) => {
      handle.exited = true
      true
    }
    None => false
  }
}

///|
/// Wait for the interrupted child to die. The spawn's `graceful_cancel`
/// handler escalates to a forceful stop at the grace deadline on its own,
/// so this only waits: `wait_ms` covers the grace window and `confirm_ms`
/// is a second window for the exit to be observed.
async fn shell_child_settle(
  handle : ShellChildHandle,
  wait_ms : Int32,
  confirm_ms : Int32,
) -> Bool {
  if shell_child_await_exit(handle, wait_ms) {
    true
  } else {
    kill_process_tree_sigkill(handle.proc.pid)
    shell_child_await_exit(handle, confirm_ms)
  }
}

///|
async fn ShellTools::bash_foreground(
  self : ShellTools,
  ctx : @posoco.ToolCallContext,
  session~ : ShellSession? = None,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let cmd = extract_command(ctx.arguments)
  let timeout_ms = bash_timeout_ms(ctx.arguments)
  if cmd == "" {
    raise bash_empty_command_failure()
  }
  // Register the cancellable facet before spawning so an abort racing the
  // spawn still routes to this provider.
  (ctx.register_cancel)(self as &@posoco.ToolCancellable)
  // cwd is passed explicitly (never inherited) when an anchor is set, so the
  // child cannot drift from the workspace root the model was told about.
  let raw_cwd : String? = match self.anchor {
    Some(anchor) => Some(anchor.root)
    None => None
  }
  let raw_spec : ShellCommandSpec = {
    program: "sh",
    args: ["-c", cmd],
    cwd: raw_cwd,
  }
  let wrapped = match resolve_wrapped_shell_command(raw_spec, self.wrapper) {
    Ok(spec) => spec
    Err(reason) =>
      return @posoco.ToolOutcome::ToolReportedError(
        content="bash: command wrapper rejected execution: " + reason,
        structured=None,
      )
  }
  let cwd : StringView? = match wrapped.cwd {
    Some(dir) => Some(dir)
    None => None
  }
  let pipes = @process.read_from_process() catch {
    _ => raise bash_collect_output_failure()
  }
  let (reader, writer) = pipes
  let key = ctx.effect_id.to_int()
  let scoped_result : Ref[(Int32, String, Bool)?] = Ref(None)
  let child_pid : Ref[Int32?] = Ref(None)
  let completed_normally : Ref[Bool] = Ref(false)
  let timed_out : Ref[Bool] = Ref(false)
  let outer_timeout_ms = timeout_ms + shell_cancel_grace_ms + 500
  let attempted : Result[Bool?, Error] = Ok(
    @async.with_timeout_opt(outer_timeout_ms, async fn() {
      @async.with_task_group(async fn(group) {
        defer {
          if !completed_normally.val {
            match child_pid.val {
              Some(pid) => kill_process_tree_sigterm(pid)
              None => ()
            }
          }
          reader.close()
        }
        let proc = @process.spawn(
          group,
          wrapped.program,
          wrapped.args,
          stdin=@process.ProcessInput::Empty,
          // Both streams share one sink: the process package's write end is
          // already a `&ProcessOutput`, and ordering between stdout and stderr
          // is what the model needs for interleaved shell output.
          stdout=@process.ProcessOutput::Shared(writer),
          stderr=@process.ProcessOutput::DuplicateStdout,
          cwd?,
          no_console_window=true,
          cancel_handler=@process.graceful_cancel(timeout=shell_cancel_grace_ms),
        )
        // The parent's copy of the pipe write end must go away: the child's
        // exit only delivers EOF once every writer is gone.
        writer.close()
        child_pid.val = Some(proc.pid)
        // Enforce the command deadline by terminating the full descendant tree
        // BEFORE the direct child exits and reparents grandchildren to PID 1.
        group.spawn_bg(no_wait=true, async fn() {
          @async.sleep(timeout_ms)
          if !completed_normally.val {
            timed_out.val = true
            kill_process_tree_sigterm(proc.pid)
            @async.sleep(shell_cancel_grace_ms)
            if !completed_normally.val {
              kill_process_tree_sigkill(proc.pid)
              proc.cancel()
            }
          }
        })
        let handle : ShellChildHandle = { proc, exited: false, }
        self.in_flight[key] = handle
        let drain = group.spawn(async fn() {
          bash_drain_native(reader, session~)
        })
        let exit_code = proc.wait()
        match session {
          Some(active) => active.exit_code = Some(exit_code)
          None => ()
        }
        handle.exited = true
        self.in_flight.remove(key)
        // A detached grandchild may still hold the write end open.
        let drained : (String, Bool)? = @async.with_timeout_opt(
          BASH_DRAIN_GRACE_MS,
          async fn() { drain.wait() },
        )
        let (content, decode_failed) = match drained {
          Some(data) => data
          None => {
            // A detached grandchild is still holding the output pipe open;
            // sweep the process tree so backgrounded commands cannot leak.
            kill_process_tree_sigkill(proc.pid)
            reader.close()
            ("", false)
          }
        }
        completed_normally.val = true
        scoped_result.val = Some((exit_code, content, decode_failed))
      })
      true
    }),
  ) catch {
    error => Err(error)
  }
  match attempted {
    Err(error) => {
      self.in_flight.remove(key)
      raise @posoco.RuntimeError::InvocationFailed(
        "bash: process failed: " + error.to_string(),
      )
    }
    Ok(None) => {
      // with_timeout_opt cancels the scoped task group; also sweep any
      // surviving descendants (e.g. grandchildren under macOS sandbox-exec
      // or unsandboxed sh) with SIGKILL.
      match child_pid.val {
        Some(pid) => kill_process_tree_sigkill(pid)
        None => ()
      }
      self.in_flight.remove(key)
      @posoco.ToolOutcome::ToolReportedError(
        content="bash: timed out after \{timeout_ms}ms",
        structured=Some(bash_timeout_detail(timeout_ms)),
      )
    }
    Ok(Some(_)) if timed_out.val => {
      match child_pid.val {
        Some(pid) => kill_process_tree_sigkill(pid)
        None => ()
      }
      self.in_flight.remove(key)
      @posoco.ToolOutcome::ToolReportedError(
        content="bash: timed out after \{timeout_ms}ms",
        structured=Some(bash_timeout_detail(timeout_ms)),
      )
    }
    Ok(Some(_)) => {
      guard scoped_result.val is Some((exit_code, content, decode_failed)) else {
        raise @posoco.RuntimeError::InvocationFailed(
          "bash: missing process outcome",
        )
      }
      let content = if decode_failed {
        bash_decode_failure(exit_code)
      } else {
        bash_model_output(content, exit_code)
      }
      if exit_code != 0 || decode_failed {
        @posoco.ToolOutcome::ToolReportedError(content~, structured=None)
      } else {
        @posoco.ToolOutcome::Success(content~, structured=None)
      }
    }
  }
}

///|
/// UTF-8 can be split across pipe reads. Decode the largest complete prefix
/// while retaining up to three trailing bytes for the next read. An invalid
/// sequence elsewhere marks the command as a decode failure.
fn bash_utf8_complete_prefix(data : Array[Byte]) -> (String, Int32, Bool) {
  let mut used = data.length()
  let mut drop = 0
  while drop <= 3 && used >= 0 {
    let chunk = Bytes::from_array(data[0:used])
    let decoded : Result[String, Error] = Ok(@utf8.decode(chunk)) catch {
      error => Err(error)
    }
    match decoded {
      Ok(text) => return (text, used, true)
      Err(_) => {
        used -= 1
        drop += 1
      }
    }
  }
  ("", 0, false)
}

///|
/// Drain while the child is still running. Keep bounded head-and-tail text
/// rather than the first 32 KiB, since test failures usually occur at the end.
async fn bash_drain_native(
  reader : @process.ReadFromProcess,
  session~ : ShellSession? = None,
) -> (String, Bool) {
  let mut output = ""
  let mut pending : Array[Byte] = []
  let mut decode_failed = false
  for ;; {
    let chunk = reader.read()
    match chunk {
      None => break
      Some(data) => {
        if decode_failed {
          continue
        }
        let joined = pending.copy()
        for i in 0..<data.length() {
          joined.push(data[i])
        }
        let (text, used, valid) = bash_utf8_complete_prefix(joined)
        if !valid {
          decode_failed = true
          continue
        }
        // Keep output bounded as chunks arrive. Reuse the current shared
        // head/tail format without the removed bash_append_output helper.
        let combined = output + text
        let total_chars = bash_char_count(combined)
        if total_chars <= BASH_OUTPUT_CHAR_CAP {
          output = combined
        } else {
          let marker = "\n…[cut]…\n"
          let tail_chars = BASH_OUTPUT_CHAR_CAP -
            BASH_OUTPUT_HEAD_CHARS -
            bash_char_count(marker)
          output = bash_take_chars(combined, BASH_OUTPUT_HEAD_CHARS) +
            marker +
            bash_tail_chars(combined, total_chars, tail_chars)
        }
        match session {
          Some(active) => active.append(text)
          None => ()
        }
        pending = []
        for i in used..<joined.length() {
          pending.push(joined[i])
        }
      }
    }
  }
  if !pending.is_empty() {
    decode_failed = true
  }
  (output, decode_failed)
}

///|

///|
/// Native decode failure — non-UTF-8 output must not masquerade as success.
fn bash_decode_failure(_exit_code : Int32) -> String {
  "bash: invalid UTF-8"
}

///|
fn bash_collect_output_failure() -> @posoco.RuntimeError {
  @posoco.RuntimeError::InvocationFailed("bash: process failed")
}
