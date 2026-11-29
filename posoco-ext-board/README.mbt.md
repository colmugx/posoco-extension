# posoco-ext-board

Domain-agnostic **Work Management & Scheduling** extension for [Posoco](https://github.com/colmugx/posoco).

- **Pure scheduling primitives**: `BoardTask`, `TaskStatus` (`queued` / `running` / `blocked` / `done` / `cancelled`), `TaskPriority`, `TaskSchedule` (`immediate` / `deferred` / `recurring`), DAG `dependencies`, optional `workspace` / `session_id` / `assignee_id` / `model` / `metadata`.
- **Zero Agile coupling**: Agile roles (`PO/SM/RD/SET/TE`), `user_story`, `definition_of_done`, and 7-lane Kanban workflows live in `colmugx/posoco-ext-agileteam`.
- **Full Posoco `UiResources` + `UiAction` loop**: publishes `posoco_ext_board:board@1` (`surface: "rail_page"`) so hosts like Scena mount it dynamically below `Home` and send `task.create` / `task.update` / `task.transition` / `task.delete` actions directly back to the extension.
- **Agent tools**: `board_list`, `board_create`, `board_update`, `board_transition`, `board_delete` let any Agent or Orchestrator perceive and schedule board state in real time.
