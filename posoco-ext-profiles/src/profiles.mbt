///|
/// posoco-ext-profiles — profile intent packages for Posoco agents.
///
/// A profile is a named intent package: one manifest grouping related
/// operational instructions (`prompt`), skills (`skills`), MCP server
/// toolsets (`mcp_servers`), and deferred extensions (`exts`) so the model
/// can bring their full surface into the session in a single cache-write step.
/// Activation = append one UserMessage carrying the frozen
/// `profile <id> activated` header plus the profile's operational prompt,
/// skill manuals, MCP server tool manuals, and stripped extension manuals
/// (tools stay behind the lazytools gateway), and one
/// `@kit_events.ProfilesActivated` event. The extension keeps ZERO
/// in-memory activation state — the transcript is the single source of
/// truth.

///|
/// One uniform profile view. The builtin `all` and every manifest become
/// the same value shape, so lookup, enumeration, menu-free activation, and
/// injection run through one code path with no `all` special-casing.
priv struct ProfileEntry {
  id : String
  description : String
  members : Array[String]
  skills : Array[String]
  mcp_servers : Array[String]
  prompt : String?
  category : String?
  user_invoked_only : Bool
  /// Ext ids the manifest references that were neither deep-deferred nor
  /// composed. Empty entries activate nothing extra.
  dangling : Array[String]
}

///|
/// The profiles extension. Opaque: compose via `Profiles::build`.
pub struct Profiles {
  /// Authorable manifests. Grows when `/profile save` commits a manifest —
  /// immediately visible to lookup/enumeration/activation. The
  /// builtin `all` lives outside this array but every read path unifies
  /// both through `entries()`.
  priv catalog : Array[ProfileEntry]
  /// The one program-decided builtin preset: members = the deep-deferred
  /// set. Not authorable, activated like any profile.
  priv builtin_all : ProfileEntry
  /// The composition-time deep-deferred set chosen by the host. Fixed after
  /// build; injection coverage is defer_set ∩ members to avoid re-injecting
  /// resident prompt sections.
  priv defer_set : Array[String]
  /// ext_id → stripped prompt manual (the `deep_defer_extensions` product
  /// the host wires in).
  priv captured_prompts : Map[String, String]
  /// skill_name → skill instruction manual for on-demand profile disclosure.
  priv skill_prompts : Map[String, String]
  /// Dynamic skill manual lookup callback (optional fallback when not in `skill_prompts`).
  priv skill_resolver : ((String) -> String?)?
  /// mcp_server_name → MCP server tool manual/schema for on-demand profile disclosure.
  priv mcp_prompts : Map[String, String]
  /// Dynamic MCP server manual lookup callback (queries live MCPToolBridge state on activation).
  priv mcp_resolver : ((String) -> String?)?
  /// tool name → ext id — the host's composition-time static snapshot
  /// never a usage log.
  priv attribution : Map[String, String]
  /// Load-time warnings for manifests referencing uncomposed extensions.
  priv dangling_warnings : Array[String]
  /// Owner-bound publication capability for the activation notice. Wired by
  /// the host at composition (or by a test) as `system.publisher(owner~)`;
  /// `None` means "no event channel", which makes publication a silent
  /// no-op rather than an error.
  priv events : @posoco.Events?
  priv store : &ProfileStore?
  /// Host-owned submission through an ordinary Agent turn, never direct store mutation.
  priv activation_sink : &ProfileActivationSink?
  priv summarizer : ((Array[(String, Int32)]) -> (String, String))?
  /// Composed UiPort, wired once at `on_compose`. Composition wiring,
  /// not activation state.
  priv mut ui : &@posoco.UiPort?
  /// Per-session tool usage counters: session_id → tool name → count. The
  /// input to `/profile save`. Together with `catalog` this is the ONLY
  /// mutable state; there is deliberately no activated-set field.
  priv usage : Map[String, Map[String, Int32]]
  /// Per-session activated skill names observed via `activate_skill` tool calls.
  priv skill_usage : Map[String, Array[String]]
  /// Per-session MCP server names observed via `<server>__<tool>` executions.
  priv mcp_usage : Map[String, Array[String]]
}

