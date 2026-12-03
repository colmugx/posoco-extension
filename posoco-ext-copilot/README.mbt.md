# posoco-ext-copilot

An independent GitHub Copilot subscription provider for Posoco-native agents,
including Cetas. Posoco owns the agent loop, tools, context and model selection.
This is not a Copilot SDK agent, ACP adapter, or GitHub Models wrapper.

## Integration identity and authorization

Reference OpenCode's direct user OAuth integration protocol, not its identity.
GitHub's January 16, 2026 announcement confirms OpenCode's formal integration;
the technology partner program welcomes third-party integrations. Neither
document grants arbitrary OAuth clients direct inference access automatically.
The official SDK documents per-user OAuth but is a different runtime.

The distributing host must supply its own device-flow-enabled OAuth App client
ID for this integration, ideally a Posoco-owned registered client with confirmed
Copilot inference access. No user should have to register an app or paste a
client ID in the finished product. The ID is public; no client secret is shipped.
Users authorize their own GitHub accounts and use their own subscription.

Identify requests as Posoco (`User-Agent: posoco-ext-copilot`).
Never use OpenCode/VS Code client IDs, editor identities, or fabricated
integration identifiers. Do not label this an official GitHub partnership
without confirmation. If GitHub rejects the application's access, surface the
error and seek the supported onboarding process; never retry as another app.

## Protocol

1. GitHub device authorization at /login/device/code and /login/oauth/access_token.
2. Probe /copilot_internal/user on api.github.com with the user's grant; require
   a positive chat entitlement and validate the returned HTTPS inference origin.
3. Read /models using that same grant. Do not depend on the older editor
   /copilot_internal/v2/token exchange. Store the OAuth App grant directly,
   with no fabricated refresh token; account refresh re-reads entitlement and
   catalog. Rotating GitHub App grants and custom enterprise domains are deferred.
4. Offer only selectable chat/tool-call models on recognized wires, respecting
   account model policies. No automatic policy writes.
5. Route through CustomModelPort and the native router, rebuilding slots when
   credentials change. Context window, vision and output budget are derived
   from account metadata. Removed models need host slot reconciliation.

Inference and catalog requests use the canonical allowlisted GitHub Copilot
origins and the provider's own User-Agent. An earlier experimental session-token
credential must be replaced by a fresh login; do not reinterpret it as a direct
OAuth credential. Generic wire reuse is provisional; request-specific initiator,
interaction ID/type, vision, reasoning, billing and error semantics need
verification against GitHub's actual integration contract. No discount, auto
route or policy bypass is implemented.

## Host integration

Register CopilotProvider(client_id) as ProviderFactory, OAuthFactory and
RefreshableProviderFactory under `github-copilot`; use the host credential
store. Expose factory-level first login before slots exist. The user-facing
flow is `/login github-copilot` followed by GitHub's device authorization and
automatic account model discovery. The optional model setting only prefers
an already-entitled model. No client-ID entry at user login.

## Release gates

- Register/obtain a Posoco OAuth client identity and verify direct inference
  access through GitHub. Confirm required headers, accurate user/agent request
  attribution, organization policies and billing. No substitute identities.
- Real account smoke test: authorize, entitlement, models, streamed chat with
  tools, compaction, refresh, revocation and logout; audit token storage,
  redirects and logging (direct OAuth credentials have a larger blast radius
  than short-lived inference tokens).
- Native/JS compilation and tests, moon fmt and moon info. Mock fixtures only
  validate local parsing and the intended wire; they do not prove entitlement.
- Register in Cetas and validate first login, model picker and restarts.
- Keep experimental until verified. No official partnership claim.

## References

- https://github.blog/changelog/2026-01-16-github-copilot-now-supports-opencode/
- https://github.com/partners/technology-partners.html
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth
- https://github.com/anomalyco/opencode/blob/dev/packages/core/src/plugin/provider/github-copilot.ts
