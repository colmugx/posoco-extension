///|
/// Native/Wasm probe runner for `fuwabox-helper --probe`.
pub async fn probe_fuwabox_helper(
  helper_exe : String,
) -> Result[HelperProbeState, String] {
  let exe = helper_exe.trim().to_owned()
  if exe.is_empty() {
    return Err("fuwabox-helper path is empty")
  }
  let pipes = @process.read_from_process() catch {
    err => return Err("failed to create probe pipe: " + err.to_string())
  }
  let (reader, writer) = pipes
  let result : Ref[(Int32, String)?] = Ref(None)
  let attempted : Result[Unit, Error] = Ok(
    @async.with_timeout(5_000, async fn() {
      @async.with_task_group(async fn(group) {
        defer reader.close()
        let proc = @process.spawn(
          group,
          exe,
          ["--probe"],
          stdout=@process.ProcessOutput::Shared(writer),
          stderr=@process.ProcessOutput::DuplicateStdout,
        )
        writer.close()
        let drain = group.spawn(async fn() {
          let buf : Array[Byte] = []
          while true {
            match reader.read() {
              None => break
              Some(chunk) =>
                for i in 0..<chunk.length() {
                  buf.push(chunk[i])
                }
            }
          }
          @utf8.decode(Bytes::from_array(buf)) catch {
            _ => ""
          }
        })
        let code = proc.wait()
        let out = drain.wait()
        result.val = Some((code, out))
      })
    }),
  ) catch {
    err => Err(err)
  }
  match attempted {
    Err(err) =>
      Err("failed to spawn fuwabox-helper (" + exe + "): " + err.to_string())
    Ok(_) =>
      match result.val {
        None => Err("fuwabox-helper --probe returned no output")
        Some((code, text)) => {
          if code != 0 {
            return Err(
              "fuwabox-helper --probe exited with code " +
              code.to_string() +
              ": " +
              text.trim().to_owned(),
            )
          }
          parse_helper_probe(text)
        }
      }
  }
}

///|
/// Locate a bundled `fuwabox-helper` sitting beside the current executable
/// (Codex-CLI style), returning `None` if argv[0] has no directory component.
pub fn discover_sibling_fuwabox_helper() -> String? {
  let args = @env.args()
  if args.is_empty() {
    return None
  }
  let argv0 = args[0]
  let mut last_slash : Int32 = -1
  let mut i : Int32 = 0
  for ch in argv0 {
    if ch == '/' || ch == '\\' {
      last_slash = i
    }
    i += 1
  }
  if last_slash < 0 {
    return None
  }
  let dir = argv0[:last_slash].to_owned()
  if dir.is_empty() {
    None
  } else {
    Some(dir + "/fuwabox-helper")
  }
}
