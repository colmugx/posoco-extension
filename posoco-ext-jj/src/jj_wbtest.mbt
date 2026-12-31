///|
test "parse_jj_version_banner validates real jj banners and rejects shims" {
  assert_eq(parse_jj_version_banner("jj 0.28.0\n"), Some("0.28.0"))
  assert_eq(
    parse_jj_version_banner("jj 0.45.1-dev+abc123\nextra line"),
    Some("0.45.1-dev+abc123"),
  )
  assert_eq(parse_jj_version_banner("jj 0.45.1"), Some("0.45.1"))
  assert_eq(parse_jj_version_banner("git version 2.45.0"), None)
  assert_eq(parse_jj_version_banner("jj not-a-version"), None)
  assert_eq(parse_jj_version_banner(""), None)
}

///|
test "JjExtension manifest contributes zero tools and byte-stable prompt" {
  let ext = JjExtension::from_detected(
    "/opt/homebrew/bin/jj",
    "0.45.1",
    Colocated,
  )
  assert_eq(ext.extension_id(), "posoco_ext_jj")
  let m = ext.manifest()
  assert_eq(m.tools.length(), 0)
  assert_eq(m.prompt_contributors.length(), 1)
  let p1 = @posoco.SystemPromptContributor::system_prompt(ext)
  let p2 = @posoco.SystemPromptContributor::system_prompt(ext)
  assert_eq(p1, p2)
  assert_true(p1.contains("jj status"))
  assert_true(p1.contains("jj undo"))
  assert_true(p1.contains("do NOT run `git add`"))
}

///|
test "detect_repo_kind distinguishes none, git, jj, and colocated" {
  let base = "/tmp/posoco-ext-jj-test-kinds"
  let plain = base + "/plain"
  let git_dir = base + "/gitonly"
  let jj_dir = base + "/jjonly"
  let colocated = base + "/colocated"
  let nested = colocated + "/a/b"
  @xfs.create_dir(base) catch {
    _ => ()
  }
  for
    d in [
      plain,
      git_dir,
      git_dir + "/.git",
      jj_dir,
      jj_dir + "/.jj",
      colocated,
      colocated + "/.jj",
      colocated + "/.git",
      colocated + "/a",
      nested,
    ] {
    @xfs.create_dir(d) catch {
      _ => ()
    }
  }
  assert_eq(detect_repo_kind(plain), JjRepoKind::None)
  assert_eq(detect_repo_kind(git_dir), JjRepoKind::GitOnly)
  assert_eq(detect_repo_kind(jj_dir), JjRepoKind::Jj)
  assert_eq(detect_repo_kind(colocated), JjRepoKind::Colocated)
  assert_eq(detect_repo_kind(nested), JjRepoKind::Colocated)
  assert_eq(JjRepoKind::Colocated.as_word(), "colocated")
  assert_eq(JjRepoKind::GitOnly.as_word(), "git")
}

///|
async test "JjExtension::detect returns None immediately when disabled" {
  let ext = JjExtension::detect(cwd="/tmp", enabled=false)
  assert_true(ext is None)
}
