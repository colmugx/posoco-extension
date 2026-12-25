///|
/// JS (Node/Bun) async probe runner for `fuwabox-helper --probe`.

///|
#module("node:child_process")
extern "js" fn js_exec_file(
  file : String,
  args : FixedArray[String],
  opts : Json,
  cb : (Json, String, String) -> Unit,
) -> Unit = "execFile"

///|
extern "js" fn js_probe_helper_promise(
  exec_fn : (String, FixedArray[String], Json, (Json, String, String) -> Unit) -> Unit,
  helper_exe : String,
) -> @js_async.Promise[String] =
  #| (execFn, helperExe) => new Promise((resolve) => {
  #|   execFn(helperExe, ["--probe"], { encoding: "utf8", timeout: 5000 }, (err, stdout, stderr) => {
  #|     if (err) {
  #|       resolve("ERR:" + String(stderr || err.message || err));
  #|     } else {
  #|       resolve("OK:" + String(stdout || ""));
  #|     }
  #|   });
  #| })

///|
pub async fn probe_fuwabox_helper(
  helper_exe : String,
) -> Result[HelperProbeState, String] {
  let exe = helper_exe.trim().to_owned()
  if exe.is_empty() {
    return Err("fuwabox-helper path is empty")
  }
  let raw = js_probe_helper_promise(js_exec_file, exe).wait() catch {
    err => return Err("failed to probe fuwabox-helper (" + exe + "): " + err.to_string())
  }
  if raw.has_prefix("OK:") {
    parse_helper_probe(raw[3:].to_owned())
  } else if raw.has_prefix("ERR:") {
    Err("failed to probe fuwabox-helper (" + exe + "): " + raw[4:].to_owned())
  } else {
    Err("unexpected probe result from fuwabox-helper")
  }
}
