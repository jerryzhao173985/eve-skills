# custom-channel — `defineChannel`

A **custom channel** is an edge adapter you author when eve ships nothing for
your surface: an internal webhook, a WebSocket bridge, a bespoke vendor API. It
normalizes platform input into a message, owns the `continuationToken` (the
resume handle), and decides delivery (`docs/channels/overview.mdx:6-11`).

## 1. Slot & import

- **Slot:** `agent/channels/<name>.ts` — **root agent only**. Local subagents do
  not declare channels (`docs/channels/custom.mdx:8-12`).
- **Identity is the file stem.** `agent/channels/intake.ts` → `"intake"`. Never
  add a `name` field — `defineChannel` derives identity from the path
  (`packages/eve/src/public/definitions/defineChannel.ts:197`).
- **Default export** the channel definition.

```ts title="agent/channels/intake.ts"
import { defineChannel, GET, POST } from "eve/channels";
```

All helpers come from the single barrel `eve/channels`
(`packages/eve/src/public/channels/index.ts:1-34`):
`defineChannel`, the verb factories `GET POST PUT PATCH DELETE WS`,
`createWebSocketUpgradeServer`, `isChannel`, and the `type` exports
(`Channel`, `ChannelSessionOps`, `RouteHandlerArgs`, `SendOptions`, …).

## 2. When to use

| Situation | Reach for |
|---|---|
| Browser chat, `curl`, SDK clients, terminal UI | The default **eve** channel — write nothing (`components/eve-channel.md`) |
| Slack / Discord / GitHub / Linear / Telegram / Twilio / Teams | The matching **platform** channel (`components/platform-channel.md`) |
| An internal webhook, a WebSocket, a vendor with no eve channel | **Custom** `defineChannel` (this file) |

Reach for a custom channel only when no platform factory fits. A platform
channel already verifies signatures, owns its token format, and ships delivery;
a custom channel makes you author all three (`docs/channels/overview.mdx:36-58`).

## 3. Definition contract

`defineChannel(config)` (`packages/eve/src/public/definitions/defineChannel.ts:111-163`):

| Field | Required | Meaning |
|---|---|---|
| `routes` | **yes** | `RouteDefinition[]` — at least one verb route mounts the channel (`defineChannel.ts:131`). |
| `state?` | no | Seeds durable per-session adapter state; passed to `context`/`metadata` (`defineChannel.ts:117`). |
| `context?(state, session)` | no | Builds the per-step `channel` argument for `events`/`deliver`; closes over `session` to register late re-key callbacks (`defineChannel.ts:129`). |
| `events?` | no | Lifecycle-event handlers — **outbound side effects only** (`defineChannel.ts:134`). |
| `receive?(input, { send })` | no | Accepts a cross-channel hand-off; owns the resulting token format (`defineChannel.ts:132`). |
| `fetchFile?(url)` | no | Stages an authenticated file URL → `Buffer`/result/`null` (`defineChannel.ts:142`). |
| `metadata?(state)` | no | Projects observability metadata for dynamic resolvers (`defineChannel.ts:151`). |
| `kindHint?` | no | Instrumentation kind label; defaults `"http"` (stateless) / `"defineChannel"` (stateful) (`defineChannel.ts:160-163`). |

**Route handler args** `(req: Request, args)` where `args: RouteHandlerArgs`
(`packages/eve/src/channel/routes.ts:20-32`):

- `send(message, { auth, continuationToken, state?, title? })` — start **or**
  resume a session; returns a `Session`. `state` seeds new-session adapter
  state; `title` names a new workflow session, ignored on resume
  (`routes.ts:63-80`).
- `getSession(sessionId)` — look up an existing session;
  `.getEventStream({ startIndex? })` streams it.
- `receive(targetChannel, …)` — cross-channel hand-off (§4).
- `params` — matched path params (`Record<string, string>`).
- `waitUntil(promise)` — keep background work alive past the response.
- `requestIp` — client IP, or `null` (`routes.ts:32`).

**Verb factories** take `(pattern, handler)`; `WS(pattern, handler)` returns
connection lifecycle hooks (`routes.ts:219-280`).

## 4. Patterns

**Start-or-resume from a webhook.** One token does both — `send` is
deliver-then-run (`docs/channels/custom.mdx:49,184-185`):

```ts
import { defineChannel, GET, POST } from "eve/channels";

export default defineChannel({
  routes: [
    POST("/message", async (req, { send }) => {
      const body = await req.json();
      const session = await send(body.message, {
        auth: null,
        continuationToken: body.token, // channel-local raw token
      });
      return Response.json({ sessionId: session.id });
    }),
    GET("/sessions/:sessionId/stream", async (_req, { getSession, params }) => {
      const session = getSession(params.sessionId);
      return new Response(await session.getEventStream(), {
        headers: { "content-type": "application/x-ndjson; charset=utf-8" },
      });
    }),
  ],
});
```

