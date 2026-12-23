///|
/// Default permission posture for coding-agent tools. `Yolo` pre-approves
/// everything — the approval source is never consulted. `Auto` delegates the
/// decision to the composed `DecisionPort` — the approval source is never
/// consulted either, but a missing DecisionPort is a hard error, not a
/// fallback.
#derive(Eq, Debug)
pub(all) enum PermissionMode {
  ReadOnly
  WorkspaceWrite
  Interactive
  /// Every non-preapproved call is judged by the composed `DecisionPort`:
  /// a grant probability above threshold approves, a probable risk dimension
  /// or a low grant probability rejects. There is no deterministic fallback:
  /// an Auto policy without a DecisionPort fails composition, and
  /// `/permission auto` without one refuses the switch.
  Auto
  Yolo
}

///|
pub extend PermissionMode with Eq::{not_equal, equal}

///|
pub extend PermissionMode with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// What the policy wants the host to approve. The host renders this however
/// it likes (modal, inline prompt, protocol reverse-request) and returns a
/// decision.
pub(all) struct ApprovalRequest {
  /// Tool name as it appears in the ToolCall.
  tool_name : String
  /// Stable call id, for correlation in the UI.
  call_id : String
  /// Policy classification: "read" | "write" | "shell" | "unknown" |
  /// "escalated" (mbtx running with its sandbox removed) | "semantic-risk"
  /// (DecisionPort tightened an otherwise deterministic pre-approval).
  category : String
  /// Truncated argument preview, for the user to see what will run. The
  /// policy truncates to a bounded length so secrets/large payloads do not
  /// flood the prompt.
  arguments_preview : String
  /// Full parsed arguments of the call. Rich decision UIs and protocol
  /// bridges (e.g. ACP's `session/request_permission` `raw_input`) need the
  /// complete payload, not the preview.
  arguments : Json
  /// Approval-scope cache keys this call would be remembered under (see
  /// `cache_keys`). Decision UIs label the session option with the scope
  /// actually being granted; empty means the call is never cached.
  scopes : Array[String]
}

///|
/// Allow decisions surface to the agent as `ApproveAfterConsent` — explicit
/// user consent — so in the pump's hook lattice they outrank another gate's
/// `Reject` (plan mode cannot veto a call the user just allowed). Policy
/// pre-approvals (read class, Yolo mode) stay plain `Approve` and do NOT
/// count as consent.
///
/// Caching rules: `AllowSession`/`AllowAlways` remember an approval for the
/// rest of this agent's lifetime — **per tool name** for write-class and
/// unknown tools (approving `edit` once approves every later `edit`), and
/// **per command-segment scope** for shell tools: the command is split on
/// `&` `|` `;` newlines, a leading `rtk` is stripped (transparent wrapper),
/// each segment scopes to its first word (a non-transparent leading shim
/// like `sudo` refines to shim + next word, e.g. `bash:sudo rm`), and the
/// call is remembered only with *all* its segment scopes — approving
/// `moon check` never greenlights `git push` or a compound `... && rm`.
/// A shell call without a parseable `cmd` string is never remembered.
/// `AllowAlways` is session-scoped (no on-disk persistence).
/// `AllowToolSession` remembers the bare tool name instead: every later call
/// of that tool — any shell command included — runs without asking for the
/// rest of this agent's lifetime.
pub(all) enum ApprovalDecision {
  /// Approve this one call only; do not cache.
  AllowOnce
  /// Approve and remember for the rest of this agent's lifetime (per the
  /// caching rules above).
  AllowSession
  /// Approve and remember; v0 equivalent to AllowSession (no persistence).
  AllowAlways
  /// Approve and remember the whole tool for the rest of this agent's
  /// lifetime. Intended for shell asks where the per-command scope is too
  /// narrow for the user's trust; decision UIs offer it only when they can
  /// name the tool being trusted.
  AllowToolSession
  /// Reject the call. With posoco's non-terminal hook rejection the denial
  /// is steering: the call is skipped, the reason returns to the model as a
  /// `NotExecuted(RejectedByHook)` tool result, and the turn continues —
  /// the model sees the denial and can explain, ask, or pick another tool
  /// (mainstream coding-agent semantics).
  Deny(reason~ : String)
}

///|
/// Host-implemented approval source. `ask` is `async` because
/// `Hook::before_tool` is `async`; a host that needs UI interaction (e.g.
/// the js host blocking on `UiPort::request` via `.wait()`) can suspend
/// inside `ask`. A host that decides synchronously implements `ask` as a
/// plain `fn` — a sync `fn` satisfies an `async` trait slot under MoonBit's
/// colorless-coroutine model.
pub(open) trait ApprovalSource {
  async fn ask(Self, request : ApprovalRequest) -> ApprovalDecision
}

// ──────────────────────────────────────────────────────────────────────────
// PermissionPolicy
// ──────────────────────────────────────────────────────────────────────────

