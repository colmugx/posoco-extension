///|
/// Built-in `layerfs` skill descriptor embedded inside `posoco-ext-layerfs`,
/// mirroring `posoco-ext-pstack`'s `embedded_descriptors()` pattern. Hosts
/// merge this into their `posoco-ext-skills` catalog ONLY when the LayerFS
/// integration is enabled so disabled users pay zero prompt-token tax.

///|
fn layerfs_skill_body() -> String {
  let lines = [
    "# LayerFS CoW Workspace Guide",
    "",
    "You are working inside a Posoco host with **LayerFS** integration enabled.",
    "",
    "## Core Rules",
    "1. **Transparent Port-Adapter mode**: When the workspace is bound to a LayerFS project and *Run in LayerFS* is ON (the default), standard `read`, `edit`, `write`, `glob`, `grep`, and `bash` calls already operate on the session's isolated LayerFS branch. Use them normally.",
    "2. **Explicit operations**: For branch inspection, merging, publishing, diffing, or exporting, use the `layerfs` tool (or `layerfs <family> <call> --caller <name> --json`).",
    "3. **Safety guardrails**:",
    "   - Never pass `--force` / `-f` on shared or published branches or mounts.",
    "   - Never pass plaintext `--password` flags on the CLI.",
    "   - On Exit Code 3 (`outcome_unknown`), re-read state (`status` / `list`) before retrying any mutation.",
    "4. **Merging & Publishing**:",
    "   - Before publishing a branch to `main`, if `main` moved since the fork point, merge `main` into the working branch first (`branch merge`).",
    "   - Unmount active workspaces before `branch merge` or `branch publish` if a mount holds the branch (`InUse`).",
    "   - Avoid committing build caches (`_build/`, `target/`, `node_modules/`, `__pycache__/`, `.git/index`).",
    "5. **Returning code to disk**: LayerFS `main` is isolated inside the Store — it is NOT the user's local git working tree. Remind the user they can click **Sync Back to Local** in the LayerFS Surface (or the right-pane LayerFS tab) to selectively apply changed files back to their real repository folder.",
  ]
  lines.join("\n")
}

///|
pub fn LayerFsExtension::embedded_descriptor() -> @skills.SkillDescriptor {
  @skills.SkillDescriptor::builtin(
    name="layerfs",
    description="Work safely with LayerFS copy-on-write workspaces, branches, merges, publishes, and syncing changes back to the local repository.",
    body=layerfs_skill_body(),
    user_invoked_only=false,
  )
}

///|
pub fn LayerFsExtension::embedded_descriptors() -> Array[@skills.SkillDescriptor] {
  [LayerFsExtension::embedded_descriptor()]
}
