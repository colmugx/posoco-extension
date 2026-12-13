///|
/// Bound compiler diagnostics returned to the model. The full build output
/// remains host-side; repeated model retries must not carry 30KB+ diagnostics.
pub fn ptc_bounded_diagnostics(value : String) -> String {
  let limit = 8192
  let chars : Array[Char] = []
  for char in value {
    if chars.length() >= limit {
      return String::from_array(chars) +
        "\\n...[compiler diagnostics truncated at 8192 characters]"
    }
    chars.push(char)
  }
  value
}

///|
/// Model-facing PTC wrapper over the extension-owned MBTX guest runtime.
///
/// IMPORTANT: Posoco 0.22.1 has no governed nested-tool invocation port.
/// \`scoped_invoker\` is an externally injected, trusted integration point.
/// A missing bridge is a hard fail-closed state for nested calls, never
/// permission to invoke wrapped ToolProviders directly.
pub struct BunrakuExtension {
  priv runtime : @mbtx.Runtime
  priv tool_names : Array[String]
  priv scoped_invoker : &ToolInvoker?
  priv call_observers : Array[(NestedCallEvent) -> Unit]
  priv stage_observers : Array[(BunrakuStageEvent) -> Unit]
  priv max_output_bytes : Int32
  priv traces : Map[String, Array[@mbtx.ToolCallTrace]]
  priv mut tasks : @posoco.Tasks?
  priv task_session : (() -> String)?
  priv mut next_task_id : Int32
}

///|
/// Only the PTC transport is model-visible. Do NOT also compose the wrapped
/// native ToolProviders into this agent's visible catalog; doing so duplicates
/// model schemas and permits direct calls that bypass the PTC presentation.
///
/// Tool definitions are for SDK discoverability, NOT authority. Only the
/// supplied scoped invoker can execute nested calls under host governance.
/// Without it, ctx.call() is explicitly unavailable; pure code still runs.
pub fn BunrakuExtension::BunrakuExtension(
  exposed~ : Array[@posoco.ToolDef] = [],
  scoped_invoker? : &ToolInvoker,
  call_observers~ : Array[(NestedCallEvent) -> Unit] = [],
  stage_observers~ : Array[(BunrakuStageEvent) -> Unit] = [],
  home? : String,
  max_output_bytes~ : Int32 = 65536,
  build_cache? : String,
  task_session? : () -> String,
) -> BunrakuExtension {
  let tool_names : Array[String] = []
  for def in exposed {
    let name = def.name.to_string()
    if name != "run_code" && !tool_names.contains(name) {
      tool_names.push(name)
    }
  }
  {
    runtime: @mbtx.Runtime(
      home?,
      build_cache=build_cache.unwrap_or_else(() => {
        let path = home.unwrap_or(@devkit.home_dir().unwrap_or(""))
        if path == "" {
          ""
        } else {
          path + "/.cetas/ptc_build_cache"
        }
      }),
    ),
    tool_names,
    scoped_invoker,
    call_observers: call_observers.copy(),
    stage_observers: stage_observers.copy(),
    max_output_bytes,
    traces: Map([]),
    tasks: None,
    task_session,
    next_task_id: 0,
  }
}

///|
pub fn BunrakuExtension::allowed_tools(
  self : BunrakuExtension,
) -> Array[String] {
  self.tool_names.copy()
}

///|
pub fn BunrakuExtension::toolchain_status(self : BunrakuExtension) -> String {
  self.runtime.toolchain_status()
}

///|
/// Snapshot of completed nested tool requests for one enclosing effect.
/// This diagnostic channel is not included in the model-facing final result.
pub fn BunrakuExtension::trace(
  self : BunrakuExtension,
  effect_id : String,
) -> Array[@mbtx.ToolCallTrace] {
  match self.traces.get(effect_id) {
    Some(calls) => calls.copy()
    None => []
  }
}

///|
pub impl @posoco.Extension for BunrakuExtension with fn extension_id(
  _self : BunrakuExtension,
) -> String {
  "posoco_ext_bunraku"
}

