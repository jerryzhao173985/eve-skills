# remote-agent — call another deployed eve agent as a subagent

`defineRemoteAgent` delegates to a **separately deployed, separately owned** eve
app behind a URL, lowering it to the *same* model-visible subagent tool shape as
a local child. Reach for it when the specialist is its own deployment, not a
directory in your repo (`docs/guides/remote-agents.md:6`).

## 1. Slot & import

Authored as a **single file directly under `agent/subagents/`** — the tool name
is the file stem, never a `name` field (identity is path-derived, CLAUDE.md
principle 5; `docs/guides/remote-agents.md:8`). Contrast a *local* subagent,
which is a **directory** `agent/subagents/<id>/agent.ts`
(`components/subagent.md`; `docs/reference/typescript-api.md:49`).

```ts title="agent/subagents/weather.ts"
import { defineRemoteAgent } from "eve";
import { vercelOidc } from "eve/agents/auth";

export default defineRemoteAgent({
  url: "https://weather-agent.example.com",
  description: "Answers weather, temperature, forecast, wind, rain, and snow questions.",
  auth: vercelOidc(),
});
```

`defineRemoteAgent` is exported from `"eve"` (`packages/eve/src/public/definitions/remote-agent.ts:53`);
the outbound auth helpers come from `"eve/agents/auth"`
(`packages/eve/src/public/agents/auth.ts:35,48,62`). The default export is the
`RemoteAgentDefinition` the call returns — `defineRemoteAgent` stamps
`kind: "remote"` and the `path` default for you (`remote-agent.ts:53-58`).

> **IMPORTANT — `eve/agents/auth` ≠ `eve/channels/auth`.** This file attaches
> auth to your **outbound** call. `eve/channels/auth` verifies **inbound**
> callers of *your* deployment (`components/eve-channel.md`). Both export a
> `vercelOidc`, but they return different types — see §7.

## 2. When to use

- The capability you delegate to is **a different eve deployment** with its own
  URL, lifecycle, and owner (`docs/guides/remote-agents.md:6`).
- You want the *local-subagent ergonomics* (one `{ message }` tool, isolated
  child, optional structured result) across a network boundary
  (`docs/guides/remote-agents.md:32-34`).

Not when the specialist can be a directory in this repo — use a local
[subagent](./subagent.md) (runs inline, shares nothing but is far simpler).
Not when you only need an HTTP call with a typed result — that is a
[tool](./tool.md) or [connection](./mcp-connection.md).

## 3. Definition contract

Authored input is `RemoteAgentDefinitionInput` =
`Omit<RemoteAgentDefinition, "kind" | "path"> & { path?: string }`
(`remote-agent.ts:42-44`) — you never author `kind`.

| Field | Type | Req | Meaning |
|---|---|---|---|
| `url` | `string` | **Yes** | Base URL of the remote eve deployment to call (`remote-agent.ts:34`). |
| `description` | `string` | **Yes** | The parent reads this as the lowered tool's description — model-visible (`remote-agent.ts:14-16`). |
| `auth` | `OutboundAuthFn` | No | Outbound auth hook from `eve/agents/auth`; runs once per request, returns headers to merge (`remote-agent.ts:12`; `auth.ts:11-13`). |
| `headers` | `HeadersValue` | No | Static map or per-request resolver merged onto the request (`remote-agent.ts:17`; `client/types.ts:41-43`). |
| `path` | `string` | No | Route appended to `url` for create-session. Defaults to `/eve/v1/session` (`remote-agent.ts:30,57`; `protocol/routes.ts:24`). |
| `outputSchema` | `StandardSchema \| JSON Schema` | No | Structured return the caller requires; lowered to JSON Schema and enforced by the remote as a task-mode output schema (`remote-agent.ts:19-25`). |

`OutboundAuthFn` is `() => Promise<{ readonly headers: Readonly<Record<string, string>> }>`
(`auth.ts:11-13`). Three constructors:

