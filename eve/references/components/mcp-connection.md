# mcp-connection — external MCP server (`defineMcpClientConnection`)

Wire the agent into an external **MCP server you do not author**. The server
owns its tool schemas; eve discovers them and surfaces the matched set to the
model. Reach for MCP when the service already exposes an MCP endpoint.

## 1. Slot & import

- **Slot:** `agent/connections/<name>.ts` — one file per connection. The
  **filename is the connection name**: `agent/connections/linear.ts` → `"linear"`
  (`docs/connections/overview.mdx:9`). No `name` field (CLAUDE.md principle 5;
  `../anti-patterns.md` → `naming/authored-name-field`).
- **Import + default export:**

```ts title="agent/connections/linear.ts"
import { defineMcpClientConnection } from "eve/connections";

export default defineMcpClientConnection({
  url: "https://mcp.linear.app/sse",
  description: "Linear workspace: issues, projects, cycles, and comments.",
  auth: { getToken: async () => ({ token: process.env.LINEAR_API_TOKEN! }) },
});
```

The model **never sees `url` or credentials**. It discovers tools through the
built-in `connection_search` and calls them by qualified name
`<connection>__<tool>` (e.g. `linear__list_issues`)
(`docs/connections/overview.mdx:9`). Auth/interactive-auth helpers and error
classes come from the same `eve/connections` barrel
(`packages/eve/src/public/connections/index.ts:18,20-23,29-37`); approval helpers
come from `eve/tools/approval`.

## 2. When to use

- **Reach for MCP** when the external service already exposes an MCP server — it
  owns its tool schemas dynamically and one connection surfaces a whole family of
  remote tools (`docs/connections/mcp.mdx:6-8`).
- **Use OpenAPI instead** (`./openapi-connection.md`) when the service publishes
  an OpenAPI 3.x / Swagger 2.0 document and you want one tool per operation.
- **Write a `tool` instead** (`./tool.md`) when the action runs in *your* app
  runtime against your own code/SDK — a connection is only for a remote server
  you point at, not for hand-rolled logic.

## 3. Definition contract

`defineMcpClientConnection({ url, description, auth?, headers?, approval?, tools? })`
(`packages/eve/src/public/definitions/connections/mcp.ts:23-83`).

| Field | Req | Type | Meaning |
|---|---|---|---|
| `url` | yes | `string` | MCP endpoint; **must speak Streamable HTTP or SSE** (eve tries Streamable HTTP, falls back to SSE) (`mcp.ts:24-29`, `docs/connections/mcp.mdx:26`). |
| `description` | yes | `string` | Written **for the model** — shown in `connection_search` and the system prompt so the model picks which connection to query (`mcp.ts:30-37`, `mcp.mdx:26`). |
| `auth` | no | `ConnectionAuthDefinition` | Token strategy; eve sends `Authorization: Bearer <token>`. Omit for no-auth servers (`mcp.ts:38-53`). |
| `headers` | no | `HeadersDefinition` | Non-Bearer schemes / extra config; stacks on top of `auth`. Map or per-value may be a `(ctx) =>` callback (`mcp.ts:66-74`). |
| `approval` | no | `Approval` | Gates **every** tool the connection serves (`mcp.ts:54-65`). |
| `tools` | no | `ToolFilterDefinition` | Client-side filter; **exactly one of** `{ allow }` / `{ block }`. Filtered-out tools never reach `connection_search` (`mcp.ts:75-82`, `mcp.mdx:32`). |

The factory runs `normalizeAuthorizationSpec` at definition time, enforcing the
interactive-auth "both-or-neither" rule eagerly
(`mcp.ts:88-101`).

## 4. Patterns

**Tool filter — smallest safe surface.** Use `allow` to expose only read tools on
a server that also has write tools; use `block` only to hide a few on an
otherwise broad, stable server (`docs/connections/mcp.mdx:45`):

```ts title="agent/connections/linear.ts"
import { defineMcpClientConnection } from "eve/connections";

export default defineMcpClientConnection({
  url: "https://mcp.linear.app/sse",
  description: "Linear: read-only issue search.",
  auth: { getToken: async () => ({ token: process.env.LINEAR_API_TOKEN! }) },
  tools: { allow: ["search_issues", "get_issue"] },
});
```

