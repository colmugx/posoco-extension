///|
/// config_wbtest.mbt — configuration validation, loopback detection, and
/// the credential boundary (scenarios: remote-without-credential,
/// explicit credential precedence, InvalidConfig shapes).

///|
test "default configuration uses the documented local gateway" {
  let config = local_config()
  inspect(config.base_url, content="http://127.0.0.1:3425")
  inspect(config.enabled, content="true")
  inspect(config.connect_timeout_ms, content="5000")
  debug_inspect(config.credential, content="None")
  // Loopback endpoint with no credential: neutral default app token (never claims bare "posoco").
  debug_inspect(effective_token(config), content="Some(\"magpie-posoco-app\")")
}

///|
test "host app_id and app_version separate product attribution from posoco runtime" {
  let scena_cfg = must_config(() => {
    MagpieConfig::MagpieConfig(app_id="scena", app_version=Some("0.9.0"))
  })
  debug_inspect(effective_token(scena_cfg), content="Some(\"magpie-scena\")")
  let headers = gateway_headers_for_config(scena_cfg, "magpie-scena")
  inspect(
    headers.get("User-Agent").unwrap_or(""),
    content="scena/0.9.0 (posoco-ext-magpie)",
  )
  let third_party = must_config(() => {
    MagpieConfig::MagpieConfig(app_id="acme-agent")
  })
  debug_inspect(
    effective_token(third_party),
    content="Some(\"magpie-acme-agent\")",
  )
  let tp_headers = gateway_headers_for_config(third_party, "magpie-acme-agent")
  inspect(
    tp_headers.get("User-Agent").unwrap_or(""),
    content="acme-agent (posoco-ext-magpie)",
  )
  try MagpieConfig::MagpieConfig(app_id="bad/id with spaces") catch {
    MagpieGatewayError::InvalidConfig(_) => ()
    _ => fail("expected InvalidConfig for invalid app_id")
  } noraise {
    _ => fail("expected InvalidConfig for invalid app_id")
  }
}

///|
test "base_url normalization and scheme validation" {
  inspect(
    must_config(() => {
      MagpieConfig::MagpieConfig(base_url="http://127.0.0.1:3425/")
    }).base_url,
    content="http://127.0.0.1:3425",
  )
  inspect(
    must_config(() => {
      MagpieConfig::MagpieConfig(base_url="https://magpie.example.com")
    }).base_url,
    content="https://magpie.example.com",
  )
  try MagpieConfig::MagpieConfig(base_url="ftp://magpie.example.com") catch {
    MagpieGatewayError::InvalidConfig(_) => ()
    _ => fail("expected InvalidConfig")
  } noraise {
    _ => fail("expected InvalidConfig")
  }
  try MagpieConfig::MagpieConfig(base_url="http://") catch {
    MagpieGatewayError::InvalidConfig(_) => ()
    _ => fail("expected InvalidConfig")
  } noraise {
    _ => fail("expected InvalidConfig")
  }
}

///|
test "non-positive timeout and effort-without-model are invalid" {
  try MagpieConfig::MagpieConfig(connect_timeout_ms=0) catch {
    MagpieGatewayError::InvalidConfig(_) => ()
    _ => fail("expected InvalidConfig")
  } noraise {
    _ => fail("expected InvalidConfig")
  }
  try MagpieConfig::MagpieConfig(selected_effort=Some("high")) catch {
    MagpieGatewayError::InvalidConfig(_) => ()
    _ => fail("expected InvalidConfig")
  } noraise {
    _ => fail("expected InvalidConfig")
  }
}

///|
test "explicit credential wins; remote endpoints get none without one" {
  let remote = "https://magpie.example.com"
  debug_inspect(
    effective_token(
      must_config(() => MagpieConfig::MagpieConfig(base_url=remote)),
    ),
    content="None",
  )
  debug_inspect(
    effective_token(
      must_config(() => {
        MagpieConfig::MagpieConfig(
          base_url=remote,
          credential=Some("sk-magpie-gateway"),
        )
      }),
    ),
    content="Some(\"sk-magpie-gateway\")",
  )
  // A configured credential is honored even on loopback.
  debug_inspect(
    effective_token(
      must_config(() => {
        MagpieConfig::MagpieConfig(credential=Some("sk-magpie-gateway"))
      }),
    ),
    content="Some(\"sk-magpie-gateway\")",
  )
}

///|
test "loopback detection covers the documented hosts and ports" {
  inspect(is_loopback_url("http://127.0.0.1:3425/api/hello"), content="true")
  inspect(is_loopback_url("http://localhost:3425/v1/models"), content="true")
  inspect(is_loopback_url("http://[::1]:3425/api/hello"), content="true")
  inspect(is_loopback_url("http://user@127.0.0.1:3425"), content="true")
  inspect(is_loopback_url("https://magpie.example.com"), content="false")
  inspect(is_loopback_url("http://192.168.1.20:3425"), content="false")
  inspect(is_loopback_url("not a url"), content="false")
}

///|
test "gateway urls append the path to the normalized base" {
  let config = must_config(() => {
    MagpieConfig::MagpieConfig(base_url="http://127.0.0.1:3425/")
  })
  inspect(
    gateway_url(config, "/api/hello"),
    content="http://127.0.0.1:3425/api/hello",
  )
  inspect(
    gateway_url(config, "/v1/models"),
    content="http://127.0.0.1:3425/v1/models",
  )
}
