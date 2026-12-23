///|
fn action_call(name : String, action : String?) -> @posoco.ToolCall {
  let args : Map[String, Json] = Map::from_array([])
  match action {
    Some(value) => args["action"] = Json::string(value)
    None => ()
  }
  @posoco.ToolCall::{
    call_id: @posoco.CallId::unchecked("call-category"),
    name: @posoco.ToolName::unchecked(name),
    arguments: Json::object(args),
  }
}

///|
fn forme_like_category(args : Json) -> String {
  match args {
    Json::Object(fields) =>
      match fields.get("action") {
        Some(Json::String("inspect")) => "read"
        _ => "write"
      }
    _ => "write"
  }
}

///|
test "register_tool_category validates categories and rejects conflicts" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
  )
  assert_true(policy.register_tool_category("browser_eval", "write") is Ok(_))
  assert_true(policy.register_tool_category("browser_eval", "write") is Ok(_))
  assert_true(policy.register_tool_category("bash", "read") is Err(_))
  assert_true(policy.register_tool_category("write", "read") is Err(_))
  assert_true(policy.register_tool_category("", "read") is Err(_))
  assert_true(policy.register_tool_category("x", "unknown") is Err(_))
  assert_true(policy.register_tool_category("x", "semantic-risk") is Err(_))
  assert_true(policy.register_tool_category("x", "escalated") is Err(_))
  assert_true(policy.register_tool_category("x", "") is Err(_))
  assert_true(policy.register_tool_category("browser_eval", "read") is Err(_))
  assert_true(
    policy.register_tool_classifier("browser_eval", forme_like_category)
    is Err(_),
  )
}

///|
test "register_tool_classifier rejects built-ins and duplicate rules" {
  let policy = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
  )
  assert_true(
    policy.register_tool_classifier("bash", forme_like_category) is Err(_),
  )
  assert_true(
    policy.register_tool_classifier("read", forme_like_category) is Err(_),
  )
  assert_true(
    policy.register_tool_classifier("", forme_like_category) is Err(_),
  )
  assert_true(
    policy.register_tool_classifier("scena_forme", forme_like_category) is Ok(_),
  )
  assert_true(
    policy.register_tool_classifier("scena_forme", forme_like_category)
    is Err(_),
  )
  assert_true(policy.register_tool_category("scena_forme", "write") is Err(_))
}

///|
async test "registered categories govern ReadOnly Interactive and Yolo" {
  let ro = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(ReadOnly)
  assert_true(ro.register_tool_category("browser_read_page", "read") is Ok(_))
  assert_true(ro.register_tool_category("browser_eval", "write") is Ok(_))
  assert_true(
    ro.before_tool(test_call("browser_read_page"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    ro.before_tool(test_call("browser_eval")) is @posoco.ToolDecision::Reject(_),
  )

  let source = ScriptedApproval::{ decision: AllowSession, asked: 0, }
  let interactive = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    interactive.register_tool_category("browser_eval", "write") is Ok(_),
  )
  let first = interactive.before_tool(test_call("browser_eval"))
  assert_true(first is @posoco.ToolDecision::ApproveAfterConsent(..))
  assert_eq(source.asked, 1)
  let second = interactive.before_tool(test_call("browser_eval"))
  assert_true(second is @posoco.ToolDecision::ApproveAfterConsent(..))
  assert_eq(source.asked, 1)

  let yolo_source = ScriptedApproval::{
    decision: Deny(reason="must not be consulted"),
    asked: 0,
  }
  let yolo = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Yolo,
    approval=Some(yolo_source as &ApprovalSource),
  )
  assert_true(yolo.register_tool_category("browser_eval", "write") is Ok(_))
  assert_true(
    yolo.before_tool(test_call("browser_eval"))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(yolo_source.asked, 0)
}

///|
async test "argument classifier splits mixed tools and fails closed on bad output" {
  let ro = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(ReadOnly)
  assert_true(
    ro.register_tool_classifier("scena_forme", forme_like_category) is Ok(_),
  )
  assert_true(
    ro.before_tool(action_call("scena_forme", Some("inspect")))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_true(
    ro.before_tool(action_call("scena_forme", Some("set_mcp")))
    is @posoco.ToolDecision::Reject(_),
  )
  assert_true(
    ro.before_tool(action_call("scena_forme", None))
    is @posoco.ToolDecision::Reject(_),
  )

  let source = ScriptedApproval::{ decision: AllowOnce, asked: 0, }
  let interactive = @posoco-ext-permission.PermissionPolicy::PermissionPolicy(
    Interactive,
    approval=Some(source as &ApprovalSource),
  )
  assert_true(
    interactive.register_tool_classifier("scena_forme", forme_like_category)
    is Ok(_),
  )
  assert_true(
    interactive.before_tool(action_call("scena_forme", Some("inspect")))
    is @posoco.ToolDecision::Approve(_),
  )
  assert_eq(source.asked, 0)
  assert_true(
    interactive.before_tool(action_call("scena_forme", Some("set_model")))
    is @posoco.ToolDecision::ApproveAfterConsent(..),
  )
  assert_eq(source.asked, 1)

  let bad_classifier = fn(_args : Json) -> String { "banana" }
  assert_true(
    ro.register_tool_classifier("broken_tool", bad_classifier) is Ok(_),
  )
  assert_true(
    ro.before_tool(test_call("broken_tool")) is @posoco.ToolDecision::Reject(_),
  )
}