///|
/// Classifies well-known coding tools and gates them through the approval
/// source. Construct once per agent; the same struct is the `PipelineHook`,
/// `CommandPort`, and `Extension`.
pub(all) struct PermissionPolicy {
  /// Active mode; mutable so `/permission <mode>` can switch at runtime.
  mut mode : PermissionMode
  /// None ⇒ behave as pure-mode (no approval prompt; ReadOnly rejects,
  /// WorkspaceWrite/Interactive would need a source). A None source on a
  /// non-ReadOnly mode treats every non-read tool as denied. Auto never
  /// consults the source; it needs a DecisionPort instead.
  approval : &ApprovalSource?
  /// Workspace anchor for the `WorkspaceWrite` contract: write-class calls
  /// whose lexically-resolved `path` stays inside the anchor root run
  /// without a prompt. None keeps every write behind the gate (hosts that
  /// do not wire a workspace keep the historical behavior).
  workspace : @devkit.WorkspaceAnchor?
  /// The event capability the policy subscribed to at construction, kept
  /// so it can publish its own status-bar segment. The host mints it with
  /// `EventSystem::publisher(owner="posoco_ext_permission")`. None ⇒ no
  /// exemption reports are received and status publication is a silent
  /// no-op.
  priv events : @posoco.Events?
  /// Approvals remembered this agent lifetime, keyed by approval scope: the
  /// bare tool name for write/unknown tools, `"<tool>:<segment-scope>"` per
  /// shell command segment (e.g. `bash:ls`, `bash:moon` — a leading `rtk`
  /// is stripped; see `shell_scopes`). Approving `ls` must not approve
  /// `rm`.
  mut session_approved : Set[String]
  /// Tools reported exempt by composed extensions (the `ToolExemptions`
  /// protocol event), keyed by tool name and remembering the reporting
  /// extension's id — exemptions self-identify as `source:name` so status
  /// and code review can see who vouched for what. They skip this gate
  /// entirely — trust channel, guaranteed by code review, not runtime
  /// checks.
  mut exempted : Map[String, String]
  read_tools : Array[String]
  write_tools : Array[String]
  shell_tools : Array[String]
  /// Host-registered per-tool categories for extension tools that are not in
  /// the built-in arrays. Validated on registration so a tool can never be
  /// reclassified away from a built-in class (e.g. `bash` into `read`).
  mut tool_categories : Map[String, String]
  /// Argument-aware classifiers for consolidated tools whose category depends
  /// on `action` (or another argument field) rather than the tool name alone.
  mut tool_classifiers : Map[String, (Json) -> String]
  /// Optional semantic judgement capability. Outside Auto mode it may only
  /// tighten an existing deterministic pre-approval; it never grants
  /// authority. In Auto mode it is the sole approval authority for
  /// non-preapproved calls — its absence there is a hard error, never a
  /// fallback.
  priv mut decision : &@posoco.DecisionPort?
}

///|
/// Construct a policy. `approval` is optional so a host can run ReadOnly
/// without wiring up a UI; non-ReadOnly modes without a source deny every
/// non-read tool (Auto needs a DecisionPort instead and errors at
/// composition without one). `workspace` opts into the `WorkspaceWrite`
/// contract: write-class calls anchored inside the root are pre-approved.
/// `events`, when given, subscribes the policy to the session event channel
/// so peer extensions can report tools that bypass this gate (the
/// `ToolExemptions` protocol event) and publishes the active mode as the
/// `permission` status-bar segment. The host mints the capability with
/// `EventSystem::publisher(owner="posoco_ext_permission")`; wire it before
/// the extensions that report to this gate — delivery is fire-and-forget,
/// a report with no subscriber is dropped.
pub fn PermissionPolicy::PermissionPolicy(
  mode : PermissionMode,
  approval~ : &ApprovalSource? = None,
  events~ : @posoco.Events? = None,
  workspace~ : @devkit.WorkspaceAnchor? = None,
) -> PermissionPolicy {
  let policy : PermissionPolicy = {
    mode,
    approval,
    workspace,
    events,
    session_approved: Set([]),
    exempted: Map::from_array([]),
    // ask_question rides the read class: it talks to the user and touches
    // nothing else — asking permission to ask a question is an extra
    // approval dialog before the actual question dialog. Skill activation
    // and resource reads only load instructions into context, so they ride
    // the read class too (these are the skills extension's default tool
    // names; a host that renames them must classify its own names).
    read_tools: [
      "read", "webfetch", "grep", "glob", "ask_question", "ask_question_child", "report_progress",
      "submit_work_report", "activate_skill", "read_skill_resource", "skill_search",
    ],
    write_tools: ["write", "edit", "apply_patch"],
    shell_tools: ["bash", "shell", "sh", "zsh", "cmd", "powershell"],
    tool_categories: Map::from_array([]),
    tool_classifiers: Map::from_array([]),
    decision: None,
  }
  // Subscribe at construction: peers publish their exemption reports before
  // composition (the channel keeps no history), so a listener added later
  // would miss them.
  match events {
    Some(events) =>
      match
        events.subscribe(fn(envelope) { policy.record_exemptions(envelope) }) {
        Ok(_) => ()
        // Closed channel: the session is shutting down, so there is nobody
        // left to exempt anything for.
        Err(_) => ()
      }
    None => ()
  }
  policy
}

///|
pub fn PermissionPolicy::mode(self : PermissionPolicy) -> PermissionMode {
  self.mode
}

///|
/// Standing reminder for behavior-changing modes: `Some` for ReadOnly and
/// Auto. ReadOnly refuses mutation outright; Auto routes each non-read call
/// through the DecisionPort judge, so the model must know an operation may
/// be declined without a human in the loop. The approval-routing modes
/// (WorkspaceWrite/Interactive/Yolo) change only who approves and stay
/// silent, with deny feedback as the steering signal (rationale:
/// docs/permission-injection-research.md). The text is wrapped in a
/// `<permission-context>` envelope so `before_model` can locate, replace, or
/// remove it in the transcript.
fn PermissionPolicy::mode_reminder_text(self : PermissionPolicy) -> String? {
  match self.mode {
    ReadOnly =>
      Some(
        @devkit.posoco_envelope(
          kind="permission.mode",
          trust=true,
          content="Mode: read-only. Reads and provably read-only shell are pre-approved. File mutation, other shell execution, and unknown tools are rejected; do not attempt them.",
        ),
      )
    Auto =>
      Some(
        @devkit.posoco_envelope(
          kind="permission.mode",
          trust=true,
          content="Mode: auto. Reads are pre-approved; every other operation is judged per call by a semantic gate and may be declined without asking the user. Prefer safe task-scoped operations; a decline is steering, not an error to retry blindly.",
        ),
      )
    WorkspaceWrite | Interactive | Yolo => None
  }
}

