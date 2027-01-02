///|
/// Agile Team composition preset built directly on `posoco-ext-board` and
/// `posoco-ext-team`, pre-configuring PO / SM / RD / SET / TE roles and
/// mapping Agile ticket fields into core `BoardTask.metadata`.

///|
pub fn agile_team_member_presets() -> Array[@core_team.RecruitMemberInput] {
  [
    @core_team.RecruitMemberInput::new(
      id="agile-po",
      name="PO",
      avatar="clipboard",
      role_title="Product Owner",
      personality="Clear, user-focused, prioritizes scope and acceptance criteria.",
      system_prompt="You clarify user stories, definition of done, and task priority for the agile team.",
      skills=["planning", "requirements"],
      metadata=Json::object(
        Map::from_array([("agile_role", Json::string("PO"))]),
      ),
    ),
    @core_team.RecruitMemberInput::new(
      id="agile-sm",
      name="SM",
      avatar="compass",
      role_title="Scrum Master",
      personality="Calm, systematic, unblocks dependencies and tracks sprint flow.",
      system_prompt="You coordinate dependencies, unblock stalled tickets, and keep board stages moving cleanly.",
      skills=["facilitation", "board"],
      metadata=Json::object(
        Map::from_array([("agile_role", Json::string("SM"))]),
      ),
    ),
    @core_team.RecruitMemberInput::new(
      id="agile-rd",
      name="RD",
      avatar="code",
      role_title="Developer",
      personality="Pragmatic, clean-code oriented, verifies changes thoroughly.",
      system_prompt="You implement scoped engineering tickets cleanly and supply clear verification notes.",
      skills=["coding", "refactoring"],
      metadata=Json::object(
        Map::from_array([("agile_role", Json::string("RD"))]),
      ),
    ),
    @core_team.RecruitMemberInput::new(
      id="agile-set",
      name="SET",
      avatar="flask",
      role_title="Software Engineer in Test",
      personality="Detail-oriented, builds deterministic automated test coverage.",
      system_prompt="You design and run automated regression, integration, and edge-case tests.",
      skills=["testing", "automation"],
      metadata=Json::object(
        Map::from_array([("agile_role", Json::string("SET"))]),
      ),
    ),
    @core_team.RecruitMemberInput::new(
      id="agile-te",
      name="TE",
      avatar="shield",
      role_title="Test Engineer",
      personality="User-advocate, catches real-world usability and verification gaps.",
      system_prompt="You perform end-to-end acceptance review and report clear verification evidence.",
      skills=["qa", "review"],
      metadata=Json::object(
        Map::from_array([("agile_role", Json::string("TE"))]),
      ),
    ),
  ]
}

///|
/// Seed a `posoco-ext-team` `TeamService` with the full Agile preset roles
/// (idempotent: skips roles already present).
pub fn bootstrap_agile_team(service : @core_team.TeamService) -> Unit {
  for preset in agile_team_member_presets() {
    ignore(service.recruit_member(preset))
  }
}

///|
fn map_agile_stage_to_core(
  stage : @domain.BoardStage,
) -> @core_board.TaskStatus {
  match stage {
    Created | Refining => @core_board.TaskStatus::Backlog
    Ready => @core_board.TaskStatus::Todo
    Running | Verification => @core_board.TaskStatus::InProgress
    Review => @core_board.TaskStatus::Review
    Suspended => @core_board.TaskStatus::Paused
    Done => @core_board.TaskStatus::Done
    Cancelled => @core_board.TaskStatus::Cancelled
  }
}

///|
fn map_agile_priority_to_core(
  priority : @domain.BoardPriority,
) -> @core_board.TaskPriority {
  match priority {
    Low => @core_board.TaskPriority::Low
    Normal => @core_board.TaskPriority::Normal
    High => @core_board.TaskPriority::High
    Critical => @core_board.TaskPriority::Critical
  }
}

///|
/// Project an Agile ticket onto a domain-agnostic `posoco-ext-board` `BoardTask`
/// while preserving all Agile-specific metadata losslessly.
pub fn agile_task_to_core_board_task(
  task : @domain.BoardTask,
) -> @core_board.BoardTask {
  let meta = Json::object(
    Map::from_array([
      ("agile_stage", Json::string(@debug.to_string(task.stage))),
      ("user_story", Json::string(task.user_story)),
      (
        "definition_of_done",
        Json::array(task.definition_of_done.map(fn(s) { Json::string(s) })),
      ),
      (
        "implementation_suggestions",
        Json::string(task.implementation_suggestions),
      ),
      (
        "required_roles",
        Json::array(
          task.required_roles.map(fn(r) { Json::string(@debug.to_string(r)) }),
        ),
      ),
    ]),
  )
  let assignee = if task.assignments.is_empty() {
    None
  } else {
    Some(task.assignments[0].member_id)
  }
  let model = match task.model {
    Some(m) => Some(m.slot)
    None => None
  }
  {
    id: task.id.value,
    title: task.title,
    description: task.description,
    status: map_agile_stage_to_core(task.stage),
    priority: map_agile_priority_to_core(task.priority),
    workspace: None,
    session_id: None,
    origin_session_id: None,
    assignee_id: assignee,
    parent_id: None,
    dependencies: task.dependencies.map(fn(d) { d.value }),
    model,
    schedule: @core_board.TaskSchedule::Immediate,
    result_summary: None,
    metadata: Some(meta),
    created_at_ms: task.created_at_ms,
    updated_at_ms: task.updated_at_ms,
  }
}
