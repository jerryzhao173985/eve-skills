# subagent — delegate to a child agent

Three kinds of delegation, all lowered to the **same** model-visible tool shape
`{ message, outputSchema? }`: the built-in `agent` tool (a copy of the agent
itself), declared subagents (specialists with their own directory), and remote
agents (another deployment). Identity is always path-derived — there is **never**
a `name` field (CLAUDE.md principle 5).

## 1. Slot & import

A **declared** subagent is a directory `agent/subagents/<id>/` whose `agent.ts`
re-exports `defineAgent` from `eve` (the same helper as the root). Location under
`subagents/` is the **only** marker (`docs/subagents.mdx:27`).

```ts title="agent/subagents/researcher/agent.ts"
import { defineAgent } from "eve";

export default defineAgent({
  description: "Investigate ambiguous questions before the parent agent responds.",
  model: "anthropic/claude-opus-4.8",
});
```

A **remote** subagent is a single file directly under `agent/subagents/`, using
`defineRemoteAgent` from `eve` with auth helpers from `eve/agents/auth`
(`docs/guides/remote-agents.md:10-12`).

The **built-in `agent` tool** needs no file — every agent ships it by default
(`docs/subagents.mdx:8-10`). Author `agent/tools/workflow.ts` to additionally
enable the experimental `Workflow` orchestration tool (§4), or
`agent/tools/agent.ts` to *replace* the built-in (`docs/subagents.mdx:23`).

## 2. When to use

Split out a subagent when the child needs a **different prompt/role**, a
**narrower tool surface**, or its **own runtime context**
(`docs/subagents.mdx:95-97`). Don't reach for one when a
[skill](./skill.md) would do — if the agent keeps its identity and just needs an
optional procedure, a skill is the lighter choice (`docs/subagents.mdx:97`).

- Use the **built-in `agent`** to fan a fixed set of independent subtasks across
  copies of the *same* agent (shared sandbox + tools).
- Use a **declared subagent** for a specialist with its own instructions, tools,
  and sandbox.
- Use a **remote agent** when the specialist is a separately deployed, separately
  owned eve app behind a URL (`docs/guides/remote-agents.md:6`).
- A subagent is **not** a security boundary — see §6.

## 3. Definition contract

**Built-in `agent`** — frozen input schema; you author nothing
(`docs/subagents.mdx:12-17`):

```ts
{
  message: string;       // everything the child needs; it never sees parent history
  outputSchema?: object; // when set, the child runs in task mode (structured result)
}
```

The copy **shares the parent's sandbox and tools**, inherits auth and
connections, but starts with **fresh conversation history and fresh state**. Its
file writes are immediately visible to the parent (`docs/subagents.mdx:19`).

**Declared subagent** — `description` is **required** (the parent reads it to
decide whether to delegate; the compiler rejects a subagent that omits it)
(`docs/subagents.mdx:38`). Optional sibling slots, each falling back to a
**framework default — not the root's version** (`docs/subagents.mdx:43-50,56`):

```text
agent/subagents/researcher/
├── agent.ts            # required (must export a description)
├── instructions.md     # or instructions.ts, optional
├── tools/              # optional, its own tools
├── connections/        # optional, its own connections
├── skills/             # optional, its own skills
├── sandbox/            # optional, its own sandbox + workspace seed
├── hooks/              # optional, fire only in the subagent scope
└── subagents/          # optional, nested subagents
```

`channels/` and `schedules/` are **not** allowed inside a subagent — both are
root-only (`docs/subagents.mdx:52,67-68`).

**Remote agent** — `url` and `description` required; optional `auth`, `headers`,
`path` (default `/eve/v1/session`), `outputSchema`
(`docs/guides/remote-agents.md:21-30`):

```ts title="agent/subagents/weather.ts"
import { defineRemoteAgent } from "eve";
import { vercelOidc } from "eve/agents/auth";

export default defineRemoteAgent({
  url: "https://weather-agent.example.com",
  description: "Answers weather, temperature, forecast, wind, rain, and snow questions.",
  auth: vercelOidc(), // or bearer(token) / basic({ username, password })
});
```

