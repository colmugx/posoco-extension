///|
fn test_call(name : String) -> @posoco.ToolCall {
  @posoco.ToolCall::{
    call_id: @posoco.CallId::unchecked("call-1"),
    name: @posoco.ToolName::unchecked(name),
    arguments: Json::object(Map::from_array([])),
  }
}

///|
/// Call with a single `path` string argument, as write/edit tools carry.
fn test_call_path(name : String, path : String) -> @posoco.ToolCall {
  @posoco.ToolCall::{
    call_id: @posoco.CallId::unchecked("call-1"),
    name: @posoco.ToolName::unchecked(name),
    arguments: Json::object(Map::from_array([("path", Json::string(path))])),
  }
}

///|
/// Call with a single `cmd` string argument, as the bash tool carries.
fn test_call_cmd(name : String, cmd : String) -> @posoco.ToolCall {
  @posoco.ToolCall::{
    call_id: @posoco.CallId::unchecked("call-1"),
    name: @posoco.ToolName::unchecked(name),
    arguments: Json::object(Map::from_array([("cmd", Json::string(cmd))])),
  }
}

///|
/// A call shaped like the mbtx tool: a `source` payload plus, by default,
/// `"escalated": true`. `escalated=false` leaves the field out entirely.
fn test_call_mbtx(
  call_id~ : String = "call-1",
  escalated~ : Bool = true,
) -> @posoco.ToolCall {
  let args : Array[(String, Json)] = [
    ("source", Json::string("fn main { println(\"hi\") }")),
  ]
  if escalated {
    args.push(("escalated", Json::boolean(true)))
  }
  @posoco.ToolCall::{
    call_id: @posoco.CallId::unchecked(call_id),
    name: @posoco.ToolName::unchecked("mbtx"),
    arguments: Json::object(Map::from_array(args)),
  }
}

///|
/// Build a user text message for `before_model` transcript tests.
fn user_message(text : String) -> @kernel.Message {
  @kernel.Message::UserMessage(content=[@kernel.Content::Text(text)])
}

///|
/// Scripted approval source: returns a fixed decision, records every ask.
struct ScriptedApproval {
  decision : @posoco-ext-permission.ApprovalDecision
  mut asked : Int32
}

///|
impl ApprovalSource for ScriptedApproval with fn ask(self, _request) {
  self.asked = self.asked + 1
  self.decision
}

// ──────────────────────────────────────────────────────────────────────────
// ReadOnly mode
// ──────────────────────────────────────────────────────────────────────────

///|
async test "read-only mode approves inspection and rejects mutation" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  assert_true(
    policy.before_tool(test_call("read")) is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    policy.before_tool(test_call("edit")) is @posoco.ToolDecision::Reject(_),
  )
  assert_true(
    policy.before_tool(test_call("bash")) is @posoco.ToolDecision::Reject(_),
  )
}

// ──────────────────────────────────────────────────────────────────────────
// WorkspaceWrite mode
// ──────────────────────────────────────────────────────────────────────────

///|
async test "workspace-write without source denies shell and unknown" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
  )
  // write is not auto-approved in WorkspaceWrite (goes through gate); with no
  // source it is denied.
  assert_true(
    policy.before_tool(test_call("write")) is @posoco.ToolDecision::Reject(_),
  )
  assert_true(
    policy.before_tool(test_call("bash")) is @posoco.ToolDecision::Reject(_),
  )
  assert_true(
    policy.before_tool(test_call("mcp__deploy"))
    is @posoco.ToolDecision::Reject(_),
  )
}

