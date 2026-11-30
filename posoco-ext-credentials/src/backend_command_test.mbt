///|
priv struct CredentialCommandUi {
  requests : Array[@posoco.UiRequest]
  responses : Array[Result[@posoco.UiResponse, @posoco.UiError]]
}

///|
impl @posoco.UiPort for CredentialCommandUi with fn ui_descriptor(_self) {
  @posoco.UiDescriptor::empty()
}

///|
impl @posoco.UiPort for CredentialCommandUi with fn render(_self, _render) {
  ()
}

///|
impl @posoco.UiPort for CredentialCommandUi with fn request(self, request) {
  let index = self.requests.length()
  self.requests.push(request)
  match self.responses.get(index) {
    Some(Ok(response)) => response
    Some(Err(error)) => raise error
    None =>
      raise @posoco.UiError::InvalidRequest(detail="unexpected test prompt")
  }
}

///|
priv suberror SettingsIoFailure {
  SettingsIoFailure(String)
}

///|
priv struct CommandFixture {
  command : @posoco-ext-credentials.CredentialBackendCommand
  settings : Ref[Json]
  requests : Array[@posoco.UiRequest]
  saves : Array[String]
}

///|
fn command_fixture(
  initial : Json,
  responses : Array[Result[@posoco.UiResponse, @posoco.UiError]],
  keychain_available~ : () -> Bool = () => true,
  fail_save~ : Bool = false,
) -> CommandFixture {
  let settings = Ref(initial)
  let requests = []
  let saves = []
  let command = @posoco-ext-credentials.CredentialBackendCommand(
    ui=(CredentialCommandUi::{ requests, responses, } : &@posoco.UiPort),
    load=() => @posoco-ext-credentials.parse_credential_backend(settings.val),
    save=backend => {
      if fail_save {
        raise SettingsIoFailure("internal diagnostic with private settings")
      }
      let backend = backend.id()
      saves.push(backend)
      settings.val = { "credential_backend": backend }
    },
    keychain_available~,
  )
  { command, settings, requests, saves, }
}

///|
fn expect_choice(
  outcome : @posoco.CommandOutcome,
  backend : String,
  changed : Bool,
) -> Unit raise {
  guard outcome is Success(structured=Some(structured), ..) else {
    fail("expected a credential backend outcome")
  }
  assert_eq(structured, { "credential_backend": backend, "changed": changed })
}

///|
fn expect_command_failure(
  outcome : @posoco.CommandOutcome,
  expected : String,
) -> Unit raise {
  guard outcome is Failure(reason~) else { fail("expected command failure") }
  assert_eq(reason, expected)
}

///|
test "credential backend defaults only when absent and rejects malformed settings" {
  assert_eq(@posoco-ext-credentials.parse_credential_backend({}).id(), "file")
  assert_eq(
    @posoco-ext-credentials.parse_credential_backend({
      "credential_backend": "file",
    }).id(),
    "file",
  )
  assert_eq(
    @posoco-ext-credentials.parse_credential_backend({
      "credential_backend": "keychain",
    }).id(),
    "keychain",
  )
  try @posoco-ext-credentials.parse_credential_backend([]) catch {
    @posoco-ext-credentials.CredentialBackendConfigError::InvalidSettingsObject =>
      ()
    err => raise err
  } noraise {
    _ => fail("expected a settings object error")
  }
  let invalid_settings : Array[Json] = [
    { "credential_backend": null },
    { "credential_backend": true },
    { "credential_backend": "unknown" },
  ]
  for settings in invalid_settings {
    try @posoco-ext-credentials.parse_credential_backend(settings) catch {
      @posoco-ext-credentials.CredentialBackendConfigError::InvalidBackend => ()
      err => raise err
    } noraise {
      _ => fail("expected an invalid credential backend error")
    }
  }
}

///|
async test "extension contributes only a slash command that selects and confirms a change" {
  let fixture = command_fixture({}, [Ok(Selected(1)), Ok(Yes)])
  let extension : &@posoco.Extension = (fixture.command : &@posoco.Extension)
  let manifest = extension.manifest()
  assert_eq(manifest.id, "posoco_ext_credentials")
  assert_true(manifest.tools.is_empty())
  guard manifest.commands is [port] else { fail("expected one CommandPort") }
  guard port.commands() is [command] else { fail("expected one slash command") }
  assert_eq(command.id, "credentials")
  assert_true(command.visible)
  guard command.params is [param] else {
    fail("expected one backend parameter")
  }
  assert_eq(param.name, "backend")
  assert_true(param.positional && !param.required)
  assert_eq(param.choices.unwrap_or([]), ["file", "keychain"])
  expect_choice(port.invoke("credentials", {}), "keychain", true)
  guard fixture.requests
    is [
      Select(prompt=selector, options~, default=Some(0)),
      Confirm(prompt=confirm),
    ] else {
    fail("expected selection and confirmation")
  }
  assert_true(selector.contains("current: file"))
  assert_eq(options, ["File", "macOS Keychain"])
  assert_true(confirm.contains("will not be copied or deleted"))
  assert_true(confirm.contains("Sign in again"))
  assert_eq(fixture.saves, ["keychain"])
  assert_eq(
    @posoco-ext-credentials.parse_credential_backend(fixture.settings.val).id(),
    "keychain",
  )
}

