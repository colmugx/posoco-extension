# posoco-kit-fuwabox

Posoco adaptation layer bridging `posoco-ext-workspace` and `posoco-kit-keychain` to **`colmugx/fuwabox`** with zero changes to `colmugx/posoco` core.

## Responsibilities

1. **Workspace Policy Translation (`policy_bridge.mbt`)**: Converts `@workspace.WorkspacePolicy` roots and protected defaults (`.git` RO, `.env` Hidden) into a fail-closed Fuwabox `SandboxPlan` JSON payload ready for `fuwabox-helper`.
2. **Keychain SecretResolver Adapter (`keychain_resolver.mbt`)**: Wraps `@keychain.read(service, account)` into a trusted host-side `HostSecretResolver` trait (fail-closed on missing items or unsupported platforms; never discloses secret bytes in errors).
3. **Helper Command Wrapping (`helper_plan.mbt`)**: Compiles `(program, args, cwd)` into a fail-closed `fuwabox-helper` invocation when the probed backend reports `run_enabled=true`.
