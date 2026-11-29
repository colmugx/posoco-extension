///|
pub struct TeamExtension {
  priv service : TeamService
  priv mut ui_resources : @posoco.UiResources?
  priv mut sub_id : Int32?
  priv proposal_refs : Map[String, @posoco.UiResourceRef]
}

///|
pub fn TeamExtension::TeamExtension(
  service~ : TeamService = TeamService::new(),
) -> TeamExtension {
  {
    service,
    ui_resources: None,
    sub_id: None,
    proposal_refs: Map::from_array([]),
  }
}

///|
pub fn TeamExtension::service(self : TeamExtension) -> TeamService {
  self.service
}

///|
fn TeamExtension::publish_roster(self : TeamExtension) -> Unit {
  match self.ui_resources {
    Some(res) => ignore(res.publish(draft=self.service.roster_ui_draft()))
    None => ()
  }
}

///|
fn TeamExtension::publish_proposal(
  self : TeamExtension,
  proposal : RecruitProposal,
) -> Unit {
  match self.ui_resources {
    Some(res) =>
      match res.publish(draft=proposal_ui_draft(proposal)) {
        Ok(snap) => {
          let key = TEAM_PROPOSAL_KEY_PREFIX + proposal.proposal_id
          self.proposal_refs[key] = snap.resource
        }
        Err(_) => ()
      }
    None => ()
  }
}

///|
pub impl @posoco.Extension for TeamExtension with fn extension_id(
  _self : TeamExtension,
) -> String {
  TEAM_EXTENSION_ID
}

///|
pub impl @posoco.Extension for TeamExtension with fn manifest(
  self : TeamExtension,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id=TEAM_EXTENSION_ID,
    tools=[self],
    lifecycle=[self],
    requires=[@posoco.Capability::Ui],
  )
}

///|
pub impl @posoco.Lifecycle for TeamExtension with fn on_compose(
  self : TeamExtension,
  ctx : @posoco.CompositionView,
) -> Unit raise @posoco.CompositionError {
  self.ui_resources = ctx.ui_resources()
  match self.ui_resources {
    Some(res) => {
      ignore(
        res.set_action_handler(handler=invocation => {
          match
            self.service.apply_ui_action(invocation.action, invocation.payload) {
            Ok(Some(withdrawn_key)) => {
              match self.proposal_refs.get(withdrawn_key) {
                Some(r) => {
                  ignore(res.remove(resource=r))
                  self.proposal_refs.remove(withdrawn_key)
                }
                None => ()
              }
              Ok(())
            }
            Ok(None) => Ok(())
            Err(err) => Err(err)
          }
        }),
      )
      let sub = self.service.subscribe(fn(_snap) { self.publish_roster() })
      self.sub_id = Some(sub)
      self.publish_roster()
    }
    None => ()
  }
}

///|
pub impl @posoco.Lifecycle for TeamExtension with fn on_shutdown(
  self : TeamExtension,
) -> Unit {
  match self.sub_id {
    Some(id) => {
      self.service.unsubscribe(id)
      self.sub_id = None
    }
    None => ()
  }
  self.ui_resources = None
}

///|
fn team_tool_def(
  name : String,
  description : String,
  properties : Array[(String, Json)],
  required : Array[String],
) -> @posoco.ToolDef {
  let schema_fields : Array[(String, Json)] = [
    ("type", Json::string("object")),
    ("properties", Json::object(Map::from_array(properties))),
  ]
  if !required.is_empty() {
    schema_fields.push(
      ("required", Json::array(required.map(fn(r) { Json::string(r) }))),
    )
  }
  @posoco.ToolDef(
    name=@posoco.ToolName::unchecked(name),
    description~,
    input_schema=Json::object(Map::from_array(schema_fields)),
    owner=@posoco.OwnerId::unchecked(TEAM_EXTENSION_ID),
    policy=@posoco.ExecutionPolicy::Sequential,
    provenance=Some(TEAM_EXTENSION_ID),
  )
}

