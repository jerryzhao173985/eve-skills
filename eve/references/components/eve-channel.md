# eve-channel — the default HTTP channel & route auth

The framework's built-in session API: the routes the terminal UI,
[`useEveAgent`](../client-and-frontend.md), `curl`, and SDK clients all talk to.
You author `agent/channels/eve.ts` **only to override defaults — almost always
the route auth policy** (`docs/channels/eve.mdx:8`).

## 1. Slot & import

- **Path:** `agent/channels/eve.ts` (root agent only; the file stem `eve` is the
  channel id — never add a `name` field) (`docs/channels/overview.mdx:16-18`).
- **Default export** is the channel (`docs/channels/overview.mdx:18`).
- **Imports:**

```ts title="agent/channels/eve.ts"
import { eveChannel, defaultEveAuth } from "eve/channels/eve";
import {
  type AuthFn,
  localDev,
  vercelOidc,
  placeholderAuth,
} from "eve/channels/auth";
```

`eveChannel` lives at `packages/eve/src/public/channels/eve.ts:125`;
`defaultEveAuth` at `eve.ts:76`. Every auth helper is exported from
`eve/channels/auth` (`auth.ts`). Import auth helpers from **`eve/channels/auth`**,
not `eve/channels` — they are separate subpaths.

## 2. When to use

| Goal | Action |
|---|---|
| Browser chat, `curl`, SDK clients, terminal UI, `useEveAgent` | **Write nothing** — the channel is mounted by default |
| Override the route auth policy (the usual reason) | Author `agent/channels/eve.ts` |
| Add per-request context / observe stream events on HTTP sessions | Same file: `onMessage` / `events` |
| A non-HTTP surface (Slack, webhook, WebSocket) | A [platform-channel](./platform-channel.md) or [custom-channel](./custom-channel.md), not this |

The eve channel is **mounted even with no file**:
`getFrameworkChannelDefinitions()` builds `eveChannel({ auth: [localDev(),
vercelOidc()] })` automatically (`docs/channels/eve.mdx:6`, `channels.md:42-47`).
Most apps never write this file. Add it only to change a default.

## 3. Definition contract

`eveChannel(input: EveChannelInput)` (`eve.ts:84,125`):

| Field | Type | Req | Meaning |
|---|---|---|---|
| `auth` | `AuthFn<Request> \| readonly AuthFn<Request>[]` | yes | Ordered route-auth policy. First `AuthFn` to return a `SessionAuthContext` wins; exhaustion → **401, fail closed** (`eve.ts:90`, `channels.md:64-66`) |
| `uploadPolicy` | `UploadPolicyInput` | no | Attachment policy for inbound file parts. Omit → framework default (25 MB cap, all media types); `"disabled"` rejects every attachment; a partial config merges onto the default. Violations reject **413** (too large) / **415** (bad type) (`eve.ts:95`) |
| `onMessage` | `(ctx, message) => result \| null \| Promise<…>` | no | Inject request context and choose session auth before dispatch; return `null` → 204 accept-without-dispatch (`eve.ts:100`, `docs/channels/eve.mdx:62-87`) |
| `events` | `EveChannelEvents` | no | Observe stream events from sessions this channel created — **observability only; push-free** (`eve.ts:108`, `channels.md:86`) |

**`AuthFn<TEvent = Request>`** (`auth.ts:485`) is `(request) => SessionAuthContext
| null | Promise<…>`. Helpers from `eve/channels/auth`:

| Helper | `auth.ts` | Use |
|---|---|---|
| `localDev()` | `598` | accept requests during local dev (keys on request hostname); inert in prod |
| `vercelOidc()` | `880` | let the local CLI / trusted internal deployments reach a deployed agent |
| `placeholderAuth()` | `539` | setup-focused **401 in production** until you swap in real auth |
| `httpBasic(credentials)` | `889` | HTTP Basic |
| `oidc(config)` | `920` | verify a third-party OIDC token |
| `jwtHmac(config)` / `jwtEcdsa(config)` | `897` / `906` | verify a signed JWT (HS / ES) |
| `none()` | `568` | **no auth — open route**; use deliberately |

