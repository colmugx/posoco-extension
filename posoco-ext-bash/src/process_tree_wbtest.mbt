///|
async test "bash timeout terminates grandchild process tree without leaving orphans" {
  let root = @fs.tmpdir(prefix="posoco-bash-tree-test")
  let pid_file = root + "/grandchild.pid"
  let tools = ShellTools(
    anchor=Some(@devkit.WorkspaceAnchor::WorkspaceAnchor(root)),
  )
  let ctx : @posoco.ToolCallContext = @posoco.ToolCallContext(
    effect_id=@kernel.EffectId::{ value: 901, },
    call_id=@posoco.CallId::unchecked("tc_tree_timeout"),
    name=@posoco.ToolName::unchecked("bash"),
    arguments=Json::object(
      Map::from_array([
        ("cmd", Json::string("sleep 30 & echo $! > grandchild.pid; wait")),
        ("timeout_ms", Json::number(400.0)),
      ]),
    ),
    register_cancel=fn(_ : &@posoco.ToolCancellable) { () },
  )
  match tools.execute(ctx) {
    @posoco.ToolOutcome::ToolReportedError(content~, ..) =>
      assert_true(content.contains("timed out"))
    other =>
      fail("expected timeout ToolReportedError, got " + other.to_string())
  }
  let res = @process.run(
    "cat",
    [pid_file],
    stdout=@process.ProcessOutput::Collect,
  )
  let raw_pid = res.stdout_text().trim().to_owned()
  assert_true(!raw_pid.is_empty())
  @async.sleep(150)
  // A terminated grandchild is either reaped (empty) or zombie (Z) in
  // containers without a subreaper PID 1; it must never remain live.
  let ps_res = @process.run(
    "sh",
    ["-c", "ps -o stat= -p " + raw_pid + " || true"],
    stdout=@process.ProcessOutput::Collect,
  )
  let stat = ps_res.stdout_text().trim().to_owned()
  if !stat.is_empty() && !stat.has_prefix("Z") {
    fail("grandchild survived timeout with state: " + stat)
  }
}
