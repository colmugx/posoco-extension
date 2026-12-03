# posoco-ext-copilot

GitHub Copilot as an OAuth subscription model provider for Posoco-native agents.
Posoco owns the agent loop, conversation, tool execution and model selection.
This is not an ACP adapter, an SDK agent subprocess, or GitHub Models.

## Authorization and compatibility

Third-party Copilot integration is supported: GitHub announced its formal
OpenCode partnership on 2026-01-16, documents Pi using Copilot inference in
GitHub Agentic Workflows, and documents user OAuth for independent applications
using the Copilot SDK. The SDK accepts user tokens issued to the application's
own OAuth App and attributes usage to the user's subscription.

The raw inference interface used by this provider is a compatibility interface,
not the SDK's documented public API. Successful GitHub OAuth authorization
does not itself prove that an application can exchange its token for a Copilot
inference session. A 403/404 at that exchange is an access/compatibility
failure to investigate, not a reason to borrow an editor identity or retry
under another application. No client-ID spoofing, policy mutation, shared
account tokens, or rate-limit circumvention.

## Set up the application

1. Register an OAuth App under GitHub Settings > Developer settings > OAuth
   Apps. Use the Posoco application name, real project URL and a callback URL
   owned by the application; enable Device Flow.
2. Supply the application's public Client ID to `CopilotProvider(client_id)`
   in the host composition root. Device login does not require distributing a
   client secret. Do not use another integration's client ID.
3. Register the factory as `ProviderFactory`, `OAuthFactory` and
   `RefreshableProviderFactory` using the canonical provider/credential id
   `github-copilot`. Use the host's credential store and interaction, not a
   plaintext provider setting. First login must be exposed by the host's
   factory-level login path even when no model slot exists yet.
4. The user completes the GitHub device login. Verify that the exchange,
   model catalog and a small inference request succeed with normal subscription
   billing and policy enforcement.

A separate OAuth App registration is needed only once for a distributed
Posoco client; end users authorize that app with their own accounts. A
registration alone does not guarantee access to Copilot's internal endpoints.

## Catalog and lifecycle

Login exchanges the GitHub grant for a short-lived Copilot token and reads
the account's /models catalog. Refresh repeats this against the user's grant;
the normalized account model snapshot is persisted in credential metadata.
Build is synchronous and consumes that snapshot. The explicit catalog refresh
reads the account again and persists the new snapshot when the host supplies
a credential store. No static list grants access to a model.

Only picker-enabled chat models with declared tool-call support, a supported
endpoint, and an enabled or absent model policy are offered. The provider
never enables models automatically. Accounts with only an auto selection
route or unknown catalog shape may have no supported models; no policy
fallback is assumed. The model's supported_endpoints determines the wire
(Responses, Messages, or Chat Completions); context window, image support and
output limit come from the account response when present. The optional
`model` setting prefers an already-entitled model in the picker.

Use `CustomModelPort` for generic codecs and the host's ModelSlot rebuild
contract; Posoco still owns tool execution. The GitHub grant is retained only
as the renewal credential, not sent to inference. Inference and catalog
origins are exact HTTPS allowlisted GitHub Copilot origins; the client
identifies itself as Posoco. Refresh replaces the token and account snapshot.
Removed models must be reconciled by the host on catalog refresh; stale
slots are rebuilt without usable credentials.

## Remaining verification

- Validate Posoco-owned client ID, authorized direct inference access and real
  subscription billing. If the direct route is unavailable, seek GitHub's
  supported integration route rather than impersonating another application.
- Run native and JS MoonBit checks/tests and generate the public interface
  with moon info. Test OAuth polling timing, cancellation, slow-down, expiry,
  entitlement failures, refresh, model catalog, and router slot lifecycle.
- Validate actual wire-specific streaming, reasoning, tool replay, images,
  compaction, quota and rate limits, and request identity/redirect/logging
  behavior with real requests. No other editor's headers are embedded.
- Integrate host composition and verify first login, model selection and
  logout across restarts. GitHub App rotating grants and custom enterprise
  domains are not covered by the initial implementation.

## References

- https://blog.github.com/changelog/2026-01-16-github-copilot-now-supports-opencode/
- https://github.github.io/gh-aw/engines/pi/
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth
- https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app
- https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps
- https://github.com/earendil-works/pi/blob/main/packages/ai/src/auth/oauth/github-copilot.ts
- https://github.com/earendil-works/pi/blob/main/packages/ai/src/providers/github-copilot.ts
