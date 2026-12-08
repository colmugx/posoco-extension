///|
/// Regressions for overlapping profile activation, header-only compact
/// restoration, and full-spectrum on-demand capability mounting (Operations
/// prompt + skills + MCP servers + deferred extension manuals).

///|
async test "overlapping_profiles_inject_each_extension_manual_once" {
  let profiles = Profiles::build(
    manifests=[
      parsed_manifest("research", exts=["web", "memory"]),
      parsed_manifest("deep", exts=["web", "memory", "database"]),
    ],
    defer_set=["web", "memory", "database"],
    captured_prompts=Map::from_array([
      ("web", "UNIQUE_WEB_MANUAL"),
      ("memory", "UNIQUE_MEMORY_MANUAL"),
      ("database", "UNIQUE_DATABASE_MANUAL"),
    ]),
    attribution=Map::from_array([]),
  )
  let messages : Array[@posoco.Message] = [
    assistant_with_calls([
      activate_call("c1", profile="research"),
      activate_call("c2", profile="deep"),
    ]),
    tool_result("c1", "activated: research"),
    tool_result("c2", "activated: deep"),
  ]
  let output = profiles.before_model(messages)
  assert_eq(output.length(), 5)
  let first = match output[3] {
    @posoco.Message::UserMessage(content~) =>
      match content {
        [@posoco.Content::Text(text), ..] => text
        _ => ""
      }
    _ => ""
  }
  let second = match output[4] {
    @posoco.Message::UserMessage(content~) =>
      match content {
        [@posoco.Content::Text(text), ..] => text
        _ => ""
      }
    _ => ""
  }
  assert_true(first.contains("UNIQUE_WEB_MANUAL"))
  assert_true(first.contains("UNIQUE_MEMORY_MANUAL"))
  assert_false(first.contains("UNIQUE_DATABASE_MANUAL"))
  assert_true(second.contains("UNIQUE_DATABASE_MANUAL"))
  assert_false(second.contains("UNIQUE_WEB_MANUAL"))
  assert_false(second.contains("UNIQUE_MEMORY_MANUAL"))
}

///|
async test "compact_header_only_profile_rehydrates_manual_without_new_activation" {
  let profiles = Profiles::build(
    manifests=[parsed_manifest("research", exts=["web"])],
    defer_set=["web"],
    captured_prompts=Map::from_array([("web", "WEB_MANUAL_RESTORED")]),
    attribution=Map::from_array([]),
  )
  let messages : Array[@posoco.Message] = [
    user_msg("profile research activated"),
  ]
  let output = profiles.before_model(messages)
  assert_eq(output.length(), 1)
  match output[0] {
    @posoco.Message::UserMessage(content~) =>
      match content {
        [@posoco.Content::Text(text), ..] => {
          assert_true(text.has_prefix("profile research activated"))
          assert_true(text.contains("WEB_MANUAL_RESTORED"))
        }
        _ => fail("missing restored text")
      }
    _ => fail("missing restored activation message")
  }
}

///|
async test "direct_profile_command_rejects_unknown_id_before_submitting" {
  let sink = RecordingActivationSink::{ calls: [], failure: None, }
  let profiles = Profiles::build(
    manifests=[parsed_manifest("research")],
    defer_set=[],
    captured_prompts=Map::from_array([]),
    attribution=Map::from_array([]),
    activation_sink=Some(sink),
  )
  match
    profiles.invoke(
      "profiles",
      Json::object(
        Map::from_array([
          ("profile", Json::string("missing")),
          ("session_id", Json::string("s1")),
        ]),
      ),
    ) {
    @posoco.CommandOutcome::Failure(reason~) =>
      assert_true(reason.contains("unknown profile"))
    _ => fail("unknown profile must fail without submitting")
  }
  assert_eq(sink.calls.length(), 0)
}