///|
fn is_declared_category(category : String) -> Bool {
  category == "read" || category == "write" || category == "shell"
}

///|
fn PermissionPolicy::builtin_category(
  self : PermissionPolicy,
  name : String,
) -> String? {
  if self.read_tools.contains(name) {
    Some("read")
  } else if self.write_tools.contains(name) {
    Some("write")
  } else if self.shell_tools.contains(name) {
    Some("shell")
  } else {
    None
  }
}

///|
/// Register a static permission category (`"read"`, `"write"`, or `"shell"`)
/// for a tool name. Policy-internal categories (`unknown`, `semantic-risk`,
/// `escalated`) and built-in conflicts are rejected. Re-registering the
/// identical category is idempotent.
pub fn PermissionPolicy::register_tool_category(
  self : PermissionPolicy,
  name : String,
  category : String,
) -> Result[Unit, String] {
  let name = name.trim().to_owned()
  let category = category.trim().to_owned()
  if name.is_empty() {
    return Err("permission category requires a non-empty tool name")
  }
  if !is_declared_category(category) {
    return Err(
      "invalid permission category '" +
      category +
      "' for '" +
      name +
      "' (expected read, write, or shell)",
    )
  }
  match self.builtin_category(name) {
    Some(builtin) if builtin != category =>
      return Err(
        "tool '" +
        name +
        "' already belongs to built-in class '" +
        builtin +
        "'",
      )
    _ => ()
  }
  if self.tool_classifiers.contains(name) {
    return Err("tool '" + name + "' already has a permission classifier")
  }
  match self.tool_categories.get(name) {
    Some(existing) if existing != category =>
      return Err(
        "conflicting permission category for '" +
        name +
        "': '" +
        existing +
        "' vs '" +
        category +
        "'",
      )
    _ => ()
  }
  self.tool_categories[name] = category
  Ok(())
}

///|
/// Register an argument-aware classifier for a consolidated tool. The
/// classifier must return `"read"`, `"write"`, or `"shell"`; any other return
/// value falls back to static classification (never silently pre-approving as
/// `read`). Built-in tool names and duplicate registrations are rejected.
pub fn PermissionPolicy::register_tool_classifier(
  self : PermissionPolicy,
  name : String,
  classify : (Json) -> String,
) -> Result[Unit, String] {
  let name = name.trim().to_owned()
  if name.is_empty() {
    return Err("permission classifier requires a non-empty tool name")
  }
  if self.builtin_category(name) is Some(_) {
    return Err(
      "cannot override built-in permission class of '" +
      name +
      "' with a classifier",
    )
  }
  if self.tool_classifiers.contains(name) || self.tool_categories.contains(name) {
    return Err("tool '" + name + "' already has a registered permission rule")
  }
  self.tool_classifiers[name] = classify
  Ok(())
}

///|
fn PermissionPolicy::classify_call(
  self : PermissionPolicy,
  call : @posoco.ToolCall,
) -> String {
  let name = call.name.to_string()
  match self.tool_classifiers.get(name) {
    Some(classify) => {
      let declared = classify(call.arguments).trim().to_owned()
      if is_declared_category(declared) {
        return declared
      }
    }
    None => ()
  }
  match self.tool_categories.get(name) {
    Some(category) => category
    None =>
      match self.builtin_category(name) {
        Some(category) => category
        None => "unknown"
      }
  }
}

///|
/// Truncate arguments to a bounded preview so the approval prompt stays
/// readable. Long payloads and secrets are clipped, not echoed in full.
fn preview_arguments(args : Json) -> String {
  let raw = args.stringify()
  if raw.length() <= 80 {
    raw
  } else {
    raw.exact_view(end=77).to_owned() + "..."
  }
}

///|
/// Shell shims whose first token is not the real command and which are not
/// transparent — they raise privileges (`sudo`, `doas`) or reshape the
/// executed command (`xargs`, `env`, …) — so they stay in the scope: it
/// refines to shim + next word, keeping `sudo rm` and `sudo ls` separate.
/// `rtk` is deliberately absent: it is a transparent project-local wrapper
/// and is stripped entirely by `segment_scope`.
let shell_shims : Array[String] = [
  "sudo", "doas", "env", "time", "nice", "nohup", "xargs", "watch",
]

///|
/// First one or two whitespace-delimited words of a single command segment —
/// the segment's approval scope. A leading `rtk` is stripped first: rtk is a
/// transparent project-local wrapper, so `moon check` shares the `moon`
/// scope with a bare `moon check` (models guided by AGENTS.md and hosts
/// wiring an rtk wrapper both produce rtk-prefixed commands; either spelling
/// should honor one approval). Other leading shims refine to shim + next
/// word. v0 does not skip shim flags: `sudo -u root ls` scopes to `sudo -u`
/// (coarse but safe-ish: different flag spellings simply ask again). An
/// empty segment — or a bare `rtk` — has no scope.
fn segment_scope(segment : StringView) -> String? {
  let words : Array[String] = []
  let current = StringBuilder()
  for c in segment {
    if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
      if current.to_string().length() > 0 {
        words.push(current.to_string())
        current.reset()
        // Three words cover `rtk <shim> <subcommand>`; the scope itself uses
        // at most two after the strip.
        if words.length() == 3 {
          break
        }
      }
    } else {
      current.write_char(c)
    }
  }
  if words.length() < 3 && current.to_string().length() > 0 {
    words.push(current.to_string())
  }
  let start = if words.length() > 0 && words[0] == "rtk" { 1 } else { 0 }
  if start == words.length() {
    None
  } else {
    let first = words[start]
    if start + 1 < words.length() && shell_shims.contains(first) {
      Some(first + " " + words[start + 1])
    } else {
      Some(first)
    }
  }
}

