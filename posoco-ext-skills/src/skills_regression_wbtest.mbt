///|
async test "explicit: scan respects boundaries, code spans, fences, IME prefixes, and dotted/colon names" {
  let fs = FakeFs()
  let skills = must_skills(
    fs,
    catalog_of([
      descriptor("design", "Design", "/skills/design"),
      descriptor("org:deploy", "Deploy", "/skills/deploy"),
      descriptor("v1.2-check", "Check", "/skills/check"),
    ]),
  )
  assert_eq(skills.scan_explicit_mentions("帮我用$design优化界面"), ["design"])
  assert_eq(skills.scan_explicit_mentions("¥design and ￥org:deploy."), [
    "design", "org:deploy",
  ])
  assert_eq(skills.scan_explicit_mentions("run $v1.2-check: now"), [
    "v1.2-check",
  ])
  assert_eq(
    skills.scan_explicit_mentions("foo$design bar_¥design $$design"),
    [],
  )
  assert_eq(
    skills.scan_explicit_mentions("run `echo $design` outside code"),
    [],
  )
  assert_eq(
    skills.scan_explicit_mentions(
      "```bash\necho $design\n```\n~~~sh\n$org:deploy\n~~~\nthen $v1.2-check",
    ),
    ["v1.2-check"],
  )
  assert_eq(skills.scan_explicit_mentions("it's a stray ` then $design"), [
    "design",
  ])
}

///|
async test "explicit: queued user message activates newly mentioned skill without duplicating prior ones" {
  let fs = FakeFs()
  fs.add_dir("/skills/alpha", ["SKILL.md"])
  fs.add_file(
    "/skills/alpha/SKILL.md",
    "---\nname: alpha\ndescription: A\n---\nAlpha body.",
  )
  fs.add_dir("/skills/beta", ["SKILL.md"])
  fs.add_file(
    "/skills/beta/SKILL.md",
    "---\nname: beta\ndescription: B\n---\nBeta body.",
  )
  let skills = must_skills(
    fs,
    catalog_of([
      descriptor("alpha", "A", "/skills/alpha"),
      descriptor("beta", "B", "/skills/beta"),
    ]),
  )
  let hook = skills as &@posoco.PipelineHook
  let first = hook.before_model([
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("use $alpha")]),
  ])
  assert_eq(first.length(), 2)
  let queued = first.copy()
  queued.push(
    @posoco.Message::UserMessage(content=[
      @posoco.Content::Text("also apply $beta and keep $alpha"),
    ]),
  )
  let second = hook.before_model(queued)
  assert_eq(second.length(), 4)
  let added = single_user_text(second, 0)
  assert_true(added.contains("source=\"skill:beta\""))
  assert_false(added.contains("source=\"skill:alpha\""))
  assert_eq(hook.before_model(second), second)
}

///|
async test "explicit: re-running after activation error envelope is idempotent" {
  let dir = "/skills/broken"
  let fs = FakeFs()
  fs.add_dir(dir, ["SKILL.md"])
  fs.add_file(
    dir + "/SKILL.md",
    "---\nname: broken\ndescription: changed\n---\nBody.",
  )
  let skills = must_skills(
    fs,
    catalog_of([descriptor("broken", "original", dir)]),
  )
  let hook = skills as &@posoco.PipelineHook
  let first = hook.before_model([
    @posoco.Message::UserMessage(content=[@posoco.Content::Text("$broken")]),
  ])
  assert_eq(first.length(), 2)
  assert_eq(hook.before_model(first), first)
}

///|
async test "skill_search omits user_invoked_only skills from matches and indexed count" {
  let fs = FakeFs()
  let skills = must_skills(
    fs,
    catalog_of([
      descriptor("pdf", "Create PDF documents", "/skills/pdf"),
      descriptor(
        "secret-pdf",
        "Internal manual PDF workflow",
        "/skills/secret-pdf",
        user_invoked_only=true,
      ),
    ]),
  )
  let match_call : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("search-hidden-1"),
    name: @posoco.ToolName::unchecked("skill_search"),
    arguments: Json::object({ "query": Json::string("secret pdf") }),
  }
  match skills.execute(test_ctx(match_call)) {
    @posoco.ToolOutcome::Success(content~, ..) => {
      assert_true(content.contains("pdf"))
      assert_false(content.contains("secret-pdf"))
    }
    _ => fail("expected skill_search success")
  }
  let miss_call : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("search-hidden-2"),
    name: @posoco.ToolName::unchecked("skill_search"),
    arguments: Json::object({ "query": Json::string("unrelated capability") }),
  }
  match skills.execute(test_ctx(miss_call)) {
    @posoco.ToolOutcome::Success(content~, ..) =>
      assert_eq(content, "(no match among 1 skills)")
    _ => fail("expected skill_search no-match result")
  }
}

///|
async test "activate rejects newly added disable-model-invocation drift while allowing host deferral" {
  let dir = "/skills/drift"
  let fs = FakeFs()
  fs.add_dir(dir, ["SKILL.md"])
  fs.add_file(
    dir + "/SKILL.md",
    "---\nname: drift\ndescription: Same\ndisable-model-invocation: true\n---\nBody.",
  )
  let skills = must_skills(
    fs,
    catalog_of([descriptor("drift", "Same", dir, user_invoked_only=false)]),
  )
  match skills.activate("drift") {
    @posoco.ToolOutcome::ToolReportedError(content~, ..) =>
      assert_true(content.contains("metadata changed"))
    _ =>
      fail("expected metadata drift error when disable-model-invocation flips")
  }
  let deferred_dir = "/skills/deferred"
  fs.add_dir(deferred_dir, ["SKILL.md"])
  fs.add_file(
    deferred_dir + "/SKILL.md",
    "---\nname: deferred\ndescription: Same\n---\nDeferred body.",
  )
  let deferred_skills = must_skills(
    fs,
    catalog_of([
      descriptor("deferred", "Same", deferred_dir, user_invoked_only=true),
    ]),
  )
  match deferred_skills.activate("deferred") {
    @posoco.ToolOutcome::Success(content~, ..) =>
      assert_true(content.contains("Deferred body."))
    _ => fail("expected host-deferred skill to activate cleanly")
  }
}
