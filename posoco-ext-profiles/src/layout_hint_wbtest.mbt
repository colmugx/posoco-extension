///|
test "ProfileManifest layout_hint round-trips and omits when unset" {
  let minimal = ProfileManifest(
    id="minimal",
    name="Minimal",
    description="No layout hint",
    exts=[],
  )
  assert_eq(minimal.layout_hint, None)
  match minimal.to_json() {
    Json::Object(fields) => assert_false(fields.contains("layout_hint"))
    _ => fail("expected JSON object")
  }

  let studio = ProfileManifest(
    id="studio",
    name="Studio",
    description="Creator layout",
    exts=["posoco_ext_read"],
    layout_hint=Some("creator_studio"),
  )
  let wire = studio.to_json()
  match parse_profile_manifest(wire) {
    Ok(parsed) => {
      assert_eq(parsed.layout_hint, Some("creator_studio"))
      assert_eq(parsed, studio)
    }
    Err(err) => fail("unexpected parse error: " + err)
  }
}