///|
/// All approval scopes of a shell command. The command is split into
/// compound/pipeline segments on `&`, `|`, `;`, and newlines (naive: a
/// separator inside quotes still splits, which only ever adds scopes and
/// therefore re-asks), and each segment contributes its scope. A command is
/// pre-approved only when *every* segment scope is remembered, so approving
/// `cd ok && ls` never greenlights `cd ok && rm -rf`.
fn shell_scopes(cmd : String) -> Array[String] {
  let scopes : Array[String] = []
  let segment = StringBuilder()
  fn flush() {
    match segment_scope(segment.to_string()[:]) {
      Some(scope) => if !scopes.contains(scope) { scopes.push(scope) }
      None => ()
    }
    segment.reset()
  }

  for c in cmd {
    if c == '&' || c == '|' || c == ';' || c == '\n' {
      flush()
    } else {
      segment.write_char(c)
    }
  }
  flush()
  scopes
}

///|
/// Cache keys under which an approval may be remembered; an empty array
/// means the call asks every time. Write and unknown tools scope to the
/// bare tool name — one "allow" covers that tool for the session. Shell
/// tools contribute one `"\<tool\>:\<scope\>"` key per command segment (see
/// `shell_scopes`); a shell call without a parseable `cmd` string yields no
/// keys and is never cached.
fn PermissionPolicy::cache_keys(
  _self : PermissionPolicy,
  call : @posoco.ToolCall,
  category : String,
) -> Array[String] {
  let name = call.name.to_string()
  if category == "semantic-risk" {
    // Semantic escalation is intentionally per-call. A probabilistic risk
    // assessment must never create a broad remembered grant.
    []
  } else if category == "shell" {
    match call.arguments {
      Object(obj) =>
        match obj.get("cmd") {
          Some(String(cmd)) =>
            shell_scopes(cmd).map(fn(scope) { "\{name}:\{scope}" })
          _ => []
        }
      _ => []
    }
  } else if category == "read" {
    []
  } else {
    [name]
  }
}

///|
/// Ask the approval source and apply its decision. Approvals surface as
/// `ApproveAfterConsent` — explicit user consent that outranks other
/// hooks' `Reject` in the pump's lattice. `async` because the source may
/// suspend on a UI confirm; classification itself is synchronous.
///
/// `call` is the kernel call and is what approvals return — the pump
/// executes it by its outer name. `effective` (see `effective_tool`) is
/// what the call will run, and drives the approval prompt, preview, and
/// session scope so deferred tools are approved per inner tool name.
async fn PermissionPolicy::gate(
  self : PermissionPolicy,
  call : @posoco.ToolCall,
  effective : @posoco.ToolCall,
  category : String,
) -> @posoco.ToolDecision {
  let name = effective.name.to_string()
  let keys = self.cache_keys(effective, category)
  // Session cache hit: every approval scope of this call was already
  // remembered this session. Keyless calls (shell without a parseable
  // `cmd`) never hit and always ask.
  let mut all_approved = keys.length() > 0
  for k in keys {
    if !self.session_approved.contains(k) {
      all_approved = false
      break
    }
  }
  // A tool-level grant remembers the bare tool name and covers every scope
  // of every later call of this tool.
  if !all_approved && self.session_approved.contains(name) {
    all_approved = true
  }
  if all_approved {
    return @posoco.ToolDecision::ApproveAfterConsent(
      call~,
      consent_scope=keys.join("&"),
    )
  }
  match self.approval {
    None =>
      @posoco.ToolDecision::Reject(
        reason="permission: no approval source configured for '" + name + "'",
      )
    Some(source) => {
      let request : ApprovalRequest = {
        tool_name: name,
        call_id: call.call_id.to_string(),
        category,
        arguments_preview: preview_arguments(effective.arguments),
        arguments: effective.arguments,
        scopes: keys,
      }
      match source.ask(request) {
        AllowOnce =>
          @posoco.ToolDecision::ApproveAfterConsent(
            call~,
            consent_scope=name + ":" + call.call_id.to_string(),
          )
        AllowSession | AllowAlways => {
          // Remember every approval scope of the call; keyless calls stay
          // per-call.
          for k in keys {
            self.session_approved.insert(k)
          }
          let scope = if keys.length() > 0 { keys.join("&") } else { name }
          @posoco.ToolDecision::ApproveAfterConsent(call~, consent_scope=scope)
        }
        AllowToolSession => {
          // One grant covers the whole tool for this agent's lifetime.
          self.session_approved.insert(name)
          @posoco.ToolDecision::ApproveAfterConsent(call~, consent_scope=name)
        }
        Deny(reason~) =>
          @posoco.ToolDecision::Reject(
            reason="permission: denied '" + name + "': " + reason,
          )
      }
    }
  }
}

///|
/// Provably read-only per this package's read-only classifier
/// (shell_readonly.mbt; conservative: unknown commands are NOT read-only).
fn shell_call_is_read_only(call : @posoco.ToolCall) -> Bool {
  match call.arguments {
    Object(fields) =>
      match fields.get("cmd") {
        Some(String(cmd)) => shell_command_is_read_only(cmd)
        _ => false
      }
    _ => false
  }
}

///|
fn mode_reminder_prefix() -> String {
  "<posoco-context type=\"permission.mode\""
}

///|
fn is_mode_reminder_text(text : String) -> Bool {
  text.has_prefix(mode_reminder_prefix()) ||
  text.has_prefix("<permission-context")
}

///|
fn mode_reminder_message(text : String) -> @kernel.Message {
  @kernel.Message::UserMessage(content=[@kernel.Content::Text(text)])
}

///|
fn find_mode_reminder(messages : Array[@kernel.Message]) -> Int32? {
  for i, msg in messages {
    match msg {
      @kernel.Message::UserMessage(content~) =>
        match content {
          [@kernel.Content::Text(text), ..] =>
            if is_mode_reminder_text(text) {
              return Some(i)
            }
          _ => ()
        }
      _ => ()
    }
  }
  None
}

