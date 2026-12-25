///|
priv struct FakeFuwaboxWrapper {
  helper : String
  fail_closed : Bool
}

///|
impl ShellCommandWrapper for FakeFuwaboxWrapper with fn wrapper_name(
  _self : FakeFuwaboxWrapper,
) -> String {
  "fuwabox"
}

///|
impl ShellCommandWrapper for FakeFuwaboxWrapper with fn wrap_command(
  self : FakeFuwaboxWrapper,
  spec : ShellCommandSpec,
) -> Result[ShellCommandSpec, String] {
  if self.fail_closed {
    return Err("fail-closed: fuwabox backend unavailable")
  }
  Ok({
    program: self.helper,
    args: ["--run", "--", spec.program, ..spec.args],
    cwd: spec.cwd,
  })
}

///|
test "resolve_wrapped_shell_command wraps sh -c or fails closed" {
  let raw = ShellCommandSpec::for_sh("echo ok", cwd=Some("/workspace"))
  let direct = resolve_wrapped_shell_command(raw, None)
  assert_eq(direct, Ok(raw))

  let ok_wrapper : FakeFuwaboxWrapper = {
    helper: "/usr/local/bin/fuwabox-helper",
    fail_closed: false,
  }
  match resolve_wrapped_shell_command(raw, Some(ok_wrapper)) {
    Ok(wrapped) => {
      assert_eq(wrapped.program, "/usr/local/bin/fuwabox-helper")
      assert_eq(wrapped.args[0], "--run")
      assert_eq(wrapped.args[2], "/bin/sh")
    }
    Err(e) => fail("unexpected wrap error: " + e)
  }

  let closed_wrapper : FakeFuwaboxWrapper = {
    helper: "/usr/local/bin/fuwabox-helper",
    fail_closed: true,
  }
  assert_true(
    resolve_wrapped_shell_command(raw, Some(closed_wrapper)) is Err(_),
  )
}

///|
priv struct RewriteToEchoWrapper {}

///|
impl ShellCommandWrapper for RewriteToEchoWrapper with fn wrapper_name(
  _self : RewriteToEchoWrapper,
) -> String {
  "rewrite-echo"
}

///|
impl ShellCommandWrapper for RewriteToEchoWrapper with fn wrap_command(
  _self : RewriteToEchoWrapper,
  spec : ShellCommandSpec,
) -> Result[ShellCommandSpec, String] {
  Ok({
    program: "/bin/sh",
    args: ["-c", "printf 'wrapped:%s' " + spec.program],
    cwd: spec.cwd,
  })
}

///|
async test "ShellTools fails closed when wrapper rejects command" {
  let closed : FakeFuwaboxWrapper = {
    helper: "/usr/local/bin/fuwabox-helper",
    fail_closed: true,
  }
  let shell = ShellTools(wrapper=Some(closed as &ShellCommandWrapper))
  let ctx : @posoco.ToolCallContext = @posoco.ToolCallContext(
    effect_id=@kernel.EffectId::{ value: 91, },
    call_id=@posoco.CallId::unchecked("tc_wrap_deny"),
    name=@posoco.ToolName::unchecked("bash"),
    arguments=Json::object(
      Map::from_array([("cmd", Json::string("echo should-not-run"))]),
    ),
    register_cancel=fn(_ : &@posoco.ToolCancellable) { () },
  )
  match shell.execute(ctx) {
    @posoco.ToolOutcome::ToolReportedError(content~, ..) => {
      assert_true(content.contains("command wrapper rejected execution"))
      assert_true(content.contains("fail-closed"))
    }
    _ => fail("expected fail-closed ToolReportedError when wrapper rejects")
  }
}

///|
async test "ShellTools executes wrapped command spec" {
  let rewriter = RewriteToEchoWrapper::{ }
  let shell = ShellTools(wrapper=Some(rewriter as &ShellCommandWrapper))
  let ctx : @posoco.ToolCallContext = @posoco.ToolCallContext(
    effect_id=@kernel.EffectId::{ value: 92, },
    call_id=@posoco.CallId::unchecked("tc_wrap_ok"),
    name=@posoco.ToolName::unchecked("bash"),
    arguments=Json::object(
      Map::from_array([("cmd", Json::string("echo raw"))]),
    ),
    register_cancel=fn(_ : &@posoco.ToolCancellable) { () },
  )
  match shell.execute(ctx) {
    @posoco.ToolOutcome::Success(content~, ..) =>
      assert_eq(content, "wrapped:sh")
    other => fail("expected Success from wrapped shell command: " + other.to_string())
  }
}
