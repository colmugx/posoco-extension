///|
/// Native child handle. Teardown escalation (signal → grace → hard kill)
/// lives in the spawn's `graceful_cancel` handler, which the local task
/// group runs when the effect task is cancelled; `PowerShellTools::cancel`
/// only needs to trigger the same handler and wait out the grace period.
struct Ps1ChildHandle {
  proc : @process.Process
  mut exited : Bool
}

///|
fn ps1_child_interrupt(handle : Ps1ChildHandle) -> Unit {
  handle.proc.cancel()
}

///|
async fn ps1_child_await_exit(
  handle : Ps1ChildHandle,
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
async fn ps1_child_settle(
  handle : Ps1ChildHandle,
  wait_ms : Int32,
  confirm_ms : Int32,
) -> Bool {
  if ps1_child_await_exit(handle, wait_ms) {
    true
  } else {
    ps1_child_await_exit(handle, confirm_ms)
  }
}

///|
pub impl @posoco.ToolProvider for PowerShellTools with fn list_tools(
  self : PowerShellTools,
) -> Array[@posoco.ToolDef] {
  shared_list_tools(self.exe)
}

///|
pub impl @posoco.ToolProvider for PowerShellTools with fn execute(
  self : PowerShellTools,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let cmd = extract_command(ctx.arguments)
  if cmd == "" {
    raise ps1_empty_command_failure()
  }
  let timeout_ms = extract_timeout_ms(ctx.arguments)
  let wrapped_cmd = ps1_wrap_utf8_command(cmd)
  // Register the cancellable facet before spawning so an abort racing the
  // spawn still routes to this provider.
  (ctx.register_cancel)(self as &@posoco.ToolCancellable)
  // cwd is passed explicitly (never inherited) when an anchor is set, so the
  // child cannot drift from the workspace root the model was told about.
  let cwd : StringView? = match self.anchor {
    Some(anchor) => Some(anchor.root)
    None => None
  }
  let pipes = @process.read_from_process() catch {
    _ => raise ps1_collect_output_failure()
  }
  let (reader, writer) = pipes
  let key = ctx.effect_id.to_int()
  let outcome : Ref[(Int32, String)?] = Ref(None)
  let attempted : Result[Unit, Error] = Ok(
    @async.with_task_group(async fn(group) {
      let mut reader_open = true
      let mut writer_open = true
      defer (if reader_open { reader.close() })
      defer (if writer_open { writer.close() })
      let args = ["-NoProfile", "-NonInteractive", "-Command", wrapped_cmd]
      let proc = @process.spawn(
        group,
        self.exe,
        args,
        stdin=@process.ProcessInput::Empty,
        stdout=@process.ProcessOutput::Shared(writer),
        stderr=@process.ProcessOutput::Shared(writer),
        cwd?,
        no_console_window=true,
        cancel_handler=@process.graceful_cancel(timeout=ps1_cancel_grace_ms),
      ) catch {
        error =>
          // Stock Windows machines often only ship Windows PowerShell 5.1
          // (`powershell.exe`) without PowerShell 7 (`pwsh`). Fall back cleanly
          // instead of failing every tool call.
          if self.exe == "pwsh" && ps1_platform_is_windows() {
            @process.spawn(
              group,
              "powershell",
              args,
              stdin=@process.ProcessInput::Empty,
              stdout=@process.ProcessOutput::Shared(writer),
              stderr=@process.ProcessOutput::Shared(writer),
              cwd?,
              no_console_window=true,
              cancel_handler=@process.graceful_cancel(
                timeout=ps1_cancel_grace_ms,
              ),
            )
          } else {
            raise error
          }
      }
      // Close the parent's copy of the write end right after spawn so `reader`
      // observes EOF immediately when the child closes its end — preventing
      // both Windows 4 KiB pipe deadlocks and a mandatory 1s drain-grace stall
      // on every command.
      writer.close()
      writer_open = false
      let handle : Ps1ChildHandle = { proc, exited: false, }
      self.in_flight[key] = handle
      // Drain stdout+stderr concurrently while the child runs so output larger
      // than the OS pipe buffer never deadlocks `proc.wait()`.
      let chunks : Array[Bytes] = []
      let drain_task = group.spawn(async fn() { ps1_drain_into(reader, chunks) })
      let wait_result : Int32? = @async.with_timeout_opt(timeout_ms, async fn() {
        proc.wait()
      })
      let mut timed_out = false
      let exit_code = match wait_result {
        Some(code) => code
        None => {
          timed_out = true
          ps1_child_interrupt(handle)
          ignore(
            ps1_child_settle(
              handle,
              ps1_cancel_grace_ms + 500,
              ps1_kill_confirm_ms,
            ),
          )
          -1
        }
      }
      handle.exited = true
      self.in_flight.remove(key)
      // Give the concurrent drain task up to `ps1_drain_grace_ms` to hit EOF.
      // If a detached grandchild holds the inherited pipe open, cancel the
      // drain and close `reader` so buffered output returns without hanging.
      let drained : Unit? = @async.with_timeout_opt(ps1_drain_grace_ms, async fn() {
        drain_task.wait()
      })
      if drained is None {
        drain_task.cancel()
        if reader_open {
          reader.close()
          reader_open = false
        }
      }
      let buffer = @buffer.Buffer::Buffer()
      for chunk in chunks {
        buffer.write_bytesview(chunk[:])
      }
      let decoded = ps1_decode_output(buffer.to_bytes())
      let content = if timed_out {
        ps1_timeout_output(decoded, timeout_ms)
      } else {
        decoded
      }
      outcome.val = Some((exit_code, content))
    }),
  ) catch {
    error => Err(error)
  }
  match attempted {
    Err(error) => {
      self.in_flight.remove(key)
      raise @posoco.RuntimeError::InvocationFailed(
        "powershell: process failed: " + error.to_string(),
      )
    }
    Ok(_) => {
      guard outcome.val is Some((exit_code, content)) else {
        raise @posoco.RuntimeError::InvocationFailed(
          "powershell: missing process outcome",
        )
      }
      let content = ps1_model_output(content, exit_code)
      if exit_code != 0 {
        @posoco.ToolOutcome::ToolReportedError(content~, structured=None)
      } else {
        @posoco.ToolOutcome::Success(content~, structured=None)
      }
    }
  }
}

///|
/// Upper bound on retained drain volume. Model-visible output is capped far
/// below this; the bound only stops a pathological pipe-holder from growing
/// memory without limit while still draining the pipe so the child never
/// blocks on a full buffer.
const PS1_DRAIN_BYTE_CAP : Int64 = 67_108_864L

///|
const PS1_READ_CHUNK_BYTES : Int32 = 8192

///|
/// Continuously drain merged child output into `chunks` until EOF or reader
/// close. Runs concurrently with `proc.wait()` so large outputs cannot fill
/// the pipe buffer and deadlock the child.
async fn ps1_drain_into(
  reader : @process.ReadFromProcess,
  chunks : Array[Bytes],
) -> Unit {
  let buf : FixedArray[Byte] = FixedArray::make(PS1_READ_CHUNK_BYTES, b'\x00')
  let mut total : Int64 = 0L
  while true {
    let n = reader.read_into(buf.mut_view()) catch { _ => 0 }
    if n <= 0 {
      break
    }
    if total < PS1_DRAIN_BYTE_CAP {
      let remaining = PS1_DRAIN_BYTE_CAP - total
      let keep = if n.to_int64() > remaining { remaining.to_int() } else { n }
      chunks.push(Bytes::from_array(buf[0:keep]))
      total += keep.to_int64()
    }
  }
}

///|
/// Decode child output as UTF-8, falling back to lossy decoding so legacy
/// Windows console tools emitting non-UTF-8 bytes still return readable output
/// instead of discarding the entire command result.
fn ps1_decode_output(output : Bytes) -> String {
  @utf8.decode(output) catch {
    _ => @utf8.decode_lossy(output)
  }
}

///|
/// Native collect_output failure.
fn ps1_collect_output_failure() -> @posoco.RuntimeError {
  @posoco.RuntimeError::InvocationFailed("powershell: process failed")
}