///|
pub impl @posoco.Extension for BunrakuExtension with fn manifest(
  self : BunrakuExtension,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id="posoco_ext_bunraku",
    tools=[self],
    prompt_contributors=[self],
    lifecycle=[self],
    requires=[@posoco.Capability::Tasks],
    // Nested invocation face, owner-level and default-deny: a guest ctx.call
    // may only reach these owners' tools, through the kernel child pipeline.
    // Same single source as bunraku_tool_call_owners().
    tool_call_owners=bunraku_nested_source_owners(),
  )
}

///|
pub extend BunrakuExtension with @posoco.Extension::{manifest, extension_id}

///|
pub impl @posoco.ToolProvider for BunrakuExtension with fn list_tools(
  _self : BunrakuExtension,
) -> Array[@posoco.ToolDef] {
  [
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked("run_code"),
      description="Programmatic MoonBit batch scripting (ctx.call + ctx.stage). Proactively prefer run_code over serial tool calls whenever a task needs 3+ predictable reads/searches/edits/checks, loops over files or items, bulk transforms, or local filtering/aggregation of large outputs. Use direct tools for single targeted calls, uncertain exploratory steps, or image inspection. Supply code or source, not both; return concise final JSON.",
      input_schema={
        "type": "object",
        "properties": {
          "background": {
            "type": "boolean",
            "description": "Adopt execution as an Agent-owned background task when session attribution is available.",
          },
          "source": {
            "type": "string",
            "description": "Full MoonBit .mbtx source: import posoco/ears@0.1.0 and use @ears.serve(run). Exclusive with code.",
          },
          "code": {
            "type": "string",
            "description": "Body of the run_code guest handler: statements using ctx.call(name, args) and input. Exclusive with source.",
          },
          "input": { "description": "JSON input supplied to the program" },
          "description": {
            "type": "string",
            "description": "Brief summary of what the program will do",
          },
        },
        "required": ["description"],
        "additionalProperties": false,
      },
      owner=@posoco.OwnerId::unchecked("posoco_ext_bunraku"),
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some("posoco_ext_bunraku"),
    ),
  ]
}

///|
pub extend BunrakuExtension with @posoco.ToolProvider::{list_tools, execute}