`localDev()` and `vercelOidc()` **do not admit browser users or external clients
in production** (`docs/channels/eve.mdx:50-57`). For a public app, supply your own
`AuthFn` (Clerk, Auth.js, an API-key verifier).

## 4. Patterns

**a. Minimal override (the default policy, written explicitly).**

```ts title="agent/channels/eve.ts"
import { eveChannel } from "eve/channels/eve";
import { localDev, vercelOidc } from "eve/channels/auth";

export default eveChannel({ auth: [localDev(), vercelOidc()] });
```

**b. Scaffold default — `eve init` writes this** (`docs/channels/eve.mdx:57`):

```ts title="agent/channels/eve.ts"
import { eveChannel } from "eve/channels/eve";
import { localDev, placeholderAuth, vercelOidc } from "eve/channels/auth";

export default eveChannel({
  // Open on localhost for `eve dev`; ignored in production.
  // vercelOidc lets the eve TUI + your deployments reach the agent.
  // placeholderAuth refuses browser requests in production until replaced.
  auth: [localDev(), vercelOidc(), placeholderAuth()],
});
```

Verbatim from `apps/templates/web-chat-next/agent/channels/eve.ts`.

**c. Inject context + observe completion** (`docs/channels/eve.mdx:65-87`):

```ts title="agent/channels/eve.ts"
import { eveChannel, defaultEveAuth } from "eve/channels/eve";
import { localDev, vercelOidc } from "eve/channels/auth";

export default eveChannel({
  auth: [localDev(), vercelOidc()],
  onMessage(ctx, message) {
    const callerId = ctx.eve.caller?.principalId ?? "anonymous";
    return { auth: defaultEveAuth(ctx), context: [`HTTP caller ${callerId}`] };
  },
  events: {
    "message.completed"(eventData, channel, ctx) {
      console.log("done", { sessionId: ctx.session.id });
    },
  },
});
```

`defaultEveAuth(ctx)` (`eve.ts:76`) builds the session auth inside `onMessage`.

## 5. Lifted from the repo

A real custom `AuthFn` wrapping Auth.js, verbatim from
`apps/frameworks/next/agent/channels/eve.ts:1-35`:

```ts title="apps/frameworks/next/agent/channels/eve.ts"
import { type AuthFn, localDev, vercelOidc } from "eve/channels/auth";
import { eveChannel } from "eve/channels/eve";
import { getAuthJsSession } from "@/lib/auth";

function authjsSession(): AuthFn<Request> {
  return async (request) => {
    const session = await getAuthJsSession(request);
    if (!session) return null;

    const attributes: Record<string, string> = {
      providerId: session.providerId,
    };
    if (session.profile.email) {
      attributes.email = session.profile.email;
    }
    if (session.profile.name) {
      attributes.name = session.profile.name;
    }
    if (session.profile.image) {
      attributes.image = session.profile.image;
    }
    return {
      attributes,
      authenticator: "authjs",
      issuer: session.issuer,
      principalId: session.profile.sub,
      principalType: "user",
      subject: session.profile.sub,
    };
  };
}

export default eveChannel({
  auth: [authjsSession(), localDev(), vercelOidc()],
});
```

The `AuthFn` returns a `SessionAuthContext` for a signed-in user or `null` to
defer; `localDev()`/`vercelOidc()` follow as fallbacks. (The `nuxt` and
`sveltekit` framework apps instead use `[localDev(), none()]` — a deliberately
open demo gated by Vercel deployment protection,
`apps/frameworks/nuxt/agent/channels/eve.ts`.)

## 6. Durability & safety

- **Runs in the app runtime, not the sandbox.** Auth executes on the inbound
  request before any model turn; it never reaches `/workspace`.
