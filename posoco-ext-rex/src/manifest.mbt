///|
pub impl @posoco.Extension for RexReporter with fn extension_id(
  _self : RexReporter,
) -> String {
  "posoco_ext_rex"
}

///|
/// A RexReporter contributes one Observer, itself as Lifecycle (to emit
/// `state=clear` on Agent shutdown), and one SystemPromptContributor (to
/// surface the current `REX_BLOCK` identity and Rex CLI orchestration
/// guidance).
pub impl @posoco.Extension for RexReporter with fn manifest(
  self,
) -> @posoco.ExtensionManifest {
  @posoco.ExtensionManifest(
    id="posoco_ext_rex",
    observers=[self],
    lifecycle=[self],
    prompt_contributors=[self as &@posoco.SystemPromptContributor],
  )
}
