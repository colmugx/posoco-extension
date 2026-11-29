# posoco-ext-team

Fine-grained, domain-neutral **Team Member & Recruitment** extension for [Posoco](https://github.com/colmugx/posoco).

- **Member profiles**: `name`, `avatar`, `role_title`, `personality`, `system_prompt`, `skills`, `visible_workspaces`, `model`, `effort`, and execution `backend` (`NativeSession` or future `AcpClient`).
- **Manual & Auto-Recruit**:
  - Hosts manage members via `posoco_ext_team:roster@1` (`member.recruit`, `member.update`, `member.remove`).
  - Orchestrators suggest new partners via `team_propose_recruit`, which publishes an interactive `posoco_ext_team:recruit_proposal@1` (`surface: "transcript_card"`) with `proposal.accept` / `proposal.dismiss`.
- **Reusable**: powers both Scena's Critters / 乐手 / こびと and Cetas's `posoco-ext-agileteam` presets.