- **Fail closed.** `routeAuth` walks `auth` in order; if none admits, the route
  returns **401** (`channels.md:64-66`). An empty/loose policy is a security bug,
  not a convenience.
- **The channel is pull-based / push-free.** Clients read the NDJSON stream from
  `GET /eve/v1/session/:id/stream`; `events` handlers are observability-only and
  cannot deliver to the client (`channels.md:86`, `docs/channels/eve.mdx:86`).
- **Secrets:** an `AuthFn` may read tokens/headers — keep verification
  constant-time and never trust body-supplied identity (see custom-channel).
- **`onMessage` returning `null` → 204** (accept without dispatching a turn);
  it is not an error path (`docs/channels/eve.mdx:62-87`).

### Routes it serves (`docs/channels/eve.mdx:19-27`)

| Method + path | Purpose |
|---|---|
| `GET /eve/v1/health` | liveness |
| `GET /eve/v1/info` | agent metadata |
| `POST /eve/v1/session` | start a session → `{ sessionId, continuationToken }` |
| `POST /eve/v1/session/:sessionId` | send a follow-up |
| `GET /eve/v1/session/:sessionId/stream` | NDJSON event feed (`application/x-ndjson`) |

The **client** side of these routes (`eve/client`, `useEveAgent`, continuation
token, reconnect) lives in [../client-and-frontend.md](../client-and-frontend.md).
`GET /eve/v1/info` returns the running agent's inspection snapshot (model,
tools, skills, channels, …) and `GET /eve/v1/health` is the liveness check
(`docs/concepts/sessions-runs-and-streaming.md:104-111`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| Ship `eveChannel({ auth: [placeholderAuth()] })` to production | `eveChannel({ auth: [vercelOidc()] })` (or `httpBasic`/`jwtHmac`/`oidc`/a custom `AuthFn`) | `placeholderAuth()` returns 401 in prod; a half-configured app stays closed (`docs/channels/eve.mdx:57`). See `../anti-patterns.md` → `deploy/placeholder-auth` |
| Expect a browser app to "just work" under `[localDev(), vercelOidc()]` | Add your own `AuthFn` for end users | Neither helper admits browser/external clients in prod (`docs/channels/eve.mdx:50-57`) |
| `import { localDev } from "eve/channels"` | `import { localDev } from "eve/channels/auth"` | Auth helpers are a separate subpath (`auth.ts`) |
| Add `name: "eve"` to the config | Let the file stem `eve.ts` be the id | Identity is path-derived (`docs/channels/overview.mdx:16-18`); see `../anti-patterns.md` → `naming/authored-name-field` |
| Use `events` to push a reply to the browser | Let the client pull the NDJSON stream | The eve channel is push-free; `events` are observability-only (`channels.md:86`) |

## 8. Source references & never invent

**Sources:** `eveChannel` `eve.ts:125`; `EveChannelInput` `eve.ts:84` (`auth` `:90`,
`uploadPolicy` `:95`, `onMessage` `:100`, `events` `:108`); `defaultEveAuth` `eve.ts:76`; `AuthFn`
`auth.ts:485`; helpers `auth.ts:{539,568,598,880,889,897,906,920}`; routes &
auth narrative `docs/channels/eve.mdx:6,19-27,50-57,62-87`; placement
`docs/channels/overview.mdx:16-18`.

**Never invent:**

- No auth helper other than the eight above exists on `eve/channels/auth`. Do
  not invent `apiKey()`, `bearer()`, `clerk()` — wrap those in your own `AuthFn`.
- `eveChannel` takes only `auth`, `uploadPolicy`, `onMessage`, `events`. There is
  **no** `routes`, `name`, `path`, `cors`, or `middleware` field — read the
  `EveChannelInput` interface (`eve.ts:84`) before adding any other key.
- Do not place `eve.ts` outside the root `agent/channels/`, and do not give a
  subagent a channel (`docs/channels/overview.mdx:16-18`).
- Do not hand-edit the namespaced `eve:<token>` continuation token; the
  framework owns the `eve:` prefix.