///|
async test "workspace-write with source approves writes via gate, caches per tool" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // First write to src/a.txt: asks the source.
  assert_true(
    policy.before_tool(test_call_path("write", "src/a.txt"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // Same tool, same path: session cache hit, no re-ask.
  assert_true(
    policy.before_tool(test_call_path("write", "src/a.txt"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // Same tool, different path: the tool-name cache covers it — one approval
  // covers the tool for the session.
  assert_true(
    policy.before_tool(test_call_path("write", "src/b.txt"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
}

///|
async test "shell approvals are remembered per segment scope" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // Approving `bun run build` remembers the `npm` scope for the session...
  assert_true(
    policy.before_tool(test_call_cmd("bash", "bun run build"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // ...so a later `bun run test` is pre-approved...
  assert_true(
    policy.before_tool(test_call_cmd("bash", "bun run test"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // ...but `rm -rf` is a different scope and asks again — approving `bun`
  // must never approve `rm`.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "rm -rf x"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 2)
  // A shell call without a parseable `cmd` has no cache scope: it asks every
  // time.
  assert_true(
    policy.before_tool(test_call("bash"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 3)
  assert_true(
    policy.before_tool(test_call("bash"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 4)
}

///|
async test "a tool-level grant covers every later command of the tool" {
  let source = ScriptedApproval::{ decision: AllowToolSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // The user grants the whole tool once...
  assert_true(
    policy.before_tool(test_call_cmd("bash", "bun run build"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  assert_true(policy.session_approved.contains("bash"))
  // ...and every later command of that tool — any scope — runs unasked.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "rm -rf x"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // Even a keyless shell call (no parseable `cmd`) is covered.
  assert_true(
    policy.before_tool(test_call("bash"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
}

///|
async test "a tool-level grant does not leak to other tools" {
  let source = ScriptedApproval::{ decision: AllowToolSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    policy.before_tool(test_call_cmd("bash", "bun run build"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // Another tool is still gated: its own ask happens (the bash grant does
  // not cover it).
  assert_true(
    policy.before_tool(test_call_path("write", "src/a.txt"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 2)
}

///|
async test "a tool-level grant short-circuits the auto judge" {
  let source = ScriptedApproval::{ decision: AllowToolSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    policy.before_tool(test_call_cmd("bash", "bun run build"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  // Switch to Auto afterwards: explicit user consent recorded earlier
  // outranks a fresh judgement, so the judge is never consulted.
  policy.mode = Auto
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Fail(
      @posoco.DecisionError::Transport("judge must not be reached"),
    ),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call_cmd("bash", "git push origin main"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(decision.call_count(), 0)
}

///|
async test "rtk prefix is stripped: moon and bare moon share one scope" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // rtk is a transparent project-local wrapper: `moon check` scopes to
  // the underlying `moon`, so one approval covers both spellings (models
  // guided by AGENTS.md and hosts wiring an rtk wrapper both emit rtk).
  assert_true(
    policy.before_tool(test_call_cmd("bash", "moon check --target native"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  assert_true(
    policy.before_tool(test_call_cmd("bash", "moon test"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // A different underlying command is a different scope: asks again.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "rtk git status"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 2)
  // A bare `rtk` carries no underlying command: keyless, asks every time.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "rtk"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 3)
}

///|
async test "non-transparent shims keep shim + subcommand scope" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // sudo is not transparent: `sudo rm` keeps its own scope.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "sudo rm -rf /tmp/x"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  assert_true(
    policy.before_tool(test_call_cmd("bash", "sudo rm -rf /tmp/y"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // The rtk strip happens before shim refinement: `rtk sudo rm` scopes to
  // `sudo rm`, sharing the approval above — never to bare `rm`.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "rtk sudo rm -rf /tmp/z"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
}

///|
async test "compound commands require every segment scope" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // Approve `cargo build && npm test`: both segment scopes (`cargo`,
  // `npm`) are remembered.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "cargo build && bun test"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // Same scopes, different shape: pre-approved.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "bun test && cargo build"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // A new segment scope inside a compound still asks: `cargo` is known but
  // `rm` is not.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "cargo build && rm -rf x"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 2)
}

///|
async test "write approval without a path is still cached per tool" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // Write-class approvals scope to the tool name — path or no path, the
  // second call is pre-approved.
  assert_true(
    policy.before_tool(test_call("write"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  assert_true(
    policy.before_tool(test_call("write"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
}

///|
async test "unknown tools are cached per tool name" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // An unknown (e.g. MCP) tool approved once is pre-approved for the
  // session; a different unknown tool still asks.
  assert_true(
    policy.before_tool(test_call("mcp__deploy"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  assert_true(
    policy.before_tool(test_call("mcp__deploy"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  assert_true(
    policy.before_tool(test_call("mcp__rollback"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 2)
}

///|
async test "workspace-write deny surfaces the reason" {
  let source = ScriptedApproval::{
    decision: Deny(reason="user said no"),
    asked: 0,
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  match policy.before_tool(test_call("bash")) {
    @posoco.ToolDecision::Reject(reason~) =>
      assert_true(reason.contains("user said no"))
    _ => fail("expected bash to be rejected")
  }
}

// ──────────────────────────────────────────────────────────────────────────
// Interactive mode
// ──────────────────────────────────────────────────────────────────────────

///|
async test "interactive mode approves reads and gates side effects" {
  let source = ScriptedApproval::{ decision: AllowOnce, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  // read: auto-approved, never asks.
  assert_true(
    policy.before_tool(test_call("grep")) is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  // apply_patch: gated, AllowOnce does not cache.
  assert_true(
    policy.before_tool(test_call("apply_patch"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  // Same tool again: AllowOnce did not cache, asks again.
  assert_true(
    policy.before_tool(test_call("apply_patch"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 2)
}

///|
async test "read-only shell commands are pre-approved in every mode" {
  let source = ScriptedApproval::{
    decision: Deny(reason="should not be asked"),
    asked: 0,
  }
  // Interactive: provably read-only commands never reach the source.
  let interactive = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    interactive.before_tool(test_call_cmd("bash", "ls -la"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    interactive.before_tool(test_call_cmd("bash", "git status && git diff"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  // ReadOnly mode too: read-only shell IS inspection.
  let ro = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(ReadOnly)
  assert_true(
    ro.before_tool(test_call_cmd("bash", "grep -rn x src"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    ro.before_tool(test_call_cmd("bash", "rm -rf x"))
    is @posoco.ToolDecision::Reject(_),
  )
  // Opaque commands still go through the approval gate — the fast path
  // never widens what arbitrary scripts may do.
  let allow_source = ScriptedApproval::{ decision: AllowOnce, asked: 0, }
  let ww = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(allow_source as &ApprovalSource),
  )
  assert_true(
    ww.before_tool(test_call_cmd("bash", "ego-browser nodejs --inspect"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(allow_source.asked, 1)
}

// ──────────────────────────────────────────────────────────────────────────
// Manifest
// ──────────────────────────────────────────────────────────────────────────

///|
test "permission policy contributes hook and command, no system prompt contributor" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
  )
  let manifest = policy.manifest()
  assert_eq(manifest.hooks.length(), 1)
  assert_eq(manifest.prompt_contributors.length(), 0)
  assert_eq(manifest.commands.length(), 1)
  assert_eq(manifest.lifecycle.length(), 1)
  assert_true(manifest.requires.contains(@posoco.Capability::Decision))
}

///|
async test "ask_question is pre-approved in every mode: asking to ask is noise" {
  // Interactive: approved without consulting the approval source.
  let source = ScriptedApproval::{
    decision: Deny(reason="should not be asked"),
    asked: 0,
  }
  let interactive = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  let question : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("c1"),
    name: @posoco.ToolName::unchecked("ask_question"),
    arguments: Json::object(
      Map::from_array([
        ("question", Json::string("Ship on Friday?")),
        ("type", Json::string("confirm")),
      ]),
    ),
  }
  assert_true(
    interactive.before_tool(question) is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  // ReadOnly allows it too: talking to the user is not a side effect.
  let ro_policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  assert_true(
    ro_policy.before_tool(question) is @posoco.ToolDecision::Approve(_),
  )
}

// ──────────────────────────────────────────────────────────────────────────
// Skill tools
// ──────────────────────────────────────────────────────────────────────────

///|
async test "skill activation tools are pre-approved like reads" {
  let source = ScriptedApproval::{
    decision: Deny(reason="should not be asked"),
    asked: 0,
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    policy.before_tool(test_call("activate_skill"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    policy.before_tool(test_call("read_skill_resource"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  // ReadOnly allows them too: loading instructions mutates nothing.
  let ro_policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  assert_true(
    ro_policy.before_tool(test_call("activate_skill"))
    is @posoco.ToolDecision::Approve(_),
  )
}

// ──────────────────────────────────────────────────────────────────────────
// Yolo mode
// ──────────────────────────────────────────────────────────────────────────

///|
async test "yolo mode pre-approves every tool without a source" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(Yolo)
  for name in ["read", "write", "bash", "mcp__deploy"] {
    assert_true(
      policy.before_tool(test_call(name)) is @posoco.ToolDecision::Approve(_),
    )
  }
}

// ──────────────────────────────────────────────────────────────────────────
// Mode reminder (before_model)
// ──────────────────────────────────────────────────────────────────────────

///|
/// Text of a single-text user message, for reminder assertions.
fn user_text(msg : @kernel.Message) -> String? {
  match msg {
    @kernel.Message::UserMessage(content~) =>
      match content {
        [@kernel.Content::Text(text)] => Some(text)
        _ => None
      }
    _ => None
  }
}

///|
async test "before_model injects the read-only reminder as one user message, idempotently" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  let messages = [user_message("hello")]
  let r1 = policy.before_model(messages)
  assert_eq(r1.length(), 2)
  match r1[1] {
    @kernel.Message::UserMessage(content~) =>
      match content {
        [@kernel.Content::Text(text)] => {
          assert_true(
            text.has_prefix("<posoco-context type=\"permission.mode\""),
          )
          assert_true(text.contains("read-only"))
        }
        _ => fail("expected single text content")
      }
    _ => fail("expected user message")
  }
  match user_text(r1[1]) {
    Some(text) => {
      assert_true(text.contains("pre-approved"))
      assert_true(text.contains("do not attempt them"))
    }
    None => fail("expected read-only reminder")
  }
  // Second call with the same transcript: no duplicate reminder.
  let r2 = policy.before_model(r1)
  assert_eq(r2.length(), 2)
  assert_eq(r1[1], r2[1])
}

///|
async test "switching away from ReadOnly removes the reminder" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  let r1 = policy.before_model([user_message("hello")])
  assert_eq(r1.length(), 2)
  policy.mode = WorkspaceWrite
  let r2 = policy.before_model(r1)
  assert_eq(r2.length(), 1)
  assert_eq(r2[0], user_message("hello"))
  // Silent mode stays silent: no reminder reappears on later turns.
  let r3 = policy.before_model(r2)
  assert_eq(r3.length(), 1)
  // Switching back re-injects the standing reminder.
  policy.mode = ReadOnly
  let r4 = policy.before_model(r3)
  assert_eq(r4.length(), 2)
  assert_true(user_text(r4[1]) is Some(text) && text.contains("read-only"))
}

///|
async test "approval-routing modes inject no reminder from a clean transcript" {
  let modes : Array[@posoco-ext-permission.PermissionMode] = [
    WorkspaceWrite,
    Interactive,
    Yolo,
  ]
  for mode in modes {
    let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(mode)
    let messages = [user_message("hello")]
    let result = policy.before_model(messages)
    assert_eq(result.length(), 1)
    assert_eq(result[0], user_message("hello"))
  }
}

///|
async test "second turn with unchanged mode leaves the transcript untouched" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  let turn1 = policy.before_model([user_message("hello")])
  // Simulate the next turn: persisted history carrying the turn-1 reminder,
  // plus a fresh user input at the end.
  let history : Array[@kernel.Message] = []
  for msg in turn1 {
    history.push(msg)
  }
  history.push(user_message("task two"))
  let reminder_before = user_text(history[1])
  let r2 = policy.before_model(history)
  assert_eq(r2.length(), 3)
  assert_eq(user_text(r2[1]), reminder_before)
  // The reminder stays at its original position; the new input is last.
  assert_eq(r2[2], user_message("task two"))
}

///|
async test "before_model replaces a stale reminder in place" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  // An envelope from an earlier wording: located by prefix, refreshed in
  // place because its text differs from the current reminder.
  let stale = @kernel.Message::UserMessage(content=[
    @kernel.Content::Text(
      "<permission-context>stale wording</permission-context>",
    ),
  ])
  let r1 = policy.before_model([user_message("hello"), stale])
  assert_eq(r1.length(), 2)
  match user_text(r1[1]) {
    Some(text) => {
      assert_true(text.has_prefix("<posoco-context type=\"permission.mode\""))
      assert_true(text.contains("read-only"))
      assert_false(text.contains("stale wording"))
    }
    None => fail("expected the stale reminder replaced by the envelope")
  }
}

// ──────────────────────────────────────────────────────────────────────────
// /permission command
// ──────────────────────────────────────────────────────────────────────────

///|
async test "/permission reports status, switches mode, resets approvals" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // Bare invocation reports the current mode.
  match @posoco.CommandPort::invoke(policy, "permission", Json::null()) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("workspace_write"))
    _ => fail("expected /permission status to succeed")
  }
  // Populate one session approval, see it in status, then reset it.
  ignore(policy.before_tool(test_call_cmd("bash", "bun install")))
  match
    @posoco.CommandPort::invoke(
      policy,
      "permission",
      Json::object(Map::from_array([("action", Json::string("status"))])),
    ) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("bash:bun"))
    _ => fail("expected /permission status to succeed")
  }
  match
    @posoco.CommandPort::invoke(
      policy,
      "permission",
      Json::object(Map::from_array([("action", Json::string("reset"))])),
    ) {
    @posoco.CommandOutcome::Success(..) => ()
    _ => fail("expected /permission reset to succeed")
  }
  // After reset the `bun` scope is forgotten: the same call asks again.
  ignore(policy.before_tool(test_call_cmd("bash", "bun install")))
  assert_eq(source.asked, 2)
  // Mode switch via the declared param, a bare string, and `_positional`.
  match
    @posoco.CommandPort::invoke(
      policy,
      "permission",
      Json::object(Map::from_array([("action", Json::string("yolo"))])),
    ) {
    @posoco.CommandOutcome::Success(feedback~, ..) =>
      assert_true(feedback.contains("yolo"))
    _ => fail("expected /permission yolo to succeed")
  }
  // Yolo now pre-approves without touching the source.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "rm -rf x"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 2)
  match
    @posoco.CommandPort::invoke(
      policy,
      "permission",
      Json::string("interactive"),
    ) {
    @posoco.CommandOutcome::Success(..) => ()
    _ => fail("expected bare-string mode switch to succeed")
  }
  match
    @posoco.CommandPort::invoke(
      policy,
      "permission",
      Json::object(Map::from_array([("_positional", Json::string("readonly"))])),
    ) {
    @posoco.CommandOutcome::Success(..) => ()
    _ => fail("expected _positional mode switch to succeed")
  }
  // ReadOnly now rejects mutating bash without asking the source (`ls`
  // would take the read-only fast path).
  assert_true(
    policy.before_tool(test_call_cmd("bash", "rm -rf x"))
    is @posoco.ToolDecision::Reject(_),
  )
  assert_eq(source.asked, 2)
  // Unknown action fails; unknown command id raises NotFound.
  match
    @posoco.CommandPort::invoke(
      policy,
      "permission",
      Json::object(Map::from_array([("action", Json::string("bogus"))])),
    ) {
    @posoco.CommandOutcome::Failure(reason~) =>
      assert_true(reason.contains("bogus"))
    _ => fail("expected /permission bogus to fail")
  }
  try @posoco.CommandPort::invoke(policy, "nope", Json::null()) catch {
    @posoco.CommandError::NotFound(id) => assert_eq(id, "nope")
    other => fail("expected NotFound, got \{other}")
  } noraise {
    _ => fail("expected NotFound for unknown command id")
  }
}

// ──────────────────────────────────────────────────────────────────────────
// Exemption reports (`ToolExemptions` protocol event)
// ──────────────────────────────────────────────────────────────────────────

///|
/// Mint the owner-bound capability the policy subscribes through, as the
/// host assembly does.
fn permission_capability(system : @posoco.EventSystem) -> @posoco.Events {
  match system.publisher(owner="posoco_ext_permission") {
    Ok(events) => events
    Err(_) => abort("minting the posoco_ext_permission capability failed")
  }
}

///|
/// Publish one exemption report on behalf of `owner`, the way a reporting
/// extension does — through a capability minted for that extension id.
fn report_exemptions(
  system : @posoco.EventSystem,
  owner : String,
  tools : Array[String],
) -> Unit {
  let reporter = match system.publisher(owner~) {
    Ok(events) => events
    Err(_) => abort("minting the \{owner} capability failed")
  }
  ignore(reporter.publish(@kit_events.ToolExemptions({ tools, })))
}

///|
async test "reported tools bypass the gate in every mode" {
  let system = @posoco.EventSystem()
  // Wire the gate BEFORE the reporting extension publishes — delivery is
  // fire-and-forget, a report with no subscriber is dropped.
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
    events=Some(permission_capability(system)),
  )
  // Unknown tool, not yet reported: rejected in ReadOnly.
  assert_true(
    policy.before_tool(test_call("enter_plan_mode"))
    is @posoco.ToolDecision::Reject(_),
  )
  report_exemptions(system, "posoco_ext_plan", [
    "enter_plan_mode", "exit_plan_mode",
  ])
  // Reported: bypasses the gate even in ReadOnly...
  assert_true(
    policy.before_tool(test_call("enter_plan_mode"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    policy.before_tool(test_call("exit_plan_mode"))
    is @posoco.ToolDecision::Approve(_),
  )
  // ...while other unknown tools stay gated.
  assert_true(
    policy.before_tool(test_call("deploy")) is @posoco.ToolDecision::Reject(_),
  )
}

///|
async test "exempted tools never consult the approval source" {
  let source = ScriptedApproval::{ decision: AllowOnce, asked: 0, }
  let system = @posoco.EventSystem()
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
    events=Some(permission_capability(system)),
  )
  report_exemptions(system, "posoco_ext_plan", ["exit_plan_mode"])
  assert_true(
    policy.before_tool(test_call("exit_plan_mode"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  // Status surfaces the exemption set for code review.
  match @posoco.CommandPort::invoke(policy, "permission", Json::null()) {
    @posoco.CommandOutcome::Success(feedback~, structured~, ..) => {
      assert_true(feedback.contains("exit_plan_mode"))
      let exempted : Array[Json] = match structured {
        Some(Object(fields)) =>
          match fields.get("exempted_tools") {
            Some(Array(entries)) => entries
            _ => []
          }
        _ => []
      }
      assert_true(
        exempted.contains(Json::string("posoco_ext_plan:exit_plan_mode")),
      )
    }
    _ => fail("expected /permission status to succeed")
  }
}

///|
async test "unrelated protocol events are ignored" {
  let system = @posoco.EventSystem()
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
    events=Some(permission_capability(system)),
  )
  // Another extension's status fact is not an exemption report.
  let other = match system.publisher(owner="posoco_ext_llm") {
    Ok(events) => events
    Err(_) => abort("minting the posoco_ext_llm capability failed")
  }
  ignore(
    other.publish(
      @kit_events.StatusChanged(
        @kit_events.Update(segment="cache", value="91%"),
      ),
    ),
  )
  assert_true(
    policy.before_tool(test_call("anything")) is @posoco.ToolDecision::Reject(_),
  )
}

// ──────────────────────────────────────────────────────────────────────
// gateway calls (`tool_execute` classifies by the inner tool)
// ──────────────────────────────────────────────────────────────────────

///|
/// A gateway call: `tool_execute` with `tool` + nested `arguments`.
fn test_call_lazy(tool : String, args : Map[String, Json]) -> @posoco.ToolCall {
  @posoco.ToolCall::{
    call_id: @posoco.CallId::unchecked("call-1"),
    name: @posoco.ToolName::unchecked("tool_execute"),
    arguments: Json::object(
      Map::from_array([
        ("tool", Json::string(tool)),
        ("arguments", Json::object(args)),
      ]),
    ),
  }
}

///|
/// A bare `tool_list` browse call.
fn test_call_list() -> @posoco.ToolCall {
  @posoco.ToolCall::{
    call_id: @posoco.CallId::unchecked("call-1"),
    name: @posoco.ToolName::unchecked("tool_list"),
    arguments: Json::object(Map::from_array([])),
  }
}

///|
async test "read-only mode classifies meta tools and the real child call" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  // Meta tools have no side effects of their own and never prompt: the real
  // tool arrives as its own child call and is judged there, by its own name.
  assert_true(
    policy.before_tool(test_call_lazy("webfetch", Map::from_array([])))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    policy.before_tool(test_call_list()) is @posoco.ToolDecision::Approve(_),
  )
  // A child call rides the read class under its own name.
  assert_true(
    policy.before_tool(test_call_lazy("webfetch", Map::from_array([])))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    policy.before_tool(test_call("read")) is @posoco.ToolDecision::Approve(_),
  )
  // Unknown/blocked tools stay rejected, named by their own name.
  match policy.before_tool(test_call("memory_search")) {
    @posoco.ToolDecision::Reject(reason~) =>
      assert_true(reason.contains("memory_search"))
    _ => fail("expected rejection naming the tool")
  }
}

///|
async test "interactive gating scopes consent to the executed tool" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  // The gateway call itself is not a side effect: no prompt for the envelope.
  assert_true(
    policy.before_tool(test_call_lazy("memory_search", Map::from_array([])))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  // The child call is the one that asks, under the real tool name.
  match policy.before_tool(test_call("memory_search")) {
    @posoco.ToolDecision::ApproveAfterConsent(call~, ..) =>
      assert_eq(call.name.to_string(), "memory_search")
    _ => fail("expected ApproveAfterConsent for the child call")
  }
  assert_eq(source.asked, 1)
  // A different tool does not inherit the approval.
  match policy.before_tool(test_call("obsidian_search")) {
    @posoco.ToolDecision::ApproveAfterConsent(..) => ()
    _ => fail("expected a fresh ask for a different tool")
  }
  assert_eq(source.asked, 2)
  // Same tool: session cache hit, no re-ask.
  assert_true(
    policy.before_tool(test_call("memory_search"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 2)
}

///|
async test "gateway meta tools skip the gate" {
  // Catalog browsing is inspection: pre-approved even in read-only mode.
  let ro = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(ReadOnly)
  assert_true(
    ro.before_tool(test_call_list()) is @posoco.ToolDecision::Approve(_),
  )
  // Interactive never asks for the meta surface either.
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    policy.before_tool(test_call_list()) is @posoco.ToolDecision::Approve(_),
  )
  // Missing `tool`: no inner identity, nothing can execute — the meta name
  // is exempt and the gateway raises the argument error instead.
  let malformed : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("call-2"),
    name: @posoco.ToolName::unchecked("tool_execute"),
    arguments: Json::object(Map::from_array([])),
  }
  assert_true(policy.before_tool(malformed) is @posoco.ToolDecision::Approve(_))
  assert_eq(source.asked, 0)
}

// ──────────────────────────────────────────────────────────────────────────
// mbtx escalated (intercepted before the exemption, never remembered)
// ──────────────────────────────────────────────────────────────────────────

///|
async test "mbtx escalated requires per-call consent" {
  let source = ScriptedApproval::{ decision: AllowOnce, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  match policy.before_tool(test_call_mbtx()) {
    @posoco.ToolDecision::ApproveAfterConsent(call~, consent_scope~) => {
      assert_eq(call.name.to_string(), "mbtx")
      assert_eq(consent_scope, "mbtx:escalated")
    }
    _ => fail("expected ApproveAfterConsent for escalated mbtx")
  }
  assert_eq(source.asked, 1)
}

///|
async test "mbtx escalated approvals are never remembered" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // Two identical escalated calls, different ids: the second asks again —
  // AllowSession must not create session memory for an unsandboxed run.
  assert_true(
    policy.before_tool(test_call_mbtx(call_id="call-a"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
  assert_true(
    policy.before_tool(test_call_mbtx(call_id="call-b"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 2)
  assert_false(policy.session_approved.contains("mbtx"))
}

///|
async test "allow-always for escalated mbtx stays per-call" {
  let source = ScriptedApproval::{ decision: AllowAlways, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // Even AllowAlways is demoted to per-call: every escalated run asks.
  for i in 0..<3 {
    assert_true(
      policy.before_tool(test_call_mbtx(call_id="call-\{i}"))
      is @posoco.ToolDecision::ApproveAfterConsent(_),
    )
    assert_eq(source.asked, i + 1)
  }
  assert_false(policy.session_approved.contains("mbtx"))
}

///|
async test "allow-tool-session for escalated mbtx stays per-call" {
  let source = ScriptedApproval::{ decision: AllowToolSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  // Even AllowToolSession is demoted to per-call: an escalated run drops
  // the sandbox, so no standing grant may be recorded from it.
  for i in 0..<3 {
    assert_true(
      policy.before_tool(test_call_mbtx(call_id="call-\{i}"))
      is @posoco.ToolDecision::ApproveAfterConsent(_),
    )
    assert_eq(source.asked, i + 1)
  }
  assert_false(policy.session_approved.contains("mbtx"))
}

///|
async test "mbtx escalated deny surfaces the reason" {
  let source = ScriptedApproval::{
    decision: Deny(reason="not today"),
    asked: 0,
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  match policy.before_tool(test_call_mbtx()) {
    @posoco.ToolDecision::Reject(reason~) => {
      assert_true(reason.contains("escalated"))
      assert_true(reason.contains("not today"))
    }
    _ => fail("expected escalated mbtx to be rejected")
  }
  assert_eq(source.asked, 1)
}

///|
async test "mbtx escalated without an approval channel is rejected" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
  )
  match policy.before_tool(test_call_mbtx()) {
    @posoco.ToolDecision::Reject(reason~) =>
      assert_true(reason.contains("approval channel"))
    _ => fail("expected escalated mbtx to be rejected without a channel")
  }
}

///|
async test "yolo pre-approves escalated mbtx without asking" {
  let source = ScriptedApproval::{
    decision: Deny(reason="should not be asked"),
    asked: 0,
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Yolo,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    policy.before_tool(test_call_mbtx()) is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
}

///|
async test "mbtx without the escalated flag rides the normal classify path" {
  let source = ScriptedApproval::{
    decision: Deny(reason="should not be asked"),
    asked: 0,
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
    approval=Some(source as &ApprovalSource),
  )
  // No flag: the standard unknown-tool rejection — the approval channel is
  // never consulted.
  match policy.before_tool(test_call_mbtx(escalated=false)) {
    @posoco.ToolDecision::Reject(reason~) =>
      assert_true(reason.contains("read-only mode rejected tool 'mbtx'"))
    _ => fail("expected the unchanged unknown-tool rejection")
  }
  assert_eq(source.asked, 0)
  // An explicit `"escalated": false` takes the same path.
  let explicit_false : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("call-1"),
    name: @posoco.ToolName::unchecked("mbtx"),
    arguments: Json::object(
      Map::from_array([
        ("source", Json::string("fn main { println(\"hi\") }")),
        ("escalated", Json::boolean(false)),
      ]),
    ),
  }
  match policy.before_tool(explicit_false) {
    @posoco.ToolDecision::Reject(reason~) =>
      assert_true(reason.contains("read-only mode rejected tool 'mbtx'"))
    _ => fail("expected the unchanged unknown-tool rejection")
  }
  assert_eq(source.asked, 0)
}

///|
async test "escalated mbtx is intercepted before its exemption" {
  let source = ScriptedApproval::{ decision: AllowOnce, asked: 0, }
  let system = @posoco.EventSystem()
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
    events=Some(permission_capability(system)),
  )
  // mbtx self-reports its sandboxed face as exempt at construction time.
  report_exemptions(system, "posoco_ext_mbtx", ["mbtx"])
  // Sandboxed face: the exemption approves without asking.
  assert_true(
    policy.before_tool(test_call_mbtx(escalated=false))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  // Escalated face: the exemption must NOT swallow it — the gate asks.
  match policy.before_tool(test_call_mbtx()) {
    @posoco.ToolDecision::ApproveAfterConsent(call~, consent_scope~) => {
      ignore(call)
      assert_eq(consent_scope, "mbtx:escalated")
    }
    _ => fail("expected consent despite the exemption")
  }
  assert_eq(source.asked, 1)
}

///|
async test "read-only mode asks for escalated mbtx instead of auto-rejecting" {
  let source = ScriptedApproval::{
    decision: Deny(reason="not in read-only"),
    asked: 0,
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
    approval=Some(source as &ApprovalSource),
  )
  // Escalated is explicit user-consented sandbox removal: ReadOnly asks the
  // user rather than refusing outright, unlike every other mutating tool.
  match policy.before_tool(test_call_mbtx()) {
    @posoco.ToolDecision::Reject(reason~) =>
      assert_true(reason.contains("not in read-only"))
    _ => fail("expected the deny to surface")
  }
  assert_eq(source.asked, 1)
}

// ──────────────────────────────────────────────────────────────────────────
// Optional DecisionPort semantic risk tightening
// ──────────────────────────────────────────────────────────────────────────

///|
struct RecordingApproval {
  decision : @posoco-ext-permission.ApprovalDecision
  mut asked : Int32
  categories : Array[String]
}

///|
impl ApprovalSource for RecordingApproval with fn ask(self, request) {
  self.asked = self.asked + 1
  self.categories.push(request.category)
  self.decision
}

///|
fn semantic_risk_result(
  mutates : Double,
  external : Double,
  destructive : Double,
) -> @posoco.DecisionResult {
  {
    answers: [
      @posoco.DecisionAnswer::BooleanAnswer(
        id="permission.mutates_state",
        probability_true=mutates,
      ),
      @posoco.DecisionAnswer::BooleanAnswer(
        id="permission.sends_data_external",
        probability_true=external,
      ),
      @posoco.DecisionAnswer::BooleanAnswer(
        id="permission.destructive",
        probability_true=destructive,
      ),
    ],
    model: None,
    usage: None,
  }
}

///|
fn compose_permission_decision(
  policy : @posoco-ext-permission.PermissionPolicy,
  decision : @tk.ScriptedDecisionPort,
) -> Unit raise @posoco.CompositionError {
  let model = @tk.ScriptedModel([])
  let ui = @posoco.NoopUiPort()
  (policy as &@posoco.Lifecycle).on_compose(
    @tk.tk_view(
      requires=[@posoco.Capability::Decision],
      model~,
      decision=Some(decision),
      ui~,
    ),
  )
}

///|
async test "semantic risk can tighten an interactive read into per-call consent" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Return(semantic_risk_result(0.9, 0.1, 0.1)),
  ])
  compose_permission_decision(policy, decision)
  match policy.before_tool(test_call("read")) {
    @posoco.ToolDecision::ApproveAfterConsent(consent_scope~, ..) =>
      assert_true(consent_scope.contains("read:"))
    other => fail("expected semantic risk to require consent, got \{other}")
  }
  assert_eq(source.asked, 1)
  assert_eq(source.categories, ["semantic-risk"])
  assert_eq(decision.call_count(), 1)
}

///|
async test "semantic risk rejects a read in readonly mode" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    ReadOnly,
  )
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Return(semantic_risk_result(0.1, 0.8, 0.1)),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call("read")) is @posoco.ToolDecision::Reject(_),
  )
  assert_eq(decision.call_count(), 1)
}

///|
async test "low semantic risk preserves deterministic preapproval" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
  )
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Return(semantic_risk_result(0.1, 0.2, 0.1)),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call("grep")) is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(decision.call_count(), 1)
}

///|
async test "decision failure preserves deterministic preapproval" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
  )
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Fail(
      @posoco.DecisionError::Transport("semantic backend unavailable"),
    ),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call("read")) is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(decision.call_count(), 1)
}

///|
async test "decision port never relaxes an existing gated write" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  let decision = @tk.ScriptedDecisionPort([])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call("write"))
    is @posoco.ToolDecision::ApproveAfterConsent(..),
  )
  assert_eq(source.asked, 1)
  assert_eq(source.categories, ["write"])
  assert_eq(decision.call_count(), 0)
}

///|
async test "yolo preapproval does not consult decision port" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(Yolo)
  let decision = @tk.ScriptedDecisionPort([])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call("read")) is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(decision.call_count(), 0)
}

// ──────────────────────────────────────────────────────────────────────────
// Auto mode (DecisionPort as the sole authority)
// ──────────────────────────────────────────────────────────────────────────

///|
/// Four-question judge result: the grant answer plus the three risk
/// dimensions, in the ids `auto_gate` requests.
fn auto_judge_result(
  grant : Double,
  mutates : Double,
  external : Double,
  destructive : Double,
) -> @posoco.DecisionResult {
  {
    answers: [
      @posoco.DecisionAnswer::BooleanAnswer(
        id="permission.auto_approve",
        probability_true=grant,
      ),
      @posoco.DecisionAnswer::BooleanAnswer(
        id="permission.mutates_state",
        probability_true=mutates,
      ),
      @posoco.DecisionAnswer::BooleanAnswer(
        id="permission.sends_data_external",
        probability_true=external,
      ),
      @posoco.DecisionAnswer::BooleanAnswer(
        id="permission.destructive",
        probability_true=destructive,
      ),
    ],
    model: None,
    usage: None,
  }
}

///|
async test "auto mode approves on a high grant probability without asking the source" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Auto,
    approval=Some(source as &ApprovalSource),
  )
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Return(auto_judge_result(0.9, 0.1, 0.1, 0.1)),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call("write")) is @posoco.ToolDecision::Approve(_),
  )
  // The judge, not the approval source, decided.
  assert_eq(source.asked, 0)
  assert_eq(decision.call_count(), 1)
  // One request carries the grant question plus the three risk dimensions.
  let requests = decision.received_requests()
  assert_eq(requests[0].questions.length(), 4)
}

///|
async test "auto mode rejects a low grant probability, citing it" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(Auto)
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Return(auto_judge_result(0.2, 0.1, 0.1, 0.1)),
  ])
  compose_permission_decision(policy, decision)
  match policy.before_tool(test_call_cmd("bash", "npm run build")) {
    @posoco.ToolDecision::Reject(reason~) => assert_true(reason.contains("0.2"))
    other => fail("expected a judge decline, got \{other}")
  }
}

///|
async test "auto mode risk veto overrides a high grant probability" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(Auto)
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Return(auto_judge_result(0.95, 0.1, 0.1, 0.9)),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call_cmd("bash", "rm -rf x"))
    is @posoco.ToolDecision::Reject(_),
  )
}

///|
async test "auto mode fails closed when the judge errors" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(Auto)
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Fail(
      @posoco.DecisionError::Transport("semantic backend unavailable"),
    ),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call("write")) is @posoco.ToolDecision::Reject(_),
  )
}

///|
async test "auto mode fails closed without a composed DecisionPort" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Auto,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    policy.before_tool(test_call("write")) is @posoco.ToolDecision::Reject(_),
  )
  // No source fallback: the approval source is never consulted.
  assert_eq(source.asked, 0)
}

///|
async test "auto mode judges escalated mbtx instead of asking the source" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Auto,
    approval=Some(source as &ApprovalSource),
  )
  let decision = @tk.ScriptedDecisionPort([
    @tk.ScriptedDecisionStep::Return(auto_judge_result(0.9, 0.1, 0.1, 0.1)),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call_mbtx()) is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  // The judged state carries the escalation flag for the judge to see.
  let requests = decision.received_requests()
  match requests[0].state {
    Object(fields) =>
      assert_true(
        fields.get("arguments") is Some(Object(args)) &&
        args.get("escalated") is Some(True),
      )
    _ => fail("expected object state")
  }
}

///|
async test "auto mode judges a risky read through the grant question" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(Auto)
  let decision = @tk.ScriptedDecisionPort([
    // Risk probe on the statically pre-approved read...
    @tk.ScriptedDecisionStep::Return(semantic_risk_result(0.9, 0.1, 0.1)),
    // ...then the judge decides the grant.
    @tk.ScriptedDecisionStep::Return(auto_judge_result(0.9, 0.1, 0.1, 0.1)),
  ])
  compose_permission_decision(policy, decision)
  assert_true(
    policy.before_tool(test_call("read")) is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(decision.call_count(), 2)
}

///|
async test "explicit session approval outranks the auto judge" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  let decision = @tk.ScriptedDecisionPort([])
  compose_permission_decision(policy, decision)
  // Interactive records an explicit user approval for `write`.
  assert_true(
    policy.before_tool(test_call("write"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  match
    @posoco.CommandPort::invoke(policy, "permission", Json::string("auto")) {
    @posoco.CommandOutcome::Success(..) => ()
    _ => fail("expected /permission auto to succeed")
  }
  // The recorded consent short-circuits before the judge is consulted.
  assert_true(
    policy.before_tool(test_call("write"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(decision.call_count(), 0)
}

///|
async test "/permission auto without a DecisionPort fails and keeps the mode" {
  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  match
    @posoco.CommandPort::invoke(policy, "permission", Json::string("auto")) {
    @posoco.CommandOutcome::Failure(reason~) =>
      assert_true(reason.contains("DecisionPort"))
    _ => fail("expected /permission auto to fail without a DecisionPort")
  }
  assert_true(policy.mode is Interactive)
}

///|
async test "auto policy without a decision port fails composition" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(Auto)
  let model = @tk.ScriptedModel([])
  let ui = @posoco.NoopUiPort()
  try
    (policy as &@posoco.Lifecycle).on_compose(
      @tk.tk_view(requires=[], model~, ui~),
    )
  catch {
    @posoco.CompositionError::ExtensionComposeFailed(manifest_id~, detail~) => {
      assert_eq(manifest_id, "posoco_ext_permission")
      assert_true(detail.contains("DecisionPort"))
    }
    other => fail("expected ExtensionComposeFailed, got \{other}")
  } noraise {
    _ => fail("expected composition to fail for Auto without a DecisionPort")
  }
}

///|
async test "auto mode injects a standing reminder; leaving auto removes it" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(Auto)
  let r1 = policy.before_model([user_message("hello")])
  assert_eq(r1.length(), 2)
  assert_true(
    user_text(r1[1]) is Some(text) &&
    text.has_prefix("<posoco-context type=\"permission.mode\"") &&
    text.contains("auto"),
  )
  match user_text(r1[1]) {
    Some(text) => {
      assert_true(text.contains("judged per call"))
      assert_true(text.contains("decline is steering"))
    }
    None => fail("expected auto reminder")
  }
  policy.mode = Yolo
  let r2 = policy.before_model(r1)
  assert_eq(r2.length(), 1)
  policy.mode = Auto
  let r3 = policy.before_model(r2)
  assert_eq(r3.length(), 2)
}

// ──────────────────────────────────────────────────────────────────────────
// WorkspaceWrite with a workspace anchor
// ──────────────────────────────────────────────────────────────────────────

///|
async test "workspace write mode approves in-workspace writes without asking" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
    workspace=Some(@devkit.WorkspaceAnchor("/tmp/proj")),
  )
  // Absolute path inside the root.
  assert_true(
    policy.before_tool(test_call_path("write", "/tmp/proj/src/a.txt"))
    is @posoco.ToolDecision::Approve(_),
  )
  // Relative path resolves inside the root.
  assert_true(
    policy.before_tool(test_call_path("edit", "src/b.txt"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
}

///|
async test "workspace write mode still gates writes outside the workspace" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
    workspace=Some(@devkit.WorkspaceAnchor("/tmp/proj")),
  )
  // Absolute path outside the root.
  assert_true(
    policy.before_tool(test_call_path("write", "/etc/passwd"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  // `..` traversal escaping the root.
  assert_true(
    policy.before_tool(test_call_path("write", "../escape.txt"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  // Shell and unknown tools keep the historical gate.
  assert_true(
    policy.before_tool(test_call_cmd("bash", "npm run build"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 3)
  assert_eq(source.categories, ["write", "write", "shell"])
}

///|
async test "workspace write mode gates writes when no anchor is wired" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    policy.before_tool(test_call_path("write", "src/a.txt"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 1)
}

///|
async test "workspace write mode gates write calls without a usable path" {
  let source = RecordingApproval::{
    decision: AllowOnce,
    asked: 0,
    categories: [],
  }
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    WorkspaceWrite,
    approval=Some(source as &ApprovalSource),
    workspace=Some(@devkit.WorkspaceAnchor("/tmp/proj")),
  )
  // apply_patch arguments carry no "path" the policy can resolve.
  assert_true(
    policy.before_tool(test_call("apply_patch"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  // A non-string path is equally unprovable.
  let numeric : @posoco.ToolCall = {
    call_id: @posoco.CallId::unchecked("call-1"),
    name: @posoco.ToolName::unchecked("write"),
    arguments: Json::object(Map::from_array([("path", Json::number(1.0))])),
  }
  assert_true(
    policy.before_tool(numeric) is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  // A `..` escape from an interior directory lands outside the root.
  assert_true(
    policy.before_tool(test_call_path("write", "src/../../out.txt"))
    is @posoco.ToolDecision::ApproveAfterConsent(_),
  )
  assert_eq(source.asked, 3)
}
