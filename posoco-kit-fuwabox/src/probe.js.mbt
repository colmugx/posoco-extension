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
    err =>
      return Err(
        "failed to probe fuwabox-helper (" + exe + "): " + err.to_string(),
      )
  }
  if raw.has_prefix("OK:") {
    parse_helper_probe(raw[3:].to_owned())
  } else if raw.has_prefix("ERR:") {
    Err("failed to probe fuwabox-helper (" + exe + "): " + raw[4:].to_owned())
  } else {
    Err("unexpected probe result from fuwabox-helper")
  }
}

///|
#module("node:fs")
extern "js" fn js_fs_exists_sync(path : String) -> Bool = "existsSync"

///|
#module("node:path")
extern "js" fn js_path_dirname(path : String) -> String = "dirname"

///|
#module("node:path")
extern "js" fn js_path_join(a : String, b : String) -> String = "join"

///|
extern "js" fn js_discover_sibling_helper(
  exists_fn : (String) -> Bool,
  dirname_fn : (String) -> String,
  join_fn : (String, String) -> String,
) -> String =
  #| (existsFn, dirnameFn, joinFn) => {
  #|   const name = process.platform === "win32" ? "fuwabox-helper.exe" : "fuwabox-helper";
  #|   const dirs = [];
  #|   if (process.execPath) dirs.push(dirnameFn(process.execPath));
  #|   if (process.argv && process.argv[1]) dirs.push(dirnameFn(process.argv[1]));
  #|   for (const dir of dirs) {
  #|     const candidate = joinFn(dir, name);
  #|     if (existsFn(candidate)) return candidate;
  #|   }
  #|   return "";
  #| }

///|
pub fn discover_sibling_fuwabox_helper() -> String? {
  let found = js_discover_sibling_helper(
    js_fs_exists_sync, js_path_dirname, js_path_join,
  )
  if found.is_empty() {
    None
  } else {
    Some(found)
  }
}
