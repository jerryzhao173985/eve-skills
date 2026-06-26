# hook — observe-only stream subscriber

A `defineHook` file subscribes to the runtime **event stream** and runs side
effects **after** each event is durably recorded: audit logging, metrics and
alerting, persisting sessions to your own analytics DB. Hooks are observe-only —
they cannot change the agent's behavior.

## 1. Slot & import

Lives at `agent/hooks/<slug>.ts`; the slug is the path-relative basename
(`agent/hooks/audit.ts` → `"audit"`, `agent/hooks/auth/load-profile.ts` →
`"auth/load-profile"`) (`docs/guides/hooks.md:25`). Identity is path-derived —
**no `name` field** (`state-hooks-and-dynamic.md:6-7`).

```ts title="agent/hooks/audit.ts"
import { defineHook } from "eve/hooks";

export default defineHook({
  events: {
    async "session.started"(_event, ctx) {
      console.info("session started", { sessionId: ctx.session.id });
    },
    async "message.completed"(event) {
      console.info("model finished", { length: event.data.message?.length ?? 0 });
    },
  },
});
```

`defineHook`, `HookDefinition`, and `HookContext` all live on `eve/hooks`
(`docs/guides/hooks.md:27`). `toolResultFrom` (used in §4–§5) imports from
`eve/tools` (`docs/guides/hooks.md:45`).

## 2. When to use

Reach for a hook to **observe** what the agent does without writing a tool, a
context provider, or a channel adapter handler (`docs/guides/hooks.md:6`). The
decisive constraint: hooks are **observe-only — they cannot inject model
context** (`docs/guides/hooks.md:29`, `state-hooks-and-dynamic.md:94-95`).

- Need to **contribute model messages** per session? That is not a hook — use
  [dynamic-context](./dynamic-context.md) (`defineDynamic` + `defineInstructions`)
  (`docs/guides/hooks.md:29`).
- Need to **provide structured input to the model on demand**? Write a
  [tool](./tool.md) (`docs/guides/hooks.md:97`).
- Subscribing to **platform-specific** events (e.g. a Slack reaction)? Use a
  channel adapter handler instead — structurally identical, but scoped to the
  adapter (`docs/guides/hooks.md:99-101`).

## 3. Definition contract