**No auth** — omit `auth` entirely; only for intentionally public or local-only
servers (`docs/connections/overview.mdx:31-44`):

```ts title="agent/connections/local.ts"
import { defineMcpClientConnection } from "eve/connections";

export default defineMcpClientConnection({
  url: "http://localhost:3001/mcp",
  description: "Local dev server.",
});
```

**Vercel Connect (managed interactive OAuth)** — user-scoped by default; the
`connect("name/uid")` arg is the registered Connect client UID
(`docs/connections/overview.mdx:114-127`):

```ts
import { connect } from "@vercel/connect/eve";
// ...
auth: connect("linear/myagent"),
```

**Per-caller auth** — make `auth` a function of `ctx`; use `principalType: "user"`
so eve rejects unauthenticated callers and keys its cache by user
(`docs/connections/overview.mdx:60-90`):

```ts
auth: (ctx) => ({
  principalType: "user",
  getToken: async () => ({ token: await tenantToken(ctx.session.auth.current) }),
}),
```

## 5. Lifted from the repo

Real self-hosted interactive OAuth (OAuth 2.1 + PKCE) — the **canonical
MCP-with-user-OAuth** pattern. Lifted from
`apps/fixtures/agent-tui-client/agent/connections/stub-mcp-user.ts:80-118`
(`defineInteractiveAuthorization` shape verbatim; PKCE/URL body abbreviated):

```ts
// apps/fixtures/agent-tui-client/agent/connections/stub-mcp-user.ts:80-118
definition.auth = defineInteractiveAuthorization<OAuthState>({
  async getToken({ principal }) {
    // `defineInteractiveAuthorization` pins `principalType: "user"`,
    // so the runtime always passes a user-principal here.
    if (principal.type === "user") {
      const cached = principalTokens.get(principal.id);
      if (cached !== undefined) {
        return { token: cached };
      }
    }
    throw new ConnectionAuthorizationRequiredError("stub-mcp-user");
  },
  async startAuthorization({ callbackUrl }) {
    const verifier = randomBytes(32).toString("base64url");
    const challenge = createHash("sha256").update(verifier).digest("base64url");
    const state = randomBytes(16).toString("base64url");
    const authorizeUrl = new URL(`${oauthBase}/oauth2/v2.0/authorize`);
    // ...set client_id / redirect_uri=callbackUrl / code_challenge / state...
    return {
      challenge: {
        url: authorizeUrl.toString(),
        instructions: "Authorize the smoke-test stub app on the emulator.",
      },
      resume: { verifier, state },
    };
  },
  async completeAuthorization({ principal, resume, callbackUrl, callback }) {
    // verify `callback.params.state === resume.state`, exchange code → token,
    // then `principalTokens.set(principal.id, token)` and `return { token }`.
    // ...
  },
});

export default defineMcpClientConnection(definition);
```

The fixture's own doc-comment states the shape it proves: *"real MCP connections
use user principal and interactive OAuth"* and *"carries the PKCE `verifier` in
`resume`, which the framework serializes across workflow steps to survive the
park"* (`stub-mcp-user.ts:11-37`). The env-gated `definition.auth` assignment
shows `auth` is genuinely optional — omit it and the connection is inert.

## 6. Durability & safety

- **Tokens resolved per step, never serialized, never to the model.** `getToken`
  runs on each connection attempt and the bearer is cached **per step**; it never
  lands in conversation history (`docs/connections/overview.mdx:25-29`). Set
  `expiresAt` (epoch ms) when the token has a known TTL so eve refreshes ahead of
  a `401` (`overview.mdx:25`).
- **Interactive auth parks the turn durably.** `startAuthorization` runs in a
  durable step; eve mints a callback URL, parks (suspends) the turn on a
  framework webhook, and resumes when the provider redirects
  (`overview.mdx:131`). Any `resume` value you return is journaled across the park
  — keep it to flow state (the PKCE `verifier`), not secrets.
