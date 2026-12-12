///|
/// Self-report GoalRunner's port contributions to the agent composer.
pub impl @posoco.Extension for GoalRunner with fn extension_id(_self) -> String {
  "posoco_ext_goal"
}

///|
/// Declare the ports GoalRunner contributes: ToolProvider (plan rewriting)
/// and Observer (turn/token accounting, tool-repetition tracking). There is
/// no SystemPromptContributor — core 0.13.0 assembles the system prompt once
/// per Agent lifetime — so the charter rides the first working turn's user
/// input instead. The same `self` reference appears under every field so the
/// views share one state machine; goal-run turn inputs are driven by
/// `execute`, not by a pipeline hook.
pub impl @posoco.Extension for GoalRunner with fn manifest(self) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id="posoco_ext_goal",
    tools=[self],
    observers=[self],
    lifecycle=[self],
    commands=[self],
    // CompositionView only exposes capabilities explicitly declared here.
    // Decision is optional even when declared: no provider => None.
    requires=if self.options.enable_semantic_advice {
      [@posoco.Capability::Decision]
    } else {
      []
    },
  )
}

///|
/// Expose Extension methods on GoalRunner for dot-syntax callers and so
/// `&GoalRunner` coerces to `&@posoco.Extension` when placed in an
/// `Array[&@posoco.Extension]`.
pub extend GoalRunner with @posoco.Extension::{extension_id, manifest}

///|
/// Convenience factory: a GoalRunner with default options for the given
/// goal condition. Hosts that need budgets or custom markers build
/// `GoalOptions::default(goal_condition~)` and construct `GoalRunner`
/// directly.
pub fn goal_extension(goal_condition~ : String) -> GoalRunner {
  GoalRunner(options=GoalOptions::default(goal_condition~))
}

///|
/// Interactive desktop/CLI factory: enables automatic independent verification
/// turns (`SelfVerifyFallback`) so claiming completion always triggers a real
/// verification round (and auto-rework on gaps) even when no custom external
/// `GoalVerifier` is attached.
pub fn goal_interactive_extension(
  goal_condition~ : String,
  checklist~ : Array[String] = [],
  max_turns~ : Int32 = 20,
) -> GoalRunner {
  let opts = GoalOptions::default(goal_condition~)
  opts.budget.max_turns = max_turns
  for item in checklist {
    opts.completion_checklist.push(item)
  }
  opts.verification_policy = GoalVerificationPolicy::SelfVerifyFallback
  GoalRunner(options=opts)
}

///|
/// Optional DecisionPort composition, never a required capability.
/// Semantic evaluation is opt-in because it can disclose claim text to
/// the configured provider. Unavailable providers are a normal state.
pub impl @posoco.Lifecycle for GoalRunner with fn on_compose(
  self : GoalRunner,
  ctx : @posoco.CompositionView,
) -> Unit raise @posoco.CompositionError {
  if self.options.enable_semantic_advice {
    match ctx.decision() {
      Some(port) => self.set_decision_adviser(port)
      None => ()
    }
  }
}

///|
pub impl @posoco.Lifecycle for GoalRunner with fn on_shutdown(self : GoalRunner) -> Unit {
  self.adviser = None
}

///|
pub extend GoalRunner with @posoco.Lifecycle::{
  on_compose,
  on_start,
  on_shutdown,
}
