///|
/// Semantic Posoco `UiResourceDraft` (`posoco_ext_loop:jobs@1`) projection for
/// `posoco-ext-loop`. Hosts (TUI or desktop GUI) render this panel natively
/// without coupling to scheduler internals.

///|
pub fn loop_jobs_ui_resource_draft(
  jobs : Array[LoopJob],
  session_id~ : String = "",
) -> @posoco.UiResourceDraft {
  let mut active_count = 0
  let job_rows : Array[Json] = jobs.map(fn(job) {
    if job.status == "active" || job.status == "running" {
      active_count = active_count + 1
    }
    Json::object(
      Map::from_array([
        ("id", Json::string(job.id)),
        ("session_id", Json::string(job.session_id)),
        ("prompt", Json::string(job.prompt)),
        ("interval_ms", Json::number(job.interval_ms.to_double())),
        ("next_due_at_ms", Json::number(job.next_due_at_ms.to_double())),
        ("status", Json::string(job.status)),
        ("run_count", Json::number(job.run_count.to_double())),
        ("failure_count", Json::number(job.failure_count.to_double())),
      ]),
    )
  })
  let actions : Array[@posoco.UiActionSpec] = if jobs.is_empty() {
    []
  } else {
    [
      {
        id: "pause",
        label: "Pause",
        payload: @posoco.UiActionPayloadKind::JsonPayload,
      },
      {
        id: "resume",
        label: "Resume",
        payload: @posoco.UiActionPayloadKind::JsonPayload,
      },
      {
        id: "stop",
        label: "Stop",
        payload: @posoco.UiActionPayloadKind::JsonPayload,
      },
    ]
  }
  let scope = if session_id.is_empty() {
    @posoco.UiResourceScope::AgentScope
  } else {
    @posoco.UiResourceScope::SessionScope(id=session_id)
  }
  @posoco.UiResourceDraft::new(
    key="loop_jobs",
    kind=@posoco.UiResourceKind::custom(
      namespace_="posoco_ext_loop",
      name="jobs",
      schema_version=1,
    ),
    scope~,
    lifetime=@posoco.UiResourceLifetime::OwnerBound,
    title="Scheduled Loops",
    body=@posoco.UiResourceBody::Custom(
      Json::object(
        Map::from_array([
          ("surface", Json::string("panel")),
          ("job_count", Json::number(jobs.length().to_double())),
          ("active_count", Json::number(active_count.to_double())),
          ("jobs", Json::array(job_rows)),
        ]),
      ),
    ),
    actions~,
  )
}

///|
/// Snapshot live loop jobs and project them as `posoco_ext_loop:jobs@1`.
pub async fn LoopExtension::ui_resource_draft(
  self : LoopExtension,
) -> @posoco.UiResourceDraft {
  let jobs = self.snapshot()
  loop_jobs_ui_resource_draft(jobs, session_id=self.session_id.unwrap_or(""))
}
