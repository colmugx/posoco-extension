///|
priv enum JournalKind {
  Missing
  Regular
  Link
  Other
}

///|
#cfg(not(target="js"))
async fn journal_kind(path : String) -> JournalKind raise @posoco.SessionError {
  let kind = @fs.kind(path, follow_symlink=false) catch {
    @os_error.OsError(NotFound, ..) => return Missing
    e =>
      raise @posoco.SessionError::Load(
        "jsonl: failed to inspect " + path + ": " + e.to_string(),
      )
  }
  match kind {
    @fs.FileKind::Regular => Regular
    @fs.FileKind::SymLink => Link
    _ => Other
  }
}

///|
/// Stop at the first nonblank record, even if the body is corrupt. Return
/// None only for missing journals; an empty journal has an empty header.
#cfg(not(target="js"))
async fn read_journal_header(
  path : String,
) -> String? raise @posoco.SessionError {
  let file = @fs.open(path, mode=ReadOnly) catch {
    @os_error.OsError(NotFound, ..) => return None
    e =>
      raise @posoco.SessionError::Load(
        "jsonl: failed to open header of " + path + ": " + e.to_string(),
      )
  }
  defer file.close()
  try {
    while file.read_until(b"\n"[:]) is Some(line) {
      let text = @utf8.decode(line[:])
      if !text.trim(chars=" \t\r").is_empty() {
        return Some(text)
      }
    }
    Some("")
  } catch {
    e =>
      raise @posoco.SessionError::Load(
        "jsonl: failed to read header of " +
        path +
        ": " +
        @debug.Repr(e).to_string(),
      )
  }
}

///|
#cfg(not(target="js"))
async fn remove_journal(path : String) -> Unit raise @posoco.SessionError {
  @fs.remove(path, recursive=false, allow_missing=true) catch {
    e =>
      raise @posoco.SessionError::Save(
        "jsonl: failed to delete " + path + ": " + e.to_string(),
      )
  }
}

///|
#cfg(target="js")
#module("node:fs")
extern "js" fn journal_lstat_sync(path : String) -> Json = "lstatSync"

///|
#cfg(target="js")
extern "js" fn journal_kind_ffi(
  lstat : (String) -> Json,
  path : String,
) -> JsJournalResult =
  #| (lstat, path) => {
  #|   try {
  #|     const stat = lstat(path);
  #|     return { code: 0, text: stat.isFile() ? "file" : stat.isSymbolicLink() ? "link" : "other" };
  #|   } catch (error) {
  #|     if (error?.code === "ENOENT") return { code: 0, text: "missing" };
  #|     return { code: 2, text: String(error?.message ?? error) };
  #|   }
  #| }

///|
#cfg(target="js")
fn journal_kind(path : String) -> JournalKind raise @posoco.SessionError {
  let res = journal_kind_ffi(journal_lstat_sync, path)
  if res.code() == 2 {
    raise @posoco.SessionError::Load(
      "jsonl[js]: failed to inspect " + path + ": " + res.text(),
    )
  }
  match res.text() {
    "file" => Regular
    "link" => Link
    "missing" => Missing
    _ => Other
  }
}

///|
#cfg(target="js")
#module("node:fs")
extern "js" fn journal_read_sync(
  fd : Int32,
  buffer : Bytes,
  offset : Int32,
  length : Int32,
  position : Int32,
) -> Int32 = "readSync"

///|
#cfg(target="js")
extern "js" fn journal_header_ffi(
  open : (String, String, Int32) -> Int32,
  read : (Int32, Bytes, Int32, Int32, Int32) -> Int32,
  close : (Int32) -> Unit,
  path : String,
) -> JsJournalResult =
  #| (open, read, close, path) => {
  #|   try {
  #|     const fd = open(path, "r", 0);
  #|     try {
  #|       const buffer = Buffer.alloc(4096);
  #|       let parts = [];
  #|       for (;;) {
  #|         const count = read(fd, buffer, 0, buffer.length, null);
  #|         if (count === 0) return { code: 0, bytes: Buffer.concat(parts) };
  #|         let start = 0;
  #|         for (let i = 0; i < count; i++) {
  #|           if (buffer[i] !== 10) continue;
  #|           parts.push(buffer.subarray(start, i));
  #|           const line = Buffer.concat(parts);
  #|           if (line.some(byte => byte !== 32 && byte !== 9 && byte !== 13)) return { code: 0, bytes: line };
  #|           parts = [];
  #|           start = i + 1;
  #|         }
  #|         if (start < count) parts.push(Buffer.from(buffer.subarray(start, count)));
  #|       }
  #|     } finally {
  #|       close(fd);
  #|     }
  #|   } catch (error) {
  #|     return { code: error?.code === "ENOENT" ? 1 : 2, text: String(error?.message ?? error) };
  #|   }
  #| }

///|
#cfg(target="js")
fn read_journal_header(path : String) -> String? raise @posoco.SessionError {
  let res = journal_header_ffi(
    fs_open_sync, journal_read_sync, fs_close_sync, path,
  )
  if res.code() == 2 {
    raise @posoco.SessionError::Load(
      "jsonl[js]: failed to read header of " + path + ": " + res.text(),
    )
  }
  if res.code() == 1 {
    None
  } else {
    Some(
      @utf8.decode(res.bytes()[:]) catch {
        e =>
          raise @posoco.SessionError::Load(
            "jsonl: invalid UTF-8 in header of " +
            path +
            ": " +
            @debug.Repr(e).to_string(),
          )
      },
    )
  }
}

///|
#cfg(target="js")
extern "js" fn journal_unlink_ffi(
  unlink : (String) -> Unit,
  path : String,
) -> JsJournalResult =
  #| (unlink, path) => {
  #|   try { unlink(path); return { code: 0, text: "" }; }
  #|   catch (error) {
  #|     if (error?.code === "ENOENT") return { code: 0, text: "" };
  #|     return { code: 2, text: String(error?.message ?? error) };
  #|   }
  #| }

///|
#cfg(target="js")
fn remove_journal(path : String) -> Unit raise @posoco.SessionError {
  let res = journal_unlink_ffi(fs_unlink_sync, path)
  if res.code() == 2 {
    raise @posoco.SessionError::Save(
      "jsonl[js]: failed to delete " + path + ": " + res.text(),
    )
  }
}
