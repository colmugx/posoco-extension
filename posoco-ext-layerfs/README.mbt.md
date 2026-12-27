# posoco-ext-layerfs

Execution-state **Workspace VCS & Swarm isolation** extension for Posoco hosts (`cetas` and `scena`), integrating [LayerFS v2](https://github.com/Ephemeral-AI-Lab/layerfs) via Posoco's native `UiResource`, `UiHost` bidirectional action, and `UiPort` confirmation protocols.

## Why LayerFS + Posoco UI Protocol

Like LayerFS's official DeepSeek Harness plugin (`dsh-layerfs`), LayerFS's workspace topology, parallel Swarm branch graph, and CLI call audit log need first-class visual surfaces and interactive controls rather than plain text tool outputs:

- **`UiResource` (`@posoco.UiResources` + `@posoco.UiResourceDraft`)**:
  - `posoco_ext_layerfs:workspace@1` (`key = "layerfs_workspace"`) — Project binding, machine/store health (`doctor`), mounted Workspaces, and orphan lease count.
  - `posoco_ext_layerfs:graph@1` (`key = "layerfs_graph"`) — Parallel Swarm branch tree, per-branch diff stats/status, and Turn checkpoints.
  - `posoco_ext_layerfs:call_log@1` (`key = "layerfs_call_log"`) — Structured ring buffer of recent `layerfs` invocations, exit codes (highlighting Exit Code 3 outcome-unknown events), and latency.
- **`UiHost` bidirectional actions (`set_action_handler`)**:
  - Handles `doctor.run`, `project.bind`, `workspace.unmount`, `orphans.cleanup`, `branch.diff`, `branch.deliver`, `branch.discard`, `checkpoint.create`, `turn.rewind`, and `log.clear` directly from Scena / Cetas UI surfaces and re-publishes updated `UiResourceDraft`s.
- **`UiPort` fail-closed governance (`@posoco.UiPort` + `Capability::Ui`)**:
  - Destructive or host-mutating actions (`branch.deliver`, `branch.discard`, `turn.rewind`, `orphans.cleanup`) require an explicit `@posoco.UiRequest::Confirm` approval when `require_ui_confirmation = true`. If no `UiPort` is attached or the user declines, execution fails closed.

## Safety Guardrails

1. **No `--force` / `-f`**: `build_layerfs_argv` and `layerfs_workspace_exec` reject `--force` / `-f` flags.
2. **No CLI `--password`**: `build_layerfs_argv` rejects `--password` arguments (use `--password-stdin` in backend adapters).
3. **Exit Code 3 (`outcome_unknown`)**: Treated as an uncertain outcome requiring state reconciliation (`layerfs_status` / `layerfs_branch_list`) rather than blind retry.
4. **Caller-scoped leases**: Only Workspaces owned by this extension's `caller` prefix (`scena:<session>:<agent>`) are unmounted on shutdown or orphan cleanup.
5. **Host Git repo remains the durable source of truth**: LayerFS branches isolate execution state; changes enter the host repo only through explicit review and delivery.

## Tools & Slash Command

- **Tools (`ToolProvider`)**: `layerfs_status`, `layerfs_branch_fork`, `layerfs_branch_list`, `layerfs_workspace_commit`, `layerfs_branch_diff`, `layerfs_workspace_exec`, `layerfs_deliver`, `layerfs_discard`, `layerfs_rewind`.
- **Command (`CommandPort`)**: `/layerfs` (alias `/lfs`) supporting `status`, `bind`, `doctor`, `branch`, `checkpoint`, `rewind`, `deliver`, `discard`.

## Host Integration

Host applications (`scena` Go/MoonBit bridge or `cetas` CLI runner) implement the narrow `LayerFsBackend` trait invoking `layerfs <family> <call> ... --caller <name> --json` and mount `LayerFsExtension` in their extension registry.
