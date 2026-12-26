///|
/// Probe result parsed from `fuwabox-helper --probe` and helper argv wrapper.

///|
#derive(Debug, Eq)
pub(all) struct HelperProbeState {
  backend : String
  substrate_detected : Bool
  run_enabled : Bool
  reason : String
}

///|
pub fn parse_helper_probe(
  raw_json : String,
) -> Result[HelperProbeState, String] {
  let parsed = @json.parse(raw_json) catch {
    err => return Err("invalid fuwabox-helper probe JSON: " + err.to_string())
  }
  let fields = match parsed {
    Json::Object(f) => f
    _ => return Err("probe payload must be a JSON object")
  }
  let backend = match fields.get("backend") {
    Some(Json::String(s)) => s
    _ => "unavailable"
  }
  let substrate_detected = match fields.get("substrate_detected") {
    Some(Json::True) => true
    _ => false
  }
  let run_enabled = match fields.get("run_enabled") {
    Some(Json::True) => true
    _ => false
  }
  let reason = match fields.get("reason") {
    Some(Json::String(s)) => s
    _ => ""
  }
  Ok({ backend, substrate_detected, run_enabled, reason, })
}

///|
/// Compile a wrapped `(executable, argv)` pair for spawning `fuwabox-helper`.
/// Fails closed if `probe.run_enabled` is false unless `allow_experimental` is
/// explicitly opted into by the caller.
pub fn wrap_for_fuwabox_helper(
  helper_exe : String,
  probe : HelperProbeState,
  plan : FuwaboxShellPlan,
  allow_experimental~ : Bool = false,
) -> Result[(String, Array[String]), String] {
  let exe = helper_exe.trim().to_owned()
  if exe.is_empty() {
    return Err("fail-closed: fuwabox-helper path is empty")
  }
  if !probe.run_enabled && !allow_experimental {
    return Err(
      "fail-closed: fuwabox-helper execution disabled (" + probe.reason + ")",
    )
  }
  let flag = if probe.run_enabled {
    "--run"
  } else if probe.backend == "macos_seatbelt" {
    "--experimental-macos-run"
  } else {
    "--experimental-linux-run"
  }
  Ok((exe, [flag, "--plan-json", plan.to_plan_json().stringify()]))
}