///|
pub impl @posoco.ToolProvider for BunrakuExtension with fn execute(
  self : BunrakuExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  if ctx.name.to_string() != "run_code" {
    return @posoco.ToolOutcome::ToolReportedError(
      content="PTC accepts run_code only",
      structured=None,
    )
  }
  let input = match ctx.arguments {
    { "input": value, .. } => value
    _ => Json::null()
  }
  let source = match ctx.arguments {
    { "source": String(_), "code": _, .. } =>
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code: specify source or code, not both",
        structured=None,
      )
    { "source": String(source), .. } => source
    { "code": String(code), .. } =>
      match reject_wrapped_code(code) {
        Some(message) =>
          return @posoco.ToolOutcome::ToolReportedError(
            content=message,
            structured=None,
          )
        None => inline_guest_source(code)
      }
    _ =>
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code: expected code or source",
        structured=None,
      )
  }
  if source.trim().is_empty() || source.length() > 100000 {
    return @posoco.ToolOutcome::ToolReportedError(
      content="run_code: source must be 1..100000 bytes",
      structured=None,
    )
  }
  // Background tasks are Agent-owned. They must have a host-supplied
  // session identity and an active composed Tasks capability; model input
  // can request handoff but can never select the owning session.
  if ctx.arguments is { "background": true, .. } {
    let tasks = match self.tasks {
      Some(value) => value
      None =>
        return @posoco.ToolOutcome::ToolReportedError(
          content="PTC background tasks are unavailable outside an Agent scope",
          structured=None,
        )
    }
    let session = match self.task_session {
      Some(get_session) => get_session()
      None => ""
    }
    if session == "" {
      return @posoco.ToolOutcome::ToolReportedError(
        content="PTC background session attribution is missing",
        structured=None,
      )
    }
    self.next_task_id += 1
    let invocation_id = session +
      ":ptc-background-" +
      self.next_task_id.to_string()
    let label = match ctx.arguments {
      { "description": String(description), .. } => description
      _ => "PTC background program"
    }
    let spec : @posoco.TaskSpec = {
      session_id: session,
      mode: @posoco.TaskMode::Background,
      label,
      timeout_ms: Some(300000),
      run: async fn() {
        let outcome = self.execute_source(
          source,
          input,
          invocation_id,
          parent_call=ctx.call_id.to_string(),
          description=label,
          source_preview=match ctx.arguments {
            { "code": String(c), .. } => c
            _ => source
          },
          on_call=None,
          face=self.tool_names,
        )
        let content = match outcome {
          @kernel.ToolOutcome::Success(content~, structured=_) => content
          @kernel.ToolOutcome::ToolReportedError(content~, structured=_) =>
            content
          _ => "PTC program failed"
        }
        @kernel.Message::UserMessage(content=[
          @kernel.Content::Text("PTC background result: " + content),
        ])
      },
    }
    return match tasks.submit(spec) {
      Ok(handle) =>
        @posoco.ToolOutcome::Success(
          content="PTC background task accepted: " + handle.receipt().id,
          structured=Some({ "task_id": handle.receipt().id }),
        )
      Err(_) =>
        @posoco.ToolOutcome::ToolReportedError(
          content="PTC background task was not admitted",
          structured=None,
        )
    }
  }
  let invocation_id = ctx.effect_id.to_string()
  (ctx.register_cancel)(self as &@posoco.ToolCancellable)
  // Kernel-wired nested face: when the executor supplied the child-pipeline
  // context, derive both the invoker and the guest-visible tool list from
  // it (ToolCallContext::tools is the kernel-computed face — non-Disabled
  // definitions owned by an allowed owner). An injected scoped_invoker or an
  // empty kernel face keeps the previous behavior: the exposed list plus
  // the injected bridge, or a hard fail-closed ToolInvocationUnavailable.
  let kernel_face = ctx.tools()
  let on_call : (async (String, Json) -> @mbtx.Outcome)? = match
    self.scoped_invoker {
    Some(invoker) => Some((name, args) => invoker.invoke(name, args))
    None =>
      if kernel_face.is_empty() {
        None
      } else {
        let kernel_invoker = KernelScopedInvoker(ctx~) as &ToolInvoker
        Some((name, args) => kernel_invoker.invoke(name, args))
      }
  }
  let guest_face : Array[String] = if kernel_face.is_empty() {
    self.tool_names
  } else {
    kernel_face.map(fn(def) { def.name.to_string() })
  }
  let description = match ctx.arguments {
    { "description": String(d), .. } => d
    _ => "Run code"
  }
  let source_preview = match ctx.arguments {
    { "code": String(c), .. } => c
    _ => source
  }
  self.execute_source(
    source,
    input,
    invocation_id,
    parent_call=ctx.call_id.to_string(),
    description~,
    source_preview~,
    on_call~,
    face=guest_face,
  ) catch {
    error =>
      @posoco.ToolOutcome::ToolReportedError(
        content="run_code failed: " + error.to_string(),
        structured=None,
      )
  }
}

///|
priv struct LiveStage {
  id : String
  title : String
  mut status : String
  mut detail : String
  started_at : Int64
  mut elapsed_ms : Int64
  calls : Array[BunrakuStageCall]
  call_starts : Map[Int32, Int64]
}

///|
priv struct StageTracker {
  parent_call : String
  description : String
  source_preview : String
  started_at : Int64
  mut status : String
  mut result_summary : String
  stages : Array[LiveStage]
  mut active_stage_idx : Int32
  observers : Array[(BunrakuStageEvent) -> Unit]
}

///|
fn compact_preview(text : String, max_chars : Int32) -> String {
  let buf = StringBuilder()
  let mut n = 0
  for ch in text.trim() {
    if n >= max_chars {
      return buf.to_string() + "…"
    }
    buf.write_char(ch)
    n += 1
  }
  buf.to_string()
}

///|
fn summarize_call_args(args : Json) -> String {
  match args {
    Json::Object(fields) => {
      for
        key in [
          "path", "file_path", "pattern", "needle", "cmd", "command", "url", "query",
        ] {
        match fields.get(key) {
          Some(Json::String(s)) if !s.trim().is_empty() =>
            return compact_preview(s, 72)
          _ => ()
        }
      }
      compact_preview(args.stringify(), 72)
    }
    _ => compact_preview(args.stringify(), 72)
  }
}

