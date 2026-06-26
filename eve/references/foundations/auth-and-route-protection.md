# Auth & Route Protection — eve's two auth systems

eve has **two independent auth systems**, and conflating them is the most common
authoring mistake:

| | **Inbound route auth** | **Outbound tool/connection auth** |
|---|---|---|
| Question | *Who can reach my agent's HTTP routes?* | *How does my agent sign in to a service it calls?* |
| Runs at | the channel layer, before any model work | later, when a tool or connection reaches out |
| Surface | `auth` on `eveChannel` / `agent/channels/eve.ts` | `auth` on a connection, or `ctx.getToken`/`ctx.requireAuth` in a tool |
| Import | `eve/channels/auth` | `@vercel/connect/eve`, `eve/connections`, tool `ctx` |
| Outcome on failure | `401` / `403` HTTP response | OAuth consent challenge (a URL the caller visits) |

A third, smaller surface — **outbound remote-agent dispatch auth**
(`eve/agents/auth`) — attaches credentials when *this* agent calls *another*
remote agent. It is covered last and shares the `vercelOidc` name with route
auth but is a different function.

Authoritative source: `docs/guides/auth-and-route-protection.md`. Helper
implementations: `packages/eve/src/public/channels/auth.ts` (route auth) and
`packages/eve/src/public/agents/auth.ts` (remote-agent dispatch). Start with
route auth — it gates the request before anything else runs.

---

## Inbound route auth: the ordered walk

Route auth lives on the HTTP channel factory (`agent/channels/eve.ts`) and
guards three routes:

- `POST /eve/v1/session`
- `POST /eve/v1/session/:sessionId`
- `GET /eve/v1/session/:sessionId/stream`

`GET /eve/v1/health` is **always public** and skips the walk entirely, so load
balancers and uptime monitors probe it without credentials
(`docs/guides/auth-and-route-protection.md:23`).

`auth` takes a single `AuthFn` or an array eve walks **in order**
(`auth.ts:485`, `routeAuth` at `auth.ts:499`). Each entry has three outcomes:

- returns a `SessionAuthContext` → **accept and stop** the walk
- returns `null` / `undefined` → **skip** to the next entry
- **throws** → **reject** with a specific status

```ts title="agent/channels/eve.ts"
import { eveChannel } from "eve/channels/eve";
import { localDev, vercelOidc } from "eve/channels/auth";

export default eveChannel({
  auth: [localDev(), vercelOidc()],
});
```

eve **fails closed**: if every entry skips, the request gets a `401`. An empty
array `auth: []` rejects everything. Production browser traffic is rejected
unless an `AuthFn` accepts it, and anonymous access requires an explicit
`none()` (`auth.ts:524`, `:484`). Put your own providers **ahead** of the
catch-all helpers; any entry that doesn't recognize the caller returns `null`
and the walk moves on.

```ts
import { type AuthFn, localDev, vercelOidc } from "eve/channels/auth";
import { eveChannel } from "eve/channels/eve";
import { getSession } from "@/lib/auth";

function appSession(): AuthFn<Request> {
  return async (request) => {
    const session = await getSession(request);
    if (!session) return null; // skip; fall through to the next entry
    return {
      attributes: { providerId: session.providerId },
      authenticator: "app",
      principalId: session.userId,
      principalType: "user",
    };
  };
}

export default eveChannel({
  auth: [appSession(), localDev(), vercelOidc()],
});
```

`vercelOidc()` is a *convenience* for Vercel-hosted and Vercel-to-Vercel
callers, not a requirement. A custom `AuthFn` is first-class and can fully
replace it. On non-Vercel hosts, omit `vercelOidc()` unless you specifically
want to accept Vercel-issued tokens.

### Throwing to reject precisely

To reject with an exact status instead of skipping, throw `UnauthenticatedError`
(`401`, `auth.ts:449`) or `ForbiddenError` (`403`, `auth.ts:464`). `routeAuth`
catches both and returns their pre-built `Response`; any other thrown error
follows the normal channel failure path (`auth.ts:512-522`).

```ts
import { ForbiddenError, UnauthenticatedError } from "eve/channels/auth";

throw new UnauthenticatedError({
  code: "authentication_required",
  message: "Sign in to continue.",
}); // 401
throw new ForbiddenError({ message: "Not allowed on this workspace." }); // 403
```

---

## Route-auth helpers (`eve/channels/auth`)

