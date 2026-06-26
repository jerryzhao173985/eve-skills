# Calling & wiring a UI to an eve agent

Operational guide for wiring a client, script, or browser UI to a running eve
agent. Every eve app speaks the same stable HTTP API over a **durable session**.
You drive it three ways, lowest to highest: raw HTTP routes, the `eve/client`
TypeScript SDK, or the `useEveAgent` framework hook. All three hit the same
`/eve/v1/*` routes.

## 1. What / when

- **Raw HTTP** (`curl`, any language): one-off scripts, non-TS callers, or
  understanding the wire. NDJSON stream you parse yourself.
- **`eve/client`** (`new Client(...)`): TS scripts, server-to-server, tests,
  evals, custom UIs. Typed POST + NDJSON loop, auth, reconnection.
- **`useEveAgent`** from `eve/react` | `eve/vue` | `eve/svelte`: browser chat
  UIs. Holds session state, streaming, optimistic messages, HITL projection.
- Pick the lowest layer that does the job. A React chat UI almost never touches
  the routes by hand (`docs/guides/frontend/overview.mdx:10-14`).

### The two handles (the contract you hold)

Mixing these up is the most common mistake (`docs/concepts/sessions-runs-and-streaming.md:8-16`):

- **`continuationToken`** — the **resume** handle, owned by the **channel**.
  Send a follow-up to the same conversation. A session has **one active
  continuation at a time**; a stale token is rejected, and the session must be
  `session.waiting` to accept it.
- **`sessionId` / `runId`** — the **stream-and-inspect** handle, owned by the
  **runtime**. Attach to the event stream, reconnect, inspect. Returned in the
  POST body and the `x-eve-session-id` response header.

## 2. Authoring

### The stable HTTP API (`docs/concepts/sessions-runs-and-streaming.md:19-95`)

| Route | Verb | Does |
| --- | --- | --- |
| `/eve/v1/session` | POST | Create a session. Body `{ message, ... }`. Returns `{ sessionId, continuationToken }` + `x-eve-session-id` header. |
| `/eve/v1/session/:sessionId` | POST | Continue. Body `{ continuationToken, message }`. Reuses history + state. |
| `/eve/v1/session/:sessionId/stream` | GET | NDJSON event stream. `?startIndex=<count>` reconnects/rewinds by event count. |
| `/eve/v1/info` | GET | JSON inspection: model, instructions, tools, skills, channels, schedules, subagents, connections, hooks. |
| `/eve/v1/health` | GET | `{ ok, status: "ready", workflowId }`. Fail-fast probe. |

```bash
# create, then stream
curl -X POST http://127.0.0.1:3000/eve/v1/session \
  -H 'content-type: application/json' \
  -d '{"message":"Summarize the latest forecast."}'
curl "http://127.0.0.1:3000/eve/v1/session/<sessionId>/stream"
# follow up once you see session.waiting
curl -X POST http://127.0.0.1:3000/eve/v1/session/<sessionId> \
  -H 'content-type: application/json' \
  -d '{"continuationToken":"<token>","message":"Now the short version."}'
```

### `eve/client` — minimal correct flow

```ts
import { Client } from "eve/client";

const client = new Client({ host: "http://127.0.0.1:3000" });
const session = client.session();              // one conversation
const response = await session.send("What is the weather in Brooklyn?");
const result = await response.result();        // drains the stream
console.log(result.message, result.status);    // status: completed|waiting|failed
```

`client.session(state?)`: no arg starts fresh; a **string** is shorthand for a
continuation token; a `SessionState` object resumes (`client/client.ts:124`).
`response` is an `AsyncIterable<HandleMessageStreamEvent>` — call `result()` to
aggregate, or `for await...of` for live events (single-consumption, re-iterating
throws). One `Client` can own many sessions, each tracking its own
`sessionId`/`continuationToken`/`streamIndex`.

### `useEveAgent` — minimal React chat

```tsx
"use client";
import { useEveAgent } from "eve/react";

export function Chat() {
  const agent = useEveAgent();                 // same-origin /eve/v1/* by default
  const isBusy = agent.status === "submitted" || agent.status === "streaming";
  // render agent.data.messages; void agent.send({ message }) on submit
}
```

Returned surface (`docs/guides/frontend/overview.mdx:62-74`):
`data` (reducer output, default `{ messages }`), `status`
(`ready`/`submitted`/`streaming`/`error`), `error`, `events` (authoritative
server stream), `session` (cursor), `send`, `stop`, `reset`. Vue/Svelte ship the
same surface; only the reactivity binding differs.

## 3. Patterns

### Stream-event vocabulary

The NDJSON stream (`docs/concepts/sessions-runs-and-streaming.md:37-73`). One
JSON event per line; each carries `meta.at`.