///|
fn StageTracker::emit(self : StageTracker) -> Unit {
  if self.observers.is_empty() {
    return
  }
  let now = @async.now()
  let snapshots : Array[BunrakuStageSnapshot] = []
  for st in self.stages {
    let elapsed = if st.status == "running" || st.status == "compiling" {
      let d = now - st.started_at
      if d > 0L {
        d
      } else {
        0L
      }
    } else {
      st.elapsed_ms
    }
    snapshots.push({
      id: st.id,
      title: st.title,
      status: st.status,
      detail: st.detail,
      elapsed_ms: elapsed,
      calls: st.calls.copy(),
    })
  }
  let total_elapsed = {
    let d = now - self.started_at
    if d > 0L {
      d
    } else {
      0L
    }
  }
  let ev : BunrakuStageEvent = {
    parent_call: self.parent_call,
    description: self.description,
    status: self.status,
    elapsed_ms: total_elapsed,
    source_preview: self.source_preview,
    result_summary: self.result_summary,
    stages: snapshots,
  }
  for obs in self.observers {
    obs(ev)
  }
}

///|
fn StageTracker::enter_stage(
  self : StageTracker,
  id : String,
  title : String,
  detail : String,
) -> Unit {
  let now = @async.now()
  if self.active_stage_idx >= 0 && self.active_stage_idx < self.stages.length() {
    let prev = self.stages[self.active_stage_idx]
    if prev.status == "running" || prev.status == "compiling" {
      prev.status = "done"
      let d = now - prev.started_at
      prev.elapsed_ms = if d > 0L { d } else { 0L }
    }
  }
  let clean_id = if id.trim().is_empty() {
    "stage-" + (self.stages.length() + 1).to_string()
  } else {
    id.trim().to_owned()
  }
  let clean_title = if title.trim().is_empty() {
    clean_id
  } else {
    title.trim().to_owned()
  }
  self.stages.push({
    id: clean_id,
    title: clean_title,
    status: "running",
    detail: detail.trim().to_owned(),
    started_at: now,
    elapsed_ms: 0L,
    calls: [],
    call_starts: Map([]),
  })
  self.active_stage_idx = self.stages.length() - 1
  self.status = "running"
  self.emit()
}

///|
fn StageTracker::complete_stage(
  self : StageTracker,
  id : String,
  detail : String,
) -> Unit {
  let now = @async.now()
  let mut idx = self.active_stage_idx
  if !id.trim().is_empty() {
    for i, st in self.stages {
      if st.id == id.trim().to_owned() {
        idx = i
        break
      }
    }
  }
  if idx >= 0 && idx < self.stages.length() {
    let st = self.stages[idx]
    st.status = "done"
    if !detail.trim().is_empty() {
      st.detail = detail.trim().to_owned()
    }
    let d = now - st.started_at
    st.elapsed_ms = if d > 0L { d } else { 0L }
    self.emit()
  }
}

///|
fn StageTracker::on_phase(self : StageTracker, phase : String) -> Unit {
  let now = @async.now()
  if phase == "compiling" {
    self.status = "compiling"
    self.stages.push({
      id: "compile",
      title: "Compile",
      status: "compiling",
      detail: "Wasm",
      started_at: now,
      elapsed_ms: 0L,
      calls: [],
      call_starts: Map([]),
    })
    self.active_stage_idx = self.stages.length() - 1
    self.emit()
  } else if phase == "running" {
    if self.active_stage_idx >= 0 &&
      self.active_stage_idx < self.stages.length() {
      let prev = self.stages[self.active_stage_idx]
      if prev.id == "compile" && prev.status == "compiling" {
        prev.status = "done"
        let d = now - prev.started_at
        prev.elapsed_ms = if d > 0L { d } else { 0L }
      }
    }
    self.status = "running"
    self.emit()
  }
}

