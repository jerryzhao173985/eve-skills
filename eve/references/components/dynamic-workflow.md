# dynamic-workflow — the opt-in experimental `Workflow` tool

**Experimental, OFF by default.** A one-line re-export of a marker turns on a
`Workflow` tool that lets the *model* author JavaScript to orchestrate **this
agent's own subagents** (sequence, fan-out, map-reduce) as **one durable step**.
It is the successor to the removed "code mode" and **may change or disappear**
(`packages/eve/src/public/definitions/tool.ts:329`,
`docs/guides/dynamic-workflows.md:6`). Pairs with [subagent](./subagent.md) (what
it orchestrates) and [`../foundations/execution-and-durability.md`](../foundations/execution-and-durability.md)
(the durability rules it relies on).

## 1. Slot & import

The slot is a file under `agent/tools/` whose **default export is the marker**.
Conventionally `agent/tools/workflow.ts`; the filename is *conventional, not
load-bearing* — any `agent/tools/<name>.ts` re-exporting the marker enables it,
and the model-facing tool is always named `Workflow`, never derived from the
filename (`packages/eve/src/public/definitions/tool.ts:310-313,329-330`).

```ts title="agent/tools/workflow.ts"
export { ExperimentalWorkflow as default } from "eve/tools";
```

`ExperimentalWorkflow` is exported from `eve/tools`
(`packages/eve/src/public/tools/index.ts:18`). There is **no `name` field and
nothing to construct** — you re-export a frozen sentinel; identity (the
`Workflow` tool) is fixed by the framework, not by you (CLAUDE.md principle 5).

## 2. When to use

A single turn already calls several subagents, and parallel tool calls dispatch
concurrently. Reach for `Workflow` only when you need **programmatic
coordination** the model cannot express as a few one-off calls: the program
decides *how many* children to run from an earlier result, *which* output feeds
*which* call, and *how* to combine them (`docs/guides/dynamic-workflows.md:6-8`).

- **Use it** for runtime-sized fan-out (one child per discovered item),
  map-reduce, or a sequential pipe where step N's input is step N−1's output.
- **Don't use it** when a fixed set of parallel `agent` calls in one model
  response suffices — that needs no opt-in ([subagent](./subagent.md) §4).
- **Don't use it** to do non-orchestration work: it has **no** files, network,
  shell, skills, or connections (`docs/guides/dynamic-workflows.md:52`).
- The agent must actually **have subagents** worth coordinating, or the built-in
  `agent` — otherwise the tool earns nothing (`docs/guides/dynamic-workflows.md:18`).

## 3. Definition contract

The *authored* surface is a single re-export; there is no config object.

| Field | Type | Req | Meaning |
|---|---|---|---|
| default export | `EnableWorkflowToolSentinel` (`{ readonly kind: "eve:enable-workflow-tool" }`) | **yes** | The opt-in marker. Re-export `ExperimentalWorkflow` as `default`; never hand-build the object (`packages/eve/src/public/definitions/tool.ts:315-334`). |
| file slug | `agent/tools/<name>.ts` | path | Presence of the marker default export is the switch; `workflow.ts` is the convention (`tool.ts:310-313`). |

The *runtime* contract is what the **model** authors inside the sandbox (not you):

| Surface | Shape | Meaning |
|---|---|---|
| `tools.<subagentName>(input)` | `(input: { message: string; outputSchema?: object }) => Promise<result>` | Bridges out to dispatch that subagent, exactly like a direct delegation; `outputSchema` requests a structured result (`docs/guides/dynamic-workflows.md:52`). |
| program `return` | any JSON-serializable value | Becomes the `Workflow` tool result the parent turn sees. |

Callable agents are exactly: the built-in `agent` (a copy of itself), declared
subagents, and remote agents — **the whole list**
(`docs/guides/dynamic-workflows.md:50-52`).

## 4. Patterns

**Enable it + a subagent worth orchestrating.** These are the only two files you
author; the orchestration JS is the model's (`docs/guides/dynamic-workflows.md:14-27`):

