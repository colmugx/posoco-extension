///|
/// posoco_ext_ps1_wbtest.mbt — Whitebox tests for PowerShellTools.
///
/// Pure tests run everywhere. Runtime tests spawn the user's real pwsh, so
/// they are opt-in: they run only when PS1_LIVE=1 is set (CI and default
/// runs skip, and no probe process is started either).

///|
/// Effect context for provider calls (no-op registrar).
fn test_ctx(call : @posoco.ToolCall) -> @posoco.ToolCallContext {
  @posoco.ToolCallContext::ToolCallContext(
    effect_id=@kernel.EffectId::{ value: 1, },
    call_id=call.call_id,
    name=call.name,
    arguments=call.arguments,
    register_cancel=fn(_ : &@posoco.ToolCancellable) { () },
  )
}

///|
async test "list_tools_contains_powershell" {
  let tools = PowerShellTools(exe="pwsh")
  let tool_defs = tools.list_tools()
  let names = tool_defs.map(fn(t) { t.name.to_string() })
  assert_true(names.contains("powershell"))
  assert_eq(tool_defs.length(), 1)
}

///|
async test "list_tools_description_names_exe_and_syntax" {
  let pwsh_defs = PowerShellTools(exe="pwsh").list_tools()
  assert_true(pwsh_defs[0].description.contains("pwsh"))
  assert_true(pwsh_defs[0].description.contains("PowerShell, not bash"))
  assert_true(pwsh_defs[0].description.contains("Select-String"))
  assert_true(pwsh_defs[0].description.contains("$env:NAME"))
  assert_true(pwsh_defs[0].description.contains("&&"))
  assert_true(pwsh_defs[0].description.contains("Start-Process"))
  let ps51_defs = PowerShellTools(exe="powershell").list_tools()
  assert_true(ps51_defs[0].description.contains("NOT supported"))
  assert_true(ps51_defs[0].description.contains("if ($?)"))
}

///|
async test "list_tools_tool_defs_have_input_schema" {
  let tools = PowerShellTools(exe="pwsh")
  let tool_defs = tools.list_tools()
  for tool in tool_defs {
    assert_true(tool.input_schema is Json::Object(_))
  }
}

///|
async test "list_tools_have_provenance" {
  let tools = PowerShellTools(exe="pwsh")
  let tool_defs = tools.list_tools()
  for tool in tool_defs {
    match tool.provenance {
      Some(s) => assert_eq(s, "posoco_ext_ps1")
      None => fail("expected provenance to be set")
    }
  }
}

///|
/// A missing cmd/command raises a typed error instead of silently falling
/// back to running the JSON blob as a shell command.
async test "extract_command_empty_object_raises_typed_error" {
  let args = Json::object(Map::from_array([]))
  let result = Ok(extract_command(args)) catch { e => Err(e) }
  match result {
    Err(@posoco.RuntimeError::UnknownTool(msg)) =>
      assert_true(msg.contains("missing"))
    _ => fail("expected UnknownTool error for missing cmd")
  }
}

///|
async test "extract_command_wrong_type_raises_precise_error" {
  for
    pair in [
      ("cmd", Json::object(Map::from_array([("cmd", Json::number(1.0))]))),
      (
        "command",
        Json::object(Map::from_array([("command", Json::boolean(true))])),
      ),
    ] {
    let (field, args) = pair
    let result = Ok(extract_command(args)) catch { error => Err(error) }
    match result {
      Err(@posoco.RuntimeError::UnknownTool(message)) => {
        assert_true(message.contains("'" + field + "'"))
        assert_true(message.contains("must be a string"))
        assert_false(message.contains("missing"))
      }
      _ => fail("expected wrong-type shell command to be rejected")
    }
  }
}

///|
async test "empty_command_is_compact_failure" {
  let call : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("tc_empty"),
    name: @posoco.ToolName::unchecked("powershell"),
    arguments: Json::object(Map::from_array([("cmd", Json::string(""))])),
  }
  let result = Ok(PowerShellTools(exe="pwsh").execute(test_ctx(call))) catch {
    error => Err(error)
  }
  match result {
    Err(@posoco.RuntimeError::InvocationFailed(message)) =>
      assert_eq(message, "powershell: empty cmd")
    _ => fail("expected empty command to fail before process execution")
  }
}

///|
test "collect_output_failure_mapping_is_compact" {
  match ps1_collect_output_failure() {
    @posoco.RuntimeError::InvocationFailed(message) =>
      assert_eq(message, "powershell: process failed")
    _ => fail("expected collect_output mapping to be InvocationFailed")
  }
}

