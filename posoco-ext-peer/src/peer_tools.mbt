///|
/// peer_tools.mbt — the model-facing M7 tool surface, defined once so the Go
/// and JS hosts cannot drift apart on names or schemas. The package owns only
/// the definitions: every call is executed by the host that owns the socket,
/// the registry, and the session scheduler.

///|
/// Build the six M7 tool definitions under one owner id. `owner` is the host
/// extension id so tool provenance and collision diagnostics name the real
/// composition root.
pub fn peer_tool_defs(owner~ : String) -> Array[@posoco.ToolDef] {
  let owner = @posoco.OwnerId::unchecked(owner)
  let def = fn(
    name : String,
    description : String,
    properties : Map[String, Json],
    required : Array[String],
  ) -> @posoco.ToolDef {
    let required_json : Array[Json] = []
    for key in required {
      required_json.push(Json::string(key))
    }
    @posoco.ToolDef(
      name=@posoco.ToolName::unchecked(name),
      description~,
      input_schema=Json::object(
        Map::from_array([
          ("type", Json::string("object")),
          ("properties", Json::object(properties)),
          ("required", Json::array(required_json)),
        ]),
      ),
      owner~,
      policy=@posoco.ExecutionPolicy::Sequential,
      provenance=Some("cetas.peer/1"),
    )
  }
  let string_prop = fn(description : String) -> Json {
    Json::object(
      Map::from_array([
        ("type", Json::string("string")),
        ("description", Json::string(description)),
      ]),
    )
  }
  let bool_prop = fn(description : String) -> Json {
    Json::object(
      Map::from_array([
        ("type", Json::string("boolean")),
        ("description", Json::string(description)),
      ]),
    )
  }
  let int_prop = fn(description : String) -> Json {
    Json::object(
      Map::from_array([
        ("type", Json::string("integer")),
        ("description", Json::string(description)),
      ]),
    )
  }
  [
    def(
      "peer_list",
      "List other live Cetas sessions on this machine (same user) with their surface, workspace, model, and capabilities. Read-only.",
      Map::from_array([]),
      [],
    ),
    def(
      "peer_inspect",
      "Read one live Cetas session's public metadata. Never returns its transcript or credentials.",
      Map::from_array([
        ("session_id", string_prop("Target session id from peer_list.")),
      ]),
      ["session_id"],
    ),
    def(
      "peer_send",
      "Send one bounded text message to another Cetas session. It is delivered as untrusted data; it cannot approve permissions or run commands. With notify_when_idle the target also writes one notice when it next goes idle, which requires timeout_ms.",
      Map::from_array([
        ("session_id", string_prop("Target session id from peer_list.")),
        ("text", string_prop("Message body, at most 1 MiB.")),
        (
          "notify_when_idle",
          bool_prop(
            "Subscribe to one idle notice for this delivery. Requires timeout_ms and a target that advertises notify_when_idle.",
          ),
        ),
        (
          "timeout_ms",
          int_prop(
            "Idle subscription deadline in milliseconds (max 600000). Only meaningful with notify_when_idle.",
          ),
        ),
      ]),
      ["session_id", "text"],
    ),
    def(
      "peer_ask",
      "Ask another Cetas session a question and wait for its correlated answer within the deadline.",
      Map::from_array([
        ("session_id", string_prop("Target session id from peer_list.")),
        ("text", string_prop("Question body, at most 1 MiB.")),
        (
          "timeout_ms",
          int_prop("Deadline in milliseconds (max 600000). Defaults to 120000."),
        ),
      ]),
      ["session_id", "text"],
    ),
    def(
      "peer_delegate",
      "Ask another Cetas session to run a bounded task with its own subagent and return a summary. The target owns approval, permissions, workspace, and budgets.",
      Map::from_array([
        ("session_id", string_prop("Target session id from peer_list.")),
        (
          "task",
          string_prop("Bounded task description for the target's subagent."),
        ),
        ("timeout_ms", int_prop("Deadline in milliseconds (max 600000).")),
      ]),
      ["session_id", "task"],
    ),
    def(
      "peer_reply",
      "Answer a peer_ask or peer_delegate that arrived from another Cetas session, addressed by the correlation id in its envelope.",
      Map::from_array([
        (
          "correlation_id",
          string_prop("Correlation id from the peer-message envelope."),
        ),
        ("text", string_prop("Answer body.")),
      ]),
      ["correlation_id", "text"],
    ),
  ]
}
