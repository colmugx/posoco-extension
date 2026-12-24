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