**Cross-channel hand-off.** Pivot an inbound request onto another channel; the
first arg is the **target module's default export, imported directly** —
identity is matched by reference (`docs/channels/custom.mdx:99-137`):

```ts
import incident from "./incident.js";
// inside a route handler:
const session = await args.receive(incident, {
  message: `Investigate ${ref}`,
  target: { sessionRef: ref },
  auth: { authenticator: "webhook", principalType: "service", principalId: ref, attributes: {} },
});
```

**WebSocket** via `WS()`; for SDKs that bind a Node `http.Server`,
`createWebSocketUpgradeServer()` is the narrow escape hatch
(`docs/channels/custom.mdx:58-97`):

```ts
import { defineChannel, WS } from "eve/channels";

export default defineChannel({
  routes: [
    WS("/voice/ws", async (_req, { send }) => ({
      async message(_peer, message) {
        await send(message.text(), { auth: null, continuationToken: "voice-demo" });
      },
    })),
  ],
});
```

## 5. Lifted from the repo

The cross-channel hand-off, verbatim — the webhook starts **no** session of its
own; it hands the message to `target` and returns the new session id
(`e2e/fixtures/agent-channels/agent/channels/webhook.ts:10-30`):

```ts
import { defineChannel, POST } from "eve/channels";
import target from "./target.js";

export default defineChannel({
  routes: [
    POST("/webhook", async (req, args) => {
      const body = (await req.json().catch(() => ({}))) as { message?: string; sessionRef?: string };
      const session = await args.receive(target, {
        message: body.message ?? "Reply with the single word: hello.",
        target: { sessionRef: body.sessionRef ?? crypto.randomUUID() },
        auth: { attributes: { source: "smoke-test" }, authenticator: "webhook", principalId: "smoke-test", principalType: "service" },
      });
      return Response.json({ ok: true, sessionId: session.id });
    }),
  ],
});
```

The target owns its own token format inside `receive`
(`e2e/fixtures/agent-channels/agent/channels/target.ts:8-18`):

```ts
export default defineChannel({
  routes: [POST("/target", async () => new Response("ok"))],
  async receive(input, { send }) {
    const sessionRef = typeof input.target.sessionRef === "string" ? input.target.sessionRef : "default";
    return send(input.message, { auth: input.auth, continuationToken: `target:${sessionRef}` });
  },
});
```

State + `context` + `metadata` + the **`setContinuationToken` re-key**, lifted
from `apps/fixtures/agent-tui-client/agent/channels/anchored.ts:42-97`. The
`/anchor/start` route parks under a `pending:` placeholder; once the first
message completes, the `events` handler re-keys the session onto its durable
`anchorToken` so later replies address the same conversation:

```ts
export default defineChannel({
  state: initialState(),
  context(state) { return { state }; },
  metadata(state) {
    return { anchorToken: state.anchorToken ?? "", turnCount: state.completedTurns };
  },
  routes: [
    POST<AnchorState>("/anchor/start", async (request, { send }) => {
      const body = readBody(await request.json().catch(() => ({})));
      const anchorToken = `thread:${body.threadId}`;
      const session = await send(body.message, {
        auth: authFor("start", body.marker),
        continuationToken: `pending:${body.threadId}`, // placeholder, re-keyed below
        state: initialState(anchorToken),
      });
      return Response.json({ ok: true, anchorToken, sessionId: session.id });
    }),
  ],
  events: {
    "message.completed"(event, channel) {
      channel.state.completedTurns += 1;
      const anchorToken = channel.state.anchorToken;
      if (anchorToken !== null && !channel.continuationToken.endsWith(`:${anchorToken}`)) {
        channel.setContinuationToken(anchorToken); // pass the raw token; namespace preserved
      }
    },
  },
});
```

Note the auth (`authFor`) is built from the route, never read off the request
body (`anchored.ts:25-32`).

## 6. Durability & safety

- **`send` is deliver-then-run.** The framework namespaces the raw token
  (`<channelName>:<rawToken>`), tries `deliver` to resume a parked session, and
  falls back to `run` on no active session. One token starts or resumes — do not
  branch on "new vs resume" yourself (`docs/channels/custom.mdx:184-185`).
- **The channel owns the token format; the framework owns only the namespace
  prefix.** Re-key a parked session with `channel.setContinuationToken(rawToken)`
  / `session.setContinuationToken(rawToken)` — never hand-edit the namespaced
  string. At the next workflow boundary the runtime claims the new park before
  releasing the old token; if another live session already owns it, the re-key
  **fails** rather than stealing, and inbound to the old token is then dropped
  (`docs/channels/custom.mdx:197,228`).
