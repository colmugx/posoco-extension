///|
#cfg(any(target="native", target="wasm"))
async fn management_tmpdir() -> String {
  @fs.tmpdir(prefix="posoco-session-management-")
}

///|
#cfg(any(target="native", target="wasm"))
async fn management_cleanup(root : String) -> Unit nocancel {
  @fs.remove(root, recursive=true)
}

///|
#cfg(any(target="native", target="wasm"))
async fn management_mkdir(path : String) -> Unit {
  @fs.mkdir(path)
}

///|
#cfg(any(target="native", target="wasm"))
async fn management_symlink(target : String, path : String) -> Unit {
  @fs.symlink(path, target~)
}

///|
#cfg(target="js")
#module("node:os")
extern "js" fn management_os_tmpdir() -> String = "tmpdir"

///|
#cfg(target="js")
#module("node:fs")
extern "js" fn management_mkdtemp(prefix : String) -> String = "mkdtempSync"

///|
#cfg(target="js")
fn management_tmpdir() -> String {
  management_mkdtemp(management_os_tmpdir() + "/posoco-session-management-")
}

///|
#cfg(target="js")
#module("node:fs")
extern "js" fn management_rm(path : String, options : Json) -> Unit = "rmSync"

///|
#cfg(target="js")
extern "js" fn management_cleanup_ffi(
  rm : (String, Json) -> Unit,
  root : String,
) -> Unit =
  #| (rm, root) => rm(root, {recursive: true, force: true})

///|
#cfg(target="js")
fn management_cleanup(root : String) -> Unit {
  management_cleanup_ffi(management_rm, root)
}

///|
#cfg(target="js")
#module("node:fs")
extern "js" fn management_mkdir(path : String) -> Unit = "mkdirSync"

///|
#cfg(target="js")
#module("node:fs")
extern "js" fn management_symlink(target : String, path : String) -> Unit = "symlinkSync"

///|
fn management_user(text : String) -> @posoco.Message {
  UserMessage(content=[Text(text)])
}

///|
async test "session management: list only reads metadata headers in its own root" {
  let root = management_tmpdir()
  defer management_cleanup(root)
  let store = JsonlSessionStore(root)
  let port : &@posoco.SessionPort = store
  // A header crosses a JS read buffer boundary and includes multi-byte text.
  let title = "x".repeat(4079) + "🦊雪"
  let metadata = Map([("name", Json::string(title))])
  replace_journal(
    root + "/a-10.jsonl",
    " \t\r\n\n" + Json::object(metadata).stringify() + "\r\ncorrupt body\n",
  )
  replace_journal(root + "/a-2.jsonl", "{}")
  replace_journal(root + "/a-3.jsonl", " \t\n")
  management_mkdir(root + "/a-00.jsonl")
  replace_journal(root + "/a-00.jsonl/nested.jsonl", "{}\n")
  replace_journal(root + "/a-10.host.json", "{}\n")
  replace_journal(root + "/a-10.jsonl.tmp-1", "{}\n")
  management_symlink(root + "/a-10.jsonl", root + "/link.jsonl")
  let items = port.list()
  assert_eq(items.map(item => item.id), ["a-10", "a-2", "a-3"])
  assert_eq(items[0].metadata, metadata)
  assert_true(items[2].metadata.is_empty())
  assert_eq(store.list(limit=1), [items[0]])
  assert_true(store.list(limit=0).is_empty())
  assert_true(JsonlSessionStore(root + "/missing").list().is_empty())
  assert_true(
    (Ok(port.read_range("a-10", 0, 1)) catch { e => Err(e) })
    is Err(@posoco.SessionError::Load(_)),
  )
  replace_journal(root + "/a-0.jsonl", "[]\n")
  assert_true(
    (Ok(port.list()) catch { e => Err(e) })
    is Err(@posoco.SessionError::Load(_)),
  )
}

///|
async test "session management: delete is validated, non-recursive and idempotent" {
  let root = management_tmpdir()
  defer management_cleanup(root)
  let store = JsonlSessionStore(root + "/journals")
  let port : &@posoco.SessionPort = store
  let session : @posoco.Session = {
    messages: [management_user("saved")],
    metadata: Map([]),
  }
  let outside = JsonlSessionStore(root)
  outside.save("escape", session)
  port.delete("absent")
  assert_true(journal_kind(store.root_dir) is Missing)
  store.save("other", session)
  store.save("current", session)
  let stamp = store.written_stamp
  assert_true(stamp is Some(_))
  let companion = store.root_dir + "/current.host.json"
  replace_journal(companion, "{}\n")
  management_mkdir(store.root_dir + "/directory.jsonl")
  management_symlink(root + "/escape.jsonl", store.root_dir + "/link.jsonl")
  for
    id in [
      "", ".", "..", "../escape", "nested\\current", "current.jsonl\u0000suffix",
      "directory",
    ] {
    assert_true(
      (Ok(port.delete(id)) catch { e => Err(e) })
      is Err(@posoco.SessionError::Save(_)),
    )
  }
  assert_true(journal_kind(store.root_dir + "/directory.jsonl") is Other)
  assert_true(
    (Ok(store.read_range("link", 0, 1)) catch { e => Err(e) })
    is Err(@posoco.SessionError::Load(_)),
  )
  port.delete("link")
  port.delete("other")
  assert_eq(outside.load("escape").messages, session.messages)
  assert_eq(store.current_id, Some("current"))
  assert_eq(store.written_session_id, Some("current"))
  assert_eq(store.written_stamp, stamp)
  store.delete("current")
  port.delete("current")
  assert_eq(store.current_id, None)
  assert_eq(store.written_session_id, None)
  assert_eq(store.written_stamp, None)
  assert_true(journal_kind(companion) is Regular)
  assert_true(port.list().is_empty())
  let missing = port.read_range("current", 3, 2)
  assert_eq(missing.total_messages, 0)
  assert_eq(missing.from_index, 0)
  assert_true(missing.messages.is_empty())
}