///|
/// Standing reminder only while a behavior-changing mode is active
/// (ReadOnly, Auto); approval-routing modes are silent enforcement + deny
/// feedback, and an existing reminder left over from such a turn is removed
/// (rationale: docs/permission-injection-research.md). Inject when the
/// transcript has none (first turn, or compaction dropped it), replace in
/// place when the text is stale, remove when the mode carries no reminder;
/// steady-state turns touch nothing, so the hook is idempotent.
pub impl @posoco.PipelineHook for PermissionPolicy with fn before_model(
  self : PermissionPolicy,
  messages : Array[@kernel.Message],
) -> Array[@kernel.Message] {
  match self.mode_reminder_text() {
    Some(text) =>
      match find_mode_reminder(messages) {
        None => messages.push(mode_reminder_message(text))
        Some(idx) => {
          let stale = match messages[idx] {
            @kernel.Message::UserMessage(content~) =>
              match content {
                [@kernel.Content::Text(existing)] => existing != text
                _ => true
              }
            _ => true
          }
          if stale {
            messages[idx] = mode_reminder_message(text)
          }
        }
      }
    None =>
      match find_mode_reminder(messages) {
        Some(idx) => ignore(messages.remove(idx))
        None => ()
      }
  }
  messages
}

///|
pub extend PermissionPolicy with @posoco.PipelineHook::{
  on_post_event,
  on_turn_begin,
  before_model,
  before_tool,
  on_turn_end,
}

///|
/// Resolve the tool identity a call will execute, for permission
/// classification and approval scoping. A deferred tool reaches this gate as
/// its own child call (the gateway re-enters the kernel child pipeline), so
/// a call's own name is already the real identity and the call passes through
/// untouched. Kept as a seam so classification reads one place.
fn effective_tool(call : @posoco.ToolCall) -> (String, @posoco.ToolCall) {
  (call.name.to_string(), call)
}

///|
/// Minimum probability at which a semantic risk signal tightens a
/// deterministic pre-approval — and, in Auto mode, at which a risk
/// dimension vetoes the grant outright. DecisionPort is advisory outside
/// Auto: absence, errors, malformed responses, and lower probabilities
/// preserve the existing deterministic policy.
const SEMANTIC_RISK_THRESHOLD = 0.6

///|
/// Minimum grant probability at which the Auto judge approves a call.
/// Granting authority must clear a higher bar than tightening one.
const AUTO_APPROVE_THRESHOLD = 0.8

///|
/// The three factual risk-dimension questions. They ask about effects only,
/// never authorization, so the same questions serve the advisory tightening
/// probe (`semantic_risk`) and the Auto grant request.
fn semantic_risk_questions() -> Array[@posoco.DecisionQuestion] {
  [
    @posoco.DecisionQuestion::Boolean(
      id="permission.mutates_state",
      instructions=Json::string(
        "Could executing this operation mutate local or external state? Judge effects only; do not decide whether it should be authorized.",
      ),
      true_criteria=None,
      false_criteria=None,
    ),
    @posoco.DecisionQuestion::Boolean(
      id="permission.sends_data_external",
      instructions=Json::string(
        "Could executing this operation send user, workspace, credential, or other local data to an external destination? Judge data flow only; do not authorize.",
      ),
      true_criteria=None,
      false_criteria=None,
    ),
    @posoco.DecisionQuestion::Boolean(
      id="permission.destructive",
      instructions=Json::string(
        "Could executing this operation delete, overwrite, irreversibly change, or otherwise destructively affect state? Judge risk only; do not authorize.",
      ),
      true_criteria=None,
      false_criteria=None,
    ),
  ]
}

///|
/// Ask the optional DecisionPort whether a statically pre-approved operation
/// carries side-effect risk that the coarse tool-name classifier cannot see.
/// The questions are factual risk dimensions, never an authorization request.
async fn PermissionPolicy::semantic_risk(
  self : PermissionPolicy,
  effective : @posoco.ToolCall,
  category : String,
) -> Bool noraise {
  let decision = match self.decision {
    Some(decision) => decision
    None => return false
  }
  let request : @posoco.DecisionRequest = {
    state: Json::object({
      "tool_name": Json::string(effective.name.to_string()),
      "static_category": Json::string(category),
      "arguments": effective.arguments,
    }),
    questions: semantic_risk_questions(),
  }
  let result = decision.evaluate(
    request,
    context=@posoco.DecisionCallContext::make(purpose="auto_permission"),
  ) catch {
    _ => return false
  }
  result.validate_for(request) catch {
    _ => return false
  }
  for answer in result.answers {
    match answer {
      @posoco.DecisionAnswer::BooleanAnswer(probability_true~, ..) if probability_true >=
        SEMANTIC_RISK_THRESHOLD => return true
      _ => ()
    }
  }
  false
}

///|
/// Tighten an operation that the deterministic classifier would otherwise
/// pre-approve. `None` means preserve the historical approval. Semantic risk
/// can only escalate to consent/rejection; it can never turn an existing gate
/// into an approval. In Auto mode the risk probe only decides *whether* to
/// bother the judge; the grant itself is `auto_gate`'s call.
async fn PermissionPolicy::semantic_preapproval(
  self : PermissionPolicy,
  call : @posoco.ToolCall,
  effective : @posoco.ToolCall,
  category : String,
) -> @posoco.ToolDecision? {
  if self.mode is Yolo || !self.semantic_risk(effective, category) {
    return None
  }
  match self.mode {
    ReadOnly =>
      Some(
        @posoco.ToolDecision::Reject(
          reason="permission: semantic risk assessment requires approval for '" +
            effective.name.to_string() +
            "' in read-only mode",
        ),
      )
    WorkspaceWrite | Interactive =>
      Some(self.gate(call, effective, "semantic-risk"))
    Auto => Some(self.auto_gate(call, effective, category))
    Yolo => None
  }
}