- **`events` handlers are outbound side-effects only and fault-isolated.** They
  receive `(data, channel, ctx)`; throwers are logged and swallowed so a delivery
  failure never corrupts the event stream. The one exception: `session.failed`
  receives only `(data, channel)` — **no `ctx`**
  (`docs/channels/custom.mdx:56`, `defineChannel.ts:67-72`).
- **`metadata(state)` is the public observability projection**, re-evaluated
  after event handlers run, read by dynamic tool/skill/instruction resolvers via
  `ctx.channel.metadata` (narrow with `isChannel`) and forwarded to dispatched
  subagents. It is not a dump of adapter state (`defineChannel.ts:145-151`,
  `docs/channels/custom.mdx:139-181`).
- **`fetchFile`** stages files behind authenticated URLs: put a `URL` in
  `FilePart.data`; the URL survives the queue as its `href` string and is
  reconstituted in the workflow step; return bytes to stage, or `null` to pass
  the URL through to the model (`docs/channels/custom.mdx:231-275`).
- **Verify inbound signatures in constant time; never trust body-supplied
  identity.** The channel is the front door — derive auth from the *verified*
  signature/token, not from a `principalId` in the parsed payload (§7).
- Channels are **root-only**; a subagent never owns one
  (`docs/channels/custom.mdx:8-12`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `if (sig === computed) {…}`; trust `body.principalId` | `crypto.timingSafeEqual(Buffer.from(sig), Buffer.from(computed))`; derive identity from the verified token | A non-constant-time compare leaks the signature via timing; a body-supplied principal is attacker-controlled. (`docs/concepts/security-model.md:56-69` → `../anti-patterns.md` slug `channels/unverified-inbound`) |
| `defineChannel({ name: "intake", routes })` | `defineChannel({ routes })` in `agent/channels/intake.ts` | Identity is the file stem; a `name` field is rejected at compile time. (`defineChannel.ts:197` → `../anti-patterns.md` slug `naming/authored-name-field`) |
| Re-key by writing `channel.continuationToken = "thread:42"` | `channel.setContinuationToken("thread:42")` (raw token) | The framework owns the namespace prefix; only `setContinuationToken` re-parks the session correctly. (`anchored.ts:91-94`, `custom.mdx:197`) |
| Branch the route on "is this a new conversation?" before calling `send` | Always `send(message, { continuationToken })` — deliver-then-run handles both | Manual branching desyncs from the runtime's park lookup and breaks resume. (`custom.mdx:184-185`) |
| Mutate the event stream / rely on a thrown `events` handler | Perform delivery side effects only; tolerate failure | Throwers are swallowed and logged; handlers cannot transform events. (`defineChannel.ts:67`) |
| Read `ctx` inside a `session.failed` handler | Handle `(data, channel)` only | `session.failed` is dispatched without `ctx`. (`custom.mdx:56`) |

## 8. Source references & never invent

**Sources:**

- `packages/eve/src/public/channels/index.ts:1-34` — the `eve/channels` barrel
  (verb factories, `createWebSocketUpgradeServer`, `isChannel`, types).
- `packages/eve/src/public/definitions/defineChannel.ts:111-163` — the
  `ChannelDefinition` config: `state`/`context`/`routes`/`receive`/`events`/
  `fetchFile`/`metadata`/`kindHint`.
- `packages/eve/src/channel/routes.ts:20-32,63-80,219-280` — `RouteHandlerArgs`,
  `SendOptions`, the verb/`WS` factories.
- `docs/channels/custom.mdx` — routes, events, send, receive, metadata,
  continuation tokens, WebSocket, file uploads.
- `docs/channels/overview.mdx:6-11,36-58` — the three-part contract; which
  channel to use.
- Fixtures: `apps/fixtures/agent-tui-client/agent/channels/anchored.ts`,
  `e2e/fixtures/agent-channels/agent/channels/{webhook,target}.ts`.

**Never invent:**

- **No `name` field**, and no channel outside the **root** `agent/channels/`, and
  none on a subagent (`defineChannel.ts:197`, `custom.mdx:8-12`).
- **`routes` is the only required field**; do not assume `state`/`metadata`/
  `context` are mandatory (`defineChannel.ts:131`).
- Import only from **`eve/channels`** — do not invent a `defineConnection`-style
  helper or a per-platform import for a bespoke surface.
- Do not hand-derive the namespaced token; the framework prepends
  `<channelName>:` and `setContinuationToken` re-keys (`custom.mdx:184-197`).
- Do not fabricate stream-event names in `events`. The `ChannelEvents` keys are
  exactly `turn.started`, `message.completed`, `turn.completed`,
  `session.completed`, and `session.failed` (`defineChannel.ts:73-84`);
  `session.failed` is the only one dispatched without `ctx`
  (`defineChannel.ts:67-72`).
