///|
priv struct NativeFsIo {}

///|
/// `@fs.exists` returns false for a missing file; a raise means a real IO
/// error (permission, broken symlink), which surfaces as a RuntimeError.
impl FsIo for NativeFsIo with fn exists(_self, path : String) -> Bool {
  @fs.exists(path) catch {
    error => raise read_failure("stat", path, error.to_string())
  }
}

///|
/// Stamp for freshness tracking: `mtime` plus size taken from an open read
/// handle (`@fs` exposes size only on `File`, not as a path-based stat).
impl FsIo for NativeFsIo with fn stat(_self, path : String) -> @devkit.FileStamp {
  // Classify directories before opening: a directory read must surface with
  // the same `read` stage as the whole-file reader it replaces, not `stat`.
  let kind = @fs.kind(path) catch {
    error => raise read_failure("stat", path, error.to_string())
  }
  if kind is @fs.FileKind::Directory {
    raise read_failure("read", path, "is a directory")
  }
  let stamp = @fs.mtime(path) catch {
    error => raise read_failure("stat", path, error.to_string())
  }
  let file = @fs.open(path, mode=@fs.Mode::ReadOnly) catch {
    error => raise read_failure("stat", path, error.to_string())
  }
  let size = file.size() catch {
    error => {
      file.close()
      raise read_failure("stat", path, error.to_string())
    }
  }
  file.close()
  { mtime_s: stamp.sec(), mtime_ns: stamp.subsec_nanos(), size, }
}

///|
/// Stream the file line by line: lines before `skip` are counted but never
/// materialized, collection stops after `take` lines, and the scan continues
/// to EOF so `total_lines` is exact. Invalid UTF-8 surfaces as a distinct
/// `decode` stage, matching the whole-file reader it replaces.
async fn native_read_lines(
  path : String,
  skip : Int32,
  take : Int32,
) -> LinePage raise @posoco.RuntimeError {
  let file = @fs.open(path, mode=@fs.Mode::ReadOnly) catch {
    error => raise read_failure("read", path, error.to_string())
  }
  let total_bytes = file.size() catch {
    error => {
      file.close()
      raise read_failure("read", path, error.to_string())
    }
  }
  let lines : Array[String] = []
  let mut total = 0
  while true {
    let chunk = file.read_until(@utf8.encode("\n")[:]) catch {
      e => {
        file.close()
        raise read_failure("read", path, @debug.Repr(e).to_string())
      }
    }
    match chunk {
      None => break
      Some(raw) => {
        total += 1
        if total > skip && lines.length() < take {
          let text = @utf8.decode(raw) catch {
            _ => raise read_failure("decode", path, "invalid UTF-8")
          }
          lines.push(strip_trailing_cr(text))
        }
      }
    }
  }
  file.close()
  { lines, total_lines: total, total_bytes, }
}

///|
impl FsIo for NativeFsIo with fn read_image_base64(_self, path : String) -> String {
  // Sized fixed-buffer read: `read_all` hands back an opaque private trait
  // object, so the bytes loop is the stable path to raw payload bytes.
  let file = @fs.open(path, mode=@fs.Mode::ReadOnly) catch {
    error => raise read_failure("read", path, error.to_string())
  }
  let size64 = file.size() catch {
    error => {
      file.close()
      raise read_failure("read", path, error.to_string())
    }
  }
  let size = size64.to_int()
  let buf : FixedArray[Byte] = FixedArray::make(size, b'\x00')
  let mut filled = 0
  while filled < size {
    let n = file.read_into(buf.mut_view(start=filled)) catch {
      error => {
        file.close()
        raise read_failure("read", path, @debug.Repr(error).to_string())
      }
    }
    if n <= 0 {
      break
    }
    filled += n
  }
  file.close()
  @base64.encode(Bytes::from_array(buf[0:filled])[:])
}

///|
impl FsIo for NativeFsIo with fn read_lines(
  _self,
  path : String,
  skip : Int32,
  take : Int32,
) -> LinePage {
  native_read_lines(path, skip, take)
}

///|
/// Retain the last `take` raw lines in a bounded ring while scanning once.
/// Decode only the retained tail, matching the old two-pass behavior for
/// invalid UTF-8 outside the requested window without re-reading the file.
async fn native_read_tail_lines(
  path : String,
  take : Int32,
) -> LinePage raise @posoco.RuntimeError {
  let file = @fs.open(path, mode=@fs.Mode::ReadOnly) catch {
    error => raise read_failure("read", path, error.to_string())
  }
  let total_bytes = file.size() catch {
    error => {
      file.close()
      raise read_failure("read", path, error.to_string())
    }
  }
  let ring : Array[Bytes] = []
  let mut total = 0
  while true {
    let chunk = file.read_until(@utf8.encode("\n")[:]) catch {
      error => {
        file.close()
        raise read_failure("read", path, @debug.Repr(error).to_string())
      }
    }
    match chunk {
      None => break
      Some(raw) => {
        total += 1
        if ring.length() < take {
          ring.push(raw)
        } else {
          ring[(total - 1) % take] = raw
        }
      }
    }
  }
  file.close()
  let lines : Array[String] = []
  if ring.length() > 0 {
    let start = if total > take { total % take } else { 0 }
    for i in 0..<ring.length() {
      let index = (start + i) % ring.length()
      let text = @utf8.decode(ring[index]) catch {
        _ => raise read_failure("decode", path, "invalid UTF-8")
      }
      lines.push(strip_trailing_cr(text))
    }
  }
  { lines, total_lines: total, total_bytes, }
}

///|
impl FsIo for NativeFsIo with fn read_last_lines(
  _self,
  path : String,
  take : Int32,
) -> LinePage {
  native_read_tail_lines(path, take)
}

///|
pub impl @posoco.ToolProvider for ReadTools with fn list_tools(
  _self : ReadTools,
) -> Array[@posoco.ToolDef] {
  shared_list_tools()
}

///|
pub extend ReadTools with @posoco.ToolProvider::{list_tools}

///|
/// Execute the `read` tool on native. Business logic lives in the shared
/// `execute_read_impl`; this method only supplies the IO adaptor: the
/// @fs-backed one by default, or the injected-WorkspaceFs adaptor (with
/// @fs kept for the freshness stat) when `fs` was provided.
pub impl @posoco.ToolProvider for ReadTools with fn execute(
  self : ReadTools,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  let call : @posoco.ToolCall = {
    call_id: ctx.call_id,
    name: ctx.name,
    arguments: ctx.arguments,
  }
  let io : &FsIo = match self.fs {
    Some(fs) =>
      DelegatedFsIo::{
        fs,
        direct: NativeFsIo::{ },
        delegated_freshness: self.delegated_freshness,
      }
      as &FsIo
    None => NativeFsIo::{ } as &FsIo
  }
  execute_read_impl(io, self.freshness, self.anchor, call)
}
