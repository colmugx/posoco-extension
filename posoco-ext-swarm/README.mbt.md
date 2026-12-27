# posoco-ext-swarm

Ephemeral **Scale-Out & Reduce Agent Swarm** extension for Posoco hosts (`cetas` and `scena`).

## Architectural Boundary

Within `colmugx/posoco-extension`, multi-agent capabilities are intentionally layered into orthogonal extensions:

- `posoco-ext-subagent`: **Runtime primitive** — 1:1 child agent spawning, context isolation, background execution.
- `posoco-ext-team` / `posoco-ext-agileteam` + `posoco-ext-board`: **Persistent team** — fixed roles/personas, shared task board, cross-turn collaboration.
- `posoco-ext-workflow`: **Static orchestration** — deterministic step pipelines.
- **`posoco-ext-swarm`** (this package): **Ephemeral fan-out & convergence** — dynamic sharding for a single goal, bounded concurrency/token/critical-path budgets, distilled Context Sharding output, and automatic cleanup on completion.

## Built-in Strategies (`SwarmStrategy`)

1. **`ReviewPanel`** (always read-only): Concurrently evaluates a target across independent review dimensions (e.g., security, performance, architecture, tests) and distills deduplicated findings.
2. **`MapReduce`**: Fans out a list of independent shards (modules, files, batch items) in bounded concurrency waves and reduces results into a single summary.
3. **`BestOfN`**: Runs N competing candidates for the same goal on isolated workspaces, compares outcomes/diffs, delivers only the selected winner, and automatically releases all losing workspaces.

## Orthogonal Host Traits

- **`SwarmWorkerRunner`**: Executes and cancels individual ephemeral workers (hosts bridge `posoco-ext-subagent`'s `ChildComposer`, ACP, or CLI runners).
- **`SwarmWorkspaceLeaseProvider`**: Allocates, delivers, and releases workspaces per worker. Ships with `SharedReadOnlyWorkspaceProvider` for zero-overhead read-only Swarms; write-mode Swarms plug in `GitWorktree` or `posoco-ext-layerfs` without coupling `posoco-ext-swarm` to any specific VCS backend.

## Native Posoco UI Protocols

- **`UiResource` (`posoco_ext_swarm:run@1`)**: Live Swarm HUD rendered compactly in Cetas (TUI) and as expandable lanes/diff cards in Scena (Desktop GUI + Band Mode).
- **`UiHost` bidirectional actions (`set_action_handler`)**: `swarm.cancel`, `swarm.worker.stop`, `swarm.winner.select`, `swarm.deliver`, `swarm.discard`.
- **`UiPort` batch governance (`Capability::Ui`)**: Write-mode Swarms ask once before fan-out (plan + budget pre-flight) and once before settlement (`deliver`), avoiding per-worker permission storms while failing closed when headless.