```ts title="agent/tools/workflow.ts"
export { ExperimentalWorkflow as default } from "eve/tools";
```

```ts title="agent/subagents/analyst/agent.ts"
import { defineAgent } from "eve";

export default defineAgent({
  description: "Analyzes one metric: queries, computes, writes a short finding.",
  model: "anthropic/claude-opus-4.8",
});
```

**Fan-out / map-reduce (model-authored JS, illustrative).** A runtime-decided
list maps through one subagent inside `Promise.all`, then merges
(`docs/guides/dynamic-workflows.md:31-37`):

```js
const metrics = ["revenue", "signups", "churn"];
const findings = await Promise.all(
  metrics.map((metric) => tools.analyst({ message: `Summarize last week's ${metric}.` })),
);
return findings.join("\n\n");
```

**Sequential pipe (model-authored JS, illustrative).** Step output feeds the
next call — the coordination logic that justifies the tool:

```js
const outline = await tools.analyst({ message: "Draft an outline for the WBR." });
return tools.analyst({ message: `Expand this outline into prose:\n${outline}` });
```

## 5. Lifted from the repo

The entire opt-in, verbatim — a CI-tested fixture
(`e2e/fixtures/agent-subagents/agent/tools/workflow.ts:1`):

```ts
export { ExperimentalWorkflow as default } from "eve/tools";
```

How the eval drives it: it asks the model to use `Workflow` once to fan two
echo-marker children through `Promise.all`, then asserts both
`subagent.called` events precede either `subagent.completed` — i.e. the two
children dispatch **concurrently** before either finishes
(`e2e/fixtures/agent-subagents/evals/dynamic-workflow.eval.ts:30-43`):

```ts
t.calledTool("Workflow", { input: isFanOutProgram, times: 1 });
t.event((events) => {
  const calledIndexes = events.flatMap((event, index) =>
    event.type === "subagent.called" && event.data.name === "echo-marker" ? [index] : [],
  );
  const firstCompletedIndex = events.findIndex(
    (event) => event.type === "subagent.completed" && event.data.subagentName === "echo-marker",
  );
  return (
    calledIndexes.length === 2 &&
    firstCompletedIndex >= 0 &&
    calledIndexes.every((index) => index < firstCompletedIndex)
  );
}, "Workflow dispatched exactly two echo-marker children before either completed");
```

## 6. Durability & safety

- **Two distinct runtimes.** The orchestration *glue* runs in a small isolated
  **QuickJS sandbox** — not the agent's process and not the agent's filesystem
  [sandbox](./sandbox.md). It is an **allowlist**: only `tools.<name>` and
  ordinary language built-ins exist; no `process`, no host `globalThis`, no
  `import`/`require`, no env vars (`docs/guides/dynamic-workflows.md:54-58`).
  Each `tools.<name>` call bridges back to the **app runtime**, which dispatches
  the child exactly like a direct delegation.
- **One durable step.** The whole orchestration is a single step. Children
  dispatched together run concurrently; if a run **parks** on a long-running or
  human-gated child, it resumes where it left off after a restart
  (`docs/guides/dynamic-workflows.md:62`). See
  [`../foundations/execution-and-durability.md`](../foundations/execution-and-durability.md).
- **Replay / continuation integrity.** A parked continuation is bound to a
  **per-session signing key** (32 random bytes, regenerated only if absent) so a
  resumed program is the one that parked, not a forged one — the basis for the
  HMAC-signed continuations (`packages/eve/src/harness/workflow-continuation-security.ts:9-26`).
- **Concurrent fan-out is the fixed path (PR #301).** Earlier builds could
  serialize fan-out; the fix dispatches concurrent subagent calls together,
  replays in **deterministic program order**, and resumes across runtime
  isolates (`packages/eve/CHANGELOG.md:12`, commit `a3d8441`). The §5 eval guards
  exactly this.
- **Approval-safe.** A child that needs HITL approval mid-run surfaces its
  request to the user; the workflow picks back up once answered, same as direct
  delegation (`docs/guides/dynamic-workflows.md:63`). The gate lives on the
  *tool*, not on the fact a workflow called it — see [approval](./approval.md).
- **Secrets.** The sandbox cannot read env vars or files, so secrets cannot leak
  *into* the JS; but child `message` payloads still flow to whatever
  tools/connections the subagent inherits — pack `message` accordingly
  ([subagent](./subagent.md) §6).
- **Observable.** Every orchestrated child emits the usual `subagent.called` /
  `subagent.completed` on the parent stream and gets its own child session and
  stream, so cost attribution and dashboards keep working
  (`docs/guides/dynamic-workflows.md:42-48,64`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `export default ExperimentalWorkflow;` (importing the value, then re-exporting) | `export { ExperimentalWorkflow as default } from "eve/tools";` | The marker must be the **default export**; the re-export form is the documented opt-in (`docs/concepts/default-harness.md:94-95`). |
| `defineTool({ name: "Workflow", … })` to "configure" it | re-export the marker; the tool is framework-owned | You don't author the tool or name it — identity is fixed, not path-derived from your file (`tool.ts:329-330`). |
| program does `fetch(url)` / `readFile()` / reads `process.env` | move that work into a **subagent's** own tools/connections; the workflow only calls `tools.<name>` | The sandbox has no files/network/shell/env — those aren't blocked, they're absent (`docs/guides/dynamic-workflows.md:52,56`). Cross-link [`anti-patterns.md#fabricationinvented-api`](../anti-patterns.md#fabricationinvented-api). |
| `tools.someConnection(...)` / `tools.load_skill(...)` inside the JS | call only the agent's **subagents** / built-in `agent` / remote agents | The allowlist is subagents only (`docs/guides/dynamic-workflows.md:50-52`). Cross-link [`anti-patterns.md#toolsruntime-vs-sandbox`](../anti-patterns.md#toolsruntime-vs-sandbox). |
| enabling `Workflow` on an agent with no subagents | declare subagents first, or skip the opt-in | the tool earns nothing without agents to coordinate (`docs/guides/dynamic-workflows.md:18`). |
| treating the QuickJS sandbox as the agent's `/workspace` sandbox | they're separate; workflow JS can't touch `/workspace` | distinct isolation realms (`docs/guides/dynamic-workflows.md:54`). |

