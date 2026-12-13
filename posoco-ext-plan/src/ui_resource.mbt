///|
/// Semantic Posoco `UiResourceDraft` (`posoco_ext_plan:draft@1`) projection for
/// `posoco-ext-plan`. Hosts render planning/review UX natively (TUI modal,
/// desktop review surface, etc.) without duplicating plan state transitions.

///|
pub fn PlanMode::ui_resource_draft(self : PlanMode) -> @posoco.UiResourceDraft {
  let (status_str, plan_name, plan_text, title, actions) = match self.status {
    Off => ("off", "", "", "Plan", ([] : Array[@posoco.UiActionSpec]))
    Planning =>
      (
        "planning",
        "",
        self.draft,
        "Planning",
        [
          @posoco.UiActionSpec::{
            id: "exit",
            label: "Exit Plan Mode",
            payload: @posoco.UiActionPayloadKind::NoPayload,
          },
        ],
      )
    ReadyForApproval(name~, plan~) =>
      (
        "ready_for_approval",
        name,
        plan,
        if name.is_empty() {
          "Plan Review"
        } else {
          "Plan: " + name
        },
        [
          @posoco.UiActionSpec::{
            id: "approve",
            label: "Approve",
            payload: @posoco.UiActionPayloadKind::NoPayload,
          },
          @posoco.UiActionSpec::{
            id: "revise",
            label: "Revise",
            payload: @posoco.UiActionPayloadKind::JsonPayload,
          },
          @posoco.UiActionSpec::{
            id: "dismiss",
            label: "Dismiss",
            payload: @posoco.UiActionPayloadKind::NoPayload,
          },
        ],
      )
  }
  let scope = if self.session_name.is_empty() {
    @posoco.UiResourceScope::AgentScope
  } else {
    @posoco.UiResourceScope::SessionScope(id=self.session_name)
  }
  @posoco.UiResourceDraft::new(
    key="plan_draft",
    kind=@posoco.UiResourceKind::custom(
      namespace_="posoco_ext_plan",
      name="draft",
      schema_version=1,
    ),
    scope~,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title~,
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("review_surface")),
          ("status", Json::string(status_str)),
          ("plan_name", Json::string(plan_name)),
          ("plan", Json::string(plan_text)),
          ("draft", Json::string(self.draft)),
          ("session_name", Json::string(self.session_name)),
        ]),
      ),
    ),
    actions~,
  )
}