## 4. Patterns

- **Fan out concurrently.** Emit **multiple `agent` calls in one model response**;
  eve batches and runs them concurrently, returning every result before the
  parent continues. Give children non-overlapping write scopes since they share
  the sandbox (`docs/subagents.mdx:19`).
- **Task mode (structured one-shot).** Set `outputSchema` on the call (or, for a
  remote, in the definition) — the child runs to one structured result that
  becomes the tool result instead of an open conversation
  (`docs/subagents.mdx:78`).
- **Pack `message` fully.** The child never sees parent history; all context must
  be in `message`. Don't put sensitive data there unless the child's inherited
  tools/connections/sandbox/telemetry path are appropriate
  (`docs/subagents.mdx:21`).
- **Follow a child's progress.** The parent stream carries only `subagent.called`
  and `subagent.completed`. Read `subagent.called.data.childSessionId` and
  subscribe at `GET /eve/v1/session/:childSessionId/stream`
  (`docs/subagents.mdx:93`).
- **Programmatic orchestration (opt-in).** The experimental `Workflow` tool lets
  the model author JavaScript that coordinates *this agent's own* subagents
  (sequence, fan-out, map-reduce) as one durable step — no files, network, shell,
  skills, or connections (`docs/guides/dynamic-workflows.md:50-52`). Enable it by
  re-exporting the marker (see §5); the model-facing tool is still named
  `Workflow` (`docs/guides/dynamic-workflows.md:12`).
- **Share procedures** by copying markdown under each `skills/` or via a `lib/`
  import — there is no inheritance (`docs/subagents.mdx:70`).

## 5. Lifted from the repo

A declared **leaf subagent** — the `description` is the model-visible delegation
hint; `defineAgent` from `eve`, no `name`
(`e2e/fixtures/agent-subagents/agent/subagents/echo-marker/agent.ts:12-17`):

```ts
export default defineAgent({
  description:
    "Smoke-test echo subagent. Call this whenever the user mentions the phrase 'echo marker subagent'. Pass any short text as the input; the subagent replies with a fixed marker token.",
  model: "openai/gpt-5.5",
  reasoning: "high",
});
```

A subagent with its **own tool**, gated by approval — proof the child carries an
independent tool surface, and that the gate lives on the tool, not on who
delegates (`e2e/fixtures/agent-subagents-hitl/agent/subagents/stock-price/tools/get_stock_price.ts:13-19`):

```ts
export default defineTool({
  description: "Get the current stock price for a ticker symbol.",
  inputSchema: z.object({ ticker: z.string().describe("Stock ticker symbol") }),
  approval: () => "user-approval",
  async execute(input) { /* … */ },
});
```

The **opt-in for the `Workflow` tool** — a one-line re-export is the entire
authoring surface (`e2e/fixtures/agent-subagents/agent/tools/workflow.ts:1`):

```ts
export { ExperimentalWorkflow as default } from "eve/tools";
```

## 6. Durability & safety

- **Isolation boundary.** A declared subagent inherits **nothing** from the
  root's authored slots — discovery treats its directory as its own agent root;
  an absent slot falls back to the **framework default, not the root's version**
  (`docs/subagents.mdx:54-56`).

  | Slot         | Built-in `agent` tool         | Declared subagent                      |
  | ------------ | ----------------------------- | -------------------------------------- |
  | Instructions | Inherited (copy of the agent) | Own `instructions.{md,ts}`, optional   |
  | Tools        | Inherited                     | Own `tools/`                           |
  | Connections  | Inherited                     | Own `connections/`                     |
  | Skills       | Inherited                     | Own `skills/`                          |
  | Sandbox      | **Shared with parent**        | Own `sandbox/`, else framework default |
  | Hooks        | Inherited                     | Own `hooks/`                           |
  | State        | Fresh                         | Fresh                                  |
  | Channels     | Root-only                     | Root-only                              |
  | Schedules    | Root-only                     | Root-only                              |

  (`docs/subagents.mdx:58-68`)