///|
/// Compose the profiles extension. Every input is a composition-time
/// constant; nothing here touches a session. The host resolves the
/// two-level manifest directory (project overriding user, ids deduplicated)
/// before calling; the deferred set and attribution table come from the
/// same composition pass. `events~` is the host-minted owner-bound
/// publication capability (`system.publisher(owner~)`) that carries the
/// activation notice.
pub fn Profiles::build(
  manifests~ : Array[ProfileManifest],
  defer_set~ : Array[String],
  captured_prompts~ : Map[String, String],
  attribution~ : Map[String, String],
  skill_prompts~ : Map[String, String] = Map::from_array([]),
  skill_resolver~ : ((String) -> String?)? = None,
  mcp_prompts~ : Map[String, String] = Map::from_array([]),
  mcp_resolver~ : ((String) -> String?)? = None,
  events~ : @posoco.Events? = None,
  store~ : &ProfileStore? = None,
  activation_sink~ : &ProfileActivationSink? = None,
  summarizer~ : ((Array[(String, Int32)]) -> (String, String))? = None,
) -> Profiles {
  let deferred = defer_set.copy()
  let catalog : Array[ProfileEntry] = []
  let warnings : Array[String] = []
  let seen : Map[String, Unit] = Map::from_array([])
  for manifest in manifests {
    // `all` is reserved and duplicate ids collapse (first wins) — a
    // defensive guard for host merge bugs, not a policy path.
    if manifest.id == reserved_profile_id || seen.contains(manifest.id) {
      continue
    }
    seen[manifest.id] = ()
    let members = manifest.exts.copy()
    if !manifest.mcp_servers.is_empty() &&
      deferred.contains("posoco_ext_mcp") &&
      !members.contains("posoco_ext_mcp") {
      members.push("posoco_ext_mcp")
    }
    let dangling = dangling_ext_ids(members, deferred, attribution)
    if !dangling.is_empty() {
      warnings.push(
        "profile '\{manifest.id}' references uncomposed extensions: \{dangling.join(", ")}",
      )
    }
    catalog.push({
      id: manifest.id,
      description: manifest.description,
      members,
      skills: manifest.skills.copy(),
      mcp_servers: manifest.mcp_servers.copy(),
      prompt: manifest.prompt,
      category: manifest.category,
      user_invoked_only: manifest.user_invoked_only,
      dangling,
    })
  }
  {
    catalog,
    builtin_all: {
      id: reserved_profile_id,
      description: ALL_PROFILE_DESCRIPTION,
      members: deferred,
      skills: [],
      mcp_servers: [],
      prompt: None,
      category: None,
      user_invoked_only: false,
      dangling: [],
    },
    defer_set: deferred,
    captured_prompts,
    skill_prompts,
    skill_resolver,
    mcp_prompts,
    mcp_resolver,
    attribution,
    dangling_warnings: warnings,
    events,
    store,
    activation_sink,
    summarizer,
    ui: None,
    usage: Map::from_array([]),
    skill_usage: Map::from_array([]),
    mcp_usage: Map::from_array([]),
  }
}

///|
/// All profile entries: the builtin `all` first, then the catalog in
/// manifest order (runtime saves append at the end). One list, one read
/// path — lookup, enumeration and activation never branch on `all`.
fn Profiles::entries(self : Profiles) -> Array[ProfileEntry] {
  let all : Array[ProfileEntry] = [self.builtin_all]
  for entry in self.catalog {
    all.push(entry)
  }
  all
}

///|
fn Profiles::find_entry(self : Profiles, id : String) -> ProfileEntry? {
  for entry in self.entries() {
    if entry.id == id {
      return Some(entry)
    }
  }
  None
}

///|
/// Every activatable id: `all` plus catalog ids in catalog order.
fn Profiles::available_ids(self : Profiles) -> Array[String] {
  self.entries().map(fn(entry) { entry.id })
}

///|
/// Load-time manifest warnings: profiles referencing extensions that
/// were neither deep-deferred nor composed. Non-fatal — the menu annotates
/// the entry and activation proceeds without the missing members.
pub fn Profiles::warnings(self : Profiles) -> Array[String] {
  self.dangling_warnings.copy()
}

///|
/// Resolve a skill's instruction manual from static `skill_prompts` or the
/// dynamic `skill_resolver` callback.
fn Profiles::resolve_skill_manual(self : Profiles, name : String) -> String? {
  match self.skill_prompts.get(name) {
    Some(text) if !text.trim().is_empty() => Some(text)
    _ =>
      match self.skill_resolver {
        Some(resolve) =>
          match resolve(name) {
            Some(text) if !text.trim().is_empty() => Some(text)
            _ => None
          }
        None => None
      }
  }
}

///|
/// Resolve an MCP server's tool manual/schema from static `mcp_prompts` or the
/// dynamic `mcp_resolver` callback.
fn Profiles::resolve_mcp_manual(self : Profiles, server : String) -> String? {
  match self.mcp_prompts.get(server) {
    Some(text) if !text.trim().is_empty() => Some(text)
    _ =>
      match self.mcp_resolver {
        Some(resolve) =>
          match resolve(server) {
            Some(text) if !text.trim().is_empty() => Some(text)
            _ => None
          }
        None => None
      }
  }
}

///|
/// Ext ids not covered by the composition: outside the deep-deferred set
/// AND absent from the attribution table's values.
fn dangling_ext_ids(
  exts : Array[String],
  defer_set : Array[String],
  attribution : Map[String, String],
) -> Array[String] {
  exts.filter(fn(ext_id) {
    if defer_set.contains(ext_id) {
      return false
    }
    for _, value in attribution {
      if value == ext_id {
        return false
      }
    }
    true
  })
}
