///|
let credentials_command_id : String = "credentials"

///|
let credentials_extension_id : String = "posoco_ext_credentials"

///|
/// Opt-in command contribution for an interactive host. This object only
/// manages the configured choice; it never accesses a credential store.
pub struct CredentialBackendCommand {
  priv ui : &@posoco.UiPort
  priv load : async () -> CredentialBackend
  priv save : async (CredentialBackend) -> Unit
  priv keychain_available : () -> Bool
  priv mut in_progress : Bool
}

///|
/// `load` reads the current choice and `save` persists it. The host supplies
/// its actual Keychain capability and decides when to reopen its store.
pub fn CredentialBackendCommand::CredentialBackendCommand(
  ui~ : &@posoco.UiPort,
  load~ : async () -> CredentialBackend,
  save~ : async (CredentialBackend) -> Unit,
  keychain_available~ : () -> Bool,
) -> CredentialBackendCommand {
  { ui, load, save, keychain_available, in_progress: false, }
}

///|
pub impl @posoco.Extension for CredentialBackendCommand with fn extension_id(
  _self,
) {
  credentials_extension_id
}

///|
pub impl @posoco.Extension for CredentialBackendCommand with fn manifest(self) {
  @posoco.ExtensionManifest(id=credentials_extension_id, commands=[self])
}

///|
pub impl @posoco.CommandPort for CredentialBackendCommand with fn commands(self) {
  [
    {
      id: credentials_command_id,
      label: "Credential storage",
      description: "Choose where provider credentials are stored",
      category: "credentials",
      ctype: @posoco.CommandType::Select,
      params: [
        {
          name: "backend",
          label: "Backend",
          description: "Credential backend (omit to open the selector)",
          ptype: @posoco.ParamType::Str,
          required: false,
          default: None,
          choices: Some(
            if (self.keychain_available)() {
              ["file", "keychain"]
            } else {
              ["file"]
            },
          ),
          positional: true,
        },
      ],
      aliases: [],
      shortcut: None,
      icon: None,
      visible: true,
      metadata: None,
    },
  ]
}

///|
fn requested_backend(
  args : Json,
) -> CredentialBackend? raise @posoco.CommandError {
  guard args is Object(fields) else {
    raise @posoco.CommandError::InvalidArgs(
      reason="expected command arguments as an object",
    )
  }
  match fields.get("backend") {
    None => None
    Some(value) =>
      match credential_backend_from_json(value) {
        Some(backend) => Some(backend)
        None =>
          raise @posoco.CommandError::InvalidArgs(
            reason="expected /credentials [file|keychain]",
          )
      }
  }
}

///|
fn credential_backend_feedback(
  feedback : String,
  backend : CredentialBackend,
  changed : Bool,
) -> @posoco.CommandOutcome {
  @posoco.CommandOutcome::Success(
    feedback~,
    structured=Some(
      Json::object(
        Map([
          (CREDENTIAL_BACKEND_SETTING, Json::string(backend.id())),
          ("changed", Json::boolean(changed)),
        ]),
      ),
    ),
    ui_hint=None,
  )
}

///|
fn credential_backend_cancelled(
  current : CredentialBackend,
) -> @posoco.CommandOutcome {
  credential_backend_feedback(
    "Credential storage unchanged (\{current.id()}).",
    current,
    false,
  )
}

///|
async fn CredentialBackendCommand::choose_backend(
  self : CredentialBackendCommand,
  current : CredentialBackend,
  keychain_available : Bool,
) -> CredentialBackend? raise @posoco.UiError {
  let options = if keychain_available {
    ["File", "macOS Keychain"]
  } else {
    ["File"]
  }
  let default = if current == File {
    Some(0)
  } else if keychain_available {
    Some(1)
  } else {
    None
  }
  let prompt = "Choose credential storage (current: \{current.id()})" +
    (if keychain_available {
      ""
    } else {
      ". Keychain is unavailable on this host."
    })
  match
    self.ui.request(@posoco.UiRequest::Select(prompt~, options~, default~)) {
    Selected(0) => Some(File)
    Selected(1) if keychain_available => Some(Keychain)
    Cancelled => None
    _ =>
      raise @posoco.UiError::InvalidRequest(
        detail="invalid credential backend selection",
      )
  }
}

///|
async fn CredentialBackendCommand::change_backend(
  self : CredentialBackendCommand,
  requested : CredentialBackend?,
) -> @posoco.CommandOutcome noraise {
  let current = (self.load)() catch {
    CredentialBackendConfigError::InvalidSettingsObject =>
      return @posoco.CommandOutcome::Failure(
        reason="Cannot read credential storage: settings must be a JSON object.",
      )
    CredentialBackendConfigError::InvalidBackend =>
      return @posoco.CommandOutcome::Failure(
        reason="Invalid credential_backend setting; expected file or keychain.",
      )
    _ =>
      return @posoco.CommandOutcome::Failure(
        reason="Could not read the credential storage setting.",
      )
  }
  let available = (self.keychain_available)()
  let selected = match requested {
    Some(backend) => Some(backend)
    None =>
      self.choose_backend(current, available) catch {
        @posoco.UiError::Cancelled => None
        _ =>
          return @posoco.CommandOutcome::Failure(
            reason="Could not open the credential storage selector.",
          )
      }
  }
  guard selected is Some(backend) else {
    return credential_backend_cancelled(current)
  }
  if backend == current {
    return credential_backend_feedback(
      "Credential storage is already set to \{current.id()}.",
      current,
      false,
    )
  }
  if backend == Keychain && !available {
    return @posoco.CommandOutcome::Failure(
      reason="Keychain is unavailable on this host.",
    )
  }
  let confirmed = self.ui.request(
    @posoco.UiRequest::Confirm(
      prompt="Switch credential storage from \{current.id()} to \{backend.id()}? Existing credentials will not be copied or deleted. Sign in again for providers without a credential in the selected backend.",
    ),
  ) catch {
    @posoco.UiError::Cancelled => @posoco.UiResponse::Cancelled
    _ =>
      return @posoco.CommandOutcome::Failure(
        reason="Could not confirm the credential storage change.",
      )
  }
  match confirmed {
    Cancelled | No => credential_backend_cancelled(current)
    Yes => {
      if backend == Keychain && !(self.keychain_available)() {
        return @posoco.CommandOutcome::Failure(
          reason="Keychain is unavailable on this host.",
        )
      }
      (self.save)(backend) catch {
        _ =>
          return @posoco.CommandOutcome::Failure(
            reason="Could not save the credential storage setting.",
          )
      }
      credential_backend_feedback(
        "Credential storage set to \{backend.id()}. Restart Cetas to use it.",
        backend,
        true,
      )
    }
    _ =>
      @posoco.CommandOutcome::Failure(
        reason="Unexpected credential storage confirmation response.",
      )
  }
}

///|
pub impl @posoco.CommandPort for CredentialBackendCommand with fn invoke(
  self,
  id,
  args,
) {
  if id != credentials_command_id {
    raise @posoco.CommandError::NotFound(id)
  }
  let requested = requested_backend(args)
  if self.in_progress {
    return @posoco.CommandOutcome::Failure(
      reason="A credential storage change is already in progress.",
    )
  }
  self.in_progress = true
  defer {
    self.in_progress = false
  }
  self.change_backend(requested)
}

///|
pub extend CredentialBackendCommand with @posoco.Extension::{
  extension_id,
  manifest,
}

///|
pub extend CredentialBackendCommand with @posoco.CommandPort::{commands, invoke}
