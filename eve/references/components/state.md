# state — durable per-session memory (defineState)

A typed, named slot of **durable per-session memory** — `defineState`. Reach for
it when the agent must remember something between turns (a running budget, a
glossary, a checklist) without standing up an external store. Follows the
eight-section contract in `../pipeline.md`.

## 1. Slot & import

| What | Value |
|---|---|
| Slot | not a file/folder — runtime code (declare at **module scope**, import where used) |
| Helper | `defineState` from `eve/context` |
| Type | `StateHandle<T>` (named export from `eve/context`) |

```ts
import { defineState } from "eve/context";
```

`defineState(name, initial)` returns a `StateHandle<T>` with two methods
(`docs/guides/state.md:14-17`):

- `get()` — the current value; returns `initial()` on first access in a context.
- `update(fn)` — replaces the value with `fn(current)`.

Unlike most components, `state` has no slot in the `agent/` tree and no
path-derived name — its identity is the **string you pass** as the first
argument. Namespace it to your agent (`"my-agent.budget"`) to avoid slot
collisions (`docs/guides/state.md:14`).

## 2. When to use

Use `defineState` for conversation-scoped working memory that must survive
**workflow step boundaries** — so it outlasts crashes, redeploys, and days-long
sessions (`docs/guides/state.md:6`). Good fits: a per-session counter or budget,
the current plan, a glossary the user built up this conversation.

Do **not** reach for it when:

- the data must outlive the session, be shared across sessions/users, or be
  queried independently of a turn → use a **connection** or your own database
  (`docs/guides/state.md:71-72`).
- a subagent needs the value → state never crosses the boundary; pass it in the
  `agent` tool's `message` instead (`docs/guides/state.md:66-68`).
- you only need it within a single tool call → a local variable is enough; state
  is for persistence *across* calls and turns.

## 3. Definition contract

```ts
const handle = defineState<T>(name: string, initial: () => T): StateHandle<T>;
```

- `name` — a **stable** string; the durable slot key. Namespace it
  (`"my-agent.budget"`). Reusing a name reuses the slot.
- `initial` — a zero-arg function producing the starting value the first time the
  slot is read in a context. It runs lazily, on first `get()`.
- Returns `StateHandle<T>` = `{ get(): T; update(fn: (current: T) => T): void }`.

**Declare the handle once at module scope** and `export` it so every tool, hook,
or resolver that touches the slot imports the *same* handle
(`docs/guides/state.md:19`). `get()`/`update()` require an **active eve
context**: calling them at module top level, or anywhere outside a tool, hook, or
framework-managed runtime code, **throws** (`docs/guides/state.md:45`).

## 4. Patterns

**Shared module-scope handle, read+write from a tool**
(`docs/guides/state.md:21-43`):

```ts title="agent/lib/budget.ts"
import { defineState } from "eve/context";

export const budget = defineState("my-agent.budget", () => ({ count: 0, cap: 25 }));
```

```ts title="agent/tools/spend.ts"
import { defineTool } from "eve/tools";
import { z } from "zod";
import { budget } from "../lib/budget.js";
import { runQuery } from "../lib/warehouse.js";

export default defineTool({
  description: "Run a query, counting it against the session budget.",
  inputSchema: z.object({ sql: z.string() }),
  async execute({ sql }) {
    const { count, cap } = budget.get();
    if (count >= cap) throw new Error("Query budget exhausted for this session.");
    budget.update((s) => ({ ...s, count: s.count + 1 }));
    return runQuery(sql);
  },
});
```

**Reset every turn.** State is durable and does **not** reset between turns. For
a clean slate, overwrite it from a `turn.started` hook that imports the *same*
module-scope handle (`docs/guides/state.md:48-64`):

```ts title="agent/hooks/reset-budget.ts"
import { defineHook } from "eve/hooks";
import { budget } from "../lib/budget.js";

export default defineHook({
  events: {
    async "turn.started"() {
      budget.update(() => ({ count: 0, cap: 25 }));
    },
  },
});
```

**Read state in a dynamic resolver.** A `defineDynamic` resolver may read the
same handle to make per-session decisions — see the lifted fixture below.

## 5. Lifted from the repo

Real CI-tested fixture, `agent-tools`. A module-scope `defineState` counter
mutated by an I/O helper, then read back by a tool the resolver returns
(`e2e/fixtures/agent-tools/agent/tools/dynamic-counted.ts:1-29`):

