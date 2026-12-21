# RFC: Integrating `colmugx/fuwabox` and `colmugx/fuwapod` into `posoco-extension`

- **Status**: Draft / Ready for Implementation
- **Scope**: `colmugx/posoco-extension` (consumes `colmugx/fuwabox` and `colmugx/fuwapod`, zero changes to `colmugx/posoco` core)
- **Downstream Consumers**: `colmugx/cetas` (CLI/TUI/ACP) and `colmugx/scena` (Desktop GUI + Band Mode)

---

## 1. Motivation & Layering Rule

Both `fuwabox` (OS capability sandbox + use-without-read `SecretBroker`) and `fuwapod` (persistent compute node protocol) live as standalone, zero-Posoco-dependency MoonBit community libraries.

`posoco-extension` provides the single canonical Posoco adaptation layer so that **both `cetas` and `scena` inherit identical isolation, secret-brokering, and persistent-pod semantics** without duplicating code.

**Impact on `colmugx/posoco` core**: **Zero core changes.** Existing ports (`Extension`, `ToolProvider`, `ToolCancellable`, `UiResourceDraft`, `ApprovalSource`) already cover every requirement.

---

## 2. New Packages & Narrow Seams

### 2.1 `posoco-kit-fuwabox` (New Kit)
Bridges `colmugx/fuwabox` with existing Posoco extensions:
- **Workspace Policy Translator**: Converts `posoco-ext-workspace` (`policy.mbt`) roots and protected subpaths into `fuwabox.FileSystemPolicy` (`RO` baseline, `RW` workspace, `RO` `.git`, `Hidden` `.env` / `~/.ssh`).
- **Keychain -> `SecretResolver` Adapter**: Wraps `posoco-ext-credentials` + `posoco-kit-keychain` into `fuwabox.SecretResolver` so `SecretBroker` materializes credentials only inside the trusted host process.
- **Helper Resolution**: Locates the native `fuwabox-helper` executable across `native` (`@process`) and `js` (`Bun.spawn`) targets and caches `--probe` capability state.

### 2.2 `posoco-ext-bash` & `posoco-ext-ps1` (Incremental Seam)
Do **not** rewrite subprocess supervision or cancellation (`EffectId`, `SIGTERM -> grace -> SIGKILL`, `shell_child_settle`, Bun `AbortController`). Add an optional execution wrapper hook:

```text
Current:
  bash -> spawn("sh", ["-c", cmd])

With Fuwabox:
  bash -> Command("sh", ["-c", cmd])
       -> fuwabox.prepare(policy, backend)
       -> spawn("fuwabox-helper", [..., "--", "sh", "-c", cmd])
       -> existing CancellableShellRuntime

With Fuwapod target binding:
  bash -> Pod.ExecPort.exec("sh", ["-c", cmd])
```

### 2.3 `posoco-ext-mbtx` (Two-Layer Defense)
Wrap `moonrun` execution in `posoco-ext-mbtx/src/process.mbt` with `fuwabox`:
- `moonrun` process policy governs *what* a Wasm tool may ask to spawn.
- `fuwabox` enforces *what the entire spawned OS process tree can actually access*.

### 2.4 `posoco-ext-fuwapod` (New Extension, LazyTools-Compatible)
Mounted as a deferred extension (`posoco-ext-lazytools`) so ordinary turns pay 0 schema token overhead:
- Tools: `pod_status`, `pod_exec`, `pod_files`, `pod_request_takeover`.
- Emits semantic `UiResourceDraft` (`namespace = "posoco_ext_fuwapod"`, `name = "pod"`) surfacing Pod state (`Running`, `NeedsHuman`, `Suspended`) and takeover actions.
- Exposes `PodBinding` metadata compatible with `posoco-ext-subagent` and `posoco-ext-team` so delegated workers / Band musicians bind to isolated Pods per workspace or trust domain.

---

## 3. Rollout Order

1. **Phase 1**: Land `fuwabox` Linux backend + `fuwabox-benchmark` conformance gate (`run_enabled=true`).
2. **Phase 2**: Add `posoco-kit-fuwabox` and wire optional `CommandWrapper` into `posoco-ext-bash` and `posoco-ext-mbtx`; verify in `cetas-core`.
3. **Phase 3**: Add `posoco-ext-fuwapod` consuming `colmugx/fuwapod` (`NodeRef`, `PodState`, `ExecPort`, `DisplayPort`, `PtyPort`) and roll into both `cetas` and `scena`.
