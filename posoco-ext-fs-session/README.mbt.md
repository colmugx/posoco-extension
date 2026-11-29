# posoco-ext-fs-session

A [Posoco](https://mooncakes.io/docs/colmugx/posoco) `SessionPort` that
persists sessions as deterministic JSONL files — one `<session-id>.jsonl`
per session under a root directory.

## Ports contributed

| Port | Contribution |
|------|--------------|
| `SessionPort` | `load`, `save`, `append_messages`, `checkpoint`, `truncate`, `fork`, `list`, `delete`, `search`, `read_range` |
| `Extension` | composes into `Agent(exts=[...])` as a session extension |

## Usage

```bash
moon add colmugx/posoco-ext-fs-session
```

```moonbit nocheck
// moon.pkg: "colmugx/posoco-ext-fs-session" @fs_session

///|
let store = @fs_session.JsonlSessionStore(home + "/.cetas/sessions")

///|
let agent = @posoco.Agent(
  exts=[store, ..other_extensions],
  config~,
  events=@posoco.EventSystem(),
)
```

## File format

The first line is the session metadata object; every following line is one
message. Records written by the store end with `\n`. Images use
`media_type`/`data`; the reader also accepts the legacy `url`/`mime` shape.

## Target contract

- **Native** uses MoonBit filesystem APIs.
- **JS** uses `node:fs` and runs on Node and Bun.

Both targets return an empty session when the requested file does not exist.
Filesystem and codec failures remain observable as typed `SessionError`
values.

## Listing sessions

`JsonlSessionStore::list_ids()` (inherent method, both targets) returns every
persisted session id: the stems of the `<id>.jsonl` entries in the root,
re-checked by `validate_session_id`, deduplicated, and sorted
character-lexicographically — clock-minted ids (`cetas-<ms>`) therefore sort
chronologically. A missing root directory is an empty list, the same
missing-means-empty rule `load` applies; entries that are not `<id>.jsonl`
files or whose stem fails validation are ignored.

`SessionPort::list(limit?)` reads only the metadata headers. `delete(id)`
removes only the journal in this root and is a no-op if it is already absent;
it never deletes host-owned companion files.

`session_search` matches visible user and assistant text in this root, excluding
the active session and synthetic context. Results use zero-based message indices
for `session_read`, not physical line numbers. No cross-project scan or index is
required.

## Session titles

`JsonlSessionStore::summary()` exposes host-facing session presentation
metadata. Explicit `metadata["name"]` wins; otherwise new sessions use
Posoco's stable `metadata[@posoco.SESSION_TITLE_METADATA_KEY]` value, derived
from the first admitted caller input before memory or hook injection. Journals
created before that metadata key existed retain a compatibility-only fallback
to their first user-role message. Hosts should consume `display_title()`
instead of inferring human provenance from transcript roles.

## Versioned model selection through a neutral control

Hosts may inject `selection_control : &ModelManagerControl` when constructing
`JsonlSessionStore`. At each save or append, the store snapshots
`active_selection` and `manager_id` **through that interface**, writes
owner-qualified `posoco.model_selection_v2`, and increments its local revision
only when the logical selection changes. The store never inspects a concrete
manager type, provider name, model ID syntax, or upstream routing decision.

The v2 owner is required during restoration: `selection_for_owner` refuses
a mismatched owner even when the model ID happens to match. Existing legacy
sessions remain readable. The event-only recording path is retained
for hosts that do not inject a control. An optional manual
`observe_selection_v2` injection remains supported for existing callers.

The append fast path verifies it is still writing the last committed journal
and that no new model selection needs to be written.

## Model selection record

When the store is composed with an event channel — the owner-bound `Events`
capability passed as `JsonlSessionStore(events~)`, or the process default
`EventSystem` registered before construction — it subscribes to the ext-llm
router's `@kit_events.ModelSelection` events (filtered by the envelope's
publisher namespace, `posoco_ext_llm`) and records the active slot id and
explicit reasoning effort into the metadata line under
`posoco.model_selection` (shape `{"slot_id": ..., "effort": ... | null}`).
The record reflects the selection at the moment of the last persist — the
model that produced the transcript's tail — so a switch that is never
followed by a persist is not recorded. Stores composed without a channel never
observe anything and never decorate, leaving journals written without a channel
untouched.
`summary()` projects the record as `model`/`effort` fields, and
`model_selection_from_metadata()` reads it from an already-loaded session;
hosts use these to restore the session's model on resume.

## Behavior

- **Session ids are filename stems** — validated at the storage boundary
  (`validate_session_id`): non-empty, no path separators, no `.`/`..`, so a
  caller cannot escape the root directory.
- **`checkpoint`** appends canonical messages and optionally replaces Agent
  metadata in the same commit. A `None` metadata argument retains the existing
  metadata. The store preserves the latest explicit `/name` and applies its cwd
  and model-selection fields independently of the Agent snapshot.
- **`save`**, `truncate`, and checkpoints that update both header and tail use
  a same-directory replacement. A tail-only checkpoint can append directly to
  an unchanged, verified journal. This is not a multi-writer protocol or a
  power-loss durability guarantee.
- Malformed complete lines fail with `SessionError::Load`. An unterminated
  malformed final message is treated as a torn append; the next successful
  write removes it before adding messages.
