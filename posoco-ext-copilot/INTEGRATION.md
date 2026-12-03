# GitHub Copilot integration onboarding

Status: independent third-party integration draft; no approved Posoco OAuth
client, confirmed direct inference access, or official partnership yet.

## Contact GitHub

Use the [Technology Partnerships contact form](https://github.com/partners/technology-partners/contact)
to ask for the supported technical onboarding path for an independent
Copilot-powered coding harness. This is an inquiry, not a claim of existing
partnership. If GitHub directs us to the formal partner application, the
maintainer should review its terms and supply accurate personal/project details.

### Request description

Posoco is an open-source agent framework and Cetas is its coding-agent host.
We would like to add GitHub Copilot as a native inference provider, in the
same general integration category as OpenCode. Posoco retains its own agent
loop, tool execution, conversation state, and model selection. Users would
authorize their own GitHub accounts via GitHub's device flow and use their
own eligible Copilot subscription, subject to organization policy, usage
limits and normal billing.

We intend to identify the application and every request as Posoco/Cetas and
will not reuse another application's client ID or impersonate another editor.
Could you direct us to the supported onboarding process for third-party
harness inference, including the application identity and OAuth permissions,
integration guide/API contract, request attribution and billing requirements,
model discovery and organization policy enforcement, and any verification
or review needed before distribution? If the appropriate interface differs
from the Copilot SDK's agent-session API, please point us to that interface.

### Relevant links

- https://github.com/colmugx/posoco
- https://github.com/colmugx/posoco-extension/pull/214
- https://github.com/colmugx/cetas
- https://github.blog/changelog/2026-01-16-github-copilot-now-supports-opencode/

## Cetas composition handoff

Verified against Cetas main's shared provider assembly and login code.
Do not publish or add an unresolved module dependency before the extension
is released and its direct inference contract validated.

1. Add the released `colmugx/posoco-ext-copilot` module to
   `cetas-core/moon.mod` and its package alias to
   `cetas-core/lib/moon.pkg`. Follow the existing native, JS and wasm target
   requirements; run checks for each supported target.
2. In `cetas-core/lib/provider_assembly.mbt`, instantiate the same
   `CopilotProvider` with a distributor-owned authorized public client ID
   and add it to `provider_factories`, `oauth_factories`, and
   `refreshable_factories`. Do not add it to `api_key_factories`.
   Keep the identity constant at the composition root; users do not enter it.
   Do not add a provider-ID switch to core orchestration.
3. `cetas-core/lib/provider_login.mbt` already handles generic first login
   via factory traits and provider credential snapshots; use that path even
   when build returns Unconfigured. Confirm native and JS frontend setup
   discovery reaches it without requiring a pre-existing model slot.
4. Keep provider id `github-copilot`, persist the user OAuth credential
   through the existing host credential store, invalidate/rebuild the
   catalog after login/logout/refresh, and test revocation and account changes.
   Do not update the historical composition/recipes.csv.
5. Add host acceptance tests: no pre-existing credential, provider advertised
   in /login with OAuth only, device authorization notification, cancel,
   successful login, account catalog in /model, chat/tool call, restart,
   logout and policy removal. Redact secrets in diagnostics and traces.

## Release checklist

- [ ] GitHub confirms supported application identity and inference access.
- [ ] Correct user/agent interaction and billing attribution verified against
      the GitHub integration contract; no borrowed identities or discounts.
- [ ] Actual eligible subscription device login, model discovery, streaming
      tool calls and compaction smoke-tested; denial and revocation verified.
- [ ] Native, JS and required host targets pass compiler/tests, generated
      public interface and formatter checked in.
- [ ] Cetas publishes a build with the authorized public client identity and
      no extra user setup beyond GitHub device authorization.

No request to GitHub has been submitted by adding this document.