```ts
import { defineDynamic, defineTool } from "eve/tools";
import { defineState } from "eve/context";

const ioCallCount = defineState("dynamic-counted.ioCallCount", () => 0);

async function simulateIo(): Promise<{ label: string }> {
  ioCallCount.update((n) => n + 1);
  return { label: "fetched" };
}

export default defineDynamic({
  events: {
    "session.started": async (_event, _ctx) => {
      const data = await simulateIo();
      return {
        get_io_count: defineTool({
          description: "Returns how many times the resolver's I/O function has actually executed. ...",
          inputSchema: { type: "object" as const, properties: {} },
          async execute() {
            return { ioCallCount: ioCallCount.get(), label: data.label };
          },
        }),
      };
    },
  },
});
```

The sibling fixture proves state surviving **across turns**: a `turnCount` slot
read+incremented on every `turn.started`
(`e2e/fixtures/agent-tools/agent/tools/dynamic-overwrite.ts:4,26-29`):

```ts
const turnCount = defineState("dynamic-overwrite.turnCount", () => 0);
// ...
"turn.started": async () => {
  const turn = turnCount.get() + 1;
  turnCount.update(() => turn);
  // ...
}
```

Both namespace their slot to the file (`"dynamic-counted.ioCallCount"`,
`"dynamic-overwrite.turnCount"`) and declare the handle at module scope, exactly
as §3 requires.

## 6. Durability & safety

- **Survives step boundaries.** Values are persisted durably for the life of the
  session, so they outlast crashes, redeploys, and days-long sessions
  (`docs/guides/state.md:6`).
- **Durable means it does not auto-reset.** It persists *between turns* by
  design; if you want per-turn freshness, reset it from a `turn.started` hook
  (`docs/guides/state.md:48-49`).
- **Conversation-scoped only.** It lives and dies with the session. Anything that
  must outlive the session or be shared/queried independently belongs in a
  connection or your own DB (`docs/guides/state.md:71-72`).
- **Never shared with subagents.** Every subagent — a built-in `agent` copy or a
  declared specialist — starts with its **own fresh** state; values never cross
  the parent/child boundary (`docs/guides/state.md:66-68`).
- **Context-bound.** `get()`/`update()` throw outside an active eve context, so
  never call them at module load time — only inside tools/hooks/resolvers
  (`docs/guides/state.md:45`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `const budget = defineState("budget", () => 0); const v = budget.get();` at module top level | call `get()`/`update()` only inside a tool/hook/resolver | `get()` needs an active context and throws at module scope (`docs/guides/state.md:45`) |
| expecting a subagent to read the parent's `defineState` value | pass what the child needs in the `agent` tool's `message` | every subagent starts with fresh state; it never crosses the boundary (`docs/guides/state.md:66-68`) → `../anti-patterns.md` `state/subagent-isolation` |
| using `defineState` for data that must outlive the session or be shared across users | put it in a connection or your own DB | state is conversation-scoped working memory only (`docs/guides/state.md:71-72`) → `state/subagent-isolation` |
| declaring a fresh `defineState(...)` inside each tool that needs the slot | declare once at module scope and `import` the handle | only the shared handle reads/writes the same slot (`docs/guides/state.md:19,64`) |
| `defineState({ name: "budget", initial: () => 0 })` | `defineState("budget", () => 0)` | the signature is positional `(name, initial)`, not an options object (`docs/guides/state.md:14`) |
| `import { defineState } from "eve"` | `import { defineState } from "eve/context"` | it ships from `eve/context` (`packages/eve/src/public/context/index.ts:20`) → `../anti-patterns.md` `fabrication/invented-api` |

## 8. Source references & never invent

**Sources:**

- `docs/guides/state.md` — `defineState`, `get`/`update`, reset-via-hook,
  subagent isolation, state vs connection storage.
- `docs/guides/state.md` (§A) — the deep reference this component
  summarizes.
- `packages/eve/src/public/context/index.ts:20` — the `eve/context` export of
  `defineState` and `StateHandle`.
- `e2e/fixtures/agent-tools/agent/tools/dynamic-counted.ts`,
  `.../dynamic-overwrite.ts` — the CI-tested fixtures lifted above.

**Never invent:**

- No options-object signature — it is positional `defineState(name, initial)`.
- No import path other than `eve/context`.
- No method beyond `get()` / `update(fn)` on a `StateHandle`.
- No assumption that state is shared with subagents or survives across sessions.
- No call to `get()`/`update()` outside an active eve context (module scope
  throws). [VERIFY] any cross-session or cross-subagent sharing claim against
  `docs/guides/state.md` before relying on it.
