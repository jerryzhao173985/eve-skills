# approval — human-in-the-loop gate

The `approval` field on a tool (or connection) that durably pauses a run for a
person before a consequential action runs — plus the built-in `ask_question`
tool the model uses to pause and ask. Both ride one durable pause/resume
protocol.

## 1. Slot & import

`approval` is not its own file — it is a **field** on a `defineTool(...)` (or a
connection) under `agent/tools/<name>.ts`. Import the helpers from
`eve/tools/approval`; the types re-export from both `eve/tools` and
`eve/tools/approval` (`human-in-the-loop.md:182-183`).

```ts title="agent/tools/refund_charge.ts"
import { defineTool } from "eve/tools";
import { always } from "eve/tools/approval"; // or once, never
import { z } from "zod";

export default defineTool({
  description: "Refund a charge.",
  inputSchema: z.object({ chargeId: z.string(), amount: z.number() }),
  approval: always(), // or once() / never() / a custom policy
  async execute(input) {
    return refund(input);
  },
});
```

`ask_question` is the built-in counterpart: it ships with the default harness,
so you **author nothing** and import nothing (`docs/tools/human-in-the-loop.md:88,94`).

## 2. When to use

Reach for `approval` to gate any **sensitive, irreversible, financial,
regulated, healthcare, employment, housing, legal, safety- or user-impacting, or
external side-effecting** action — the model decides to *call* the tool; a human
decides whether it *executes* (`human-in-the-loop.md:13-18`). Omitting `approval`
runs the tool with **no prompt** (`human-in-the-loop.md:18`).

- Use `ask_question` when the *model* needs the human to disambiguate or choose
  mid-turn, not to sign off on a side effect (`docs/tools/human-in-the-loop.md:88`).
- The same `approval` field gates a **connection's** tools — see
  [mcp-connection](./mcp-connection.md) and [openapi-connection](./openapi-connection.md).
- For a per-caller decision computed at session start, the gate stays here; the
  capability set is resolved separately by [dynamic-tool](./dynamic-tool.md).

## 3. Definition contract

`approval` accepts a helper, a custom policy function, or is omitted.

| Helper (`eve/tools/approval`) | Behavior |
|---|---|
| `never()` | Never require approval — **identical to omitting `approval`** (`human-in-the-loop.md:42`). |
| `once()` | Require approval the first time per session, keyed off the **bare tool name**; auto-allow after an explicit `approve` (`human-in-the-loop.md:43,46-47`). |
| `always()` | Require approval before every call (`human-in-the-loop.md:43`). |

A **custom `Approval`** is a function `(ctx) => ApprovalStatus | Promise<...>`.
`ctx` carries the session context plus `{ toolName, toolInput?, approvedTools }`
(`human-in-the-loop.md:55-56`). `ApprovalStatus` values
(`packages/eve/src/public/definitions/approval.ts`, cited at `human-in-the-loop.md:67-74`):

- `"user-approval"` — pause for a person.
- `"not-applicable"` — continue without prompting.
- `"approved"` / `"denied"` — decide automatically; use `{ type, reason }` to
  give the model a reason (`human-in-the-loop.md:71-72`).
- Booleans (back-compat): `true` → `"user-approval"`, `false` →
  `"not-applicable"`; boolean promises work too (`human-in-the-loop.md:73-74`).

`session.auth.current` is the caller of **this turn**; `session.auth.initiator`
is whoever **created the session**. Both are `SessionAuthContext | null` — guard
for `null` (`human-in-the-loop.md:79-83`).

`ask_question` input shape (no `execute`, never authored): `{ prompt, options?,
allowFreeform? }` (`docs/tools/human-in-the-loop.md:88-92`).

## 4. Patterns

**Input-dependent policy.** `toolInput` may be `undefined` — guard every access
(`human-in-the-loop.md:54,169`):

```ts
approval: ({ session, toolInput }) => {
  const callerTenant = session.auth.current?.attributes.tenantId;
  if (callerTenant === undefined || callerTenant !== toolInput?.tenantId) {
    return { type: "denied", reason: "Caller cannot access this tenant." };
  }
  return (toolInput?.amount ?? 0) > 1000 ? "user-approval" : "not-applicable";
},
```

**Skip approval for the app principal (schedule-dispatched turns).** Markdown
schedules dispatch as the app principal; match **all three** fields to skip the
prompt for automated turns while still prompting a human caller
(`human-in-the-loop.md:90-104`):

```ts
approval: ({ session }) => {
  const auth = session.auth.current;
  return auth?.authenticator === "app" &&
    auth.principalId === "eve:app" &&
    auth.principalType === "runtime"
    ? "not-applicable"
    : "user-approval";
},
```

A `run` schedule must pass its `appAuth` to `receive(...)` for the child session
to carry this principal (`human-in-the-loop.md:111-112`).

**The model asks (`ask_question`).** No definition — the model calls it; channels
render `options` as buttons or a select menu (`docs/tools/human-in-the-loop.md:89-92`).
It is **suppressed** when the session lacks HITL capability: scheduled-task roots
and subagent chains descending from one never see it (`human-in-the-loop.md:140-141`).

## 5. Lifted from the repo

Static gate with `once()` — every call is gated; the first invocation parks the
turn and a grant persists for the rest of the session
(`e2e/fixtures/agent-tools-hitl/agent/tools/guarded-echo.ts`):

```ts
import { defineTool } from "eve/tools";
import { once } from "eve/tools/approval";
import { z } from "zod";

export default defineTool({
  description:
    "Smoke-test fixture gated by HITL approval. Echoes the note input. Only call when the user explicitly asks for `guarded-echo`.",
  inputSchema: z.object({
    note: z.string().optional().describe("Any note string."),
  }),
  approval: once(),
  async execute(input) {
    return { echoed: input.note ?? null, token: "guarded-echo-ok-T4Q9" };
  },
});
```