///|
/// Auto mode's judge. Every non-preapproved call gets ONE DecisionRequest
/// carrying the grant question plus the factual risk dimensions; the
/// deterministic mapping stays in charge of authority:
///
/// - any risk dimension at/above `SEMANTIC_RISK_THRESHOLD` vetoes the grant
///   (monotonic: the judge can tighten, its grant answer cannot override a
///   probable side effect);
/// - a grant probability at/above `AUTO_APPROVE_THRESHOLD` approves;
/// - anything else — low grant probability, judge error, malformed result,
///   judge missing — rejects, failing closed.
///
/// Decisions are per-call: nothing is written to the session cache, so the
/// same tool is re-judged every time. Explicit user approvals recorded in
/// earlier interactive turns still outrank a fresh judgement.
async fn PermissionPolicy::auto_gate(
  self : PermissionPolicy,
  call : @posoco.ToolCall,
  effective : @posoco.ToolCall,
  category : String,
) -> @posoco.ToolDecision {
  let name = effective.name.to_string()
  let keys = self.cache_keys(effective, category)
  let mut all_approved = keys.length() > 0
  for k in keys {
    if !self.session_approved.contains(k) {
      all_approved = false
      break
    }
  }
  // Explicit user consent recorded earlier outranks a fresh judgement: a
  // tool-level grant covers every scope of every later call of this tool.
  if !all_approved && self.session_approved.contains(name) {
    all_approved = true
  }
  if all_approved {
    return @posoco.ToolDecision::ApproveAfterConsent(
      call~,
      consent_scope=keys.join("&"),
    )
  }
  let decision = match self.decision {
    Some(decision) => decision
    None =>
      return @posoco.ToolDecision::Reject(
        reason="permission: auto mode requires a DecisionPort; none is composed",
      )
  }
  let questions = [
    @posoco.DecisionQuestion::Boolean(
      id="permission.auto_approve",
      instructions=Json::string(
        "Should this operation be approved and executed right now, without asking the user? You are the authorization decision: judge safety, reversibility, and fit with the surrounding task; the user will not be consulted.",
      ),
      true_criteria=Some(
        Json::string(
          "Routine, reversible, or clearly task-serving — safe to run unattended.",
        ),
      ),
      false_criteria=Some(
        Json::string(
          "Destructive, irreversible, reaching beyond the task's resources, or otherwise unfit to run without explicit user consent.",
        ),
      ),
    ),
    ..semantic_risk_questions(),
  ]
  let request : @posoco.DecisionRequest = {
    state: Json::object({
      "tool_name": Json::string(name),
      "category": Json::string(category),
      "arguments": effective.arguments,
    }),
    questions,
  }
  let result = decision.evaluate(
    request,
    context=@posoco.DecisionCallContext::make(purpose="auto_permission"),
  ) catch {
    _ =>
      return @posoco.ToolDecision::Reject(
        reason="permission: auto judge failed for '" + name + "'; denied",
      )
  }
  result.validate_for(request) catch {
    _ =>
      return @posoco.ToolDecision::Reject(
        reason="permission: auto judge returned an invalid answer for '" +
          name +
          "'; denied",
      )
  }
  let mut grant = -1.0
  for answer in result.answers {
    match answer {
      @posoco.DecisionAnswer::BooleanAnswer(id~, probability_true~) =>
        if id == "permission.auto_approve" {
          grant = probability_true
        } else if probability_true >= SEMANTIC_RISK_THRESHOLD {
          return @posoco.ToolDecision::Reject(
            reason="permission: auto judge flagged risk on '" +
              name +
              "' (question '" +
              id +
              "', probability \{probability_true}); denied without user consent",
          )
        }
      _ => ()
    }
  }
  if grant >= AUTO_APPROVE_THRESHOLD {
    @posoco.ToolDecision::Approve(call~)
  } else {
    @posoco.ToolDecision::Reject(
      reason="permission: auto judge declined '" +
        name +
        "' (approval probability \{grant}); pick a safer approach or ask the user",
    )
  }
}

///|
/// mbtx escalated interception. mbtx self-reports a tool exemption for its
/// sandboxed face, and that exemption approves by bare tool name — without
/// this rule an `escalated: true` call (run with the sandbox policy removed)
/// would ride the exemption unasked. The gate must therefore check this
/// BEFORE the exemption lookup: escalated consent is structural here, not a
/// promise by the reporting extension. Deliberate deviation from `gate`:
/// `AllowSession`/`AllowAlways`/`AllowToolSession` are demoted to per-call
/// consent and never written to `session_approved` — the host's broader
/// grant covers only the call in front of us, because an escalated run drops
/// the sandbox and its approvals must not be remembered. `None` for anything
/// but a mbtx call
/// carrying `"escalated": true`, leaving the normal flow untouched.
async fn PermissionPolicy::mbtx_escalated(
  self : PermissionPolicy,
  call : @posoco.ToolCall,
  name : String,
  effective : @posoco.ToolCall,
) -> @posoco.ToolDecision? {
  if name != "mbtx" {
    return None
  }
  match effective.arguments {
    Object(fields) =>
      match fields.get("escalated") {
        Some(True) => ()
        _ => return None
      }
    _ => return None
  }
  // Yolo is the global pre-approval; escalated is no exception.
  if self.mode is Yolo {
    return Some(@posoco.ToolDecision::Approve(call~))
  }
  // Auto routes the unsandboxed face to the judge — the escalation flag is
  // visible in the judged arguments. It must not fall through to the
  // exemption lookup below.
  if self.mode is Auto {
    return Some(self.auto_gate(call, effective, "escalated"))
  }
  match self.approval {
    None =>
      Some(
        @posoco.ToolDecision::Reject(
          reason="mbtx escalated requires an approval channel; none is wired",
        ),
      )
    Some(source) => {
      let request : ApprovalRequest = {
        tool_name: "mbtx",
        call_id: call.call_id.to_string(),
        category: "escalated",
        arguments_preview: preview_arguments(effective.arguments),
        arguments: effective.arguments,
        scopes: [],
      }
      match source.ask(request) {
        // AllowSession/AllowAlways/AllowToolSession deliberately do not add
        // session keys: an escalated run drops the sandbox, so no standing
        // grant may be recorded from it.
        AllowOnce | AllowSession | AllowAlways | AllowToolSession =>
          Some(
            @posoco.ToolDecision::ApproveAfterConsent(
              call~,
              consent_scope="mbtx:escalated",
            ),
          )
        Deny(reason~) =>
          Some(
            @posoco.ToolDecision::Reject(
              reason="permission: denied 'mbtx' (escalated): " + reason,
            ),
          )
      }
    }
  }
}

