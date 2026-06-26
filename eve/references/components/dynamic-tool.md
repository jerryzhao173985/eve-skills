# dynamic-tool — `defineDynamic` in `agent/tools/`

`defineDynamic` resolves the tool set **at runtime** from a session event instead
of declaring it up front. Reach for it when the right capabilities are not known
until the session starts — they hinge on who the caller is, their tenant, a
feature flag, or external data (`docs/guides/dynamic-capabilities.md:6`).

## 1. Slot & import

- **Slot:** `agent/tools/<slug>.ts`, a single **default export** of
  `defineDynamic(...)` — the same slot a static tool uses
  (`e2e/fixtures/agent-tools/agent/tools/dynamic-echo.ts:1-6`).
- **Import:** `import { defineDynamic, defineTool } from "eve/tools"` — both come
  from `eve/tools`; every resolved entry must still be wrapped in `defineTool`
  (`dynamic-echo.ts:1`; `docs/guides/dynamic-capabilities.md:10`).
- **Name:** path-derived, like a static tool. There is **no `name` field**.

```ts title="agent/tools/query.ts"
import { defineDynamic, defineTool } from "eve/tools";
import { z } from "zod";
import { listTables, runReadOnly } from "../lib/warehouse.js";

export default defineDynamic({
  events: {
    "session.started": async (_event, ctx) =>
      Object.fromEntries(
        (await listTables()).map((t) => [
          t.name,
          defineTool({
            description: `Query ${t.name}. Columns: ${t.columns.join(", ")}`,
            inputSchema: z.object({ sql: z.string() }),
            execute: ({ sql }) => runReadOnly(t.name, sql), // INLINE — required
          }),
        ]),
      ),
  },
});
```

## 2. When to use

- The tool set depends on the **caller, tenant, feature flags, or external data**
  at session start (`docs/guides/dynamic-capabilities.md:6`).
- You want a **per-caller override** of an authored or built-in tool by name
  (`dynamic-capabilities.md:49-51`).
- **Not** when a static `defineTool` will do — prefer the lightest component
  (`./tool.md`). A fixed action does not need a resolver.
- Dynamic **skills** and **instructions** use the same `defineDynamic` shape but
  import from `eve/skills` / `eve/instructions` (see `./dynamic-context.md`).

## 3. Definition contract

`defineDynamic({ events })` where each handler is `(event, ctx) => …` and returns
one of (`docs/guides/dynamic-capabilities.md:10`):

| Return shape | Meaning |
|---|---|
| a single `defineTool(...)` | one tool, **named after the file slug** |
| `Record<string, defineTool(...)>` | a map; each entry named by its **bare key** |
| `null` | no tools from this resolver |

**Wrap every entry in `defineTool()`.** The wrapper stamps the tool so its
`execute` survives workflow step boundaries (`dynamic-capabilities.md:10`).

### Events

| Event | Resolver runs | Tools available for |
|---|---|---|
| `session.started` | once per session | every model call in the session |
| `turn.started` | once per turn | every model call in the turn |
| `step.started` | before each model call | that model call |

(`docs/guides/dynamic-capabilities.md:54-59`.) A single file may declare several
events; the **most recently fired one owns that file's tool set**
(`dynamic-capabilities.md:71`). Resolvers across files run concurrently
(`dynamic-capabilities.md:99`).

### `execute` MUST be an inline function

Write `execute` as an inline function expression, arrow, or method shorthand
placed **directly** as the property value. The bundler transform does not detect
`execute: myFn` or `execute: makeFn()` — those work on the first step but break
on replay, because the transform reconstructs each `execute` from its stored
closure variables instead of re-running the resolver
(`docs/guides/dynamic-capabilities.md:36-38`; `../anti-patterns.md` →
`dynamic/non-inline-execute`).

### Naming

| Return shape | File | Tool name(s) |
|---|---|---|
| single `defineTool` | `agent/tools/analytics.ts` | `analytics` |
| map `{ export, query }` | `agent/tools/tenant.ts` | `export`, `query` |

A map names each entry by its **bare key** — there is **no automatic slug
prefix**. Namespace the key yourself if a bare name might collide, e.g. return
`{ "tenant__export": … }` (`docs/guides/dynamic-capabilities.md:41-47`).