///|
async test "full_spectrum_profile_injects_prompt_skills_mcp_and_exts_once" {
  let ui_expert = ProfileManifest(
    id="design-ui-designer",
    name="UI Designer",
    description="Design pixel-accurate native UI components",
    exts=["cetas_ext_genui"],
    skills=["impeccable", "animate"],
    mcp_servers=["figma"],
    prompt=Some(
      "## Core Mission\nDeliver production-ready native layouts.\n## Critical Rules\n1. Never hardcode colors.",
    ),
    category=Some("design"),
    user_invoked_only=true,
  )
  let motion_expert = ProfileManifest(
    id="design-motion",
    name="Motion Specialist",
    description="Choreograph spring animations",
    exts=["cetas_ext_genui"],
    skills=["animate", "polish"],
    mcp_servers=["figma", "lottie"],
    prompt=Some("## Core Mission\nCraft 60fps transitions."),
    category=Some("design"),
    user_invoked_only=false,
  )
  let profiles = Profiles::build(
    manifests=[ui_expert, motion_expert],
    defer_set=["cetas_ext_genui", "posoco_ext_mcp"],
    captured_prompts=Map::from_array([
      ("cetas_ext_genui", "GENUI_MANUAL"),
      ("posoco_ext_mcp", "MCP_BRIDGE_MANUAL"),
    ]),
    skill_prompts=Map::from_array([
      ("impeccable", "SKILL_IMPECCABLE_BODY"),
      ("animate", "SKILL_ANIMATE_BODY"),
    ]),
    skill_resolver=Some(fn(name) {
      if name == "polish" {
        Some("SKILL_POLISH_BODY")
      } else {
        None
      }
    }),
    mcp_prompts=Map::from_array([("figma", "MCP_FIGMA_SCHEMA")]),
    mcp_resolver=Some(fn(server) {
      if server == "lottie" {
        Some("MCP_LOTTIE_SCHEMA")
      } else {
        None
      }
    }),
    attribution=Map::from_array([]),
  )
  // `user_invoked_only: true` stays out of the Turn-1 system prompt menu
  let menu = profiles.system_prompt()
  assert_false(menu.contains("design-ui-designer"))
  assert_true(menu.contains("design-motion"))

  let messages : Array[@posoco.Message] = [
    assistant_with_calls([
      activate_call("c1", profile="design-ui-designer"),
      activate_call("c2", profile="design-motion"),
    ]),
    tool_result("c1", "activated: design-ui-designer"),
    tool_result("c2", "activated: design-motion"),
  ]
  let output = profiles.before_model(messages)
  assert_eq(output.length(), 5)
  let first = match output[3] {
    @posoco.Message::UserMessage(content~) =>
      match content {
        [@posoco.Content::Text(text), ..] => text
        _ => ""
      }
    _ => ""
  }
  let second = match output[4] {
    @posoco.Message::UserMessage(content~) =>
      match content {
        [@posoco.Content::Text(text), ..] => text
        _ => ""
      }
    _ => ""
  }
  assert_true(first.contains("Deliver production-ready native layouts."))
  assert_true(first.contains("GENUI_MANUAL"))
  assert_true(first.contains("MCP_BRIDGE_MANUAL"))
  assert_true(first.contains("SKILL_IMPECCABLE_BODY"))
  assert_true(first.contains("SKILL_ANIMATE_BODY"))
  assert_true(first.contains("MCP_FIGMA_SCHEMA"))

  // Second overlapping profile injects its own operational prompt + new skill
  // ("polish") + new MCP server ("lottie"), without re-injecting GENUI_MANUAL,
  // SKILL_ANIMATE_BODY, or MCP_FIGMA_SCHEMA.
  assert_true(second.contains("Craft 60fps transitions."))
  assert_true(second.contains("SKILL_POLISH_BODY"))
  assert_true(second.contains("MCP_LOTTIE_SCHEMA"))
  assert_false(second.contains("GENUI_MANUAL"))
  assert_false(second.contains("SKILL_ANIMATE_BODY"))
  assert_false(second.contains("MCP_FIGMA_SCHEMA"))
}