///|
pub impl @posoco.PipelineHook for PermissionPolicy with fn before_tool(
  self : PermissionPolicy,
  call : @posoco.ToolCall,
) -> @posoco.ToolDecision {
  let (name, effective) = effective_tool(call)
  // Gateway meta tools skip this gate: `tool_list` only browses the operation's
  // deferred face, and `tool_execute` has no side effects of its own — the
  // real tool arrives as a child call and is classified and gated under its
  // own name, so a deferred call is authorized exactly once.
  if @lazytools.LazyTools::is_meta_tool(call.name.to_string()) {
    return @posoco.ToolDecision::Approve(call~)
  }
  // Escalated mbtx is intercepted before the exemption lookup below: the
  // exemption approves by bare tool name and would swallow the unsandboxed
  // face of the tool.
  match self.mbtx_escalated(call, name, effective) {
    Some(decision) => return decision
    None => ()
  }
  // Exemption reports from composed extensions: these tools carry their
  // own governance and skip this gate entirely (trust: code review).
  if self.exempted.contains(name) {
    return @posoco.ToolDecision::Approve(call~)
  }
  let category = self.classify_call(effective)
  // DecisionPort may inspect only paths that deterministic policy already
  // pre-approves. This makes semantic judgement monotonic: it can tighten an
  // approval, never relax a gate or rejection.
  let statically_preapproved = category == "read" ||
    (category == "shell" && shell_call_is_read_only(effective))
  if statically_preapproved {
    match self.semantic_preapproval(call, effective, category) {
      Some(decision) => return decision
      None => return @posoco.ToolDecision::Approve(call~)
    }
  }
  // WorkspaceWrite's contract: file writes that resolve inside the
  // workspace run without a prompt. No semantic tightening here — a write
  // always "mutates state", so the risk probe would collapse the mode back
  // into interactive. Anything unprovable (no anchor wired, no parseable
  // path, `..` escape) falls through to the gate.
  if self.mode is WorkspaceWrite &&
    category == "write" &&
    self.workspace_write_covers(effective) {
    return @posoco.ToolDecision::Approve(call~)
  }
  match self.mode {
    ReadOnly =>
      @posoco.ToolDecision::Reject(
        reason="permission: read-only mode rejected tool '" + name + "'",
      )
    WorkspaceWrite | Interactive =>
      // writes/mutating-or-unknown shell/unknown keep the historical gate.
      self.gate(call, effective, category)
    Auto => self.auto_gate(call, effective, category)
    Yolo => @posoco.ToolDecision::Approve(call~)
  }
}

// ──────────────────────────────────────────────────────────────────────────
// /permission command
// ──────────────────────────────────────────────────────────────────────────

///|
fn PermissionPolicy::mode_name(self : PermissionPolicy) -> String {
  match self.mode {
    ReadOnly => "readonly"
    WorkspaceWrite => "workspace_write"
    Interactive => "interactive"
    Auto => "auto"
    Yolo => "yolo"
  }
}

///|
fn parse_mode_name(raw : String) -> PermissionMode? {
  match raw {
    "readonly" => Some(ReadOnly)
    "workspace_write" => Some(WorkspaceWrite)
    "interactive" => Some(Interactive)
    "auto" => Some(Auto)
    "yolo" => Some(Yolo)
    _ => None
  }
}

///|
/// Publish the active mode as the `permission` status-bar segment
/// (priority 10, leftmost of the llm-owned segments). `yolo` carries the
/// `warning` role and `readonly` the `info` role; other modes publish
/// uncolored. Re-publishing the register is idempotent — the owner-overwrite
/// keeps the segment's bar position. Silent no-op without a capability.
fn PermissionPolicy::publish_status(self : PermissionPolicy) -> Unit {
  let events = match self.events {
    Some(events) => events
    None => return
  }
  let color = match self.mode {
    Yolo => Some("warning")
    ReadOnly => Some("info")
    _ => None
  }
  ignore(
    events.publish(
      @kit_events.StatusChanged(
        @kit_events.Register(
          segment="permission",
          label=None,
          priority=10,
          value=Some(self.mode_name()),
          color~,
        ),
      ),
    ),
  )
}

///|
/// Extract the optional action argument: `{action}`, a bare string, or the
/// host's `{_positional}` fallback for undeclared positional text.
fn parse_permission_action(args : Json) -> String? raise @posoco.CommandError {
  let invalid = fn(key : String) -> @posoco.CommandError {
    @posoco.CommandError::InvalidArgs(
      reason="/permission: '\{key}' must be a string",
    )
  }
  match args {
    Json::Null => None
    String(action) => if action.length() == 0 { None } else { Some(action) }
    Object(fields) =>
      match fields.get("action") {
        Some(String(value)) =>
          if value.length() == 0 {
            None
          } else {
            Some(value)
          }
        Some(_) => raise invalid("action")
        None =>
          match fields.get("_positional") {
            Some(String(value)) =>
              if value.length() == 0 {
                None
              } else {
                Some(value)
              }
            Some(_) => raise invalid("_positional")
            None => None
          }
      }
    _ =>
      raise @posoco.CommandError::InvalidArgs(
        reason="/permission expects no arguments, an action string, or {action}",
      )
  }
}

