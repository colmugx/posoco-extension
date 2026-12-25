///|
/// Live end-to-end native integration test against a real `fuwabox-helper`
/// binary when `FUWABOX_HELPER` is provided in the environment.
async test "live ShellTools executes inside real fuwabox-helper when FUWABOX_HELPER is set" {
  let helper_exe = match @env.get_env_vars().get("FUWABOX_HELPER") {
    Some(p) if !p.trim().is_empty() => p.trim().to_owned()
    _ => return
  }
  let raw_ws = @fs.tmpdir(prefix="fuwabox-live-e2e")
  let ws_dir = @fs.realpath(raw_ws)
  @fs.mkdir(ws_dir + "/.git", permission=0o755)
  @async.with_task_group(async fn(group) {
    let setup = @process.spawn(
      group,
      "sh",
      [
        "-c",
        "printf 'ref: refs/heads/main\\n' > \"$1/.git/HEAD\" && printf 'SECRET_TOKEN=top_secret_123\\n' > \"$1/.env\"",
        "sh",
        ws_dir,
      ],
    )
    assert_eq(setup.wait(), 0)
  })

  let ws = @workspace.WorkspacePolicy::checked(root=ws_dir).unwrap()
  let wrapper = resolve_fuwabox_wrapper(
    workspace=ws,
    mode=Required,
    helper_exe=Some(helper_exe),
  )
  assert_true(wrapper is Some(_))
  let shell = @bash.ShellTools(
    anchor=Some(@devkit.WorkspaceAnchor::WorkspaceAnchor(ws_dir)),
    wrapper~,
  )

  // 1. Normal workspace command succeeds inside sandbox
  let ctx_ok : @posoco.ToolCallContext = @posoco.ToolCallContext(
    effect_id=@kernel.EffectId::{ value: 101, },
    call_id=@posoco.CallId::unchecked("live_ok"),
    name=@posoco.ToolName::unchecked("bash"),
    arguments=Json::object(
      Map::from_array([
        ("cmd", Json::string("echo fuwabox-live-ok > out.txt && cat out.txt")),
      ]),
    ),
    register_cancel=fn(_ : &@posoco.ToolCancellable) { () },
  )
  match shell.execute(ctx_ok) {
    @posoco.ToolOutcome::Success(content~, ..) =>
      assert_eq(content.trim().to_owned(), "fuwabox-live-ok")
    other =>
      fail("expected sandboxed workspace write to succeed: " + other.to_string())
  }

  // 2. `.env` is hidden inside sandbox
  let ctx_env : @posoco.ToolCallContext = @posoco.ToolCallContext(
    effect_id=@kernel.EffectId::{ value: 102, },
    call_id=@posoco.CallId::unchecked("live_env"),
    name=@posoco.ToolName::unchecked("bash"),
    arguments=Json::object(
      Map::from_array([("cmd", Json::string("cat .env"))]),
    ),
    register_cancel=fn(_ : &@posoco.ToolCancellable) { () },
  )
  match shell.execute(ctx_env) {
    @posoco.ToolOutcome::ToolReportedError(content~, ..) =>
      assert_false(content.contains("top_secret_123"))
    @posoco.ToolOutcome::Success(content~, ..) =>
      assert_false(content.contains("top_secret_123"))
    _ => ()
  }

  // 3. `.git` is read-only inside sandbox
  let ctx_git : @posoco.ToolCallContext = @posoco.ToolCallContext(
    effect_id=@kernel.EffectId::{ value: 103, },
    call_id=@posoco.CallId::unchecked("live_git"),
    name=@posoco.ToolName::unchecked("bash"),
    arguments=Json::object(
      Map::from_array([("cmd", Json::string("touch .git/blocked"))]),
    ),
    register_cancel=fn(_ : &@posoco.ToolCancellable) { () },
  )
  match shell.execute(ctx_git) {
    @posoco.ToolOutcome::ToolReportedError(..) => ()
    other =>
      fail(
        "expected .git write to be blocked inside sandbox: " +
        other.to_string(),
      )
  }

  @fs.remove(ws_dir, recursive=true)
}