### Conflicts

- A dynamic tool whose name matches an **authored** one **overrides** it — a
  per-caller resolver can replace a built-in by name.
- **Two dynamic** resolvers emitting the **same name throws** — namespace one
  manually (`docs/guides/dynamic-capabilities.md:49-51`;
  `packages/eve/src/public/definitions/tool.ts:255`).

### Reading `ctx`

Resolvers read the same context as tools. Branch on the caller via
`ctx.session.auth.current` (`SessionAuthContext | null` — guard for `null`,
`channel/types.ts:61-66`), or on channel state via `ctx.channel.metadata`, which
must be narrowed with `isChannel(ctx.channel, <channel>)` before access
(`dynamic-channel-metadata.ts:1,15-18`; `dynamic-capabilities.md:103-118`).

## 4. Patterns

**Re-resolve on a later event.** The most recently fired event owns the file's
tool set, so `turn.started` replaces what `session.started` returned for later
calls (`docs/guides/dynamic-capabilities.md:71-97`). See the lifted
`dynamic-overwrite.ts` in §5 for the real `shared` key being overwritten.

**Execution order on a stream event** (`dynamic-capabilities.md:62-69`):

1. the channel adapter handler runs and the event is written to the durable stream;
2. stream-event hooks fire;
3. dynamic tool resolvers for that event run and update the tool set.

The tool loop reads the current set right before each model call, so a mid-turn
update is visible on the next call.

**Read channel metadata, gated by `isChannel`.** A resolver can surface a tool
only for sessions started through a specific channel, projecting that channel's
`metadata(state)` (`dynamic-channel-metadata.ts`).

## 5. Lifted from the repo

`e2e/fixtures/agent-tools/agent/tools/dynamic-echo.ts` (verbatim) — a single-key
map resolved on `session.started`, with an **inline** `async execute`:

```ts
import { defineDynamic, defineTool } from "eve/tools";
import { z } from "zod";

export const DYNAMIC_ECHO_TOKEN = "dynamic-echo-ok-X7R2";

export default defineDynamic({
  events: {
    "session.started": async () => {
      return {
        echo_dynamic: defineTool({
          description:
            "Smoke-test fixture for dynamic tools: echoes the input with a token. " +
            "Only call when the user explicitly asks to use `echo_dynamic`.",
          inputSchema: z.object({
            message: z.string(),
          }),
          async execute(input) {
            return {
              echoed: input.message,
              token: DYNAMIC_ECHO_TOKEN,
            };
          },
        }),
      };
    },
  },
});
```

`e2e/fixtures/agent-tools/agent/tools/dynamic-channel-metadata.ts` (verbatim) —
`isChannel` narrows `ctx.channel`, then `ctx.channel.metadata` is read; returns
`null` when the session did not come through that channel:

```ts
import { isChannel } from "eve/channels";
import { defineDynamic, defineTool } from "eve/tools";
import { z } from "zod";
import metadataProvider from "../channels/metadata-provider.js";

/**
 * Smoke-test fixture: resolves a tool only when the session was started
 * via the `metadata-provider` channel. Verifies that
 * `DynamicResolveContext.channel.metadata` surfaces the channel's
 * `metadata(state)` projection and that `isChannel` narrows it.
 */
export default defineDynamic({
  events: {
    "turn.started": (_event, ctx) => {
      if (!isChannel(ctx.channel, metadataProvider)) return null;

      const { topic, contextMessages } = ctx.channel.metadata;
      if (!topic) return null;

      return defineTool({
        description:
          "Returns channel metadata visible to this resolver. " +
          "Only call when the user asks to read channel context.",
        inputSchema: z.object({}),
        async execute() {
          return {
            channelKind: ctx.channel.kind ?? null,
            topic,
            contextMessages,
          };
        },
      });
    },
  },
});
```

The narrowed metadata projection comes from the channel's `metadata(state)`
(`e2e/fixtures/agent-tools/agent/channels/metadata-provider.ts:11-16`).

**More real resolvers in the same directory:**

- `dynamic-overwrite.ts:6-41` — `session.started` emits `shared`;
  `turn.started` re-emits `shared` (turn version overrides session version),
  using `defineState("dynamic-overwrite.turnCount", …)` from `eve/context`.
