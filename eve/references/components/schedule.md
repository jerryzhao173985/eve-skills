# schedule — run the agent on a cron cadence

`defineSchedule` starts the agent on its own clock instead of waiting for an
inbound message — for daily digests, syncs, cleanup sweeps, or heartbeats
(`docs/schedules.mdx:6`). Each schedule is a **single file** under
`agent/schedules/`; the name is path-derived (`agent/schedules/billing/sweep.ts`
→ `"billing/sweep"`), nesting is allowed, and there is **no `name` field**
(CLAUDE.md principle 5). **Schedules are root-only** — a declared subagent cannot
have a `schedules/` directory (`docs/schedules.mdx:6`).

## 1. Slot & import

A schedule is a `.ts` (or `.md`) file under `agent/schedules/`. Import
`defineSchedule` from `eve/schedules` (`docs/schedules.mdx:36-37`):

```ts title="agent/schedules/heartbeat.ts"
import { defineSchedule } from "eve/schedules";

export default defineSchedule({
  cron: "*/5 * * * *",
  markdown: "Pull open Linear issues and POST a summary to the metrics endpoint.",
});
```

A `run`-form schedule that delivers to a channel imports the channel relatively
(note the `.js` extension on the compiled import)
(`e2e/fixtures/agent-schedules/agent/schedules/quiet-alerts.ts:3`):

```ts
import quietSink from "../channels/quiet-sink.js";
```

## 2. When to use

Use a schedule for **cadence-driven** work — anything that should fire on a clock
rather than in response to a request (`docs/schedules.mdx:6`).

- **Markdown form** for fire-and-forget jobs that run to completion and need no
  human/OAuth pause (a metrics POST, a cache warm).
- **`run` (handler) form** when the job must **deliver to a channel**, branch on
  conditions, or compute arguments at fire time — and when it may need to **park**
  waiting for a reply (`docs/schedules.mdx:59,86`).
- Not for request/response surfaces — those are [channels](./eve-channel.md). A
  schedule has no inbound caller; it hands off to a channel via `receive`.

## 3. Definition contract

Every schedule provides a `cron` and **exactly one** of `markdown` or `run`. The
compiler enforces the one-of rule (`defineSchedule` is a type-level
pass-through) (`docs/schedules.mdx:12-28`):

```ts
interface ScheduleDefinition {
  cron: string;
  markdown?: string; // fire-and-forget prompt (task mode)
  run?: (args: ScheduleHandlerArgs) => Promise<void> | void; // handler
}

interface ScheduleHandlerArgs {
  receive: CrossChannelReceiveFn;             // hand the work off to a channel
  waitUntil: (task: Promise<unknown>) => void; // keep the cron task alive past return
  appAuth: SessionAuthContext;                 // pre-built app principal (eve:app)
}
```

- **`markdown`** = fire-and-forget **task mode**: eve runs the agent on the prompt
  and throws away the output (it may still call tools, write backends, log). A
  task-mode session runs to completion or fails, and **cannot park** to wait for a
  person or OAuth sign-in (`docs/schedules.mdx:32-34`).
- **`run`** = a handler in full control. It has **no channel of its own**, so it
  hands work to one with `receive`. It runs on the durable engine and **can park**
  (`docs/schedules.mdx:59,86`).
  - `receive(channel, { message, target, auth })` — starts a session on another
    channel; same contract as a route handler's `args.receive`
    (`docs/schedules.mdx:82`).
  - `waitUntil(promise)` — extends the cron task's lifetime past handler return so
    the parked session and in-flight fetches settle. **Wrap the `receive` call in
    it** (`docs/schedules.mdx:83`).
  - `appAuth` — the app principal `{ authenticator: "app", principalId:
    "eve:app", principalType: "runtime" }`; pass it for work the agent does on its
    own behalf (`docs/schedules.mdx:84`).

`cron` is a standard **5-field** string (`minute hour day-of-month month
day-of-week`), minute granularity, evaluated in **UTC** on Vercel — so
`"0 9 * * 1-5"` fires 09:00 UTC on weekdays (`docs/schedules.mdx:30`).

### `.md` frontmatter form

Same semantics as `markdown`. Frontmatter takes `cron` and **nothing else**; the
body is the prompt (`docs/schedules.mdx:45-55`):

```md title="agent/schedules/cleanup.md"
---
cron: "0 0 * * 0"
---

Sweep stale workflow state.
```

## 4. Patterns

- **Conditional delivery.** A `run` schedule need not deliver every run. When the
  prompt makes delivery conditional, eve tells the agent how to finish
  successfully without sending anything — no separate filter setting
  (`docs/schedules.mdx:80`).
- **App principal skips approval friction.** Markdown schedules — and `appAuth`
  handoffs — run as `eve:app`, so approval policies can match all three principal
  fields and skip the automated turn rather than block on a human. See
  [approval](./approval.md) (`docs/schedules.mdx:84`).
- **Park inside a handler.** A `run` handoff to a channel can wait for a Slack
  reply because it runs on the durable engine; markdown task mode cannot
  (`docs/schedules.mdx:86`).
- **Trigger in dev.** `eve dev` **never** fires schedules on cadence. Dispatch one
  out of band, exactly once, via the dev-only route (`docs/schedules.mdx:88-99`):

  ```sh
  curl -X POST http://localhost:3000/eve/v1/dev/schedules/heartbeat
  # -> { "scheduleId": "heartbeat", "sessionIds": ["..."] }
  ```

  `:scheduleId` is the path-derived name (URL-encode the `/` in nested names). It
  runs the **exact** production dispatch path and returns started session ids;
  unknown id → `404` with `availableScheduleIds` (`docs/schedules.mdx:97`).