| Helper | Header it attaches |
|---|---|
| `vercelOidc(options?)` | `authorization: Bearer <Vercel OIDC token>` for deployment-to-deployment trust (`auth.ts:35`). `options` is `VercelOidcOptions` (`expirationBufferMs`, `project`, `team`; `auth.ts:19-26`). |
| `bearer(token)` | `authorization: Bearer <token>`. `token` is a `TokenValue` — string or `() => string \| Promise<string>` (`auth.ts:48`; `client/types.ts:32`). |
| `basic({ username, password })` | `authorization: Basic <base64>`; `password` is a `TokenValue`, encoded per request (`auth.ts:62-67`). |

## 4. Patterns

**Vercel-to-Vercel (most common):** OIDC proves the caller is your deployment.

```ts title="agent/subagents/billing.ts"
import { defineRemoteAgent } from "eve";
import { vercelOidc } from "eve/agents/auth";

export default defineRemoteAgent({
  url: "https://billing-agent.example.com",
  description: "Look up invoices, refunds, and subscription status for a customer.",
  auth: vercelOidc(),
});
```

**Static bearer + structured result (task mode):** set `outputSchema` so the
remote runs single-shot and returns one typed object as the tool result
(`docs/guides/remote-agents.md:34`).

```ts title="agent/subagents/scorer.ts"
import { defineRemoteAgent } from "eve";
import { bearer } from "eve/agents/auth";
import { z } from "zod";

export default defineRemoteAgent({
  url: "https://scorer.internal.example.com",
  description: "Score a support transcript for sentiment and churn risk.",
  auth: bearer(() => process.env.SCORER_TOKEN!), // resolver: read at request time, never inline the secret
  outputSchema: z.object({ sentiment: z.number(), churnRisk: z.enum(["low", "high"]) }),
});
```

**Basic auth + custom route:** point `path` at a non-default create-session
mount.

```ts title="agent/subagents/legacy.ts"
import { defineRemoteAgent } from "eve";
import { basic } from "eve/agents/auth";

export default defineRemoteAgent({
  url: "https://legacy.example.com",
  path: "/api/eve/v1/session",
  description: "Query the legacy policy engine.",
  auth: basic({ username: "svc", password: () => process.env.LEGACY_PW! }),
});
```

## 5. Lifted from the repo

No CI-tested fixture exercises `defineRemoteAgent` (a grep of `apps/**`,
`e2e/**`, `packages/eve/test/**` finds it only in docs), so this is lifted
verbatim from the authoritative guide, `docs/guides/remote-agents.md:10-19`:

```ts title="agent/subagents/weather.ts"
import { defineRemoteAgent } from "eve";
import { vercelOidc } from "eve/agents/auth";

export default defineRemoteAgent({
  url: "https://weather-agent.example.com",
  description: "Answers weather, temperature, forecast, wind, rain, and snow questions.",
  auth: vercelOidc(),
});
```

## 6. Durability & safety

- **Async dispatch, durable callback.** A local subagent runs inline; a remote
  one runs in its own deployment. The parent starts a task-mode session on the
  remote's `POST /eve/v1/session`, passing a framework callback URL, then the
  parent turn **parks** (suspends durably, holding no compute) until the remote
  posts a terminal callback, then resumes and surfaces the result
  (`docs/guides/remote-agents.md:48-55`).
- **Replay-safe.** Terminal callback delivery runs as a **durable step** on the
  workflow engine; a failed callback POST is rethrown (not marked complete) so
  the engine retries it (`docs/guides/remote-agents.md:58`). Treat the dispatch
  like any durable step — see `../foundations/execution-and-durability.md`.
- **Observability.** The parent stream carries the same `subagent.called`,
  `action.result`, and `subagent.completed` events as local delegation; for a
  remote call, `subagent.called.data.remote.url` records the target
  (`docs/guides/remote-agents.md:56`).
- **Failure surfaces as a failed tool result.** A failed *start* returns the
  error inline; a remote that starts then fails posts a terminal failure
  callback the parent receives as an errored subagent result carrying the
  remote's error, or **`REMOTE_AGENT_FAILED`** when none is supplied — so the
  caller can recover in-session (`docs/guides/remote-agents.md:58`).
