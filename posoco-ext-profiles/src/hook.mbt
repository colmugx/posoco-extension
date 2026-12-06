///|
/// before_model injection: the activation point. Every pending
/// activation — an `activate_profile` success whose header line is not yet
/// in the transcript — gets exactly one UserMessage appended here. The
/// `ProfilesActivated` event fires at this injection point too: the activation
/// knowledge lives in the hook, not in the tool's execute.

///|
/// Append one activation message per pending id. Idempotence is entirely
/// `find_pending_activations`' subtraction against the transcript scan; this
/// function keeps no memory and is safe to re-run before every model
/// request within a run.
impl @posoco.PipelineHook for Profiles with fn before_model(
  self : Profiles,
  messages : Array[@posoco.Message],
) -> Array[@posoco.Message] {
  // Compact may retain the frozen activation header but discard the manual.
  // Restore header-only records before processing new activations so resumed
  // model calls do not silently lose the instructions they depend on.
  for i, message in messages {
    match message {
      @posoco.Message::UserMessage(content~) =>
        match content {
          [@posoco.Content::Text(text), ..] =>
            for entry in self.entries() {
              if text == activation_header(entry.id) {
                messages[i] = self.activation_message(entry.id)
                break
              }
            }
          _ => ()
        }
      _ => ()
    }
  }
  let disclosed : Set[String] = Set([])
  let disclosed_skills : Set[String] = Set([])
  let disclosed_mcp : Set[String] = Set([])
  for profile_id in scan_activated_profiles(messages) {
    match self.find_entry(profile_id) {
      Some(entry) => {
        for ext_id in entry.members {
          disclosed.insert(ext_id)
        }
        for skill_name in entry.skills {
          disclosed_skills.insert(skill_name)
        }
        for server_name in entry.mcp_servers {
          disclosed_mcp.insert(server_name)
        }
      }
      None => ()
    }
  }
  for id in find_pending_activations(messages) {
    match self.find_entry(id) {
      Some(entry) => {
        messages.push(
          self.activation_message_with_disclosed(
            id,
            disclosed,
            disclosed_skills~,
            disclosed_mcp~,
          ),
        )
        for ext_id in entry.members {
          disclosed.insert(ext_id)
        }
        for skill_name in entry.skills {
          disclosed_skills.insert(skill_name)
        }
        for server_name in entry.mcp_servers {
          disclosed_mcp.insert(server_name)
        }
        self.publish_activated(id)
      }
      None => ()
    }
  }
  messages
}

///|
pub extend Profiles with @posoco.PipelineHook::{
  on_post_event,
  on_turn_begin,
  before_tool,
  on_turn_end,
}

///|
/// The one activation message both the meta-tool path and the manual
/// `/profiles` path converge on: one template, one invariant — "activated"
/// means this message exists in the transcript. First line is
/// the frozen header, then a blank line, then the manual.
///
/// Coverage = prompt + defer_set ∩ members + skills + mcp_servers, preventing
/// resident prompt sections from being re-injected: deferred members get their
/// captured manual text in fixed member order (catalog-independent);
/// members outside the deferral are already resident and only listed, never
/// re-injected.
fn Profiles::activation_message(
  self : Profiles,
  id : String,
) -> @posoco.Message {
  self.activation_message_with_disclosed(
    id,
    Set([]),
    disclosed_skills=Set([]),
    disclosed_mcp=Set([]),
  )
}

///|
/// Incremental disclosure when profiles overlap: preserve a header for each
/// activated profile, but include an extension's manual, skill instructions,
/// or MCP server tool manual only once per session.
fn Profiles::activation_message_with_disclosed(
  self : Profiles,
  id : String,
  disclosed : Set[String],
  disclosed_skills~ : Set[String] = Set([]),
  disclosed_mcp~ : Set[String] = Set([]),
) -> @posoco.Message {
  let entry_opt = self.find_entry(id)
  let members = match entry_opt {
    Some(entry) => entry.members
    None => []
  }
  let sections : Array[String] = []
  match entry_opt {
    Some(entry) =>
      match entry.prompt {
        Some(prompt_text) if !prompt_text.trim().is_empty() =>
          sections.push(prompt_text.trim().to_owned())
        _ => ()
      }
    None => ()
  }
  let manuals : Array[String] = []
  let resident : Array[String] = []
  for ext_id in members {
    if self.defer_set.contains(ext_id) && !disclosed.contains(ext_id) {
      match self.captured_prompts.get(ext_id) {
        Some(text) => manuals.push(text)
        None => ()
      }
    } else {
      resident.push(ext_id)
    }
  }
  if !manuals.is_empty() {
    sections.push(manuals.join("\n\n"))
  }
  match entry_opt {
    Some(entry) => {
      let skill_blocks : Array[String] = []
      let unresolved_skills : Array[String] = []
      for skill_name in entry.skills {
        if !disclosed_skills.contains(skill_name) {
          match self.resolve_skill_manual(skill_name) {
            Some(manual) => skill_blocks.push(manual)
            None => unresolved_skills.push(skill_name)
          }
        }
      }
      if !skill_blocks.is_empty() {
        sections.push(skill_blocks.join("\n\n"))
      }
      if !unresolved_skills.is_empty() {
        sections.push(
          "profile skills (activate via `activate_skill` when needed): \{unresolved_skills.join(", ")}",
        )
      }
      let mcp_blocks : Array[String] = []
      let unresolved_mcp : Array[String] = []
      for server_name in entry.mcp_servers {
        if !disclosed_mcp.contains(server_name) {
          match self.resolve_mcp_manual(server_name) {
            Some(manual) => mcp_blocks.push(manual)
            None => unresolved_mcp.push(server_name)
          }
        }
      }
      if !mcp_blocks.is_empty() {
        sections.push(mcp_blocks.join("\n\n"))
      }
      if !unresolved_mcp.is_empty() {
        sections.push(
          "profile MCP servers (discover via `tool_list` when needed): \{unresolved_mcp.join(", ")}",
        )
      }
    }
    None => ()
  }
  let mut body = sections.join("\n\n")
  if !resident.is_empty() {
    let line = "already resident (no re-injection): \{resident.join(", ")}"
    body = if body.is_empty() { line } else { "\{body}\n\n\{line}" }
  }
  let text = if body.is_empty() {
    activation_header(id)
  } else {
    "\{activation_header(id)}\n\n\{body}"
  }
  @posoco.Message::UserMessage(content=[@posoco.Content::Text(text)])
}

///|
/// Fire-and-forget product notification: `@kit_events.ProfilesActivated`,
/// payload `{id, members}`. Publishing with no capability or no subscribers
/// is a no-op by the event contract, and a closed system is not an error
/// path (`publish` returns `Err(Closed)` at shutdown and the notice is
/// dropped).
fn Profiles::publish_activated(self : Profiles, id : String) -> Unit {
  match self.events {
    Some(events) => {
      let members = match self.find_entry(id) {
        Some(entry) => entry.members
        None => []
      }
      let payload : @kit_events.ProfilesActivatedPayload = { id, members, }
      ignore(events.publish(@kit_events.ProfilesActivated(payload)))
    }
    None => ()
  }
}
