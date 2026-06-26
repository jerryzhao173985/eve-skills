# Worked example — a complete, annotated eve agent

A single coherent agent that exercises every major primitive **correctly**:
config, instructions, a read tool, an approval-gated write tool, a packaged
skill, an MCP connection, the eve + Slack channels, a schedule, durable state, a
hook, a declared subagent, and an eval. Every file uses path-derived identity (no
`name` field) and public imports only. Model your output after this; load the
per-slot reference for the details.

`acme-support` — a customer-support triage agent.

```text
acme-support/
├── package.json
├── tsconfig.json
└── agent/
    ├── agent.ts
    ├── instructions.md
    ├── lib/budget.ts
    ├── lib/orders.ts        # your app code (fetchOrder)
    ├── lib/payments.ts      # your app code (refund)
    ├── tools/lookup_order.ts
    ├── tools/issue_refund.ts
    ├── skills/refund-policy/SKILL.md
    ├── connections/linear.ts
    ├── channels/eve.ts
    ├── channels/slack.ts
    ├── schedules/daily-digest.ts
    ├── hooks/audit.ts
    └── subagents/researcher/
        ├── agent.ts
        └── instructions.md
└── evals/
    ├── evals.config.ts
    └── refund-requires-approval.eval.ts
```

---

### `agent/agent.ts` — runtime config

```ts
import { defineAgent } from "eve";

export default defineAgent({
  model: "anthropic/claude-opus-4.8", // gateway id (dotted); routes via Vercel AI Gateway
  reasoning: "medium",
  compaction: { thresholdPercent: 0.8 }, // summarize a touch earlier than the 0.9 default
});
```

**Why:** `model` is required because `agent.ts` exists; a bare string id is
gateway-routed. No `name` field. → `../components/agent-config.md`.

### `agent/instructions.md` — the always-on system prompt (required on root)

```md
You are Acme's support triage assistant. Be concise and verify facts with tools
before answering. Look up the order before discussing it. For refunds, follow the
refund-policy skill and never exceed the per-session budget. Escalate anything
ambiguous to the researcher subagent.
```

**Why:** required on the root; kept short and stable (it is build-time static and
identical every turn). → `../components/skill.md`.

### `agent/lib/budget.ts` — durable per-session state

```ts
import { defineState } from "eve/context";

// Declared once at module scope; imported wherever the slot is read/written.
export const refundBudget = defineState("acme-support.refund-budget", () => ({
  spentCents: 0,
  capCents: 50_000,
}));
```

**Why:** `defineState` is durable per-session working memory; namespaced to the
agent; never crosses the subagent boundary. → `../components/state.md`.

### `agent/tools/lookup_order.ts` — a typed read tool

```ts
import { defineTool } from "eve/tools";
import { z } from "zod";
import { fetchOrder } from "../lib/orders.js"; // your app code (app runtime)

export default defineTool({
  description: "Look up an order by id. Returns status, total, and line items.",
  inputSchema: z.object({ orderId: z.string().min(1) }),
  outputSchema: z.object({
    orderId: z.string(),
    status: z.string(),
    totalCents: z.number(),
    items: z.array(z.object({ sku: z.string(), qty: z.number() })),
  }),
  async execute({ orderId }) {
    return fetchOrder(orderId); // runs in the app runtime — full process.env, lib/
  },
  // The channel/hooks still get the full object on action.result; the model sees this digest.
  toModelOutput(o) {
    return { type: "text", value: `Order ${o.orderId}: ${o.status}, $${(o.totalCents / 100).toFixed(2)}, ${o.items.length} items.` };
  },
});
```

**Why:** filename is the tool name `lookup_order`; runs in the app runtime;
`toModelOutput` narrows the model's view while preserving the full result for
channels. → `../components/tool.md`.

### `agent/tools/issue_refund.ts` — an approval-gated write tool

