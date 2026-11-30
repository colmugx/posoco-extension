///|
fn expect_invalid(
  call : () -> Unit raise @posoco-kit-keychain.KeychainError,
  detail : String,
) -> Unit raise {
  try call() catch {
    @posoco-kit-keychain.KeychainError::InvalidArgument(detail=actual) =>
      assert_eq(actual, detail)
    err => raise err
  } noraise {
    _ => fail("expected InvalidArgument")
  }
}

///|
test "reject empty keys and values before opening a Keychain" {
  expect_invalid(
    () => ignore(@posoco-kit-keychain.read("", "provider")),
    "service must not be empty",
  )
  expect_invalid(
    () => @posoco-kit-keychain.delete("app", ""),
    "account must not be empty",
  )
  expect_invalid(
    () => @posoco-kit-keychain.write("app", "provider", b""),
    "value must not be empty",
  )
}

///|
test "reject the system namespace that expands the search list" {
  expect_invalid(
    () => @posoco-kit-keychain.delete("ProtectedCloudStorage.test", "provider"),
    "service uses a reserved Keychain namespace",
  )
}

///|
test "reject NUL without disclosing inputs" {
  expect_invalid(
    () => ignore(@posoco-kit-keychain.read("sensitive\u0000suffix", "provider")),
    "service must not contain NUL",
  )
  expect_invalid(
    () => @posoco-kit-keychain.delete("app", "\u0000suffix"),
    "account must not contain NUL",
  )
  expect_invalid(
    () => {
      @posoco-kit-keychain.write(
        "app",
        "provider",
        b"secret",
        label="\u0000label",
      )
    },
    "label must not contain NUL",
  )
  expect_invalid(
    () => {
      @posoco-kit-keychain.write(
        "app",
        "provider",
        b"secret",
        comment="note\u0000suffix",
      )
    },
    "comment must not contain NUL",
  )
}

///|
test "reject unpaired surrogates before encoding a key" {
  let emoji = "🔐"
  for
    malformed in [
      emoji.unsafe_substring(start=0, end=1),
      emoji.unsafe_substring(start=1, end=2),
    ] {
    expect_invalid(
      () => ignore(@posoco-kit-keychain.read(malformed, "provider")),
      "service must be valid Unicode",
    )
  }
}

///|
fn expect_unsupported(
  call : () -> Unit raise @posoco-kit-keychain.KeychainError,
) -> Unit raise {
  try call() catch {
    @posoco-kit-keychain.KeychainError::UnsupportedPlatform(detail~) =>
      assert_eq(detail, "requires the macOS native backend")
    err => raise err
  } noraise {
    _ => fail("expected UnsupportedPlatform")
  }
}

///|
test "unsupported backends do not look up, write or delete an item" {
  if !@posoco-kit-keychain.supported() {
    expect_unsupported(() => {
      ignore(@posoco-kit-keychain.read("应用🔐", "账户"))
    })
    expect_unsupported(() => {
      @posoco-kit-keychain.write("应用", "账户", b"a\x00b")
    })
    expect_unsupported(() => @posoco-kit-keychain.delete("应用", "账户"))
  }
}