All eight ship from `eve/channels/auth` (`packages/eve/package.json:209`) — a
**separate subpath** from `eve/channels`. There is no `apiKey()`, `bearer()`,
or `clerk()`; wrap those in your own `AuthFn`.

| Helper | `auth.ts` | Use when |
|---|---|---|
| `localDev()` | `598` | local dev — accepts loopback-addressed requests |
| `vercelOidc({subjects?})` | `880` | Vercel deployments + Vercel-to-Vercel callers |
| `none()` | `568` | accept anonymous traffic **explicitly** (final entry) |
| `httpBasic(credentials)` | `889` | operator/service access via shared username/password |
| `jwtHmac(config)` | `897` | you control a shared-secret JWT signer |
| `jwtEcdsa(config)` | `906` | you verify asymmetric JWTs minted elsewhere |
| `oidc(config)` | `920` | verify OIDC tokens from an arbitrary issuer |
| `placeholderAuth()` | `539` | scaffold guardrail — `401` in prod until replaced |

### `localDev()` — loopback-only, host-spoofable

Authenticates a synthetic `local-dev` principal **only** when the inbound
request URL's hostname is loopback: `localhost`, any `*.localhost` subdomain
(RFC 6761), `127.0.0.0/8`, or `[::1]` (`auth.ts:598-648`). The check keys off
the *request URL hostname*, not bare `process.env.VERCEL` — a deployment off
Vercel leaves `VERCEL` unset, so sniffing that flag alone would wave through all
public traffic. The one process-level exception is `vercel dev`, detected by
`VERCEL=1` **and** `VERCEL_ENV=development` together (`auth.ts:600`). Every other
non-loopback request returns `null` and falls through.

`localDev()` trusts the advertised hostname. An attacker who can inject a `Host`
header (no normalizing proxy in front of your origin) can spoof
`Host: localhost` and reach it. **Always layer a real authenticator on top;
never run on `localDev()` alone** (`auth.ts:593-597`).

### `vercelOidc({subjects?})` and `vercelSubject(...)`

Verifies a bearer JWT against the Vercel OIDC issuer (`verifyVercelOidc` at
`auth.ts:715`). Acceptance rule:

- Tokens whose `project_id` matches `VERCEL_PROJECT_ID` are **always** accepted
  — this is why internal subagent and runtime callers authenticate with zero
  configuration (`auth.ts:697-700`).
- Tokens carrying an `external_sub` authenticate as `principalType: "user"`, but
  only when `project_id` matches `VERCEL_PROJECT_ID` and the environment matches
  `VERCEL_TARGET_ENV` / `VERCEL_ENV`. `external_sub` becomes the session
  subject; profile claims (`name`, `picture`, `email`) surface in
  `ctx.session.auth.current.attributes` (`auth.ts:701-708`).
- Tokens from **other** Vercel projects are accepted only when their `sub`
  matches a `subjects` pattern.

Build `subjects` patterns with `vercelSubject(...)` (`auth.ts:847`) rather than
hand-writing the `owner:<team>:project:<name>:environment:<env>` string — a typo
silently rejects every caller and an over-broad `*` silently admits unrelated
ones. `vercelSubject` rejects malformed input at construction (`teamSlug` /
`projectName` may not contain `:` or `*`) and **defaults `environment` to
`"production"`** so an unspecified environment can't silently accept preview or
development tokens (`auth.ts:819-821`, `:850`).

```ts
import { vercelOidc, vercelSubject } from "eve/channels/auth";

vercelOidc({
  subjects: [
    vercelSubject({ teamSlug: "partner", projectName: "data" }), // env → "production"
    vercelSubject({ teamSlug: "acme", projectName: "agent", environment: "*" }),
  ],
});
```

The slugs are the human-readable values Vercel embeds in `sub`, not the stable
`team_…` / `prj_…` IDs. The `sub` claim flips when a team or project is renamed,
so any policy built on it must be updated alongside (`auth.ts:843-846`).

### `none()` — explicit anonymous

Accepts any request with a synthetic `principalType: "anonymous"` principal and
**halts the walk**, so it terminates whatever array it appears in. Use it only
as the **final entry** to deliberately open routes (`auth.ts:568`). The `nuxt`
and `sveltekit` framework apps use `[localDev(), none()]` as a deliberately open
demo gated by Vercel deployment protection.

### `placeholderAuth()` — fails closed, replace before prod

