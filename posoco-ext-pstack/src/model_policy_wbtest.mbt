///|
test "normalize_model_ref maps portable aliases and preserves host slot ids" {
  assert_eq(normalize_model_ref(""), PSTACK_MODEL_INHERIT_PARENT)
  assert_eq(normalize_model_ref("inherit"), PSTACK_MODEL_INHERIT_PARENT)
  assert_eq(normalize_model_ref("Inherit-Parent"), PSTACK_MODEL_INHERIT_PARENT)
  assert_eq(normalize_model_ref("parent"), PSTACK_MODEL_INHERIT_PARENT)
  assert_eq(normalize_model_ref("default"), PSTACK_MODEL_INHERIT_PARENT)
  assert_eq(normalize_model_ref("AUTO"), PSTACK_MODEL_AUTO)
  assert_eq(normalize_model_ref("  openai/gpt-5.4  "), "openai/gpt-5.4")
}

///|
test "normalize_effort strips placeholders and lowercases concrete values" {
  assert_eq(normalize_effort(""), None)
  assert_eq(normalize_effort("auto"), None)
  assert_eq(normalize_effort("inherit-parent"), None)
  assert_eq(normalize_effort("HIGH"), Some("high"))
}

///|
test "PstackModelPolicy round-trips through JSON and resolves defaults" {
  let raw =
    #|{
    #|  "version": 1,
    #|  "default_manager": "magpie",
    #|  "roles": {
    #|    "Planner": { "model": "anthropic/claude-opus-4-6", "effort": "HIGH" },
    #|    "Reviewer": "inherit"
    #|  }
    #|}
  let policy = match PstackModelPolicy::parse(raw) {
    Ok(p) => p
    Err(msg) => fail(msg)
  }
  let planner = match policy.resolve_role("planner") {
    Some(c) => c
    None => fail("missing planner role")
  }
  assert_eq(planner.model, "anthropic/claude-opus-4-6")
  assert_eq(planner.effort, Some("high"))
  assert_eq(planner.manager, Some("magpie"))
  let reviewer = match policy.resolve_role("reviewer") {
    Some(c) => c
    None => fail("missing reviewer role")
  }
  assert_eq(reviewer.model, PSTACK_MODEL_INHERIT_PARENT)
  assert_eq(reviewer.effort, None)
  let reparsed = PstackModelPolicy::parse(policy.to_json().stringify())
  assert_true(reparsed is Ok(_))
  assert_true(policy.render_prompt_section().contains("## PStack Model Policy"))
}

///|
test "validate_model_policy rejects unknown slots and unsupported efforts" {
  let available : Array[PstackModelOption] = [
    {
      manager: "magpie",
      slot_id: "anthropic/claude-sonnet-4-6",
      vendor: "anthropic",
      family: "claude-4.6",
      efforts: ["low", "medium", "high"],
      default_effort: Some("medium"),
    },
  ]
  let bad_slot : PstackModelPolicy = {
    version: PSTACK_MODEL_POLICY_VERSION,
    default_manager: None,
    roles: {
      "implementer": { model: "missing/slot", effort: None, manager: None, },
    },
  }
  assert_true(validate_model_policy(bad_slot, available) is Err(_))
  let bad_effort : PstackModelPolicy = {
    version: PSTACK_MODEL_POLICY_VERSION,
    default_manager: None,
    roles: {
      "implementer": {
        model: "anthropic/claude-sonnet-4-6",
        effort: Some("xhigh"),
        manager: Some("magpie"),
      },
    },
  }
  assert_true(validate_model_policy(bad_effort, available) is Err(_))
  let ok_policy : PstackModelPolicy = {
    version: PSTACK_MODEL_POLICY_VERSION,
    default_manager: Some("magpie"),
    roles: {
      "implementer": {
        model: "anthropic/claude-sonnet-4-6",
        effort: Some("high"),
        manager: Some("magpie"),
      },
      "researcher": {
        model: PSTACK_MODEL_INHERIT_PARENT,
        effort: None,
        manager: None,
      },
    },
  }
  assert_true(validate_model_policy(ok_policy, available) is Ok(_))
}

///|
test "default_policy_path joins under .posoco" {
  assert_eq(
    default_policy_path("/Users/alice"),
    "/Users/alice/.posoco/pstack-models.json",
  )
  assert_eq(
    default_policy_path("/Users/alice/"),
    "/Users/alice/.posoco/pstack-models.json",
  )
}
