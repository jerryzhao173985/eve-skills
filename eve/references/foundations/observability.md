# Observing an eve agent

How you see what an agent actually did — runs over time, per-turn timings, token
usage, model calls, tool args and results — and how you debug it when something
in the `agent/` directory doesn't load the way you expected.

There are **two observability surfaces**, and the most important thing to know is
that the primary one needs **zero configuration**. Do not reach for
`instrumentation.ts` just to "turn on observability"; reach for it only when you
want spans in a third-party OTel backend.

Sources: `docs/guides/instrumentation.md`, `docs/guides/deployment.md:185-189`,
plus runtime source under `packages/eve/src/execution/`, `packages/eve/src/harness/`,
and `packages/eve/src/runtime/attributes/`.

---

## Two surfaces: pick the right one

| Surface | Config | Where you read it | When |
| --- | --- | --- | --- |
| **Agent Runs dashboard** | none — automatic | Vercel → Observability → Agent Runs | Default. Always on for deployed eve projects. |
| **OpenTelemetry export** | `agent/instrumentation.ts` | Braintrust / Datadog / Honeycomb / etc. | Only when you want spans in your own OTel backend. |

The two are independent. Agent Runs is powered by framework-emitted **workflow run
tags** (`$eve.*`); OTel export is powered by **AI SDK spans**. You can run either,
both, or — by default — just the first. They never depend on each other.

## Surface 1 — the Agent Runs dashboard (primary, zero config)

This is the view you should reach for first. When you deploy an eve project on
Vercel, the platform auto-detects `eve` as the framework and surfaces an **Agent
Runs** tab under your project's **Observability** view — **no `instrumentation.ts`
required** (`docs/guides/deployment.md:185`). It is built entirely from the
`$eve.*` run tags eve emits on every run (next section), so it works on any
deployed agent out of the box.

What it shows (`docs/guides/instrumentation.md:118-141`):

- **Runs over time**, broken down by trigger (Slack, HTTP, schedule, subagent).
- **Token usage** — input, output, and cached read tokens.
- **A runs table** — triggering message, trigger kind, token counts, turn count,
  and wall-clock duration per run.
- **Drill into a single run** for per-turn timings (including skill loads and tool
  calls), the input and output, model reasoning, every tool call with its
  arguments and results, and per-turn token counts.

> The Agent Runs tab is **currently gated per team**. If you don't see it under
> Observability, your Vercel team needs the feature enabled
> (`docs/guides/deployment.md:187`). The tags are still emitted regardless.

This surface is Vercel-only — it reads Vercel Workflow run metadata. Self-hosted
Node deployments don't get the dashboard, so for those use OTel export (Surface 2).

## Surface 2 — OpenTelemetry export (optional)

When you want AI SDK spans in your own backend (Braintrust, Datadog, Honeycomb,
Arize, Jaeger), configure `agent/instrumentation.ts`. The framework auto-discovers
the file and runs its `setup` callback at server startup, before any agent code;
its mere presence enables telemetry (there is no `isEnabled` toggle).

This file is the **authoring surface** — the `setup`, `recordInputs`,
`recordOutputs`, `functionId`, and `events["step.started"]` API — and it is
documented in full in [`../components/instrumentation.md`](../components/instrumentation.md).
This foundations file covers only *what you observe*; that file covers *how to
author the exporter and per-call runtime context*.

Two cautions that belong with any export decision:

- `recordInputs` / `recordOutputs` default to `true`, so spans carry full message
  history and model outputs. Set both to `false` for sensitive or regulated data
  unless the exporter's retention path is approved
  (`docs/guides/instrumentation.md:51-57`).
- You own the data-flow disclosure for whatever backend you export to. See
  [`security-and-deployment.md`](./security-and-deployment.md) for the deployment-side controls.

## Workflow run tags (`$eve.*`)

These are the framework-owned attributes that power Surface 1. They are
**automatic, not authorable**: emitted on every session, turn, and subagent run
whether or not an `instrumentation.ts` file exists, and authored code **cannot set
or override the `$eve.` namespace** (`docs/guides/instrumentation.md:120`). They
live on the **Vercel Workflow run** and are queryable in the Workflow / Agent Runs
dashboard — **not on OTel spans**. Don't look for them in Braintrust.

**Structural tags** describe each run's place in the run tree
(`packages/eve/src/execution/eve-workflow-attributes.ts:17-24`):

- `$eve.type` — `"session" | "turn" | "subagent"`.
- `$eve.parent` — session id of the immediate parent.
- `$eve.root` — session id of the root session in the chain. Group an entire tree
  of runs behind one invocation with `search($eve.root=<id>)`
  (`eve-workflow-attributes.ts:222-223`).
- `$eve.subagent` — compiled graph node id (subagent runs only).
- `$eve.trigger` — the channel kind that started the run.
- `$eve.title` — truncated title derived from the first user message
  (`eve-workflow-attributes.ts:148`).

