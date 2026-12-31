///|
/// Pure shared core for `posoco-ext-jj`: version-banner parsing, repository
/// kind model, and byte-stable `SystemPromptContributor` guidance for Jujutsu
/// (`jj`). Zero resident tools — zero base tool-schema token tax.

///|
pub const EXTENSION_ID : String = "posoco_ext_jj"

///|
#derive(Eq, Debug)
pub(all) enum JjRepoKind {
  Jj
  Colocated
  GitOnly
  None
}

///|
pub fn JjRepoKind::as_word(self : JjRepoKind) -> String {
  match self {
    Jj => "jj"
    Colocated => "colocated"
    GitOnly => "git"
    None => "none"
  }
}

///|
pub(all) struct JjProbeResult {
  installed : Bool
  binary : String
  version : String
}

///|
pub fn JjProbeResult::not_found() -> JjProbeResult {
  { installed: false, binary: "", version: "" }
}

///|
/// Parse a `jj --version` banner (e.g. `"jj 0.28.0"` or `"jj 0.45.1-dev+abc"`).
/// Returns `None` for look-alike shims or unexpected output.
pub fn parse_jj_version_banner(raw : String) -> String? {
  let trimmed = raw.trim().to_owned()
  let first_line = match trimmed.find("\n") {
    Some(idx) => trimmed[:idx].to_owned().trim().to_owned()
    None => trimmed
  }
  if !first_line.has_prefix("jj ") {
    return None
  }
  let rest = first_line[3:].to_owned().trim().to_owned()
  if rest.is_empty() {
    return None
  }
  let token = match rest.find(" ") {
    Some(idx) => rest[:idx].to_owned().trim().to_owned()
    None => rest
  }
  if token.is_empty() {
    return None
  }
  let first = token[0].to_int()
  if first < '0'.to_int() || first > '9'.to_int() {
    return None
  }
  Some(token)
}

///|
pub struct JjExtension {
  binary : String
  version : String
  repo_kind : JjRepoKind
}

///|
pub fn JjExtension::from_detected(
  binary : String,
  version : String,
  repo_kind : JjRepoKind,
) -> JjExtension {
  { binary, version, repo_kind }
}

///|
pub fn JjExtension::binary(self : JjExtension) -> String {
  self.binary
}

///|
pub fn JjExtension::version(self : JjExtension) -> String {
  self.version
}

///|
pub fn JjExtension::repo_kind(self : JjExtension) -> JjRepoKind {
  self.repo_kind
}

///|
pub const JJ_SYSTEM_PROMPT : String =
  #|## Version Control (Jujutsu / `jj`)
  #|This repository uses Jujutsu (`jj`).
  #|- Working-copy edits are automatically snapshotted as the current change `@`; do NOT run `git add`, `git stash`, or `git checkout`.
  #|- Prefer `jj status`, `jj diff`, `jj log`, `jj describe -m "..."`, `jj new`, `jj squash`, and `jj undo` for all VCS inspection and history management.
  #|- Conflicts are first-class and non-blocking; inspect them with `jj status` and resolve cleanly in place rather than aborting.
  #|- Keep workspaces restrained: do NOT create extra `jj workspace` copies on your own unless explicitly requested or assigned by an orchestrator.

///|
pub impl @posoco.SystemPromptContributor for JjExtension with fn system_prompt(
  _self : JjExtension,
) -> String {
  JJ_SYSTEM_PROMPT
}

///|
pub impl @posoco.Extension for JjExtension with fn extension_id(
  _self : JjExtension,
) -> String {
  EXTENSION_ID
}

///|
pub impl @posoco.Extension for JjExtension with fn manifest(
  self : JjExtension,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id=EXTENSION_ID,
    prompt_contributors=[self as &@posoco.SystemPromptContributor],
  )
}

///|
pub extend JjExtension with @posoco.SystemPromptContributor::{system_prompt}

///|
pub extend JjExtension with @posoco.Extension::{extension_id, manifest}
