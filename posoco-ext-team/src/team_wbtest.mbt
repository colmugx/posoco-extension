///|
async test "team extension supports manual recruit and auto-recruit Transcript Card acceptance" {
  let svc = TeamService::new()
  let ext = TeamExtension::TeamExtension(service=svc)
  let agent = @posoco.Agent(
    exts=[
      @tk.tk_ext(id="model", model=Some(@tk.ScriptedModel([]))),
      ext as &@posoco.Extension,
    ],
    config=@posoco.agent_config(),
    events=@posoco.EventSystem(),
  )
  let host = agent.ui_host()
  let base = host.snapshot().unwrap()
  assert_eq(base.resources.length(), 1)
  assert_eq(base.resources[0].resource.key, TEAM_ROSTER_KEY)

  // Auto-recruit tool emits a recruit_proposal Transcript Card.
  let propose_call = @tk.tk_tool_call_ctx(
    name="team_propose_recruit",
    arguments=Json::object(
      Map::from_array([
        ("headline", Json::string("面试到一位前端调优乐手")),
        (
          "reason",
          Json::string("帮你解决跨仓库 UI 布局与动效难题"),
        ),
        ("name", Json::string("Yuzu")),
        ("role_title", Json::string("UI Craftsman")),
        (
          "skills",
          Json::array([Json::string("impeccable"), Json::string("animate")]),
        ),
      ]),
    ),
  )
  match ext.execute(propose_call) {
    @posoco.ToolOutcome::Success(..) => ()
    other => fail("expected Success, got \{repr(other)}")
  }
  let with_card = host.snapshot().unwrap()
  assert_eq(with_card.resources.length(), 2)
  let mut card_snap : @posoco.UiResourceSnapshot? = None
  for r in with_card.resources {
    if r.resource.key == "recruit:proposal-1" {
      card_snap = Some(r)
    }
  }
  let card = card_snap.unwrap()

  // User accepts the Transcript Card -> member recruited & card stays settled!
  let accept_req : @posoco.UiActionRequest = {
    resource: card.resource,
    action: "proposal.accept",
    expected_revision: card.revision,
    request_id: "req-accept-1",
    payload: Some(
      Json::object(
        Map::from_array([("proposal_id", Json::string("proposal-1"))]),
      ),
    ),
  }
  assert_true(host.dispatch(request=accept_req) is Ok(_))
  assert_eq(svc.snapshot().members.length(), 1)
  assert_eq(svc.snapshot().members[0].name, "Yuzu")
  let after = host.snapshot().unwrap()
  assert_eq(after.resources.length(), 2)
  let mut settled_card : @posoco.UiResourceSnapshot? = None
  for r in after.resources {
    if r.resource.key == "recruit:proposal-1" {
      settled_card = Some(r)
    }
  }
  let settled = settled_card.unwrap()
  assert_eq(settled.actions.length(), 0)
  match settled.body {
    @posoco.UiResourceBody::Custom(Json::Object(fields)) =>
      assert_eq(fields.get("status"), Some(Json::string("accepted")))
    _ => fail("expected Custom JSON body with status=accepted")
  }
}