- **`startAuthorization` + `completeAuthorization` are both-or-neither**, and the
  factory pins `principalType: "user"` (`overview.mdx:131,171`;
  `mcp.ts:88-101`).
- **Approval gates every tool** the connection serves. With `auth` + `approval`
  both set the user sees **approve, then sign in**, and the approval record
  survives the sign-in park — no double prompt (`overview.mdx:231`).
- **Revoked token mid-call:** `getToken` only runs *before* a call. MCP
  connections re-authorize automatically on a downstream `401`; for an authored
  tool calling the API directly, map a `401` to `ctx.requireAuth(provider)`
  (`overview.mdx:202-227`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `defineMcpClientConnection({ name: "linear", url, description })` | `// agent/connections/linear.ts` → drop `name` | Filename is the name; an authored `name` is rejected (`overview.mdx:9`; → `naming/authored-name-field`). |
| `tools: { allow: ["x"], block: ["y"] }` | `tools: { allow: ["x"] }` *or* `tools: { block: ["y"] }` | `tools` is **exactly one** of allow/block (`mcp.ts:75-82`, `mcp.mdx:32`; → `fabrication/invented-api`). |
| `headers: { Authorization: "Bearer …" }` while `auth` set | let `auth` own the bearer; use `headers` only for non-Bearer (e.g. `X-Api-Key`) | An `Authorization` header with `auth` set throws (`docs/connections/overview.mdx:230-232`; → cross-cutting trap, `anti-patterns.md:194`). |
| `startAuthorization` without `completeAuthorization` | provide **both** | Both-or-neither is a definition error (`overview.mdx:171`, `mcp.ts:88-101`). |
| `catch (e) { if (e instanceof ConnectionAuthorizationRequiredError) … }` | `if (isConnectionAuthorizationRequiredError(e)) …` | Guards match `err.name`, surviving the post-bundle class-identity split (`overview.mdx:200`; → `security/secret-leak` neighbor). |
| `principalType: "user"` on a connection hit by unauthenticated callers | static `getToken` (defaults `app`) for shared credentials | `user` with no authenticated caller fails non-retryably `principal_required` (`overview.mdx:90`; `docs/connections/overview.mdx:250-252`). |

## 8. Source references & never invent

**Sources:**
- `packages/eve/src/public/definitions/connections/mcp.ts:23-83` — the
  `McpClientConnectionDefinition` interface (every field).
- `packages/eve/src/public/definitions/connections/mcp.ts:88-101` — `defineMcpClientConnection`,
  definition-time auth normalization / both-or-neither.
- `packages/eve/src/public/connections/index.ts:18,20-23,29-37` — `eve/connections`
  barrel: factory, `defineInteractiveAuthorization`, error classes + guards, types.
- `docs/connections/mcp.mdx:6-55` — transport, description-for-the-model, `tools` filter.
- `docs/connections/overview.mdx:9,25-29,31-44,60-90,108,114-182,200,202-231` — shared
  auth/headers/approval, Connect, interactive OAuth, revoked-token handling.
- `apps/fixtures/agent-tui-client/agent/connections/stub-mcp-user.ts:80-118` — lifted snippet.

**Never invent:**
- No generic `defineConnection`, no `defineMcpConnection` — only
  `defineMcpClientConnection` (`mcp.ts:93`).
- No `name`/`id`/`displayName`-as-identity field on the definition — the filename
  is the name (`displayName` is presentation-only, set on the `auth` definition)
  (`overview.mdx:182`).
- No `transport`/`type`/`protocol`/`tokenUrl` keys — the only keys are `url`,
  `description`, `auth`, `headers`, `approval`, `tools` (`mcp.ts:23-83`).
- `tools` never takes both `allow` and `block`; there is no `tools: string[]`
  array form (`mcp.ts:75-82`).
- The model never receives `url`, tokens, or headers — none are serialized to it
  (`overview.mdx:29`).
- Imports: factory + `defineInteractiveAuthorization` + error classes from
  `eve/connections`; approval helpers from `eve/tools/approval`; `connect` from
  `@vercel/connect/eve`. Do not invent other module paths.
