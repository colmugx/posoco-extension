# posoco-ext-fuwapod

Location-agnostic persistent compute node (**Fuwapod**) extension for Posoco (`cetas` and `scena`).

Designed to be mounted as a deferred extension (`posoco-ext-lazytools`) so ordinary turns incur zero schema token tax.

## Tools

- `pod_status`: Inspect current Pod URI (`fuwapod://<provider>/<pod_id>`), lifecycle state (`running`, `needs_human`, `suspended`, `stopped`), display streams, and CDP availability.
- `pod_exec`: Execute a command inside the bound Pod (enforcing inner `Fuwabox` isolation). Automatically blocked while `needs_human` takeover is active.
- `pod_files`: Read or write files inside the Pod workspace (`op = "read" | "write"`).
- `pod_request_takeover`: Transition the Pod into `needs_human` for CAPTCHA, 2FA, or OAuth login and emit a semantic `UiResourceDraft` (`posoco_ext_fuwapod:pod@1`) so Cetas (TUI) and Scena (Desktop GUI + Band Mode) surface an interactive takeover card.

## Host Integration

Host applications implement the narrow `FuwapodBackend` trait backed by `colmugx/fuwapod` (`PodDaemon` / `PodRegistry` / Scena Go `pod_host/`) without modifying `colmugx/posoco` core.