///|
async test "direct arguments require confirmation; selecting the current backend is a no-op" {
  let fixture = command_fixture({ "credential_backend": "keychain" }, [Ok(Yes)])
  expect_choice(
    fixture.command.invoke("credentials", { "backend": "keychain" }),
    "keychain",
    false,
  )
  assert_true(fixture.requests.is_empty() && fixture.saves.is_empty())
  expect_choice(
    fixture.command.invoke("credentials", { "backend": "file" }),
    "file",
    true,
  )
  assert_true(fixture.requests is [Confirm(..)])
  assert_eq(fixture.saves, ["file"])
}

///|
async test "dismissed selectors and declined or cancelled confirmations never persist" {
  let selector = command_fixture({}, [Ok(Cancelled)])
  expect_choice(selector.command.invoke("credentials", {}), "file", false)
  assert_true(selector.saves.is_empty())
  for
    response in [
      Ok(@posoco.UiResponse::No),
      Ok(@posoco.UiResponse::Cancelled),
      Err(@posoco.UiError::Cancelled),
    ] {
    let fixture = command_fixture({}, [response])
    expect_choice(
      fixture.command.invoke("credentials", { "backend": "keychain" }),
      "file",
      false,
    )
    assert_true(fixture.saves.is_empty())
  }
}

///|
async test "unavailable Keychain cannot be selected but can be switched away from" {
  let fixture = command_fixture(
    { "credential_backend": "keychain" },
    [Ok(Selected(0)), Ok(Yes)],
    keychain_available=() => false,
  )
  expect_choice(fixture.command.invoke("credentials", {}), "file", true)
  guard fixture.requests
    is [Select(options~, default=None, prompt~), Confirm(..)] else {
    fail("expected selector with no default and a confirmation")
  }
  assert_eq(options, ["File"])
  assert_true(prompt.contains("current: keychain"))
  expect_command_failure(
    fixture.command.invoke("credentials", { "backend": "keychain" }),
    "Keychain is unavailable on this host.",
  )
  assert_eq(fixture.saves, ["file"])
  assert_eq(fixture.requests.length(), 2)
}

///|
async test "Keychain support is rechecked before saving" {
  let probes = Ref(0)
  let fixture = command_fixture({}, [Ok(Yes)], keychain_available=() => {
    probes.val += 1
    probes.val == 1
  })
  expect_command_failure(
    fixture.command.invoke("credentials", { "backend": "keychain" }),
    "Keychain is unavailable on this host.",
  )
  assert_true(fixture.saves.is_empty())
}

///|
async test "malformed settings and persistence failures do not report a switch" {
  let invalid = command_fixture(
    { "credential_backend": "private-invalid-choice" },
    [],
  )
  expect_command_failure(
    invalid.command.invoke("credentials", { "backend": "file" }),
    "Invalid credential_backend setting; expected file or keychain.",
  )
  assert_true(invalid.requests.is_empty() && invalid.saves.is_empty())

  let fixture = command_fixture({}, [Ok(Yes), Ok(No)], fail_save=true)
  let args : Json = { "backend": "keychain" }
  expect_command_failure(
    fixture.command.invoke("credentials", args),
    "Could not save the credential storage setting.",
  )
  expect_choice(fixture.command.invoke("credentials", args), "file", false)
  assert_true(fixture.saves.is_empty())
  assert_eq(fixture.settings.val, {})
}

///|
async test "invalid command arguments do not prompt or persist" {
  let fixture = command_fixture({}, [])
  for
    args in [
      Json::null(),
      { "backend": 1 },
      { "backend": "private-invalid-choice" },
    ] {
    try fixture.command.invoke("credentials", args) catch {
      @posoco.CommandError::InvalidArgs(reason~) =>
        assert_true(!reason.contains("private-invalid-choice"))
      err => raise err
    } noraise {
      _ => fail("expected invalid arguments")
    }
  }
  assert_true(fixture.requests.is_empty() && fixture.saves.is_empty())
}

///|
async test "a second invocation cannot race an in-flight configuration write" {
  let started = @async.Semaphore(1, initial_value=0)
  let finish = @async.Semaphore(1, initial_value=0)
  let saved = Ref(false)
  let requests = []
  let command = @posoco-ext-credentials.CredentialBackendCommand(
    ui=(
      CredentialCommandUi::{ requests, responses: [Ok(Yes)], } : &@posoco.UiPort),
    load=() => @posoco-ext-credentials.CredentialBackend::File,
    save=_ => {
      started.release()
      finish.acquire()
      saved.val = true
    },
    keychain_available=() => true,
  )
  @async.with_task_group(group => {
    let first = group.spawn(() => {
      command.invoke("credentials", { "backend": "keychain" })
    })
    started.acquire()
    expect_command_failure(
      command.invoke("credentials", {}),
      "A credential storage change is already in progress.",
    )
    assert_false(saved.val)
    assert_eq(requests.length(), 1)
    finish.release()
    expect_choice(first.wait(), "keychain", true)
    assert_true(saved.val)
  })
}