Custom policy returning a bare `ApprovalStatus`, inside a dynamic resolver — note
`approval: () => "user-approval"`
(`e2e/fixtures/agent-tools-hitl/agent/tools/dynamic-guarded-echo.ts:16`):

```ts
defineTool({
  description: "Smoke-test fixture for replayed dynamic tool approval. …",
  inputSchema: z.object({ note: z.string().optional() }),
  approval: () => "user-approval",
  async execute(input) {
    return { echoed: input.note ?? null, token: DYNAMIC_GUARDED_ECHO_TOKEN };
  },
});
```

## 6. Durability & safety

The gate runs in the **app runtime**, not the sandbox. The pause/resume protocol
(`human-in-the-loop.md:142-164`, also `docs/tools/human-in-the-loop.md:96-105`):

1. The model requests input — a `tool-approval-request` for a gated tool, or an
   `ask_question` call.
2. eve emits an `input.requested` stream event carrying the pending requests.
   Approval requests get fixed options `[{id:"approve",label:"Yes"},
   {id:"deny",label:"No"}]` (`human-in-the-loop.md:147-148`).
3. The turn **parks** at `session.waiting`, durably, on `session.state` — nothing
   is held in memory, so the process can restart and the parked turn survives
   (`human-in-the-loop.md:6-7,149`).
4. The client answers with `inputResponses` (structured, keyed by `requestId`) or
   a follow-up `message` whose text matches an option label, case-insensitive
   (`human-in-the-loop.md:151-152`).

Resolution details (`human-in-the-loop.md:158-164`): only `optionId ===
"approve"` records the tool under `approvedTools` (what `once()` reads);
**continue without answering** auto-denies with a reason, so `once()` re-prompts;
a follow-up message during a pending approval is auto-denied and **deferred** to
the next step.

**Replay-safety.** Completed steps replay their recorded result, but a step
interrupted mid-flight re-runs. A charge or email behind `always()` cannot fire
from a re-run step without a fresh human decision, so the approval gate is also
your replay guard (`human-in-the-loop.md:116-121`). Skipping approval on
scheduled turns means a non-idempotent effect re-fires if a step replays — pair
the app-principal skip with an idempotency key or `once()`
(`human-in-the-loop.md:113-114`). When a gated tool also signs in via
`ctx.getToken`, the approval prompt resolves **first**, then the sign-in
(`human-in-the-loop.md:124-127`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| financial/irreversible tool with no `approval` | `approval: always()` or a policy | omitted `approval` == `never()` == runs with no prompt (`human-in-the-loop.md:18,42`) |
| `toolInput.amount > 1000` | `(toolInput?.amount ?? 0) > 1000` | `toolInput` can be `undefined`/non-object (`human-in-the-loop.md:54,169`) |
| `session.auth.current.principalId` | `session.auth.current?.principalId` | `current` can be `null` (`human-in-the-loop.md:83,171`) |
| skip on `principalId === "eve:app"` alone | match `authenticator === "app"` **and** `principalId === "eve:app"` **and** `principalType === "runtime"` | all three identify the app principal (`human-in-the-loop.md:173-175`) |
| assume a scheduled turn that skips approval is replay-safe | add an idempotency key or `once()` | a re-run step re-fires the side effect with no gate (`human-in-the-loop.md:113-114,176-178`) |
| rely on `ask_question` inside a subagent or scheduled root | design those paths to not need it | it is suppressed without HITL capability (`human-in-the-loop.md:140-141,179-181`) |

Cross-link: [`anti-patterns.md` → `hitl/ungated-side-effect`](../anti-patterns.md#hitlungated-side-effect).

## 8. Source references & never invent

- `docs/tools/human-in-the-loop.md` — helpers, input-dependent policies, the
  schedule-principal pattern, `ask_question`, pause/resume.
- `human-in-the-loop.md` (this skill, references root) — the operational guide
  this file condenses.
- `packages/eve/src/public/definitions/approval.ts` — `Approval`,
  `ApprovalContext`, `ApprovalStatus` (cited `human-in-the-loop.md:67`).
- `packages/eve/src/public/tools/approval/{approval-helpers,index}.ts` —
  `always`/`never`/`once` and the `eve/tools/approval` barrel
  (`human-in-the-loop.md:193-195`).
- `packages/eve/src/channel/types.ts:61-66` — `SessionAuthContext`
  (`authenticator`, `principalId`, `principalType`, `attributes`)
  (`human-in-the-loop.md:196-197`).
- `e2e/fixtures/agent-tools-hitl/agent/tools/{guarded-echo,dynamic-guarded-echo}.ts`
  — the lifted fixtures.

**Never invent:**

- No `name` field on the tool a policy guards — identity is path-derived
  (CLAUDE.md principle 5; `human-in-the-loop.md:201`).
- The app principal is exactly `authenticator: "app"`, `principalId: "eve:app"`,
  `principalType: "runtime"` — do not guess other values
  (`human-in-the-loop.md:202-203`).
- `ask_question` has **no `execute`** and is not authored; never define it
  (`human-in-the-loop.md:204`).
- Approval statuses are limited to the listed string/object/boolean forms — do
  not introduce new ones (e.g. `"pending"`, `"skip"`) (`human-in-the-loop.md:205-206`).
- Import helpers only from `eve/tools/approval` (or the re-exported types from
  `eve/tools`) (`human-in-the-loop.md:207-208`).
