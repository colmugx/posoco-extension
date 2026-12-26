///|
test "plan_from_workspace_policy generates fail-closed RO/RW/Hidden rules" {
  let ws = match @workspace.WorkspacePolicy::checked(root="/workspace/app") {
    Ok(p) => p
    Err(err) => fail("expected workspace policy: " + err)
  }
  let plan = match
    plan_from_workspace_policy(
      ws,
      "/bin/sh",
      ["-c", "moon test"],
      extra_hidden_paths=["/home/user/.ssh"],
      broker_socket=Some("/tmp/fb.sock"),
    ) {
    Ok(p) => p
    Err(err) => fail("expected plan: " + err)
  }
  assert_false(plan.network_allow_all)
  assert_eq(plan.cwd, "/workspace/app")
  assert_eq(plan.rules.length(), 5)
  assert_eq(plan.rules[0], { path: "/workspace/app", access: ReadWrite, })
  assert_eq(plan.rules[1], { path: "/workspace/app/.git", access: ReadOnly, })
  assert_eq(plan.rules[2], { path: "/workspace/app/.env", access: Hidden, })
  assert_eq(plan.rules[4], { path: "/home/user/.ssh", access: Hidden, })

  let encoded = plan.to_plan_json().stringify()
  assert_true(encoded.contains("\"network\":\"deny\""))
  assert_true(encoded.contains("\"broker_socket\":\"/tmp/fb.sock\""))
}

///|
test "wrap_for_fuwabox_helper enforces fail-closed run_enabled gate" {
  let probe = match
    parse_helper_probe(
      "{\"backend\":\"linux_bwrap\",\"substrate_detected\":true,\"run_enabled\":false,\"reason\":\"conformance pending\"}",
    ) {
    Ok(p) => p
    Err(err) => fail("unexpected probe parse error: " + err)
  }
  let ws = @workspace.WorkspacePolicy::checked(root="/workspace/app").unwrap()
  let plan = plan_from_workspace_policy(ws, "/bin/echo", ["hi"]).unwrap()

  assert_true(
    wrap_for_fuwabox_helper("/usr/local/bin/fuwabox-helper", probe, plan)
    is Err(_),
  )

  let exp = wrap_for_fuwabox_helper(
    "/usr/local/bin/fuwabox-helper",
    probe,
    plan,
    allow_experimental=true,
  )
  match exp {
    Ok((exe, argv)) => {
      assert_eq(exe, "/usr/local/bin/fuwabox-helper")
      assert_eq(argv[0], "--experimental-linux-run")
      assert_eq(argv[1], "--plan-json")
    }
    Err(err) => fail("expected experimental wrap: " + err)
  }
}

///|
test "KeychainSecretResolver rejects empty secret_id fail-closed" {
  let resolver = KeychainSecretResolver::new(service="posoco.test")
  assert_true(resolver.resolve_secret("   ") is Err(_))
}

///|
test "FuwaboxCommandWrapper wraps ShellCommandSpec and rejects escaping cwd" {
  let probe = parse_helper_probe(
    "{\"backend\":\"linux_bwrap\",\"substrate_detected\":true,\"run_enabled\":true,\"reason\":\"ok\"}",
  ).unwrap()
  let ws = @workspace.WorkspacePolicy::checked(root="/workspace/app").unwrap()
  let wrapper = FuwaboxCommandWrapper::new(
    helper_exe="/usr/local/bin/fuwabox-helper",
    probe~,
    workspace=ws,
  )
  assert_eq(wrapper.wrapper_name(), "fuwabox")

  let ok_spec : @bash.ShellCommandSpec = {
    program: "/bin/sh",
    args: ["-c", "echo hi"],
    cwd: Some("/workspace/app/sub"),
  }
  match wrapper.wrap_command(ok_spec) {
    Ok(wrapped) => {
      assert_eq(wrapped.program, "/usr/local/bin/fuwabox-helper")
      assert_eq(wrapped.args[0], "--run")
      assert_eq(wrapped.args[1], "--plan-json")
      assert_true(wrapped.args[2].contains("\"cwd\":\"/workspace/app/sub\""))
      assert_true(wrapped.cwd is None)
    }
    Err(err) => fail("expected wrapped spec: " + err)
  }

  let escape_spec : @bash.ShellCommandSpec = {
    program: "/bin/sh",
    args: ["-c", "pwd"],
    cwd: Some("/etc"),
  }
  assert_true(wrapper.wrap_command(escape_spec) is Err(_))
}

///|
test "FailClosedCommandWrapper always rejects execution" {
  let wrapper = FailClosedCommandWrapper::new("fuwabox-helper not installed")
  let spec = @bash.ShellCommandSpec::for_sh("echo nope", cwd=Some("/workspace"))
  match wrapper.wrap_command(spec) {
    Err(msg) => assert_true(msg.contains("fuwabox-helper not installed"))
    Ok(_) => fail("expected FailClosedCommandWrapper to fail closed")
  }
}