`eve init` scaffolds `[localDev(), vercelOidc(), placeholderAuth()]`. Outside
production `placeholderAuth()` returns `null` (skips like any other entry); in
production (`VERCEL_ENV === "production"`) it **throws a structured 401** so a
generated web chat app can say "auth isn't configured yet" rather than throwing
an internal error (`auth.ts:539-551`). Replace it before a browser caller
submits a production request — swap in your app's `AuthFn` or a shipped helper.
Deleting the channel file entirely falls back to the framework default
`[localDev(), vercelOidc()]`, which **also** rejects production browser traffic.

---

## Low-level verifiers & custom routes

When no shipped helper fits, write your own `AuthFn` or call the **low-level
verifiers** — the pure functions behind each strategy helper. Each returns
`{ ok: true, sessionAuth }` or `{ ok: false }` (no failure detail, so routes
don't leak which check failed; `auth.ts:40`).

| Verifier | `auth.ts` | Behind | Input |
|---|---|---|---|
| `verifyHttpBasic(header, credentials)` | `63` | `httpBasic()` | raw `Authorization` header |
| `verifyJwtHmac(token, config)` | `126` | `jwtHmac()` | bearer token (HMAC JWT) |
| `verifyJwtEcdsa(token, config)` | `194` | `jwtEcdsa()` | bearer token (ECDSA JWT) |
| `verifyOidc(token, config)` | `264` | `oidc()` | bearer token (any OIDC issuer) |
| `verifyVercelOidc(token, opts)` | `715` | `vercelOidc()` | bearer token (Vercel OIDC) |

Pull the token with `extractBearerToken(request.headers.get("authorization"))`
(`auth.ts:317`) before handing it to the JWT/OIDC verifiers. The configs
(`VerifyJwtHmacConfig`, `VerifyJwtEcdsaConfig`, `VerifyOidcConfig`) take
`issuer`, `audiences`, the signing material (`secret` / `publicKey` /
`discoveryUrl`), and optional `subjects` / `claims` matchers (`auth.ts:99-118`,
`:163-185`, `:231-254`). `verifyOidc` never grants the Vercel current-project
bypass that `verifyVercelOidc` does (`auth.ts:262`).

```ts
import { extractBearerToken, verifyJwtHmac, type AuthFn } from "eve/channels/auth";

function hmacAuth(): AuthFn<Request> {
  return async (request) => {
    const token = extractBearerToken(request.headers.get("authorization"));
    const result = await verifyJwtHmac(token, {
      algorithm: "HS256",
      issuer: "https://auth.example.com",
      audiences: ["agent"],
      secret: process.env.JWT_SECRET!,
    });
    return result.ok ? result.sessionAuth : null;
  };
}
```

### Reusing the walk and hand-building failures in a custom channel

In a custom `defineChannel`, call `routeAuth(request, auth)` (`auth.ts:499`) to
reuse the exact walk semantics — first `SessionAuthContext` wins, all-skip →
`401`. If a route handler runs its own checks instead, emit a framework-shaped
failure with `createUnauthorizedResponse(...)` (`auth.ts:400`): a `Response` with
`cache-control: no-store`, a `{ ok: false, code, error }` body, and one
`www-authenticate` header per challenge.

```ts title="agent/channels/intake.ts"
import { defineChannel, POST } from "eve/channels";
import { createUnauthorizedResponse } from "eve/channels/auth";

export default defineChannel({
  routes: [
    POST("/message", async (req, { send }) => {
      if (!isAllowed(req)) {
        return createUnauthorizedResponse({
          status: 403, // defaults to 401; code defaults to "forbidden"/"unauthorized"
          message: "Not allowed on this workspace.",
          challenges: [{ scheme: "Bearer" }],
        });
      }
      // authenticated: handle the request
    }),
  ],
});
```

`UnauthenticatedError` / `ForbiddenError` wrap this builder — throw those from
an `AuthFn` that `routeAuth` walks; call `createUnauthorizedResponse` directly
only from a hand-rolled route. See [../components/custom-channel.md](../components/custom-channel.md).

### Network policy (drops before auth)

`createIpAllowList(entries)` (`auth.ts:341`) parses exact IPs or CIDR blocks into
a reusable list (throws on `*` wildcards — use exact syntax); `isIpAllowed(ip,
allowList)` (`auth.ts:349`) checks one IP (`null` always returns `false`). A
request failing the network policy is **dropped ahead of both auth and runtime
execution** — it is a coarser, earlier gate than the `AuthFn` walk.

---

## What reaches `ctx.session.auth`

Route auth's result flows into runtime code as a caller snapshot on
`ctx.session.auth` (type `SessionAuth`, `context/keys.ts:35`):

- **`auth.current`** — the caller on the active inbound turn (`keys.ts:36`).
- **`auth.initiator`** — the caller that started the durable session
  (`keys.ts:37`).

A follow-up message updates `auth.current` but leaves `auth.initiator` pinned to
whoever started the session — so when a different caller follows up on the same
session, `current` tracks the new caller while `initiator` stays fixed. Both are
`SessionAuthContext | null`; they are `null` **only** on internal runtime paths
(subagents, internal fetches) that never went through an authored route. HTTP
traffic always populates `auth.current`, since the walk either accepts with a
`SessionAuthContext` or returns `401`.

A `SessionAuthContext` (`channel/types.ts:61`) carries `principalId`,
`principalType`, `authenticator`, optional `subject`, and an `attributes` map.

**Route auth does not enforce session ownership.** Access is decided once at the
HTTP boundary; there is no second per-session ownership ACL stacked on top. If
multiple users or tenants can reach the same route, **you** must implement the
per-user, per-tenant, or per-session authorization your app requires — read the
principal off `auth.current` (or `auth.initiator`) to scope tools, resolve
dynamic capabilities, or enforce tenant boundaries. See
[../components/eve-channel.md](../components/eve-channel.md) for `onMessage` and
`defaultEveAuth`.

---

## Outbound tool/connection auth

This is how your agent signs in to an **external service** that wants an
interactive OAuth flow (e.g. an OAuth MCP server). Providers take three shapes,
the same on a connection or inline on a tool:

- `connect("connector/myagent")` from `@vercel/connect/eve` — Vercel
  Connect-brokered OAuth.
- a full interactive definition (`defineInteractiveAuthorization`).
- a plain `{ getToken }` object — static API keys / pre-provisioned JWTs;
  `principalType` defaults to `"app"` (`tool.ts:34-38`,
  `runtime/connections/types.ts:283`).

The first call needing the credential kicks off sign-in, surfaced as an
authorization challenge (a URL the caller visits). Vercel Connect brokers the
flow and holds the credentials, **resolved and cached per workflow step, never
serialized into history, and never shown to the model**.

### On a connection

Attach the provider to the connection's `auth` field
(`definitions/connections/mcp.ts:53`):

```ts title="agent/connections/linear.ts"
import { connect } from "@vercel/connect/eve";
import { defineMcpClientConnection } from "eve/connections";
import { once } from "eve/tools/approval";

export default defineMcpClientConnection({
  url: "https://mcp.linear.app/mcp",
  description: "Linear: project management, issue tracking, and team workflows.",
  auth: connect("linear/myagent"),
  approval: once(),
});
```

Every tool exposed by that connection authenticates through this one provider.
For a non-interactive connection, pass a static `{ getToken }` in place of
`connect()`. See [../components/mcp-connection.md](../components/mcp-connection.md).

### On a single tool (inline)

When one tool calls a service behind OAuth, keep the provider at the call site
and skip the separate connection. The tool `ctx` exposes two accessors
(`tool.ts:74-87`):

- **`ctx.getToken(provider, options?)`** resolves the bearer token for an inline
  provider, using the same cache, callback, and sign-in machinery as connection
  auth, scoped to that provider's tool-qualified auth key (`tool.ts:80`).
- **`ctx.requireAuth(provider, options?)`** evicts the cached token and starts a
  fresh authorization challenge. Use it **after a downstream `401`** rejects a
  token returned by `getToken` (`tool.ts:86`).

> Note: `defineTool` no longer accepts a top-level `auth` field — it throws and
> tells you to pass providers inline to `ctx.getToken`/`ctx.requireAuth`
> (`tool.ts:199-204`).

```ts title="agent/tools/list_okta_groups.ts"
import { defineTool } from "eve/tools";
import { connect } from "@vercel/connect/eve";
import { z } from "zod";

const oktaAuth = connect("okta/myagent");

export default defineTool({
  description: "List the caller's Okta groups.",
  inputSchema: z.object({}),
  async execute(_input, ctx) {
    const { token } = await ctx.getToken(oktaAuth);
    const res = await fetch("https://api.okta-proxy.internal/groups", {
      headers: { authorization: `Bearer ${token}` },
    });
    return res.json();
  },
});
```

**Multiple credentials per tool** fall out of the inline shape — resolve each
provider separately, and re-authorize the one that a downstream `401` rejects:

```ts title="agent/tools/sync_ticket.ts"
const githubAuth = connect("github/myagent");
const linearAuth = connect("linear/myagent");

export default defineTool({
  description: "Sync GitHub context into Linear.",
  inputSchema: z.object({ issueId: z.string() }),
  async execute({ issueId }, ctx) {
    const { token: githubToken } = await ctx.getToken(githubAuth);
    const { token: linearToken } = await ctx.getToken(linearAuth);

    const repo = await fetch("https://api.github.com/user/repos", {
      headers: { authorization: `Bearer ${githubToken}` },
    });
    if (repo.status === 401) ctx.requireAuth(githubAuth);

    return updateLinearIssue(issueId, linearToken, await repo.json());
  },
});
```

### Targeting, options, and triggering consent

- **OAuth scopes / resources** go on the provider via `tokenParams`, **not** in
  `getToken` options. For Vercel Connect, use the object form of `connect`:

  ```ts
  const githubAuth = connect({
    connector: "github/myagent",
    tokenParams: {
      authorizationDetails: [
        { type: "github_app_installation", org: "acme", repositories: ["agent-runtime"] },
      ],
    },
  });
  ```

- **`getToken` options** (`ToolAuthOptions`, `tool.ts:45-65`) are runtime-only:
  - `displayName` overrides the name users see in the sign-in UI; it is
    **presentation only**, with no effect on scopes, cache keys, or callback
    URLs (`tool.ts:54-56`). Vercel Connect providers usually supply their own,
    so set this only to override.
  - `authKey` controls eve's **cache and callback keys** for the auth flow — it
    is **not** an OAuth scope (`tool.ts:57-64`). Inline providers derive a stable
    key from Vercel Connect metadata automatically; give each *custom* provider
    that lacks metadata an explicit `authKey` (e.g.
    `ctx.getToken(auth, { authKey: "github" })`) so they don't collide.

- **Triggering consent from a `getToken`:** throw
  `ConnectionAuthorizationRequiredError` (`connections/errors.ts:104`) from an
  inline provider's `getToken` to start the consent flow. If an
  already-resolved token is later rejected by a downstream request, call
  `ctx.requireAuth(provider)` to evict and re-authorize it.

See [../components/tool.md](../components/tool.md) for the full tool contract.

---

## Outbound remote-agent dispatch auth (`eve/agents/auth`)

A distinct, smaller outbound surface: when this agent dispatches to **another
remote agent**, the `auth` on the remote-agent definition
(`definitions/remote-agent.ts:12`) is an `OutboundAuthFn` that returns the
headers to merge onto each outbound request (`agents/auth.ts:11`). Three
builders ship from `eve/agents/auth`
(`packages/eve/package.json:119`):

| Builder | `agents/auth.ts` | Emits |
|---|---|---|
| `vercelOidc(options?)` | `35` | `Authorization: Bearer <Vercel OIDC token>` |
| `bearer(token)` | `48` | `Authorization: Bearer <token>` (string or per-request resolver) |
| `basic({ username, password })` | `62` | `Authorization: Basic <base64>` |

> **Name collision, different function.** `vercelOidc` exists in *both*
> `eve/channels/auth` (inbound — *verifies* an incoming Vercel OIDC bearer) and
> `eve/agents/auth` (outbound — *emits* a Vercel OIDC bearer for a request this
> agent sends). They are unrelated; import from the subpath that matches the
> direction you mean.

`bearer` and `basic` accept a `TokenValue` (a static string or a
`() => Promise<string>` resolver) for the credential, refreshed per outbound
request (`agents/auth.ts:48-75`).

---

## Cross-links

- [../components/eve-channel.md](../components/eve-channel.md) — the inbound
  channel contract and `onMessage` / `defaultEveAuth`.
- [../components/mcp-connection.md](../components/mcp-connection.md) — connection
  `auth` shapes (`connect()` vs static `{ getToken }`).
- [../components/tool.md](../components/tool.md) — the tool contract and
  `ctx.getToken` / `ctx.requireAuth`.
- [../components/custom-channel.md](../components/custom-channel.md) — `routeAuth`
  and `createUnauthorizedResponse` in a hand-built channel.
- [security-and-deployment.md](security-and-deployment.md) — trust boundary,
  where route-auth secrets live, and the pre-production checklist.
