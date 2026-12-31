///|
/// Live catalog registry for `posoco-ext-pluginsys`.
///
/// Tracks enabled plugin tools and hooks across composed sessions, protects
/// built-in tool names from shadowing, and pushes live `ToolContributions`
/// updates when plugins are enabled, disabled, reloaded, or uninstalled.

///|
pub struct PluginSysRegistry {
  mut tools : Array[PluginToolSpec]
  mut tool_index : Map[String, PluginToolSpec]
  mut hooks : Array[PluginHookSpec]
  reserved_tools : Map[String, Bool]
  contributions : Array[(@port.ToolContributions, &@port.ToolProvider)]
}

///|
pub fn PluginSysRegistry::new() -> PluginSysRegistry {
  {
    tools: [],
    tool_index: Map([]),
    hooks: [],
    reserved_tools: Map([]),
    contributions: [],
  }
}

///|
/// Register built-in / kernel tool names that user plugins may never shadow.
pub fn PluginSysRegistry::set_reserved_tool_names(
  self : PluginSysRegistry,
  names : Array[String],
) -> Unit {
  self.reserved_tools.clear()
  for name in names {
    let clean = name.trim().to_owned()
    if !clean.is_empty() {
      self.reserved_tools[clean] = true
    }
  }
  // Re-filter active tools if any now collide with a newly reserved name.
  if !self.tools.is_empty() {
    let kept : Array[PluginToolSpec] = []
    let next_index : Map[String, PluginToolSpec] = Map([])
    for tool in self.tools {
      if !self.reserved_tools.contains(tool.name) &&
        !next_index.contains(tool.name) {
        kept.push(tool)
        next_index[tool.name] = tool
      }
    }
    self.tools = kept
    self.tool_index = next_index
  }
}

///|
/// Replace active tools and hooks atomically, skipping any tool that collides
/// with a reserved built-in name or an earlier plugin tool.
pub fn PluginSysRegistry::sync_catalog(
  self : PluginSysRegistry,
  catalog : PluginCatalog,
) -> Unit {
  let next_tools : Array[PluginToolSpec] = []
  let next_index : Map[String, PluginToolSpec] = Map([])
  for tool in catalog.tools {
    if tool.name.is_empty() ||
      tool.plugin_id.is_empty() ||
      self.reserved_tools.contains(tool.name) ||
      next_index.contains(tool.name) {
      continue
    }
    next_tools.push(tool)
    next_index[tool.name] = tool
  }
  let next_hooks : Array[PluginHookSpec] = []
  for hook in catalog.hooks {
    if !hook.plugin_id.is_empty() {
      next_hooks.push(hook)
    }
  }
  self.tools = next_tools
  self.tool_index = next_index
  self.hooks = next_hooks
}

///|
/// Attach a live session's `ToolContributions` handle so catalog updates hot-swap
/// plugin tools immediately.
pub fn PluginSysRegistry::attach_contribution(
  self : PluginSysRegistry,
  contrib : @port.ToolContributions,
  provider : &@port.ToolProvider,
) -> Unit {
  self.contributions.push((contrib, provider))
}

///|
/// Replace the active catalog and hot-refresh all live attached sessions.
/// Closed session contributions are pruned automatically.
pub async fn PluginSysRegistry::sync_catalog_and_refresh(
  self : PluginSysRegistry,
  catalog : PluginCatalog,
) -> Unit noraise {
  self.sync_catalog(catalog)
  let kept : Array[(@port.ToolContributions, &@port.ToolProvider)] = []
  for pair in self.contributions {
    let (contrib, provider) = pair
    if contrib.state() is @port.ToolContributionState::Closed {
      continue
    }
    match contrib.replace(provider~) {
      Ok(_) => kept.push(pair)
      Err(@port.ToolContributionError::Closed) => ()
      Err(_) => kept.push(pair)
    }
  }
  self.contributions.clear()
  for pair in kept {
    self.contributions.push(pair)
  }
}

///|
pub fn PluginSysRegistry::list_tools(
  self : PluginSysRegistry,
) -> Array[PluginToolSpec] {
  self.tools.copy()
}

///|
pub fn PluginSysRegistry::lookup_tool(
  self : PluginSysRegistry,
  name : String,
) -> PluginToolSpec? {
  self.tool_index.get(name)
}

///|
/// Dynamic permission category lookup for `posoco-ext-permission`.
pub fn PluginSysRegistry::tool_permission_category(
  self : PluginSysRegistry,
  tool_name : String,
) -> String? {
  match self.tool_index.get(tool_name) {
    Some(spec) =>
      if spec.category.is_empty() {
        Some(DEFAULT_PLUGIN_TOOL_CATEGORY)
      } else {
        Some(spec.category)
      }
    None => None
  }
}

///|
pub fn PluginSysRegistry::has_hooks_for(
  self : PluginSysRegistry,
  stage : PluginHookStage,
) -> Bool {
  for hook in self.hooks {
    if hook.stage == stage {
      return true
    }
  }
  false
}

///|
pub fn PluginSysRegistry::matching_hooks(
  self : PluginSysRegistry,
  stage : PluginHookStage,
  tool_name~ : String = "",
) -> Array[PluginHookSpec] {
  let out : Array[PluginHookSpec] = []
  for hook in self.hooks {
    if hook.stage != stage {
      continue
    }
    if !tool_name.is_empty() &&
      !hook.tool_filter.is_empty() &&
      !hook.tool_filter.contains(tool_name) {
      continue
    }
    out.push(hook)
  }
  out
}

///|
pub fn PluginSysRegistry::hook_count(self : PluginSysRegistry) -> Int32 {
  self.hooks.length()
}

///|
pub fn PluginSysRegistry::tool_count(self : PluginSysRegistry) -> Int32 {
  self.tools.length()
}