///|
test "windows_guidance_pwsh_flavor" {
  let text = windows_guidance("pwsh", "win32 10.0.26244")
  assert_true(text.contains("Environment: Windows"))
  assert_true(text.contains("NOT bash"))
  assert_true(text.contains("$env:NAME"))
  assert_true(text.contains(".NET objects"))
  assert_true(text.contains("Select-String"))
  assert_true(text.contains("awk '{print $1}'"))
  assert_true(text.contains("Get-ChildItem -Force"))
  assert_true(text.contains("Get-ChildItem -Recurse"))
  assert_true(text.contains("2>$null"))
  assert_true(text.contains("backslashes"))
  assert_true(text.contains("C:\\repo\\src\\main.rs"))
  assert_true(text.contains("pipeline chains are supported"))
  assert_true(text.contains("Start-Process"))
  assert_true(text.contains("foreground"))
}

///|
test "windows_guidance_ps51_flavor" {
  let text = windows_guidance("powershell", "")
  assert_true(text.contains("Windows PowerShell 5.1"))
  assert_true(text.contains("NOT supported"))
  assert_true(text.contains("if ($?)"))
  assert_true(text.contains("NOT bash"))
  assert_true(text.contains("Select-String"))
}

///|
async test "system_prompt_stable_and_platform_appropriate" {
  let tools = PowerShellTools(exe="pwsh")
  let first = tools.system_prompt()
  assert_eq(first, tools.system_prompt())
  if is_windows() {
    assert_true(first.contains("PowerShell"))
  } else {
    assert_eq(first, "")
  }
}

///|
/// PS1_LIVE=1 opts in to the runtime tests (they spawn the real pwsh
/// binary); unset skips them without any probe process.
fn ps1_live_enabled() -> Bool {
  match @env.get_env_var("PS1_LIVE") {
    Some("1") => true
    _ => false
  }
}

///|
async test "write_output_succeeds" {
  // PS1_LIVE=1 gate: spawns the real pwsh.
  if !ps1_live_enabled() {
    return
  }
  let tools = PowerShellTools(exe="pwsh")
  let call : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("tc_echo"),
    name: @posoco.ToolName::unchecked("powershell"),
    arguments: Json::object(
      Map::from_array([("cmd", Json::string("Write-Output 'ps1_ok'"))]),
    ),
  }
  match tools.execute(test_ctx(call)) {
    Success(content~, ..) => assert_eq(content.trim(), "ps1_ok")
    _ => fail("expected Success for Write-Output")
  }
}

///|
async test "nonzero_exit_is_reported_error" {
  // PS1_LIVE=1 gate: spawns the real pwsh.
  if !ps1_live_enabled() {
    return
  }
  let tools = PowerShellTools(exe="pwsh")
  let call : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("tc_exit3"),
    name: @posoco.ToolName::unchecked("powershell"),
    arguments: Json::object(Map::from_array([("cmd", Json::string("exit 3"))])),
  }
  match tools.execute(test_ctx(call)) {
    ToolReportedError(..) => ()
    _ => fail("expected ToolReportedError for exit 3")
  }
}

///|
/// An anchored session always starts in the anchor root. `/` is used as the
/// root because its printed form is stable.
async test "anchored_session_starts_in_anchor_root" {
  // PS1_LIVE=1 gate: spawns the real pwsh.
  if !ps1_live_enabled() {
    return
  }
  let tools = PowerShellTools(
    exe="pwsh",
    anchor=Some(@devkit.WorkspaceAnchor::WorkspaceAnchor("/")),
  )
  let call : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("tc_loc"),
    name: @posoco.ToolName::unchecked("powershell"),
    arguments: Json::object(
      Map::from_array([("cmd", Json::string("(Get-Location).Path"))]),
    ),
  }
  match tools.execute(test_ctx(call)) {
    Success(content~, ..) => assert_eq(content.trim(), "/")
    _ => fail("expected Success for (Get-Location).Path")
  }
}

///|
test "ps1_model_output_leaves_short_success_unchanged" {
  assert_eq(ps1_model_output("ok\n", 0), "ok\n")
}

///|
test "ps1_model_output_reports_nonzero_exit" {
  assert_eq(ps1_model_output("failed", 7), "exit=7\nfailed")
  assert_eq(ps1_model_output("", 2), "exit=2")
}

///|
test "ps1_model_output_caps_long_output_and_keeps_head_tail" {
  let raw = "HEAD-" + "x".repeat(40_000) + "-TAIL"
  let out = ps1_model_output(raw, 0)
  assert_eq(ps1_char_count(out), PS1_OUTPUT_CHAR_CAP)
  assert_true(out.has_prefix("HEAD-"))
  assert_true(out.contains("…[cut]…"))
  assert_true(out.has_suffix("-TAIL"))
}

