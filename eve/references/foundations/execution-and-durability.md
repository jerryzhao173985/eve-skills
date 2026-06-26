# Execution & durability: what every eve author must understand

You never write the loop. eve runs each turn as a durable workflow, checkpoints it
at every step, and resumes it across crashes, timeouts, redeploys, and multi-day
waits. That guarantee is free — but it imposes one rule on the code you write:
**a step can re-run, so your side effects must survive being run twice.** This file
is the mental model behind that rule and the handful of authoring patterns it forces.

Everything here is grounded in `docs/concepts/execution-model-and-durability.md`,
`docs/concepts/sessions-runs-and-streaming.md`, `docs/concepts/default-harness.md`,
and the runtime source (`packages/eve/src/execution/*`, `packages/eve/src/harness/*`).

---

## 1. The session / turn / step model

Work nests in three durable levels
(`docs/concepts/execution-model-and-durability.md:9-16`):

- **session** — the whole durable conversation or task. Long-lived; can span days or
  weeks over many requests without losing history or state.
- **turn** — one user message and all the work it triggers (model calls, tool calls,
  reasoning) until the agent produces its response.
- **step** — a durable checkpoint inside a turn: **exactly one model call plus the
  tool calls that model call makes.**

These map onto three cooperating workflow functions in the runtime, but you author
none of them:

| Level | Runtime function | Source |
| --- | --- | --- |
| session | `workflowEntry` (long-lived driver, one run per session) | `execution/workflow-entry.ts:77` |
| turn | `turnWorkflow` (short-lived child, one runtime turn) | `execution/turn-workflow.ts:33` |
| step | `turnStep` (`"use step"`, the atomic durable unit) | `execution/workflow-steps.ts:104` |

The model-call / tool-call cycle happens inside one managed step
(`createToolLoopHarness`, `harness/tool-loop.ts:346`), pinned to **one model call per
step** via `stopWhen: isStepCount(1)` (`tool-loop.ts:701`). The harness owns the loop,
not the AI SDK — which is *why* each model call becomes its own durable checkpoint.

**What this means for your code.** Your tool's `execute`, your channel `deliver`, your
hooks, and `defineDynamic` resolvers all run *inside* a step. They feel synchronous
(`docs/concepts/execution-model-and-durability.md:16`), but the session under them is
durable. You never call `start()` / `resumeHook()` — those are eve internals that
channels, tools, and hooks must never touch (`execution-model-and-durability.md:47`).
The only session-facing surfaces you get are `ctx.session` (id, turn, auth, parent
lineage) and `defineState` (durable per-session memory).

---

## 2. Writing durable-safe code (the idempotency rule)

This is the single most important durability rule for authors.

> Completed steps never re-run; eve replays the recorded result. **A step interrupted
> mid-execution re-runs.** Make non-idempotent side effects like charges or emails
> idempotent, or gate them with approval.
> (`docs/concepts/execution-model-and-durability.md:42-43`)

