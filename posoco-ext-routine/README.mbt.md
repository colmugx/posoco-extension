# posoco-ext-routine

Domain-agnostic scheduled and event-driven automation (**Routines**) extension for Posoco.

- Supports user-friendly presets (`manual`, `interval`, `daily`, `weekly`) alongside `cron` and `event` triggers.
- Computes sleep-safe next-run timestamps (coalesces missed periodic ticks into a single catch-up run).
- Publishes `posoco_ext_routine:routines@1` (`surface: "routine_page"`) over Posoco 0.26 `UiResources` and handles `routine.create`, `routine.update`, `routine.toggle`, `routine.delete`, and `routine.run_now` actions.
- Exposes Agent tools (`routine_list`, `routine_create`, `routine_update`, `routine_toggle`, `routine_delete`, `routine_run_now`) so conversational orchestrators can set up automations from natural language.
