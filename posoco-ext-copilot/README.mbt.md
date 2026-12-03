# posoco-ext-copilot (experimental)

Provider-level GitHub Copilot subscription integration for Posoco, not an agent
subprocess, an ACP integration, or a GitHub Models API wrapper.

**Draft only.** GitHub documents per-user OAuth for the Copilot SDK, and has
announced specific third-party harness integrations. This does not establish
that arbitrary OAuth applications can call the internal Copilot inference
service. This draft's session exchange and inference origin are compatibility
interfaces, not a documented public API. Do not release or enable this
provider by default until GitHub has confirmed the application's inference
access and a real subscription smoke test succeeds.

## Composition

The MoonBit module is `colmugx/posoco-ext-copilot`; its provider and credential
id are both `github-copilot`. Construct `CopilotProvider` with a Posoco-owned,
device-flow-enabled OAuth App client ID authorized for Copilot inference.
Register it as both `ProviderFactory` and `OAuthFactory` in the host. The host's
credential store persists the tagged OAuth credential; no API-key login is
registered. A host with only slot-based login needs to provide an initial
login path through the factory before composing a catalog.

No editor's client ID or integration identity is embedded. No user secret
belongs in settings or in this repository. GitHub Apps with rotating user
grants and GitHub Enterprise custom domains are outside the initial scope.

After a successful OAuth login, the initial static catalog requires explicit
provider settings, for example:

```json
{
  "model": "gpt-4.1",
  "protocol": "chat_completions"
}
```

This model is illustrative, not a claim about availability on an account.
Select an entitled model and its actual wire. The generic wire supports
`chat_completions`, `responses`, and `messages`; their Copilot-specific
request/stream compatibility is unverified. Do not assume all three work.

## Design

- RFC 8628 device authorization on github.com, with polling interval,
  slow-down, expiry, and cancellation checks.
- The long-lived GitHub OAuth grant is stored as the refresh credential;
  inference uses only the short-lived Copilot session token, with a five-minute
  renewal margin and a strict origin allowlist.
- Slot rebuild replaces the session token and derives the origin again.
- Provider composition is synchronous and reuses CustomModelPort rather than
  copying the Chat Completions, Responses, and Messages codecs.
- No automatic model policy enabling, no quota bypass, no fallback to another
  identity on 401/403, no arbitrary inference base URL.
- No account model discovery yet; model capabilities are deliberately minimal.

## Release gates

1. Obtain/confirm a Posoco OAuth client ID and authorized Copilot inference
   contract. Validate scopes and permitted integration headers; do not emulate
   another product. If unavailable, evaluate the official SDK/ACP route as a
   separate agent-level integration, not a drop-in ModelPort.
2. Run `moon check --target native`, `moon check --target js`,
   `moon test --target native`, and `moon test --target js`.
   Regenerate the public interface with `moon info` and format with `moon fmt`.
3. Add scripted transport tests for exact device-flow form encoding,
   cancellation/slow-down/expiry, entitlement failures, refresh and token
   secrecy; test slot rebuild and credential-store integration.
4. Discover entitled models from the account catalog; filter disabled models
   and unsupported protocols, project context windows and supported efforts.
   Never mutate account model policies without explicit user approval.
5. Validate Copilot-specific wire behavior (headers, request initiator,
   tool calls and replay, reasoning, SSE completion, images, compaction,
   rate limits, and bounded refresh/retry on 401). Audit logging and redirect
   handling before passing real credentials; verify billing with a live account.
6. Register the provider in the actual Posoco host distribution and verify
   login/model selection/logout across restarts.

References:
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth
- https://github.blog/changelog/2026-01-16-github-copilot-now-supports-opencode/
- https://github.com/earendil-works/pi/blob/main/packages/ai/src/auth/oauth/github-copilot.ts
- https://github.com/earendil-works/pi/blob/main/packages/ai/src/providers/github-copilot.ts