| Event | Meaning |
| --- | --- |
| `session.started` | Durable session created (carries `runtime` identity). |
| `turn.started` | A new turn began. |
| `message.received` | Inbound user message accepted. |
| `step.started` | A model step began. |
| `actions.requested` | Model requested tool calls. |
| `action.result` | A tool call returned (status `completed`/`failed`/`rejected`). |
| `input.requested` | Run parked for HITL (approval or `ask_question`); carries `requests`. |
| `subagent.called` | Subagent delegated; carries `childSessionId` to attach to. |
| `subagent.completed` | A delegated subagent finished. |
| `reasoning.appended` / `reasoning.completed` | Reasoning delta (cumulative) / finalized block. |
| `message.appended` / `message.completed` | Assistant text delta (cumulative) / finalized block. **`message.completed` fires more than once per turn** — check `data.finishReason` to tell tool-call narration from a terminal reply. |
| `result.completed` | Finalized structured `outputSchema` result; carries `result`. |
| `compaction.requested` / `compaction.completed` | Context compaction began / checkpoint written. |
| `authorization.required` / `authorization.completed` | Connection OAuth challenge / outcome (`authorized`/`declined`/`failed`/`timed-out`). |
| `step.completed` / `step.failed` | Step finished (`finishReason` + usage) / failed (`{code,message,details?}`). |
| `turn.completed` / `turn.failed` | Turn finished / failed (`{code,message,details?}`). |
| `session.waiting` / `session.failed` / `session.completed` | Parked for next input / failed / terminal end. |

`session.waiting`/`session.completed`/`session.failed` are the **turn-boundary**
events that end a stream.

### Auth (`eve/client` and the hooks share `ClientAuth`)

```ts
new Client({ host, auth: { bearer: async () => getAccessToken() } });
new Client({ host, auth: { basic: { username, password: () => secret() } } });
new Client({ host, auth: { vercelOidc: { token: async () => getVercelOidcToken() } },
  redirect: "manual" });
```

Three shapes: `{ bearer }`, `{ basic }`, `{ vercelOidc }`. Token/password values
are a **string or a function**; functions re-resolve **before every request,
including stream reconnects**. `vercelOidc` sends one token as both
`Authorization: Bearer` and `x-vercel-trusted-oidc-idp-token`. On any
credential-bearing client set `redirect: "manual"` or `"error"` so fetch cannot
forward auth headers across an origin (`docs/guides/client/overview.mdx:45-98`).
Use `headers` (also static or dynamic) for bypass tokens / tenant hints.

### Reconnect by event index

```ts
await session.stream({ startIndex: savedEvents.length }); // lower-level resume
```

The stream is durable and replayable (every event recorded before a step
completes). `eve/client` auto-reconnects on transient drops up to
`maxReconnectAttempts` (default 3), advancing `streamIndex` per event; a turn
boundary or a caller `abort` stops cleanly without reconnecting. After
`completed`/`failed` the cursor resets to a fresh session unless
`preserveCompletedSessions` is set; after `waiting` it is preserved for the next
`send` (`docs/concepts/sessions-runs-and-streaming.md:89-95`).

### HITL in a UI — answer via `inputResponses`

A pending request rides on a **`dynamic-tool` part** of the latest message at
`part.toolMetadata?.eve?.inputRequest`. Read it, answer through the same session
(`docs/guides/frontend/overview.mdx:102-118`):

```tsx
const request = agent.data.messages.at(-1)?.parts
  .find((p) => p.type === "dynamic-tool" && p.toolMetadata?.eve?.inputRequest)
  ?.toolMetadata?.eve?.inputRequest;

if (request) {
  await agent.send({
    inputResponses: [{ requestId: request.requestId, optionId: "approve" }],
  });
}
```

`request.prompt` and `request.options` drive the approve/deny UI. The same
`inputResponses` payload works on `session.send(...)` in `eve/client`.

### Per-turn context + resumable sessions

```tsx
await agent.send({ message: "What's on this screen?",
  clientContext: { route: "/billing", plan: "pro" } }); // ephemeral, never persisted

const agent = useEveAgent({                              // resume after reload
  initialEvents: saved.events ?? [],
  initialSession: saved.session,                         // the WHOLE cursor object
  onFinish: (s) => localStorage.setItem("chat",
    JSON.stringify({ events: s.events, session: s.session })),
});
```

`clientContext` is ephemeral per-turn context (string → user-role message,
object → JSON-serialized); it never dispatches a turn alone and never lands in
durable history. Persist the **full `session`** object (`sessionId`,
`continuationToken`, `streamIndex`), not one field. Session-shaping options
(`host`, `reducer`, `session`, `initialEvents`, `auth`, ...) are read **once** at
store creation — remount (e.g. `key={chat.id}`) to switch threads.

### Custom reducer

```tsx
import type { EveAgentReducer } from "eve/react";
const counter: EveAgentReducer<{ toolCalls: number }> = {
  initial: () => ({ toolCalls: 0 }),
  reduce: (d, e) => e.type === "actions.requested" ? { toolCalls: d.toolCalls + 1 } : d,
};
const agent = useEveAgent({ reducer: counter }); // agent.data is now your type
```