`defineHook({ events })` takes a single `events` map keyed by **event type**,
with `*` matching every event (`docs/guides/hooks.md:29`,
`state-hooks-and-dynamic.md:100-102`). Subscribe to any event in the runtime
stream vocabulary — `session.started`, `turn.completed`, `message.completed`,
`action.result`, and the rest. For the full event list see
[../client-and-frontend.md → Stream-event vocabulary](../client-and-frontend.md#3-patterns).

Each handler has the signature `(event, ctx) => void | Promise<void>`. **Return
values are ignored** (`docs/guides/hooks.md:79`). `ctx` is a `HookContext`, which
**extends the shared `SessionContext`** and adds the hook-specific `agent` and
`channel`. Beyond `session.id` (the field the doc highlights at
`docs/guides/hooks.md:36-41`), a handler may also read `ctx.session.auth` /
`ctx.session.turn` and call `ctx.getSandbox()` / `ctx.getSkill()`
(`packages/eve/src/public/definitions/hook.ts:11-20`):

```ts
interface HookContext extends SessionContext {
  readonly agent: { readonly name: string; readonly nodeId?: string };
  readonly channel: { readonly kind?: string; readonly continuationToken?: string };
  // + SessionContext: session.{ id, auth, turn, parent? }, getSandbox(), getSkill()
}
```

`toolResultFrom(result, def)` (from `eve/tools`) narrows an `action.result`
event's `event.data.result` to a specific authored tool or MCP connection
(`docs/guides/hooks.md:45-72`):

- **Authored tool** → `{ output, toolName, callId }`, `output` typed as the
  tool's `TOutput` (`docs/guides/hooks.md:72`).
- **Connection** → `{ output, toolName, connectionToolName, callId }`, `output`
  as `unknown` (`docs/guides/hooks.md:72`).
- Returns `undefined` when the result doesn't match or `isError` is `true`
  (`docs/guides/hooks.md:72`, `state-hooks-and-dynamic.md:146`).

## 4. Patterns

**Audit / metrics on lifecycle events** — the minimal shape from §1: subscribe
to typed events, read `ctx.session.id`, write to your sink.

**Typed tool-result narrowing.** Match an `action.result` to a specific tool or
connection and read typed output (`docs/guides/hooks.md:53-69`):

```ts
import { defineHook } from "eve/hooks";
import { toolResultFrom } from "eve/tools";
import getWeather from "../tools/get-weather";
import linear from "../connections/linear";

export default defineHook({
  events: {
    "action.result"(event) {
      const weather = toolResultFrom(event.data.result, getWeather);
      if (weather) console.log(weather.output.temperature); // typed as tool's TOutput
      const lin = toolResultFrom(event.data.result, linear);
      if (lin) console.log(lin.connectionToolName, lin.output); // output: unknown
    },
  },
});
```

**Wildcard catch-all.** Key a handler on `*` to observe every event (e.g. ship
the whole stream to analytics); typed handlers fire before `*`
(`docs/guides/hooks.md:79`, `state-hooks-and-dynamic.md:271-273`).

## 5. Lifted from the repo

A CI-tested hook that narrows a tool result and **throws** on a contract
violation — proving the typed-narrowing path and the throw-becomes-failure
semantics (`e2e/fixtures/agent-tools/agent/hooks/tool-result-narrowing.ts`):

```ts
import { defineHook, type HookDefinition } from "eve/hooks";
import { toolResultFrom } from "eve/tools";
import structuredEcho from "../tools/structured-echo.js";

const hook: HookDefinition = defineHook({
  events: {
    "action.result"(event) {
      const match = toolResultFrom(event.data.result, structuredEcho);
      if (match === undefined) return;

      if (typeof match.output !== "object" || match.output === null) {
        throw new Error(
          `toolResultFrom returned non-object output: ${typeof match.output}: ${JSON.stringify(match.output)}`,
        );
      }

      const output = match.output;
      if (output.echoed === undefined) {
        throw new Error(
          `toolResultFrom output missing 'echoed' field: got ${JSON.stringify(output)}`,
        );
      }

      console.info("[tool-result-narrowing] matched structured-echo", {
        echoed: output.echoed,
        timestamp: output.timestamp,
      });
    },
  },
});

export default hook;
```

Note: the fixture annotates the const with `: HookDefinition` and exports it
separately — both that shape and a direct `export default defineHook(...)` are
valid (the export must be the default).

## 6. Durability & safety

A hook runs in the **app runtime**, **after** its event is durably written to the
stream, so a throw never corrupts the stream (`docs/guides/hooks.md:82`,
`state-hooks-and-dynamic.md:159-160`). It does **not** park and does **not**
inject context.

- **A throw becomes `turn.failed`.** A thrown handler propagates through the emit
  composer and surfaces as `turn.failed`; a throw in a failure-cascade hook
  escalates to `session.failed`. Wrap the body in `try`/`catch` for
  belt-and-suspenders — eve treats a thrown hook as a real failure
  (`docs/guides/hooks.md:84-86`, `state-hooks-and-dynamic.md:150-152`).
- **Subagent-scoped.** A subagent may carry its own `agent/hooks/`. Subagent
  hooks fire **only** in the subagent scope; parent hooks do not fire for
  subagent turns, and subagent hooks see only the subagent's own context
  (`docs/guides/hooks.md:88-90`, `state-hooks-and-dynamic.md:154-156`).
- **Dispatch order.** When a stream event fires: (1) channel adapter handler runs
  and the event is written to the durable stream; (2) metadata projection; (3)
  stream-event **hooks** fire (typed first, then `*`); (4) **dynamic resolvers**
  run and update the capability set. Resolvers across files run concurrently
  (`docs/guides/hooks.md:75-81`, `state-hooks-and-dynamic.md:268-274`). A hook
  observing `action.result` therefore sees results *before* any resolver re-keys
  the tool set on that same event.

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| returning a value from a hook to change tools/context | use [dynamic-context](./dynamic-context.md) (`defineDynamic`) for context, a dynamic tool for the set | hooks are observe-only; return values are ignored (`docs/guides/hooks.md:29,79`) |
| reading `event.data.result.output` directly | `const m = toolResultFrom(event.data.result, tool); if (m) …` | raw result is untyped and may be an error/another tool's; `toolResultFrom` narrows + drops `isError` (`docs/guides/hooks.md:45,72`) |
| letting an unguarded throw fail the turn unintentionally | wrap the body in `try`/`catch` if the side effect is best-effort | a thrown hook surfaces as `turn.failed` (cascade → `session.failed`) (`docs/guides/hooks.md:84-86`) |
| expecting a root hook to fire on subagent turns | give the subagent its own `agent/hooks/` | subagent hooks fire only in subagent scope; parent hooks don't (`docs/guides/hooks.md:88-90`) |
| adding a `name` field | derive identity from the file path | slug = path-relative basename (`docs/guides/hooks.md:25`) |

Cross-link: [`anti-patterns.md` → `dynamic/non-inline-execute`](../anti-patterns.md#dynamicnon-inline-execute)
(the sibling resolver trap) and the catalog note that a hook **cannot inject
model context** — reach for [dynamic-context](./dynamic-context.md) instead
([components/index.md](./index.md), hook row).

## 8. Source references & never invent

- `docs/guides/hooks.md` — `defineHook`, `HookContext`, `toolResultFrom`, throw
  semantics, subagent scope, execution order, hook-vs-tool-vs-provider table.
- `state-hooks-and-dynamic.md` (this skill, references root) — §B condenses the
  above; §C is the `defineDynamic` companion for injecting context.
- `../client-and-frontend.md` — the full stream-event vocabulary a hook may
  subscribe to.
- `e2e/fixtures/agent-tools/agent/hooks/tool-result-narrowing.ts` — the lifted
  fixture; `e2e/fixtures/agent-tools/agent/tools/structured-echo.ts` — the tool
  it narrows.

**Never invent:**

- No `name` field — the slug is the identity (`state-hooks-and-dynamic.md:6-7`,
  `docs/guides/hooks.md:25`).
- Hooks **cannot** inject model context, change the tool set, or replace
  instructions — return values are ignored. For context, use `defineDynamic`
  (`docs/guides/hooks.md:29,79`, `state-hooks-and-dynamic.md:283-284`).
- `toolResultFrom` returns `undefined` (not `null`, not a throw) on no-match or
  `isError` — do not assume a truthy result (`docs/guides/hooks.md:72`).
- `HookContext` carries **no `toolInput`** and **no mutation handle** — a hook
  cannot change tools, context, or the turn (return values are ignored). It
  **extends `SessionContext`**, so `session.auth` / `session.turn` and
  `getSandbox()` / `getSkill()` are available for read-only observation
  (`packages/eve/src/public/definitions/hook.ts:11-20`).
- A hook does not park or request input; that is the [approval](./approval.md) /
  `ask_question` surface, not a hook. [VERIFY: no fixture exercises a `*`
  wildcard hook — the lifted fixture uses a typed `action.result` handler.]