///|
fn StageTracker::on_log(self : StageTracker, diag : @mbtx.Diagnostic) -> Unit {
  if diag.level != "bunraku.stage" {
    return
  }
  let parsed = @json.parse(diag.content) catch { _ => return }
  guard parsed is Json::Object(fields) else { return }
  let ev = match fields.get("event") {
    Some(Json::String(s)) => s
    _ => "enter"
  }
  let id = match fields.get("id") {
    Some(Json::String(s)) => s
    _ => ""
  }
  let title = match fields.get("title") {
    Some(Json::String(s)) => s
    _ => ""
  }
  let detail = match fields.get("detail") {
    Some(Json::String(s)) => s
    _ => ""
  }
  if ev == "done" {
    self.complete_stage(id, detail)
  } else {
    self.enter_stage(id, title, detail)
  }
}

///|
fn StageTracker::ensure_active_run_stage(self : StageTracker) -> LiveStage {
  if self.active_stage_idx >= 0 &&
    self.active_stage_idx < self.stages.length() &&
    self.stages[self.active_stage_idx].id != "compile" {
    return self.stages[self.active_stage_idx]
  }
  self.enter_stage("execute", "Execute", "")
  self.stages[self.active_stage_idx]
}

///|
fn StageTracker::on_call_started(
  self : StageTracker,
  id : Int32,
  name : String,
  args : Json,
) -> Unit {
  let st = self.ensure_active_run_stage()
  let now = @async.now()
  st.call_starts[id] = now
  st.calls.push({
    request_id: id,
    name,
    summary: summarize_call_args(args),
    status: "running",
    elapsed_ms: 0L,
  })
  self.emit()
}

///|
fn StageTracker::on_call_settled(
  self : StageTracker,
  trace : @mbtx.ToolCallTrace,
) -> Unit {
  let now = @async.now()
  let status = match trace.outcome {
    @protocol.Success(..) => "done"
    @protocol.Failure(..) => "failed"
  }
  for st in self.stages {
    for i, call in st.calls {
      if call.request_id == trace.request_id {
        let elapsed = match st.call_starts.get(trace.request_id) {
          Some(started) => {
            let d = now - started
            if d > 0L {
              d
            } else {
              0L
            }
          }
          None => 0L
        }
        st.calls[i] = { ..call, status, elapsed_ms: elapsed, }
        self.emit()
        return
      }
    }
  }
}

///|
fn StageTracker::finish(
  self : StageTracker,
  status : String,
  summary : String,
) -> Unit {
  let now = @async.now()
  if self.active_stage_idx >= 0 && self.active_stage_idx < self.stages.length() {
    let st = self.stages[self.active_stage_idx]
    if st.status == "running" || st.status == "compiling" {
      st.status = if status == "failed" { "failed" } else { "done" }
      let d = now - st.started_at
      st.elapsed_ms = if d > 0L { d } else { 0L }
    }
  }
  self.status = status
  self.result_summary = compact_preview(summary, 240)
  self.emit()
}