///|
async test "cancel_without_in_flight_child_reports_not_propagated" {
  let tools = PowerShellTools(exe="pwsh")
  let disposition = tools.cancel(
    run_id=@kernel.RunId::unchecked("run_ps1"),
    @kernel.EffectId::{ value: 404, },
    @kernel.CancelReason::DeadlineReached,
  )
  assert_true(disposition is @kernel.CancelDisposition::NotPropagated)
}

///|
/// Hang regression: a foreground command that never exits must be rescuable
/// through the registered cancellable facet — `cancel` kills the child and
/// the pending execute settles as ToolReportedError instead of pinning the
/// tool call forever. PS1_LIVE=1: spawns the real pwsh.
async test "never_exiting_command_is_rescued_by_cancel" {
  if !ps1_live_enabled() {
    return
  }
  let tools = PowerShellTools(exe="pwsh")
  let call : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("tc_hang"),
    name: @posoco.ToolName::unchecked("powershell"),
    arguments: Json::object(
      Map::from_array([("cmd", Json::string("Start-Sleep -Seconds 600"))]),
    ),
  }
  @async.with_task_group(async fn(group) {
    let execution = group.spawn(async fn() {
      Ok(tools.execute(test_ctx(call))) catch {
        error => Err(error)
      }
    })
    @async.sleep(1500)
    let disposition = tools.cancel(
      run_id=@kernel.RunId::unchecked("run_ps1"),
      @kernel.EffectId::{ value: 1, },
      @kernel.CancelReason::HostRequested(detail=Some("test")),
    )
    assert_true(disposition is @kernel.CancelDisposition::Stopped)
    match execution.wait() {
      Ok(@posoco.ToolOutcome::ToolReportedError(..)) => ()
      _ => fail("expected the cancelled hang to settle as ToolReportedError")
    }
  })
}

///|
/// Pipe-inheritance hang regression: after the foreground command exits, a
/// detached grandchild holding the inherited output pipe must not block the
/// call — buffered output returns after the drain grace while the
/// grandchild keeps running. PS1_LIVE=1: spawns the real pwsh.
async test "grandchild_holding_pipe_returns_after_grace" {
  if !ps1_live_enabled() {
    return
  }
  let tools = PowerShellTools(exe="pwsh")
  let call : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("tc_pipe"),
    name: @posoco.ToolName::unchecked("powershell"),
    arguments: Json::object(
      Map::from_array([
        (
          "cmd",
          Json::string(
            "Start-Process pwsh -ArgumentList '-NoProfile','-Command','Start-Sleep -Seconds 60' -NoNewWindow; Start-Sleep -Milliseconds 300; Write-Output drained",
          ),
        ),
      ]),
    ),
  }
  match tools.execute(test_ctx(call)) {
    Success(content~, ..) => assert_true(content.contains("drained"))
    _ =>
      fail("expected buffered output despite the grandchild holding the pipe")
  }
}

///|
test "extract_timeout_ms_defaults_clamps_and_validates" {
  let empty = Json::object(Map::from_array([]))
  assert_eq(extract_timeout_ms(empty), PS1_DEFAULT_TIMEOUT_MS)
  let null_val = Json::object(Map::from_array([("timeout_ms", Json::null())]))
  assert_eq(extract_timeout_ms(null_val), PS1_DEFAULT_TIMEOUT_MS)
  let valid = Json::object(
    Map::from_array([("timeout_ms", Json::number(15000.0))]),
  )
  assert_eq(extract_timeout_ms(valid), 15000)
  let huge = Json::object(
    Map::from_array([("timeout_ms", Json::number(9_999_999.0))]),
  )
  assert_eq(extract_timeout_ms(huge), PS1_MAX_TIMEOUT_MS)
  let zero = Json::object(Map::from_array([("timeout_ms", Json::number(0.0))]))
  let zero_res = Ok(extract_timeout_ms(zero)) catch { e => Err(e) }
  assert_true(zero_res is Err(_))
  let bad_type = Json::object(
    Map::from_array([("timeout_ms", Json::string("5000"))]),
  )
  let bad_res = Ok(extract_timeout_ms(bad_type)) catch { e => Err(e) }
  assert_true(bad_res is Err(_))
}

///|
test "ps1_wrap_utf8_command_prepends_utf8_encoding" {
  let wrapped = ps1_wrap_utf8_command("Get-ChildItem")
  assert_true(wrapped.contains("[Console]::OutputEncoding"))
  assert_true(wrapped.contains("UTF8Encoding($false)"))
  assert_true(wrapped.has_suffix("\nGet-ChildItem"))
}

///|
test "ps1_timeout_output_preserves_partial_output" {
  assert_eq(
    ps1_timeout_output("", 5000),
    "powershell: timed out after 5000ms",
  )
  assert_eq(
    ps1_timeout_output("partial", 5000),
    "partial\npowershell: timed out after 5000ms",
  )
}