- **Isolation.** The remote **never sees the parent's history**; the parent
  packs everything into `message` (`docs/guides/remote-agents.md:34`).
- **Secrets.** Never inline a token literal. Pass a `TokenValue` resolver to
  `bearer`/`basic` so the value is read per request from the environment
  (`auth.ts:48,62`; `client/types.ts:30-32`).
- **Securing the receiving side** (your remote verifying *this* caller) is the
  inbound-auth job — see `../foundations/security-and-deployment.md` and
  `docs/guides/auth-and-route-protection.md`.

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `import { vercelOidc } from "eve/channels/auth"` for a remote agent's `auth` | `import { vercelOidc } from "eve/agents/auth"` | Same name, different module: channels/auth's `vercelOidc` returns `AuthFn<Request>` for **inbound** verification (`channels/auth.ts:880`); agents/auth's returns `OutboundAuthFn` (`auth.ts:11,35`). Wrong path = wrong direction + type error. |
| `defineRemoteAgent({ name: "weather", url, description })` | Let the file stem be the id | Identity is path-derived; the input type has no `name` (`remote-agent.ts:42-44`). See `../anti-patterns.md` → `naming/authored-name-field` |
| Omit `url` or `description` | Both are required | Compiler/contract require them (`remote-agent.ts:14-16,32-34`). See `../anti-patterns.md` → `config/missing-required` |
| `auth: bearer("sk-live-…")` | `auth: bearer(() => process.env.TOKEN!)` | Inline literals leak into source/bundles; a resolver reads per request (`auth.ts:48`). See `../anti-patterns.md` → `security/secret-leak` |
| `path: "https://other.example.com/eve/v1/session"` | Set `url` to the base; leave `path` default | `path` is appended to `url`; it is a route, not a full URL (`remote-agent.ts:30,57`). |
| Put the remote file in a subdir to "match" a local subagent | One flat file `agent/subagents/<name>.ts` | A remote agent is a single file; the directory form is the *local* `defineAgent` slot (`docs/guides/remote-agents.md:8`; `components/subagent.md`). See `../anti-patterns.md` → `subagent/root-only-slot` |
| Expect the remote to see prior turns | Pack context into `message` | The child never sees parent history (`docs/guides/remote-agents.md:34`). See `../anti-patterns.md` → `state/subagent-isolation` |

## 8. Source references & never invent

**Sources:** `defineRemoteAgent` `remote-agent.ts:53`; `RemoteAgentDefinition`
`remote-agent.ts:11-35` (`auth` `:12`, `description` `:14-16`, `headers` `:17`,
`outputSchema` `:19-25`, `path` `:27-30`, `url` `:31-34`); input type
`remote-agent.ts:42-44`; `path` default `remote-agent.ts:57` →
`EVE_CREATE_SESSION_ROUTE_PATH` `protocol/routes.ts:24`; `OutboundAuthFn`
`auth.ts:11-13`; helpers `auth.ts:{35,48,62}`; `VercelOidcOptions`
`auth.ts:19-26`; `TokenValue`/`HeadersValue` `client/types.ts:{32,41-43}`;
narrative + field table + callback semantics `docs/guides/remote-agents.md:6,21-34,48-58`.

**Never invent:**

- `RemoteAgentDefinitionInput` accepts only `url`, `description`, `auth`,
  `headers`, `path`, `outputSchema`. There is **no** `name`, `model`, `timeout`,
  `retries`, `tools`, `instructions`, or `method` field — read the interface
  (`remote-agent.ts:11-44`) before adding any key.
- `eve/agents/auth` exports exactly `vercelOidc`, `bearer`, `basic`, the
  `OutboundAuthFn` type, and `VercelOidcOptions` (`auth.ts:11-79`). For any other
  scheme, write your own `OutboundAuthFn` returning `{ headers }` — do not invent
  `apiKey()` / `oauth()`.
- Do not author `kind` — `defineRemoteAgent` stamps `kind: "remote"`
  (`remote-agent.ts:54-58`).
- Cross-links: local delegation → [subagent](./subagent.md); receiving-side
  route auth → `../foundations/security-and-deployment.md`.