///|
/// This helper is shared by foreground ToolProvider execution and Agent-owned
/// background tasks; each receives a unique invocation ID.
async fn BunrakuExtension::execute_source(
  self : BunrakuExtension,
  source : String,
  input : Json,
  invocation_id : String,
  parent_call~ : String,
  description~ : String = "Run code",
  source_preview~ : String = "",
  on_call~ : (async (String, Json) -> @mbtx.Outcome)?,
  face~ : Array[String],
) -> @posoco.ToolOutcome {
  let tracker : StageTracker = {
    parent_call,
    description,
    source_preview: compact_preview(source_preview, 1200),
    started_at: @async.now(),
    status: "compiling",
    result_summary: "",
    stages: [],
    active_stage_idx: -1,
    observers: self.stage_observers,
  }
  // The tool-agnostic runtime forwards the guest's call frames to this
  // handler; governance stays on this side of the seam. `on_call` is either
  // the host-injected bridge or the kernel child pipeline derived from the
  // enclosing ToolCallContext; `face` is the guest-visible tool list.
  let effective_on_call : (async (String, Json) -> @mbtx.Outcome)? = match
    on_call {
    Some(injected) => Some(injected)
    None =>
      match self.scoped_invoker {
        Some(invoker) => Some((name, args) => invoker.invoke(name, args))
        None => None
      }
  }
  let result = self.runtime.run(
    source,
    input,
    invocation_id~,
    tools=face,
    on_call?=effective_on_call,
    on_call_started=fn(id, name, args) {
      tracker.on_call_started(id, name, args)
    },
    on_call_settled=fn(trace) { tracker.on_call_settled(trace) },
    on_log=fn(diag) { tracker.on_log(diag) },
    on_phase=fn(phase) { tracker.on_phase(phase) },
    max_output_bytes=self.max_output_bytes,
  ) catch {
    // Error payloads (build diagnostics, stderr, reasons) are the model's
    // only self-correction signal, so each variant renders them verbatim;
    // `Error::to_string` renders only the constructor path.
    @mbtx.RuntimeError::BuildFailed(diagnostics) => {
      tracker.finish("failed", "Build failed")
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code build failed — the program never ran; the output below is the compiler's:\n" +
          ptc_bounded_diagnostics(diagnostics),
        structured=None,
      )
    }
    @mbtx.RuntimeError::TimedOut(phase) => {
      tracker.finish("failed", "Timed out during " + phase)
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code timed out during the \{phase} phase — nothing partial is returned",
        structured=None,
      )
    }
    @mbtx.RuntimeError::GuestFailure(message) => {
      tracker.finish("failed", message)
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code guest process failed: " + message,
        structured=None,
      )
    }
    @mbtx.RuntimeError::ToolchainUnavailable(message) => {
      tracker.finish("failed", message)
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code toolchain unavailable: " + message,
        structured=None,
      )
    }
    @mbtx.RuntimeError::ProtocolFailure(reason) => {
      tracker.finish("failed", reason)
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code protocol failure: " + reason,
        structured=None,
      )
    }
    @mbtx.RuntimeError::Invalid(reason) => {
      tracker.finish("failed", reason)
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code invalid invocation: " + reason,
        structured=None,
      )
    }
    @mbtx.RuntimeError::Cancelled => {
      tracker.finish("failed", "Cancelled")
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code was cancelled before completing; no result was produced",
        structured=None,
      )
    }
    @mbtx.RuntimeError::Closed => {
      tracker.finish("failed", "Runtime closed")
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code runtime is closed",
        structured=None,
      )
    }
    error => {
      tracker.finish("failed", error.to_string())
      return @posoco.ToolOutcome::ToolReportedError(
        content="run_code failed: " + error.to_string(),
        structured=None,
      )
    }
  }
  self.traces[invocation_id] = result.calls.copy()
  // One append-only terminal fact per nested call: the enclosing run_code
  // call is the visible observer node, and these hang beneath it so flow
  // renderers can draw the guest's fan-out without fabricating states.
  for call in result.calls {
    let event : NestedCallEvent = {
      parent_call,
      request_id: call.request_id,
      name: call.name,
      arguments: call.arguments,
      outcome: call.outcome.to_json(),
    }
    for observer in self.call_observers {
      observer(event)
    }
  }
  match result.outcome {
    @protocol.Success(content~, structured~) => {
      tracker.finish("done", content)
      @posoco.ToolOutcome::Success(content~, structured~)
    }
    @protocol.Failure(code~, content~, structured~) => {
      tracker.finish("failed", code + ": " + content)
      @posoco.ToolOutcome::ToolReportedError(
        content=code + ": " + content,
        structured~,
      )
    }
  }
}

///|
pub impl @posoco.ToolCancellable for BunrakuExtension with fn cancel(
  self : BunrakuExtension,
  run_id~ : @kernel.RunId,
  effect_id : @kernel.EffectId,
  _reason : @kernel.CancelReason,
) -> @kernel.CancelDisposition {
  ignore(run_id)
  if self.runtime.cancel(effect_id.to_string()) {
    @kernel.CancelDisposition::Propagated
  } else {
    @kernel.CancelDisposition::NotPropagated
  }
}

///|
pub extend BunrakuExtension with @posoco.ToolCancellable::{cancel}

///|
pub impl @posoco.Lifecycle for BunrakuExtension with fn on_compose(
  self : BunrakuExtension,
  ctx : @posoco.CompositionView,
) -> Unit {
  self.tasks = ctx.tasks()
}

///|
pub impl @posoco.Lifecycle for BunrakuExtension with fn on_shutdown(
  self : BunrakuExtension,
) -> Unit {
  self.runtime.close()
}

///|
pub extend BunrakuExtension with @posoco.Lifecycle::{
  on_shutdown,
  on_start,
  on_compose,
}
