# posoco-ext-rex

> **Targets: native (Unix/Windows) + js (bun/node); compiles inert on wasm**

Superlogical [Rex](https://www.superlogical.com/rex/docs/automate/agent-skill) integration for [Posoco](https://mooncakes.io/docs/colmugx/posoco) agents. When a Cetas or Posoco host runs inside a Rex terminal block (`REX_BLOCK` present in the environment), `posoco-ext-rex` makes the agent a first-class participant in Rex orchestration:

1. **Live OSC 7501 Program Status reporting (`Observer` + `Lifecycle`)**: maps turn lifecycle events onto the [OSC 7501 Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status) (`idle`, `working`, `blocked` with `kind=permission|question|auth` and base64 `msg`, `done`, `error` with base64 `msg`, and `clear` on shutdown) so Rex's status bar, `rex block inspect --json`, `rex events --json`, notifications, and external orchestrating agents (Claude Code, Antigravity, Codex) track the agent's exact live state without polling screen scrapes.
2. **Session-start Rex block context injection (`SystemPromptContributor`)**: injects `<rex-environment block="..." ...>` with the current `REX_BLOCK` identity and `rex` CLI orchestration patterns (`rex split`, `rex run`, `rex send --submit`, `rex capture`, `rex block inspect`, `rex wait`), giving Cetas the same immediate topological awareness that `rex skill setup`'s session-start hook gives Claude Code and Codex.

## Ports contributed

| Struct | Port | Contribution |
|--------|------|--------------|
| `RexReporter` | `Observer` | emits OSC 7501 program-status sequences (`working`, `blocked`, `done`, `error`, `idle`) to `stderr` when `emit_osc7501` is enabled |
| `RexReporter` | `Lifecycle` | clears the OSC 7501 program-status record (`state=clear`) on Agent shutdown |
| `RexReporter` | `SystemPromptContributor` | injects `<rex-environment>` with the active `REX_BLOCK`, `REX_SERVER`, and `rex` CLI orchestration contract |
| `RexReporter` | `Extension` | id `posoco_ext_rex`; contributes the observer, lifecycle, and prompt contributor |

Detection is environment-gated on `REX_BLOCK`: outside Rex, `RexReporter::detect()` returns `None` at the cost of a single environment variable probe.

## OSC 7501 Lifecycle Mapping

```text
detect() (registration)               →  ESC ] 7501 ; state=idle:app=cetas ESC \
TurnStarted                           →  ESC ] 7501 ; state=working:app=cetas ESC \
UserRequestStarted(kind="confirm", …) →  ESC ] 7501 ; state=blocked:app=cetas:kind=permission:msg=<base64> ESC \
UserRequestStarted(kind="secret", …)  →  ESC ] 7501 ; state=blocked:app=cetas:kind=auth:msg=<base64> ESC \
UserRequestStarted(kind=…, …)         →  ESC ] 7501 ; state=blocked:app=cetas:kind=question:msg=<base64> ESC \
UserRequestFinished                   →  ESC ] 7501 ; state=working:app=cetas ESC \
TurnCompleted                         →  ESC ] 7501 ; state=done:app=cetas ESC \
TurnFailed(reason)                    →  ESC ] 7501 ; state=error:app=cetas:msg=<base64> ESC \
TurnCancelled                         →  ESC ] 7501 ; state=idle:app=cetas ESC \
Agent shutdown / release()            →  ESC ] 7501 ; state=clear ESC \
```

For TUI hosts (`cetas-go`, `cetas-js`) whose alt-screen renderers already emit OSC 7501 frames in lockstep with terminal diffs, pass `RexReporter::detect(emit_osc7501=false)` to register the `<rex-environment>` prompt contributor without duplicating OSC 7501 writes. Headless/one-shot hosts (`cetas-run`) call `RexReporter::detect()` (`emit_osc7501=true`), which writes OSC 7501 directly to `stderr` (keeping `stdout` pure for answer text or `--jsonl`).

## Scheduling Cetas from Rex, Claude Code, or Antigravity

External agents (Claude Code, Antigravity, Codex) and Rex scripts can launch and orchestrate Cetas in two modes:

1. **Interactive TUI pane with direct message startup (`cetas` / `cetas-js`)**:
   ```bash
   # Split a neighboring Rex block and start Cetas TUI immediately on a task:
   rex split --split right --focus=false --label "cetas" --json -- cetas "Audit auth middleware and add regression tests"

   # Or resume a specific Cetas session with an initial prompt:
   rex split --split right --focus=false --json -- cetas --session <session-id> "Continue with step 2"

   # Send follow-up instructions to a running Cetas block once OSC 7501 reports done/idle:
   rex send -b <block-id> --submit "Now run the integration test suite"
   ```
2. **One-shot headless worker (`cetas run` / `cetas-run`)**:
   ```bash
   rex run --split below --focus=false --wait --json -- cetas run --yolo -- "Summarize all failing tests"
   ```