///|
pub impl @posoco.ToolProvider for TeamExtension with fn list_tools(
  _self : TeamExtension,
) -> Array[@posoco.ToolDef] {
  [
    team_tool_def(
      "team_list",
      "List all recruited team partners with their specialties, skills, visible workspaces, and models.",
      [],
      [],
    ),
    team_tool_def(
      "team_propose_recruit",
      "Suggest recruiting a new specialized partner to the user via an interactive Transcript Card.",
      [
        (
          "headline",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "reason",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "name",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "avatar",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "role_title",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "personality",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "system_prompt",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
        (
          "skills",
          Json::object(
            Map::from_array([
              ("type", Json::string("array")),
              (
                "items",
                Json::object(
                  Map::from_array([("type", Json::string("string"))]),
                ),
              ),
            ]),
          ),
        ),
        (
          "visible_workspaces",
          Json::object(
            Map::from_array([
              ("type", Json::string("array")),
              (
                "items",
                Json::object(
                  Map::from_array([("type", Json::string("string"))]),
                ),
              ),
            ]),
          ),
        ),
        (
          "model",
          Json::object(Map::from_array([("type", Json::string("string"))])),
        ),
      ],
      ["headline", "reason", "name"],
    ),
  ]
}

///|
pub impl @posoco.ToolProvider for TeamExtension with fn execute(
  self : TeamExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let name = ctx.name.to_string()
  match name {
    "team_list" => {
      let snap = self.service.snapshot()
      let lines : Array[String] = []
      if snap.members.is_empty() {
        lines.push("No team partners recruited yet.")
      } else {
        for m in snap.members {
          lines.push("- \{m.id}: \{m.name} (\{m.role_title})")
        }
      }
      @posoco.ToolOutcome::Success(
        content=lines.join("\n"),
        structured=Some(snap.to_roster_body_json()),
      )
    }
    "team_propose_recruit" => {
      let fields = match ctx.arguments {
        Json::Object(f) => f
        _ =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="team_propose_recruit requires an object",
            structured=None,
          )
      }
      let headline = opt_str(fields, "headline").unwrap_or("Recruit suggestion")
      let reason = opt_str(fields, "reason").unwrap_or("")
      let cand_name = match opt_str(fields, "name") {
        Some(v) => v
        None =>
          return @posoco.ToolOutcome::ToolReportedError(
            content="team_propose_recruit requires 'name'",
            structured=None,
          )
      }
      let candidate : RecruitMemberInput = {
        id: None,
        name: cand_name,
        avatar: opt_str(fields, "avatar").unwrap_or("sparkles"),
        role_title: opt_str(fields, "role_title").unwrap_or(""),
        personality: match fields.get("personality") {
          Some(Json::String(s)) => s
          _ => ""
        },
        system_prompt: match fields.get("system_prompt") {
          Some(Json::String(s)) => s
          _ => ""
        },
        skills: str_array(fields, "skills"),
        visible_workspaces: match fields.get("visible_workspaces") {
          Some(_) => str_array(fields, "visible_workspaces")
          None => ["*"]
        },
        model: opt_str(fields, "model"),
        effort: opt_str(fields, "effort"),
        backend: TeamBackend::from_json(fields.get("backend")),
        metadata: None,
      }
      match self.service.propose_recruit(headline~, reason~, candidate~) {
        Ok(proposal) => {
          self.publish_proposal(proposal)
          @posoco.ToolOutcome::Success(
            content="Recruit proposal '\{proposal.proposal_id}' presented to the user.",
            structured=Some(proposal.to_card_body_json()),
          )
        }
        Err(err) =>
          @posoco.ToolOutcome::ToolReportedError(
            content="team_propose_recruit: \{err}",
            structured=None,
          )
      }
    }
    _ =>
      raise @posoco.RuntimeError::UnknownTool(
        "posoco_ext_team: unknown tool '\{name}'",
      )
  }
}

///|
pub extend TeamExtension with @posoco.Extension::{extension_id, manifest}

///|
pub extend TeamExtension with @posoco.Lifecycle::{
  on_compose,
  on_shutdown,
  on_start,
}

///|
pub extend TeamExtension with @posoco.ToolProvider::{execute, list_tools}