`reduce` also receives client projection events (`client.message.submitted`,
`client.message.failed`, `client.input.responded`); handle them for optimistic
state, else return `data` unchanged.

### Framework adapters — same-origin, zero CORS

The adapters are **build/dev plumbing, not request handlers**: they proxy/rewrite
`/eve/v1/**` to a sibling eve service so `useEveAgent()` with default `host: ""`
just works same-origin.

- **Next.js** — `import { withEve } from "eve/next"`; wrap your config:
  `export default withEve(nextConfig)`. Injects `rewrites()` for `/eve/v1/*`.
- **Nuxt** — add the `eve/nuxt` module to `nuxt.config`. It auto-imports
  `useEveAgent` from **`eve/vue`** and proxies the routes.
- **SvelteKit** — `import { eveSvelteKit } from "eve/sveltekit"`; add the Vite
  plugin. Sets a dev/preview proxy + a Vercel build rewrite.

All three default `servicePrefix` to `/_eve_internal/eve`, look for `agent/` at
the app root, and resolve the dev server via `EVE_BASE_URL` → running shared
server → a spawned `eve dev --no-ui --port 0`.

## 4. Rules & gotchas

- **Bad:** streaming with the `continuationToken`. **Good:** stream with
  `sessionId`. **Why:** continuation = resume (channel-owned); sessionId =
  stream/inspect (runtime-owned) (`sessions-runs-and-streaming.md:8-16`).
- **Bad:** firing two follow-ups at once to one session. **Good:** send one at a
  time, wait for `session.waiting` before the next. **Why:** one active
  continuation; no durable FIFO queue, bursts fold best-effort
  (`sessions-runs-and-streaming.md:87`).
- **Bad:** treating every `message.completed` as the final reply. **Good:** check
  `message.completed.data.finishReason`. **Why:** interim assistant text before a
  tool call also emits `message.completed` (`:69`).
- **Bad:** re-iterating a `MessageResponse`. **Good:** one consumption; create a
  new `send` after an abort. **Why:** single-consumption guarded
  (`message-response.ts:74`).
- **Bad:** `session.stream()` before the first `send`. **Good:** send first.
  **Why:** no `sessionId` yet — it throws (`session.ts:95`).
- **Bad:** persisting only `sessionId`. **Good:** persist the whole `session`
  cursor. **Why:** continuation + streamIndex are needed to resume the
  conversation (`frontend/overview.mdx:219`).
- **Bad:** changing `host`/`auth`/`reducer` and expecting a live re-read.
  **Good:** remount the hook. **Why:** store-creation options are read once
  (`frontend/overview.mdx:221`).
- **Bad:** credential client without `redirect`. **Good:** set `redirect:
  "manual"|"error"`. **Why:** fetch could forward auth headers across a redirect
  (`client/types.ts:88`).
- Deployed `/eve/v1/info` and the default eve channel require OIDC auth; local
  dev answers loopback requests anonymously
  (`sessions-runs-and-streaming.md:105-111`).
- HITL turns (`inputResponses` present) retry the POST up to 10× on a "target
  session was not found" 500 — the client handles this; do not add your own retry
  (`session.ts:272`).

## 5. Source references

- `docs/concepts/sessions-runs-and-streaming.md` — the two handles, routes,
  full event table, reconnect, dispatch order, `/info`.
- `docs/guides/client/overview.mdx` — `Client`, sessions, auth, health, info.
- `docs/guides/frontend/overview.mdx` — `useEveAgent`, returned state, HITL,
  `clientContext`, reducer, resumable sessions, adapters.
- `packages/eve/src/client/{client,session,message-response,types}.ts` — SDK.
- `packages/eve/src/{react,vue,svelte}/use-eve-agent.ts` — the three hooks.
- `packages/eve/src/public/{next,nuxt,sveltekit}/` — framework adapters.
- `packages/eve/src/protocol/{routes,message}.ts` — route constants + the
  `HandleMessageStreamEvent` union (stream version 16).

## 6. Never invent

- No route outside `/eve/v1/{health,info,session,session/:id,session/:id/stream}`.
- No auth shape beyond `{ bearer }` | `{ basic }` | `{ vercelOidc }`.
- Do not import `useEveAgent` from `eve/client` — it lives in
  `eve/react` | `eve/vue` | `eve/svelte` (Nuxt auto-imports the Vue one).
- HITL prompts are **not** a top-level message field — they ride on a
  `dynamic-tool` part's `toolMetadata?.eve?.inputRequest`.
- The framework adapters never run eve code in the host runtime; they only
  proxy/rewrite — do not write a Next/Nuxt/SvelteKit handler that mounts eve.
- `clientContext` is per-turn only; it is never written to durable history.