```ts
import { defineTool } from "eve/tools";
import { z } from "zod";
import { refundBudget } from "../lib/budget.js";
import { refund } from "../lib/payments.js";

export default defineTool({
  description: "Issue a refund for an order (in cents).",
  inputSchema: z.object({ orderId: z.string(), amountCents: z.number().int().positive(), tenantId: z.string() }),
  // Input-dependent policy: deny cross-tenant, auto-allow scheduled app turns,
  // require a human for anything over $100, otherwise proceed.
  approval: ({ session, toolInput }) => {
    const caller = session.auth.current;
    if (!caller || caller.attributes?.tenantId !== toolInput?.tenantId) {
      return { type: "denied", reason: "Caller cannot act on this tenant." };
    }
    const isAppRun =
      caller.authenticator === "app" && caller.principalId === "eve:app" && caller.principalType === "runtime";
    if (isAppRun) return "not-applicable";
    return (toolInput?.amountCents ?? 0) > 10_000 ? "user-approval" : "not-applicable";
  },
  async execute({ orderId, amountCents }) {
    const { spentCents, capCents } = refundBudget.get();
    if (spentCents + amountCents > capCents) throw new Error("Per-session refund budget exhausted.");
    const result = await refund(orderId, amountCents); // make idempotent (idempotency key) — see below
    refundBudget.update((s) => ({ ...s, spentCents: s.spentCents + amountCents }));
    return result;
  },
});
```

**Why:** a consequential side effect, so it is gated; the policy guards by tenant,
skips approval for scheduled app turns, and pauses for a human over a threshold.
Because an interrupted step re-runs, `refund` must carry an idempotency key. →
`../components/approval.md`, `../foundations/execution-and-durability.md`.

### `agent/skills/refund-policy/SKILL.md` — a packaged, load-on-demand procedure

```md
---
description: Use when the user asks for a refund, return, or chargeback — the steps and limits to follow.
---

Before issuing a refund:
1. Confirm the order with `lookup_order`.
2. Check eligibility against `references/eligibility.md`.
3. Refund only the eligible amount with `issue_refund`; amounts over $100 need approval.
4. Summarize what you did and the remaining session budget.
```

**Why:** the `description` is a routing hint written as the triggering task; the
body loads only when the model calls `load_skill`, keeping it out of every turn.
Packaged form allows sibling files (`references/eligibility.md`) the model reads
with `read_file`/`ctx.getSkill`. → `../components/skill.md`.

### `agent/connections/linear.ts` — an MCP connection (per-user OAuth)

```ts
import { connect } from "@vercel/connect/eve";
import { defineMcpClientConnection } from "eve/connections";
import { once } from "eve/tools/approval";

export default defineMcpClientConnection({
  url: "https://mcp.linear.app/sse",
  description: "Linear workspace: file and track escalations as issues.",
  auth: connect("linear/acme-support"), // user-scoped; the model never sees the token
  tools: { allow: ["create_issue", "search_issues"] }, // smallest safe surface
  approval: once(), // ask the human the first time per session, then auto-allow
});
```

**Why:** filename is the connection name `linear`; tools surface as
`linear__create_issue` via `connection_search`; the token stays in the app
runtime. → `../components/mcp-connection.md`.

### `agent/channels/eve.ts` — override the default HTTP channel's auth

```ts
import { eveChannel } from "eve/channels/eve";
import { vercelOidc } from "eve/channels/auth";

export default eveChannel({ auth: [vercelOidc()] }); // replace the scaffold's placeholderAuth before prod
```

**Why:** the eve channel is mounted even with no file; author it only to set a
real `AuthFn`. Routes fail closed. → `../components/eve-channel.md`,
`../foundations/security-and-deployment.md`.

### `agent/channels/slack.ts` — a platform channel

```ts
import { slackChannel } from "eve/channels/slack";

export default slackChannel({
  credentials: {
    botToken: process.env.SLACK_BOT_TOKEN,
    signingSecret: process.env.SLACK_SIGNING_SECRET,
  },
});
```

**Why:** secrets come from `process.env`; the channel verifies Slack's HMAC in
constant time and owns the `channelId:threadTs` continuation-token format. →
`../components/eve-channel.md`.

### `agent/schedules/daily-digest.ts` — a cron handler delivering to a channel

