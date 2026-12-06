///|
fn gate_summary(block : String?, server : String?, bin : String?) -> String {
  match rex_gate(block, server, bin) {
    Some(cfg) => "open(\{cfg.block}, server=\{cfg.server}, bin=\{cfg.bin})"
    None => "closed"
  }
}

///|
test "rex gate: REX_BLOCK is required, REX_SERVER optional, REX_BIN_PATH defaults to rex" {
  inspect(
    gate_summary(Some("428c0236"), None, None),
    content="open(428c0236, server=, bin=rex)",
  )
  inspect(
    gate_summary(Some("428c0236"), Some("default"), Some("/usr/local/bin/rex")),
    content="open(428c0236, server=default, bin=/usr/local/bin/rex)",
  )
  inspect(
    gate_summary(Some("  428c0236  "), Some(""), Some("  ")),
    content="open(428c0236, server=, bin=rex)",
  )
  inspect(gate_summary(None, Some("default"), None), content="closed")
  inspect(gate_summary(Some(""), Some("default"), None), content="closed")
  inspect(gate_summary(Some("   "), None, None), content="closed")
}