**Usage tags** are written per turn and accumulate cumulative totals
(**last write wins** across the turn's steps), via the per-turn rolling accumulator
in `packages/eve/src/harness/turn-tag-state.ts:2` and emitted at
`packages/eve/src/harness/tool-loop.ts:1004-1005`:

- `$eve.model` — model id for the turn.
- `$eve.input_tokens`, `$eve.output_tokens`, `$eve.cache_read_tokens` — running
  token counts.
- `$eve.tool_count` — number of tools available to the turn.

Tag writes are **best-effort**: a failure (e.g. a missing world adapter) is logged
**once per process** and then swallowed, so a broken tag emit never breaks the
agent (`packages/eve/src/runtime/attributes/emit.ts:49,70-73`). A run that's
missing a usage tag is a telemetry gap, not a runtime fault.

## Trace hierarchy (OTel spans)

When telemetry is enabled (Surface 2), each turn produces this span tree
(`docs/guides/instrumentation.md:105-114`). eve opens the `ai.eve.turn` parent span
itself (`packages/eve/src/harness/tool-loop.ts:374`) and hands enriched telemetry
to the AI SDK so model calls and tool executions nest underneath automatically:

```text
ai.eve.turn  {eve.session.id}
  +-- ai.streamText                           step 1
  |     +-- ai.streamText.doStream            model call
  |     +-- ai.toolCall  {toolName: search}   tool exec
  +-- ai.streamText                           step 2
  |     +-- ai.streamText.doStream
  |     +-- ai.toolCall  {toolName: read}
  +-- ai.streamText                           step 3 (final text)
```

Session, turn, step, and channel context is injected as the framework half of the
runtime context and rides onto these spans alongside any values your
`events["step.started"]` callback returns
(`packages/eve/src/harness/instrumentation-runtime-context.ts:61-67`):

| Attribute | Meaning |
| --- | --- |
| `eve.version` | eve framework version |
| `eve.session.id` | durable session id (also on the turn span, `tool-loop.ts:369`) |
| `eve.environment` | resolved environment |
| `eve.turn.id` | stream turn id, e.g. `turn_0` |
| `eve.turn.sequence` | turn sequence number within the session |
| `eve.step.index` | zero-based step index inside the turn |
| `eve.channel.kind` | channel discriminant (`channel:<name>`, `http`, `schedule`, `subagent`, `unknown`) |

Note the namespaces are distinct: dashboard run tags are `$eve.*` on the Workflow
run; OTel span attributes are `eve.*` on the spans. Same data model, two transports.

## Debugging: `eve info` and the `.eve/` artifacts

Most "the agent doesn't see my tool / skill / schedule" problems are **discovery**
problems, not runtime problems, and they surface before any trace exists. `eve info`
is the fastest way to see what eve actually picked up: the active tools, skills,
subagents, schedules, routes, and discovery diagnostics
(`docs/guides/instrumentation.md:147`).

eve also writes inspectable artifacts under `.eve/`, kept even when discovery hits
errors (`docs/guides/instrumentation.md:149-154`):

| Artifact | Tells you |
| --- | --- |
| `agent-discovery-manifest.json` | what eve found on disk |
| `diagnostics.json` | authored-shape errors and warnings |
| `compiled-agent-manifest.json` | the serialized surface eve loads at runtime |
| `module-map.mjs` | compiled module entrypoints eve imports |

When `eve build` fails on discovery errors, the CLI prints the full diagnostics
report (severity, message, source path) and the path to the diagnostics artifact.

### Common failures

Reproduce these before assuming a deeper bug
(`docs/guides/instrumentation.md:160-166`):

| Symptom | Likely cause and fix |
| --- | --- |
| Tool not discovered (the model never sees it) | Run `eve info`. Confirm the file is in the right slot (`agent/tools/<name>.ts`) and default-exports `defineTool(...)`; check `.eve/diagnostics.json` for shape errors. `schedules/` are root-only. |
| Model won't call a tool it should | Tighten the tool `description` and `inputSchema`; put procedural guidance in a skill, not the description. Confirm it's in the active set with `eve info`. |
| Stuck on `session.waiting` | The turn is parked on an approval, a question, or a connection sign-in. Answer it, or POST a follow-up with the `continuationToken` (a stale token is rejected). |
| 401 on production routes | Expected: auth fails closed. Replace `placeholderAuth()` with a real route policy; use `vercelOidc()` only for Vercel-issued tokens. See [`security-and-deployment.md`](./security-and-deployment.md). |
| Build fails with discovery errors | Read the printed diagnostics and `.eve/diagnostics.json`; confirm the root-vs-subagent boundary is valid and secrets come from env vars. |

## Where this connects

- [`../components/instrumentation.md`](../components/instrumentation.md) — the
  authoring API for Surface 2: `setup`, `recordInputs`/`recordOutputs`,
  `functionId`, and the `events["step.started"]` runtime-context callback.
- [`../verification.md`](../verification.md) — turning these observations into
  evidence that a change works (the verification pass, not the dashboard).
- [`security-and-deployment.md`](./security-and-deployment.md) — deploying to
  Vercel where Agent Runs appears, route auth (the 401 failure above), and the
  data-disclosure obligations of exporting telemetry.
