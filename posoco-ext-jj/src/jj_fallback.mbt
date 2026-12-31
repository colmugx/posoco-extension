///|
/// Non-native fallback for `posoco-ext-jj`.

///|
pub fn reset_jj_probe_cache() -> Unit {
  ()
}

///|
pub async fn probe_jj_binary(force~ : Bool = false) -> JjProbeResult noraise {
  ignore(force)
  JjProbeResult::not_found()
}

///|
pub fn detect_repo_kind(_cwd : String) -> JjRepoKind {
  JjRepoKind::None
}

///|
pub async fn init_colocated_jj(
  _cwd : String,
) -> Result[JjProbeResult, String] noraise {
  Err("jj is not supported on this target")
}

///|
pub async fn JjExtension::detect(
  cwd~ : String,
  enabled~ : Bool = true,
) -> JjExtension? noraise {
  ignore(cwd)
  ignore(enabled)
  None
}