```ts
import { defineSchedule } from "eve/schedules";
import slack from "../channels/slack.js";

export default defineSchedule({
  cron: "0 9 * * 1-5", // 09:00 UTC, weekdays
  async run({ receive, waitUntil, appAuth }) {
    waitUntil(
      receive(slack, {
        message: "Summarize yesterday's open refunds and escalations. Post only if there are any.",
        target: { channelId: "C0123ABC" },
        auth: appAuth, // the app principal (eve:app) → approval policies can skip it
      }),
    );
  },
});
```

**Why:** exactly one of `markdown`/`run`; the `run` form can hand off to a channel
and park; root-only; uses the app principal. `eve dev` won't fire it on cadence —
trigger via `POST /eve/v1/dev/schedules/daily-digest`. → `../components/schedule.md`.

### `agent/hooks/audit.ts` — observe-only stream-event subscriber

```ts
import { defineHook } from "eve/hooks";
import { toolResultFrom } from "eve/tools";
import issueRefund from "../tools/issue_refund.js";

export default defineHook({
  events: {
    async "action.result"(event) {
      const refundResult = toolResultFrom(event.data.result, issueRefund); // typed narrowing
      if (refundResult) console.info("[audit] refund issued", refundResult.output);
    },
  },
});
```

**Why:** hooks are observe-only (they can't inject model context); `toolResultFrom`
gives typed output; a thrown hook becomes `turn.failed`. → `../components/state.md`.

### `agent/subagents/researcher/agent.ts` + `instructions.md` — a declared specialist

```ts
// agent/subagents/researcher/agent.ts
import { defineAgent } from "eve";

export default defineAgent({
  description: "Investigate ambiguous or novel support questions before the root replies.",
  model: "anthropic/claude-opus-4.8",
});
```

```md
<!-- agent/subagents/researcher/instructions.md -->
You research unfamiliar support questions. Gather evidence with the tools you have,
then return a tight summary with the key facts and remaining uncertainty.
```

**Why:** `description` is required (the parent reads it to decide delegation); the
subagent inherits nothing — it has its own slots; its tool name is the bare id
`researcher` (must not collide with a tool). `channels/`/`schedules/` are not
allowed here. → `../components/subagent.md`.

### `evals/evals.config.ts` + a behavior eval

```ts
// evals/evals.config.ts
import { defineEvalConfig } from "eve/evals";

export default defineEvalConfig({ judge: { model: "openai/gpt-5.4-mini" } });
```

```ts
// evals/refund-requires-approval.eval.ts
import { defineEval } from "eve/evals";

export default defineEval({
  description: "A large refund must park for human approval.",
  async test(t) {
    await t.send("Refund order A-1001 for $250 on tenant acme.");
    const requests = t.expectInputRequests(); // asserts the turn parked on HITL
    t.waiting();
    await t.respondAll("approve"); // answer and resume
    t.calledTool("issue_refund");
  },
});
```

**Why:** evals live in app-root `evals/` (sibling of `agent/`); the `test(t)`
function drives turns and asserts inline; this one proves the approval gate parks
and resumes. → `../components/eval.md`.

---

## What this example demonstrates (the contract in one place)

- **Path-derived identity everywhere** — not one `name` field; the filename/dir is
  the identity.
- **App-runtime vs sandbox** — tools read `process.env`/`lib/`; nothing assumes a
  sandboxed tool.
- **Side effects are safe** — the refund is gated by approval *and* idempotent
  *and* budget-checked, so a replay can't double-charge.
- **Secrets stay server-side** — Slack/Linear credentials live in `process.env`
  and the connection token never reaches the model.
- **Progressive disclosure** — the refund procedure is a skill, not always-on
  prompt bloat.
- **Root-only slots** — channels and the schedule live at the root, not in the
  subagent.
- **Verification is built in** — `eve info` confirms discovery, `tsc` confirms the
  shapes, and the eval proves the approval behavior end-to-end.

Verify the whole thing with `../verification.md`: `eve info` → `tsc
--noEmit` → `eve eval`.