## 8. Source references & never invent

- `docs/guides/dynamic-workflows.md` — authoritative guide: enable, allowlist
  (subagents only), QuickJS sandbox, durability/approval/observability, event shapes.
- `docs/concepts/default-harness.md:90-98` — the "opt-in `Workflow` tool" section
  and the re-export.
- `packages/eve/src/public/definitions/tool.ts:303-346` — `ExperimentalWorkflow`
  sentinel, `EnableWorkflowToolSentinel` shape, "experimental" warning, the
  documented re-export.
- `packages/eve/src/public/tools/index.ts:7,18` — `ExperimentalWorkflow` /
  `EnableWorkflowToolSentinel` are exported from `eve/tools`.
- `e2e/fixtures/agent-subagents/agent/tools/workflow.ts:1`,
  `e2e/fixtures/agent-subagents/evals/dynamic-workflow.eval.ts` — the CI-tested
  fixture and its concurrent-fan-out eval.
- `packages/eve/CHANGELOG.md:12` (commit `a3d8441`, PR #301) — concurrent fan-out,
  deterministic replay, cross-isolate resume.

**Never invent:**

- The import subpath is `eve/tools`; the export is `ExperimentalWorkflow`,
  re-exported `as default`. No other form enables it.
- The model-facing tool is always named **`Workflow`** — not derived from your
  filename (`tool.ts:329-330`).
- The sandbox callable surface is **only** this agent's subagents (built-in
  `agent`, declared, remote). No files, network, shell, skills, connections,
  `process`, `import`/`require` (`docs/guides/dynamic-workflows.md:52,56`).
- Per-subagent call input is exactly `{ message, outputSchema? }` — same lowered
  shape as direct delegation ([subagent](./subagent.md) §3). Do not add fields.
- It is **experimental**: do not promise API stability.