## 5. Lifted from the repo

**Markdown (task-mode)** schedule — fired by the eval through the dev dispatch
route; the prompt is pinned to one deterministic tool call
(`e2e/fixtures/agent-schedules/agent/schedules/heartbeat.ts:12-18`):

```ts
export default defineSchedule({
  cron: "0 0 * * *",
  markdown: [
    "Call the `record-heartbeat` tool exactly once with note 'cron-tick'.",
    "Do not call any other tool. You have no other task.",
  ].join("\n"),
});
```

**Handler (`run`)** schedule — hands off to a channel with `receive`, wrapped in
`waitUntil`, carrying `appAuth`, with conditional delivery in the prompt
(`e2e/fixtures/agent-schedules/agent/schedules/quiet-alerts.ts:5-20`):

```ts
export default defineSchedule({
  cron: "* * * * *",
  run({ receive, waitUntil, appAuth }) {
    waitUntil(
      receive(quietSink, {
        auth: appAuth,
        message: [
          "Call the `check-alerts` tool exactly once with an empty object.",
          "Report the critical alerts only when the returned `alerts` list is non-empty.",
          "Do not send a message when the list is empty.",
        ].join("\n"),
        target: { id: "quiet-alerts" },
      }),
    );
  },
});
```

The **receive target** is an ordinary channel; its `receive` maps the schedule's
`target.id` onto a continuation token
(`e2e/fixtures/agent-schedules/agent/channels/quiet-sink.ts:5-10`):

```ts
receive(input, { send }) {
  return send(input.message, { auth: input.auth, continuationToken: input.target.id });
},
```

## 6. Durability & safety

- **Markdown cannot park.** Task mode runs to completion or fails; it never waits
  for a person or OAuth. Use the `run` handler form if the job must wait
  (`docs/schedules.mdx:34,86`).
- **`run` sessions are durable.** A handler-form session runs on the same durable
  engine as any other and can park (e.g. waiting on a channel reply)
  (`docs/schedules.mdx:86`).
- **No built-in dedup/locking.** Each cron tick is a fresh dispatch producing new
  session ids — design the work idempotently (`docs/schedules.mdx:30`).
- **Hosting matrix** (`docs/schedules.mdx:101-109`):
  - *Vercel:* each `defineSchedule` becomes a **Vercel Cron Job** written into
    `.vercel/output/config.json`, evaluated in UTC. Confirm under **Settings →
    Cron Jobs**; watch **Observability → Cron Jobs**.
  - *Self-hosted:* `eve build && eve start` serves Nitro's Node output and starts
    Nitro's **schedule runner**, so tasks fire while that process runs.
  - *Gotcha:* a custom host/preset that only serves HTTP and never starts Nitro's
    scheduled-task runner compiles the schedules but **never fires them** — fall
    back to `eve start`, a Nitro-scheduled-task host, or an external scheduler
    hitting an authenticated route/channel handoff.

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `defineSchedule({ cron, markdown, run })` (both) | exactly one of `markdown` / `run` | the compiler rejects setting both (`docs/schedules.mdx:28`) |
| `markdown:` schedule that waits for a Slack reply | use `run({ receive, waitUntil })` | task mode cannot park (`docs/schedules.mdx:34,86`) |
| `run({ receive }) { receive(ch, {...}); }` (no `waitUntil`) | `waitUntil(receive(ch, {...}))` | the cron task ends before the parked session settles (`docs/schedules.mdx:83`) |
| `agent/subagents/notifier/schedules/x.ts` | put schedules at the **root** only | schedules are root-only (`docs/schedules.mdx:6`) |
| `--- cron: "0 0 * * 0"\nmodel: … ---` in a `.md` | frontmatter takes **only** `cron` | extra frontmatter keys are rejected (`docs/schedules.mdx:45`) |
| expecting `eve dev` to fire on cadence | `POST /eve/v1/dev/schedules/:id` | dev never runs cron; the route is dev-only (`docs/schedules.mdx:90,99`) |
| `name: "heartbeat"` field | drop it; the path is the name | identity is path-derived (`docs/schedules.mdx:8`, CLAUDE.md principle 5) |

Cross-links:
[`anti-patterns.md` → `subagent/root-only-slot`](../anti-patterns.md#subagentroot-only-slot)
(schedules are root-only), and the cross-cutting trap "A markdown schedule cannot
park for input" ([`anti-patterns.md`](../anti-patterns.md), Cross-cutting traps).

## 8. Source references & never invent

- `docs/schedules.mdx` — `defineSchedule`, both forms, cron semantics, dev
  dispatch, hosting matrix.
- `packages/eve/src/public/definitions/schedule.ts` — `ScheduleDefinition` union,
  `ScheduleHandlerArgs`.
- `packages/eve/src/channel/schedule-auth.ts` — the `eve:app` app principal.
- `e2e/fixtures/agent-schedules/agent/schedules/{heartbeat,quiet-alerts}.ts`,
  `…/agent/channels/quiet-sink.ts` — the lifted fixtures.

**Never invent:**

- No `name` field — the schedule name is its file path under `schedules/`.
- Never set both `markdown` and `run`, and never add keys beyond
  `cron`/`markdown`/`run` (`docs/schedules.mdx:28`).
- `.md` frontmatter takes **only** `cron` — no other keys (`docs/schedules.mdx:45`).
- Markdown schedules **never** wait for human input — they run task mode
  (`docs/schedules.mdx:34`).
- Do not author a `schedules/` directory inside a subagent
  (`docs/schedules.mdx:6`).
- The app principal is exactly `{ authenticator: "app", principalId: "eve:app",
  principalType: "runtime" }` — do not guess other values
  (`docs/schedules.mdx:84`).