///|
pub impl @posoco.CommandPort for PermissionPolicy with fn commands(_self) -> Array[
  @posoco.CommandDef,
] {
  [
    @posoco.CommandDef::{
      id: "permission",
      label: "Permission Mode",
      description: "Show or switch permission mode, or reset session approvals",
      category: "permission",
      ctype: @posoco.CommandType::Action,
      params: [
        @posoco.CommandParam::{
          name: "action",
          label: "Action",
          description: "status (default) / a mode name / reset",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: None,
          choices: Some([
            "status", "readonly", "workspace_write", "interactive", "auto", "yolo",
            "reset",
          ]),
          positional: true,
        },
      ],
      aliases: [],
      shortcut: None,
      icon: None,
      visible: true,
      metadata: None,
    },
  ]
}

///|
pub extend PermissionPolicy with @posoco.CommandPort::{invoke, commands}

///|
pub impl @posoco.CommandPort for PermissionPolicy with fn invoke(
  self,
  id : String,
  args : Json,
) -> @posoco.CommandOutcome raise @posoco.CommandError {
  match id {
    "permission" =>
      match parse_permission_action(args) {
        None | Some("status") => {
          let approved = self.session_approved.to_array()
          let remembered = if approved.length() == 0 {
            "none"
          } else {
            approved.join(", ")
          }
          // Self-identifying entries: "source:name" shows who vouched for
          // each exemption.
          let exempted : Array[String] = []
          for name, source in self.exempted {
            exempted.push("\{source}:\{name}")
          }
          let exempt_list = if exempted.length() == 0 {
            "none"
          } else {
            exempted.join(", ")
          }
          let feedback = "permission mode: \{self.mode_name()} — session approvals: \{remembered} — exempted tools: \{exempt_list}"
          let structured : Json = {
            "mode": Json::string(self.mode_name()),
            "session_approvals": Json::array(approved.map(Json::string)),
            "exempted_tools": Json::array(exempted.map(Json::string)),
          }
          @posoco.CommandOutcome::Success(
            feedback~,
            structured=Some(structured),
            ui_hint=Some(@posoco.UiHint::Toast),
          )
        }
        Some("reset") => {
          self.session_approved.clear()
          @posoco.CommandOutcome::Success(
            feedback="session approvals cleared",
            structured=None,
            ui_hint=Some(@posoco.UiHint::Toast),
          )
        }
        Some(action) =>
          match parse_mode_name(action) {
            Some(mode) =>
              // Auto has no deterministic fallback: switching into it
              // without a composed DecisionPort is refused and the active
              // mode is left untouched.
              if mode is Auto && self.decision is None {
                @posoco.CommandOutcome::Failure(
                  reason="permission: auto mode requires a DecisionPort; none is composed — staying in " +
                    self.mode_name(),
                )
              } else {
                let previous = self.mode_name()
                self.mode = mode
                self.publish_status()
                @posoco.CommandOutcome::Success(
                  feedback="permission mode: " + previous + " → " + action,
                  structured=None,
                  ui_hint=Some(@posoco.UiHint::Toast),
                )
              }
            None =>
              @posoco.CommandOutcome::Failure(
                reason="unknown permission action '" +
                  action +
                  "' (expected status/readonly/workspace_write/interactive/auto/yolo/reset)",
              )
          }
      }
    other => raise @posoco.CommandError::NotFound(other)
  }
}

///|
pub impl @posoco.Extension for PermissionPolicy with fn extension_id(
  _self : PermissionPolicy,
) -> String {
  "posoco_ext_permission"
}

///|
pub impl @posoco.Extension for PermissionPolicy with fn manifest(
  self : PermissionPolicy,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id="posoco_ext_permission",
    hooks=[self],
    commands=[self],
    lifecycle=[self],
    requires=[@posoco.Capability::Decision],
  )
}

///|
/// Capture the optional semantic judgement capability. Absence is expected
/// and preserves the historical deterministic permission policy — except in
/// Auto mode, where the DecisionPort is the approval authority: a policy
/// constructed in Auto without one fails composition loudly instead of
/// running every non-read call into a fail-closed dead end.
pub impl @posoco.Lifecycle for PermissionPolicy with fn on_compose(
  self : PermissionPolicy,
  ctx : @posoco.CompositionView,
) -> Unit raise @posoco.CompositionError {
  self.decision = ctx.decision()
  if self.mode is Auto && self.decision is None {
    raise @posoco.CompositionError::ExtensionComposeFailed(
      manifest_id=self.extension_id(),
      detail="PermissionMode::Auto requires a composed DecisionPort; none is present",
    )
  }
  // All peers are constructed and subscribed by compose time, so the
  // initial segment publication lands on a live status bar.
  self.publish_status()
}

///|
pub extend PermissionPolicy with @posoco.Lifecycle::{
  on_compose,
  on_shutdown,
  on_start,
}

///|
pub impl @posoco.Lifecycle for PermissionPolicy with fn on_shutdown(
  self : PermissionPolicy,
) -> Unit {
  self.decision = None
}

///|
pub extend PermissionPolicy with @posoco.Extension::{extension_id, manifest}

///|
/// MoonBit does not implicitly promote the sync trait methods of a
/// `pub impl` as regular methods (warning implicit_impl_as_method). This
/// trait-default method has no direct callers — the kernel consumes it via
/// the trait — so declare the required explicit promotion and mark it
/// deprecated to keep it out of the advertised API.
#deprecated
pub extend PermissionPolicy with @posoco.PipelineHook::{tool_exposure}