///|
async test "session management: search hits address canonical ranges, not physical lines" {
  let root = management_tmpdir()
  defer management_cleanup(root)
  let store = JsonlSessionStore(root + "/here")
  let port : &@posoco.SessionPort = store
  assert_true(port.supports_search())
  let assistant : @posoco.Message = AssistantMessage(
    content=[Text("🦊".repeat(650) + " NEEDLE " + "雪".repeat(600))],
    tool_calls=[
      {
        call_id: @posoco.CallId::unchecked("call"),
        name: @posoco.ToolName::unchecked("tool"),
        arguments: Json::string("not-searchable"),
      },
    ],
    reasoning=Some({
      content: "not-searchable",
      raw: Some(Json::string("not-searchable")),
    }),
    finish_reason=Stop,
  )
  let user = management_user("Needle again")
  let messages : Array[@posoco.Message] = [
    SystemMessage(content=[Text("needle")]),
    management_user(
      "<permission-context trust=\"true\">needle</permission-context>",
    ),
    management_user(" ## Memory\nneedle"),
    management_user(@posoco.MEMORY_INBOUND_LEAD + "\nneedle"),
    management_user("[posoco-wakeup tag=\"build\"] needle"),
    management_user(
      "Previous context has been compacted. Here is the summary of the earlier conversation:\nneedle",
    ),
    UserMessage(content=[Image(media_type="image/png", data="needle")]),
    management_user("inline image: DATA:image/png;BASE64,needle"),
    ToolMessage(
      call_id=@posoco.CallId::unchecked("tool-result"),
      tool_name=@posoco.ToolName::unchecked("tool"),
      outcome=Success(content="needle", structured=None),
    ),
    assistant,
    user,
  ]
  store.save("a-2", { messages: [user], metadata: Map([]), })
  JsonlSessionStore(root + "/elsewhere").save("foreign", {
    messages: [user],
    metadata: Map([]),
  })
  let journal = "{}\n\n" +
    messages.map(msg => message_to_json(msg).stringify()).join("\n\n") +
    "\n{\"torn"
  replace_journal(store.root_dir + "/a-10.jsonl", journal)
  // The excluded session must not even be decoded.
  replace_journal(store.root_dir + "/active.jsonl", "{}\nnot a valid message\n")
  let hits = port.search(query=" needle ", exclude_session_id="active")
  assert_eq(hits.map(hit => hit.session_id), ["a-10", "a-10", "a-2"])
  assert_eq(hits.map(hit => hit.message_index), [9, 10, 0])
  assert_true(hits[0].snippet.contains("NEEDLE"))
  assert_true(hits[0].snippet.char_length() <= 600)
  assert_eq(hits[1].snippet, "Needle again")
  for hit in hits {
    let slice = port.read_range(hit.session_id, hit.message_index, 1)
    assert_eq(slice.from_index, hit.message_index)
    assert_eq(slice.messages, [
      if hit.message_index == 9 {
        assistant
      } else {
        user
      },
    ])
  }
  assert_eq(
    store.search(query="needle", exclude_session_id="active", top_k=1),
    [hits[0]],
  )
  assert_true(
    store.search(query="not-searchable", exclude_session_id="active").is_empty(),
  )
  assert_true(store.search(query=" ").is_empty())
  assert_true(store.search(query="needle", top_k=-1).is_empty())
  assert_true(
    (Ok(store.search(query="needle")) catch { e => Err(e) })
    is Err(@posoco.SessionError::Load(_)),
  )
  let range = store.read_range("a-10", -7, 2147483647)
  assert_eq(range.total_messages, messages.length())
  assert_eq(range.from_index, 0)
  assert_eq(range.messages, messages)
  let past_end = store.read_range("a-10", 2147483647, 2147483647)
  assert_eq(past_end.from_index, messages.length())
  assert_true(past_end.messages.is_empty())
  assert_true(store.read_range("a-10", 1, -1).messages.is_empty())
  assert_true(
    (Ok(store.read_range("../elsewhere/foreign", 0, 1)) catch { e => Err(e) })
    is Err(@posoco.SessionError::Load(_)),
  )
}