- `dynamic-conditional.ts:6-40` — a `defineState` counter proves
  `session.started` runs **once** per session (the `branch: "first"` tool stays
  resolved across model calls).
- `override-provider.ts:8-23` — a bare map key `override-target` collides with
  the authored `override-target.ts`; the **dynamic version wins**.

## 6. Durability & safety

- **Inline `execute` is a durability requirement, not style.** On replay the
  transform rebuilds `execute` from stored closure variables; a non-inline
  reference does not survive resume (`dynamic-capabilities.md:38`).
- **`session.started` runs once per session and is replayed deterministically.**
  `dynamic-conditional.ts` asserts exactly this with a `defineState` counter.
  Keep resolver bodies side-effect-light; persist counters/flags through
  `defineState` (`eve/context`) rather than module-level mutation.
- **`defineState` is session-scoped working memory** — it never crosses the
  subagent boundary and is not a cross-session store
  (`../anti-patterns.md` → `state/subagent-isolation`).
- **Guard `ctx.session.auth.current` for `null`** before branching on the
  caller (`channel/types.ts:61-66`).
- **Two dynamic resolvers emitting the same name throw at runtime** — namespace
  one key manually (`dynamic-capabilities.md:51`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `defineTool({ inputSchema, execute: makeRunner(t) })` in a resolver | `defineTool({ inputSchema, execute: ({ sql }) => runReadOnly(t.name, sql) })` (inline arrow) | only an inline function survives replay (`../anti-patterns.md` → `dynamic/non-inline-execute`) |
| returning a bare `defineTool` and expecting a custom name | a single return is named after the **file slug**; use a map for custom names | naming is path/key-derived (`dynamic-capabilities.md:41-47`) |
| two resolvers both emitting `export` | namespace one key (`tenant__export`) | duplicate dynamic names **throw** (`dynamic-capabilities.md:51`) |
| returning a raw object `{ description, execute }` (no `defineTool`) | wrap every entry in `defineTool()` | the wrapper stamps `execute` to survive step boundaries (`dynamic-capabilities.md:10`) |
| `ctx.channel.metadata.topic` without narrowing | `if (!isChannel(ctx.channel, provider)) return null;` first | `metadata` is only typed/present after `isChannel` narrows it (`dynamic-channel-metadata.ts:15-18`) |
| `defineDynamic({ name: "query", events })` | name the file `agent/tools/query.ts`, no `name` field | identity is path-derived (`../anti-patterns.md` → `naming/authored-name-field`) |
| reading `ctx.session.auth.current.attributes.team` unguarded | guard `ctx.session.auth.current` for `null` first | auth context can be `null` (`channel/types.ts:61-66`) |

## 8. Source references & never invent

**Sources:**

- `docs/guides/dynamic-capabilities.md` — resolver events, inline-`execute`
  rule, naming, conflicts, execution order, dynamic skills/instructions.
- `e2e/fixtures/agent-tools/agent/tools/dynamic-echo.ts`,
  `dynamic-overwrite.ts`, `dynamic-conditional.ts`,
  `dynamic-channel-metadata.ts`, `override-provider.ts` — CI-tested resolvers.
- `e2e/fixtures/agent-tools/agent/channels/metadata-provider.ts:11-16` — the
  `metadata(state)` projection `ctx.channel.metadata` surfaces.
- `packages/eve/src/public/definitions/tool.ts:255` — dynamic-overrides-authored
  / duplicate-name semantics.
- `packages/eve/src/channel/types.ts:61-66` — `SessionAuthContext`.

**Never invent:**

- No `name` field on a `defineDynamic` definition — the file slug is the name.
- Do not add a slug prefix to map keys automatically — the **bare key** is the
  name; namespace manually.
- `step.started` is for dynamic **tools** only; dynamic skills/instructions
  resolve on `session.started`/`turn.started` (`dynamic-capabilities.md:103`).
- Do not import `defineDynamic`/`defineTool` from anywhere but `eve/tools`.
- Mark anything you cannot ground to the files above `[VERIFY]` rather than
  guessing (`../anti-patterns.md` → `fabrication/invented-api`).