A step's recorded result is the persistence boundary — there is no separate database;
the durable session lives inside the workflow's recorded step output
(`durable-session-store.ts:1-17`, report 06 §"Step results are the persistence
boundary"). So:

- A step that **completed** is replayed from its recorded result. Its `execute` body
  does **not** run again — but it also does not get a chance to "undo" anything.
- A step that was **interrupted mid-flight** (crash, timeout, redeploy between the side
  effect and the checkpoint) **re-executes from the top.** Any side effect your tool
  performed before the interruption happens a second time.

Because a tool call runs inside the model step (`node-step.ts:241-255`,
report 09 §"Tool exposure"), this applies to **every authored tool that mutates the
outside world**: payment charges, outbound email/SMS, row deletes, ticket creation,
fund transfers, webhooks with effects.

### Make the effect idempotent

Derive a stable idempotency key from turn-stable inputs and let the downstream system
deduplicate. Re-running the step then produces the same outcome, not a second charge.

```ts
// BAD — re-running this step after an interrupt charges the customer twice.
import { defineTool } from "eve/tools";
import { z } from "zod";

export default defineTool({
  description: "Charge the customer for an order.",
  inputSchema: z.object({ customerId: z.string(), amountCents: z.number().int() }),
  async execute({ customerId, amountCents }) {
    // No idempotency: a mid-flight re-run issues a second charge.
    const charge = await billing.charge({ customerId, amountCents });
    return { chargeId: charge.id };
  },
});
```

```ts
// GOOD — a stable idempotency key makes re-execution a no-op at the provider.
import { defineTool } from "eve/tools";
import { z } from "zod";

export default defineTool({
  description: "Charge the customer for an order.",
  inputSchema: z.object({
    orderId: z.string(),       // stable across re-runs of this turn
    customerId: z.string(),
    amountCents: z.number().int(),
  }),
  async execute({ orderId, customerId, amountCents }) {
    // Same key on replay => the billing API returns the original charge,
    // never a duplicate. Most payment/email APIs accept such a key.
    const charge = await billing.charge(
      { customerId, amountCents },
      { idempotencyKey: `charge:${orderId}` },
    );
    return { chargeId: charge.id };
  },
});
```

Use a key the *caller/model supplies and that is stable for the logical action*
(an order id, a message id), not `Date.now()` or `crypto.randomUUID()` generated
inside `execute` — a fresh random value on each re-run defeats deduplication.

### …or gate it behind approval

If the effect cannot be made idempotent, require human approval. An approval parks the
turn durably *before* the effect runs; the effect executes only once the human
confirms, on the resumed step (see §3). Set `approval` on the tool (see
`../components/tool.md` / `human-in-the-loop.md` for the API). The
built-in `ask_question` tool parks the same way.

> eve also helps you here: built-in shell/file tools enforce **read-before-write** and
> stale-read detection (`docs/concepts/default-harness.md:31`), and history is
> append-only so replays stay consistent. But authored external effects are *your*
> responsibility to make safe.

---

## 3. Parked work & continuation tokens

### Parked work costs zero compute

Some work has to wait: a human approving a tool, an `ask_question`, an interactive
OAuth sign-in for a connection, or a long-running subagent. At those points **the turn
parks durably — the workflow suspends and holds no compute until the awaited input
arrives, even days later, then picks up exactly where it left off**
(`docs/concepts/execution-model-and-durability.md:49-51`).

Mechanically every wait collapses to the same shape: the harness step returns
`next: null` and stamps typed pending state onto `session.state`
(`tool-loop.ts:410-449`, `handleStepResult`; report 09 §"Park"). HITL approvals,
`ask_question`, connection OAuth, runtime-action batches, and subagent dispatch all use
this one park-and-resume path. **For you this means: you never poll, sleep, or hold a
connection open waiting for a human or a child.** Author the tool that requests input
(or delegates), return, and let the turn park. The resume re-enters your code on the
next step with the answer drained in.

### The continuation token is a resume handle, not a queue

> eve does not maintain a durable FIFO queue of user messages. The `continuationToken`
> is a resume handle for the session's current workflow hook, not a general
> message-queue address. **Only one active session can own a continuation token.**
> (`docs/concepts/execution-model-and-durability.md:53-61`)

The driver may rotate the token each turn, claiming the new hook *before* releasing the
old one so there's never an unowned window (`rekeyHook`, `workflow-entry.ts:225-248`).
A delivery to the current token wakes a *waiting* session and starts the next turn. A
delivery while a turn is active *may* be folded into the next turn, but that drain is
**best-effort and depends on workflow/transport timing** — it is not an ordered queue
(`execution-model-and-durability.md:59`).

**Authoring consequence — the send-one-wait pattern.** If you write a channel or a
client that drives a session:

1. Send exactly **one** user turn.
2. Wait for the `session.waiting` event before sending the next message to that session
   (`docs/concepts/sessions-runs-and-streaming.md:87`).
3. If your channel can receive bursts while the agent is working, **keep your own
   per-session queue** in the channel/app layer and deliver the next message only after
   the session parks again (`execution-model-and-durability.md:61`).

Separate sessions still run fully independently; the constraint is only within one
session's token.

### Distinguish the two handles

Mixing these up is the most common mistake
(`docs/concepts/sessions-runs-and-streaming.md:8-16`):

| Handle | Job | Owner |
| --- | --- | --- |
| `continuationToken` | **resume** — send a follow-up to the same conversation | the **channel** |
| `sessionId` / `runId` | **stream & inspect** — attach to the NDJSON event stream | the **runtime** |

A session has one active continuation at a time; a **stale token is rejected** — the
session must be `session.waiting` to accept a follow-up
(`sessions-runs-and-streaming.md:15-16,77`). Use `sessionId` for streaming/reconnect
(`?startIndex=<count>` rewinds, since every event is recorded before its step
completes, `sessions-runs-and-streaming.md:89-95`); never send it where a token is
expected, and never stream by token.

Schedules ride this same machinery: a scheduled fire either resumes a parked session via
its continuation token or starts a fresh `workflowEntry` run — there is no separate
durable runner (report 06 §"Schedules").

---

## 4. Compaction & deployment adoption

### Compaction rewrites old history automatically

Once a session crosses a fraction of the model's context window
(`thresholdPercent`, **`0.9` by default**), the harness summarizes the older turns into
a compact form and continues (`docs/concepts/default-harness.md:8-10`). It runs
*before* the model call so compacted messages flow into the rebuilt history
(`tool-loop.ts:491,501`). Tune it in `agent.ts`:

```ts title="agent/agent.ts"
export default defineAgent({
  model: "anthropic/claude-opus-4.8",
  compaction: { thresholdPercent: 0.75 },
});
```

Compaction also **preserves framework tool state automatically**
(`default-harness.md:21`): it **resets read-before-write tracking** (so a write after a
summary re-reads the file whose read evidence was summarized away) and **re-injects the
active todo list**. There is no per-tool hook to configure.

**What this means for your code.** History is *not* a stable place to stash durable
facts — old turns can be summarized away. Append-only ordering holds (turns and the
tool calls within them land in order, `execution-model-and-durability.md:67-69`), but
content past the threshold is lossy. **Anything that must survive long-term belongs in
`defineState`, not in the conversation transcript.** If you author a tool that depends
on a prior file read, don't assume the read message still exists verbatim — rely on the
framework's read-before-write reset rather than scanning history yourself.

### A long-lived session adopts new deployments on its next turn

When a Vercel **production** deployment changes, the next model turn in an existing
session uses **that deployment's current instructions, model, and tools**, while the
durable session keeps its conversation history and authored state
(`docs/concepts/execution-model-and-durability.md:20`). This works because the durable
snapshot persists only history/state/`agent.system`, and *omits* the model reference,
tools, and compaction thresholds — those are rebuilt each turn from the current
deployment's `bundle.turnAgent` via `hydrateDurableSession`
(`durable-session-store.ts`; `session.ts:189-234`; report 06 §"Project / hydrate",
report 09 §"Persistence boundary"). The driver run is pinned to the deployment that
started it, but child turns route to "latest" on production
(`workflow-runtime.ts:197-231`).

**What this means for your code.** Identity-based channels (e.g. a Telegram private
chat, a Twilio phone number) keep one durable session across deploys; you don't need to
mint a new session to ship an agent update. But because tools/model/instructions can
change *mid-conversation*, don't author a tool that assumes a specific other tool or
prompt wording is present from an earlier turn — the next turn may run under a newer
shape. Keep tools self-contained and read what you need from `ctx`/`defineState` at
call time.

---

## 5. Subagents: nothing crosses implicitly

A turn can hand work to a subagent. **Each subagent gets its own context and its own
durable session; a declared subagent also gets its own sandbox, skills, and state.
Nothing crosses the boundary implicitly** (`execution-model-and-durability.md:63-65`).

- `defineState` values do **not** propagate to a child — each child starts fresh
  (`docs/guides/state.md:66-69`; report 06 §"defineState").
- The built-in `agent` subagent is the one nuance: it **shares the parent's sandbox
  filesystem** (and tools/instructions) but still gets fresh history and fresh state
  (`docs/concepts/default-harness.md:38,44`; `execution/subagent-tool.ts:74-75`). A
  *declared* specialist subagent gets its own sandbox.

**What this means for your code.** Pass everything a subagent needs **explicitly** in
its prompt/input; do not expect it to read the parent's `defineState` or in-memory
context. If you need a result back, it comes through the subagent's completion, not a
shared variable — the parent parks until the child finishes
(report 06 §"Subagents").

---

## 6. Durable state is `defineState`

The one durable surface you author against directly is `defineState(name, initial)` —
a typed, named, **session-scoped** slot that survives step boundaries because the whole
state map is part of the snapshot each step returns
(`durable-session-store.ts`; report 09 §"Persistence boundary"). `get()` / `update()`
require an active eve context and throw outside a managed scope. State never crosses the
subagent boundary (§5).

This file is the *why*; for the read/write API, named-slot patterns, and gotchas
(spread-vs-fresh tool state, the `todo` tool's durable key) see
**`../components/state.md`** and `docs/guides/state.md`.

---

## 7. Rules & gotchas (cited)

- **Interrupted steps re-run; make external effects idempotent or approval-gated.** The
  one rule that governs every mutating tool you write
  (`docs/concepts/execution-model-and-durability.md:43`). §2.
- **Step results ARE the database.** No side DB for session memory; the `"use step"`
  result is the atomic commit (`durable-session-store.ts:1-17`). Don't add your own
  persistence layer for per-session conversation state — use `defineState`.
- **One active owner per continuation token.** Competing input is not forwarded; a stale
  token is rejected. Send one turn at a time, wait for `session.waiting`, queue bursts
  yourself (`execution-model-and-durability.md:53-61`,
  `sessions-runs-and-streaming.md:77,87`). §3.
- **No durable FIFO message queue.** Concurrent sends to one session are *not* an ordered
  chat queue; drains are best-effort at workflow boundaries
  (`execution-model-and-durability.md:59`).
- **Don't confuse the handles.** `continuationToken` resumes (channel-owned);
  `sessionId`/`runId` stream and inspect (runtime-owned)
  (`sessions-runs-and-streaming.md:8-16`).
- **Compaction is lossy past `0.9`.** Long-term facts go in `defineState`, not history;
  framework read-before-write + todo state are restored for you, authored history is not
  (`default-harness.md:8-21`).
- **History is append-only and in order.** Turns and intra-turn tool calls keep their
  order; nothing rewrites earlier messages except compaction
  (`execution-model-and-durability.md:67-69`; `tool-loop.ts:1532-1535`). Don't author
  logic that assumes you can edit a past turn.
- **Deployment adoption happens on the next turn (Vercel production).** Tools/model/
  instructions can change mid-conversation; keep tools self-contained
  (`execution-model-and-durability.md:20`; `workflow-runtime.ts:197-231`). §4.
- **Subagents share nothing implicitly** (the built-in `agent` shares only the sandbox
  FS). Pass inputs explicitly (`execution-model-and-durability.md:63-65`). §5.
- **Task mode cannot park for input.** A `task`/subagent/schedule run that tries to wait
  for follow-up input errors (`TASK_MODE_WAIT_ERROR_MESSAGE`,
  `turn-workflow.ts:76-108`; report 09 §"Loop continuation"). Don't author an
  `ask_question`/approval into a tool you expect to run inside a task-mode subagent or
  schedule — it has no human to wait on.
- **Dev caveat — schedules don't fire on cron under `eve dev`.** Local dev does not run
  the cron trigger; exercise scheduled behavior by delivering into the session directly
  or in a deployed/CI environment (report 06 §"Schedules"; `docs/schedules.mdx`). Don't
  conclude a schedule is broken because it stayed quiet under `eve dev`.

---

## 8. Source references

Docs:

- `docs/concepts/execution-model-and-durability.md` — sessions/turns/steps, crash
  resume, parked work, queueing, subagents, history ordering, deployment adoption.
- `docs/concepts/sessions-runs-and-streaming.md` — the two handles, NDJSON event stream,
  `session.waiting`, send-one-wait, reconnect/rewind.
- `docs/concepts/default-harness.md` — compaction (`thresholdPercent` 0.9), built-in
  tools, read-before-write, the `agent` subagent.
- `docs/guides/state.md` — `defineState` durable per-session memory.

Research reports (first-hand source investigation):

- `scratchpad/eve-research/06-sandbox-execution-durability.md` — execution model, the
  driver/turn split, replay semantics, park hooks, continuation tokens, schedules,
  subagents.
- `scratchpad/eve-research/09-runtime-harness-sessions.md` — harness loop, one-call-per-
  step, sessions/runs data model, persistence boundary, streaming protocol, compaction.

Runtime source (read-only confirmation, not author-facing API):

- `packages/eve/src/execution/workflow-entry.ts` — driver loop, park/auth hooks,
  `rekeyHook`.
- `packages/eve/src/execution/turn-workflow.ts` — per-turn child; task-mode wait guard.
- `packages/eve/src/execution/workflow-steps.ts` — `turnStep`, the atomic durable unit.
- `packages/eve/src/execution/durable-session-store.ts` — `DurableSessionState`,
  project/hydrate, versioning.
- `packages/eve/src/harness/tool-loop.ts` — one model call per step, compaction,
  park/continue/terminate.

Related skill references: `../components/state.md` (the `defineState`
API), `../components/tool.md` and `../components/approval.md`
(approval gating), `../components/sandbox.md` (sandbox persistence across turns).
