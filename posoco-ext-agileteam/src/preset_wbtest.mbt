///|
test "agileteam presets bootstrap posoco-ext-team with PO/SM/RD/SET/TE" {
  let team = @core_team.TeamService::new()
  bootstrap_agile_team(team)
  // Idempotent second call keeps exactly 5 preset members.
  bootstrap_agile_team(team)
  assert_eq(team.snapshot().members.length(), 5)
  assert_eq(team.snapshot().members[0].id, "agile-po")
  assert_eq(team.snapshot().members[2].id, "agile-rd")
}
