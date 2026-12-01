///|
pub impl @posoco.Extension for SubagentTools with fn extension_id(
  _self : SubagentTools,
) -> String {
  "posoco_ext_subagent"
}

///|
/// Port contributions: the tool provider, the `before_model` hook that
/// observes delivered background outcomes at the delivery point (it never
/// injects — core owns delivery through the session inbox), the observer
/// that tracks the parent session and (policy-gated) requests wakeup on the
/// core ready projection, and the lifecycle that captures the composed task
/// and wakeup capabilities. The prompt section guides when to delegate.
/// `requires` gates both: the capabilities read
/// `Some` only because they are declared here.
pub impl @posoco.Extension for SubagentTools with fn manifest(
  self : SubagentTools,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id="posoco_ext_subagent",
    tools=[self],
    hooks=[self as &@posoco.PipelineHook],
    observers=[self as &@posoco.Observer],
    lifecycle=[self as &@posoco.Lifecycle],
    prompt_contributors=[self as &@posoco.SystemPromptContributor],
    requires=[@posoco.Capability::Tasks, @posoco.Capability::Wakeup],
  )
}

///|
/// Stable guidance for the parent model. Children do not compose this tool.
pub impl @posoco.SystemPromptContributor for SubagentTools with fn system_prompt(
  _self : SubagentTools,
) -> String {
  (
    #|## When to use a separate context
    #|- Use `subagent` proactively for open-ended multi-file exploration, long-log diagnosis, or independent hypothesis checks. Prefer `kind="explore"` for read-only investigation when it is listed. Ask for concise findings and file/line references, not a raw transcript.
    #|- Keep small, well-scoped tasks in this session. For deterministic bulk scans or filtering, prefer `run_code` (Bunraku) when available rather than delegating the loop.
  )
}