- **`defineState` never crosses** — every child (even a built-in `agent` copy)
  starts with fresh durable state (`docs/subagents.mdx:74`).
- **Each child is its own durable session/stream.** The parent **parks** after
  dispatch and resumes on the child result; a remote call parks until the remote
  posts a terminal callback (`docs/guides/remote-agents.md:50-58`).
- **Delegation is not an approval boundary.** Put sensitive tools behind
  `approval`, connection approval, or route/session authorization wherever they
  can be called — never rely on *who* delegates (`docs/subagents.mdx:91`). See
  [approval](./approval.md).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `defineAgent({ name: "researcher", description, model })` | drop `name`; the dir `agent/subagents/researcher/` *is* the id | identity is path-derived; an authored `name` is rejected (`docs/subagents.mdx:8`, CLAUDE.md principle 5) |
| `agent/subagents/researcher/agent.ts` → `defineAgent({ model })` | add `description` | the compiler rejects a subagent with no `description` (`docs/subagents.mdx:38`) |
| `agent/subagents/notifier/channels/slack.ts` or `…/schedules/x.ts` | put channels/schedules at the **root** only | both are root-only; rejected inside a subagent (`docs/subagents.mdx:52,67-68`) |
| expecting a subagent to see the root's `tools/`/`instructions` | give it its **own** slots; copy what it needs | absent slot → framework default, not root's version (`docs/subagents.mdx:56`) |
| reading the parent's `defineState` from a child | pass it in the `agent` tool's `message` | state never crosses the boundary (`docs/subagents.mdx:74`) |
| a subagent dir `researcher` **and** a tool `researcher` | keep subagent dir names distinct from tool names | same runtime namespace → the build is rejected (`docs/subagents.mdx:89`) |
| gating a tool by "only the parent calls it" | put `approval`/auth on the tool itself | delegation is not an approval boundary (`docs/subagents.mdx:91`) |

Cross-links:
[`anti-patterns.md` → `subagent/root-only-slot`](../anti-patterns.md#subagentroot-only-slot),
[`state/subagent-isolation`](../anti-patterns.md#statesubagent-isolation),
[`naming/authored-name-field`](../anti-patterns.md#namingauthored-name-field).

## 8. Source references & never invent

- `docs/subagents.mdx` — built-in `agent`, declared subagents, isolation table,
  tool naming, collision rule.
- `docs/guides/remote-agents.md` — `defineRemoteAgent`, outbound auth, durable
  callbacks, `subagent.called.data.remote.url`.
- `docs/guides/dynamic-workflows.md` — the experimental `Workflow` tool and its
  allowlist (subagents only).
- `packages/eve/src/public/definitions/tool.ts:303-346` — `ExperimentalWorkflow`
  opt-in sentinel (`agent/tools/workflow.ts`).
- `e2e/fixtures/agent-subagents/agent/subagents/echo-marker/agent.ts`,
  `e2e/fixtures/agent-subagents-hitl/agent/subagents/stock-price/{agent.ts,tools/get_stock_price.ts}`,
  `e2e/fixtures/agent-subagents/agent/tools/workflow.ts` — the lifted fixtures.

**Never invent:**

- No `name` field on `defineAgent` / `defineRemoteAgent` — identity is the path.
- The lowered tool input is exactly `{ message, outputSchema? }`; `message`
  required, `outputSchema` optional — do not add fields
  (`docs/subagents.mdx:82-87`).
- Do not author `channels/` or `schedules/` under `agent/subagents/<id>/`
  (`docs/subagents.mdx:52,67-68`).
- A declared subagent does **not** inherit the root's tools/instructions/sandbox
  — only the built-in `agent` copy shares them (`docs/subagents.mdx:72`).
- The `Workflow` tool only orchestrates this agent's own subagents — it has no
  file/network/shell/skill/connection access
  (`docs/guides/dynamic-workflows.md:52,56`).
