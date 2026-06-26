# instrumentation — OpenTelemetry export + per-call runtime context

`agent/instrumentation.ts` is the one file that configures how an eve agent is
**observed over OpenTelemetry**: where AI SDK spans are exported, what they
record, and which per-model-call attributes ride onto them. eve auto-discovers
it and runs it at server startup **before any agent code**; its mere presence
enables telemetry — there is no `isEnabled` toggle
(`docs/guides/instrumentation.md:6`).

It is **not** where the Agent Runs dashboard or the `$eve.*` workflow run tags
come from — those are framework-owned and automatic. See §6 and the
[observability foundation](../foundations/observability.md).

## 1. Slot & import

A **root-only singleton** at the fixed path `agent/instrumentation.ts`. eve
resolves it from the agent **root directory only** — a subagent never carries
its own (`packages/eve/src/internal/application/compiled-artifacts.ts:86-98`).
Accepted extensions are `.ts`, `.mts`, `.js`, `.mjs`
(`compiled-artifacts.ts:83`). It is **optional** and **auto-discovered**:
there is no slug and **no `name` field** — identity is the fixed filename, and
there is exactly one per root agent.

```ts title="agent/instrumentation.ts"
import { BraintrustExporter } from "@braintrust/otel";
import { defineInstrumentation } from "eve/instrumentation";
import { registerOTel } from "@vercel/otel";

export default defineInstrumentation({
  setup: ({ agentName }) =>
    registerOTel({
      serviceName: agentName,
      traceExporter: new BraintrustExporter({
        parent: `project_name:${agentName}`,
        filterAISpans: true,
      }),
    }),
});
```

`defineInstrumentation` and `isChannel` both import from `eve/instrumentation`
(`packages/eve/src/public/instrumentation/index.ts:15-24,172`;
`docs/guides/instrumentation.md:24-27`). Export the result of
`defineInstrumentation` as the **default export** (`index.ts:167-176`,
`docs:41`). The OTel provider/exporter packages (`@vercel/otel`,
`@braintrust/otel`, …) are yours to add — eve does not bundle them
(`docs:47`).

## 2. When to use

Add this file when you want **AI SDK spans in a third-party OTel backend** —
Braintrust, Datadog, Honeycomb, Arize, Raindrop, or Jaeger
(`docs:47`) — and/or to attach per-model-call attributes to those spans.

- **Export spans** to an OTel backend → `setup` + `registerOTel`
  (`docs:43-47`).
- **Tune what is recorded** (sensitive data, payload size) → `recordInputs`,
  `recordOutputs`, `functionId` (`docs:49-55`).
- **Tag each model call** with session/turn/channel-derived values →
  `events["step.started"]` returning `{ runtimeContext }` (`docs:61-99`).

Do **not** reach here for the zero-config **Agent Runs** dashboard or the
`$eve.*` run tags: those are emitted automatically on every session/turn/
subagent run whether or not this file exists (`docs:118-141`). For that
surface see [../foundations/observability.md](../foundations/observability.md)
and [security-and-deployment](../foundations/security-and-deployment.md) (Agent
Runs is a Vercel-only convenience, `security-and-deployment.md:274`).

## 3. Definition contract

`defineInstrumentation({ … })` accepts exactly these fields — all optional —
and rejects unknown keys (it is typed against an exact shape,
`index.ts:172-174`):

| Field | Type | Req? | Meaning |
|---|---|---|---|
| `setup` | `(ctx: { agentName: string }) => void` | optional | Runs at server startup with the resolved agent name; call `registerOTel`/provider setup here (`index.ts:158-163`, `docs:45`). |
| `recordInputs` | `boolean` | optional | Record full model **inputs** on step spans. **Defaults `true`** when the file is present (`index.ts:147-152`, `docs:51`). |
| `recordOutputs` | `boolean` | optional | Record full model **outputs** on spans. **Defaults `true`** (`index.ts:153-157`, `docs:52`). |
| `functionId` | `string` | optional | Override `ai.telemetry.functionId` on spans; defaults to the agent name (`index.ts:136-142`, `docs:53`). |
| `events` | `{ "step.started"?: fn }` | optional | Per-model-call runtime-context hook (`index.ts:120-128,143-146`). |

`setup`'s only context field is `agentName` (`index.ts:29-35`), resolved at
**compile time** from your project — never hard-code a service name (`docs:45`).

The `events["step.started"](input)` callback runs **after** eve assembles the
final model input for one attempt and **before** the model call
(`index.ts:91-95`). It is **synchronous** and returns
`{ runtimeContext } | undefined` (`index.ts:104-128`). `input` carries
(`index.ts:96-102`, `docs:89-96`):

- `session` — `{ id, auth: { current, initiator }, parent? }`; `parent` is
  present only for delegated subagent runs (`index.ts:53-60`).
- `turn` — `{ id, sequence }`, the turn id and zero-based session position
  (`index.ts:67-70`).
- `step` — `{ index }`, the zero-based step index within the turn
  (`index.ts:76-78`).
- `channel` — the discriminated `InstrumentationChannel` (`{ kind, metadata }`),
  narrowed with `isChannel` or `channel.kind` (`channels/index.ts:107-109`).
- `modelInput` — `{ instructions, messages }`, the resolved system prompt and
  conversation passed to the model (`index.ts:86-89`).

`runtimeContext` must be a JSON object: keys beginning with `eve.` and
non-JSON-serializable values are **dropped** (`index.ts:42-43,110-115`).

## 4. Patterns

**Minimal export.** The canonical Braintrust setup from §1 — `setup` calls
`registerOTel`, `serviceName` derived from `agentName` (`docs:24-39`).

**Redact sensitive data.** Turn off input/output recording for regulated or
PII-bearing conversations and rename the span function (`docs:51-55`):

```ts
import { defineInstrumentation } from "eve/instrumentation";
import { registerOTel } from "@vercel/otel";

export default defineInstrumentation({
  recordInputs: false,
  recordOutputs: false,
  functionId: "support-agent",
  setup: ({ agentName }) => registerOTel({ serviceName: agentName }),
});
```

**Per-call tags, narrowed by channel value.** `isChannel` narrows
`input.channel` to the imported channel's metadata projection
(`docs:67-87`, `channels/index.ts:141-146`):

```ts
import { defineInstrumentation, isChannel } from "eve/instrumentation";
import supportChannel from "./channels/support.js";

export default defineInstrumentation({
  events: {
    "step.started"(input) {
      if (!isChannel(input.channel, supportChannel)) return undefined;
      return {
        runtimeContext: {
          "support.channel_id": input.channel.metadata.channelId ?? "",
          "support.user_id": input.channel.metadata.triggeringUserId ?? "",
        },
      };
    },
  },
});
```

**Narrow by kind string.** When you do not want to import the channel value,
discriminate on `input.channel.kind === "channel:<name>"` (the slug is the
channel's filename under `agent/channels/`) or the framework kinds `http`,
`schedule`, `subagent` (`docs:97`, `channels/index.ts:68-74`):

```ts
"step.started"(input) {
  if (input.channel.kind !== "channel:slack") return undefined;
  return { runtimeContext: { "slack.team_id": input.channel.metadata.teamId ?? "" } };
}
```

## 5. Lifted from the repo

[VERIFY: no fixture] — no fixture or e2e suite authors `agent/instrumentation.ts`
(grep over `apps/fixtures` and `e2e` finds none). The authoritative example is
the guide's runtime-context snippet, verbatim from
`docs/guides/instrumentation.md:67-87`:

```ts
import { defineInstrumentation, isChannel } from "eve/instrumentation";
import supportChannel from "./channels/support.js";

export default defineInstrumentation({
  events: {
    "step.started"(input) {
      if (!isChannel(input.channel, supportChannel)) {
        return undefined;
      }

      return {
        runtimeContext: {
          "support.channel_id": input.channel.metadata.channelId ?? "",
          "support.user_id": input.channel.metadata.triggeringUserId ?? "",
        },
      };
    },
  },
});
```

`isChannel` narrowing is covered by a unit test
(`packages/eve/src/public/instrumentation/index.test.ts:37-93`), so the
narrowing path itself is CI-tested even though no fixture wires the file.

## 6. Durability & safety

- **App runtime, not the sandbox.** `setup` runs **once** at server startup in
  the app runtime, before agent code (`docs:6,45`); it never executes in a
  sandbox. Register your exporter here — not inside `step.started`.
- **No parking, no replay hazard.** Instrumentation never parks or requests
  input. `step.started` runs **per attempt** after the model input is
  assembled (`index.ts:91-95`); on a retried/replayed turn it may run again, so
  keep it **pure** — compute and return context only, no side effects.
- **Best-effort, can't break a turn.** A throwing or async-returning projector
  is caught, logged once, and its output ignored — a broken callback never
  fails the turn (`packages/eve/src/internal/instrumentation.ts:45-96`,
  `docs:139`).
- **Secrets via env.** Exporter API keys come from environment variables, never
  inlined in this file (project principle; `docs:166`).
- **Recording defaults to on.** `recordInputs`/`recordOutputs` default `true`,
  so full message history and outputs reach your backend. Set both `false` for
  sensitive, regulated, or production data, and confirm the exporter and its
  retention path are **approved** before enabling (`docs:8,55,57,143`).
- **`eve.*` is reserved.** Framework context (`eve.session.id`, `eve.turn.id`,
  `eve.channel.kind`, …) is injected automatically; authored `eve.`-prefixed
  keys are dropped and cannot override it (`index.ts:42-43`, `docs:116,120`).
- **`$eve.*` run tags are separate and automatic.** They live on the Vercel
  Workflow run (not OTel spans), are emitted whether or not this file exists,
  and **cannot be configured here** (`docs:118-141`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| adding `isEnabled: true` (or `enabled`) | just create the file | presence enables telemetry; there is no toggle (`docs:6`, `index.ts:133-135`) → [`anti-patterns.md#fabrication/invented-api`](../anti-patterns.md#fabricationinvented-api) |
| `serviceName: "my-agent"` hard-coded | `setup: ({ agentName }) => registerOTel({ serviceName: agentName })` | agent name is resolved at compile time from the project (`docs:45`, `index.ts:29-35`) |
| leaving `recordInputs`/`recordOutputs` on for PII/regulated data | set both `false` | defaults are `true` and ship full message history + outputs to your backend (`docs:51-55`) → [`anti-patterns.md#security/secret-leak`](../anti-patterns.md#securitysecret-leak) |
| inlining the exporter API key | read it from `process.env` | secrets come from env, never source (`docs:166`) → [`anti-patterns.md#security/secret-leak`](../anti-patterns.md#securitysecret-leak) |
| giving a subagent its own `agent/instrumentation.ts` | keep it at the root only | eve resolves it from the agent **root** directory only (`compiled-artifacts.ts:86-98`) → [`anti-patterns.md#subagent/root-only-slot`](../anti-patterns.md#subagentroot-only-slot) |
| doing async work / side effects in `step.started` | return `{ runtimeContext }` only | the callback is sync, runs per attempt, may replay; a thrown/Promise result is swallowed (`index.ts:125-127`, `internal/instrumentation.ts:74`) |
| returning `"eve.foo"` keys to override framework tags | use your own namespace (`"support.foo"`) | `eve.*` keys are reserved and dropped (`index.ts:42-43`) |
| `return { metadata: { … } }` from `step.started` | `return { runtimeContext: { … } }` | the result field is `runtimeContext`, not `metadata` (AI SDK v7 carries per-call attributes on runtime context) (`docs:63`, `index.ts:110-115`) |

## 8. Source references & never invent

- `docs/guides/instrumentation.md` — the authoritative guide: discovery,
  `setup`/`recordInputs`/`recordOutputs`/`functionId`, `step.started`,
  `isChannel`, trace hierarchy, and the separate `$eve.*` run tags.
- `packages/eve/src/public/instrumentation/index.ts:136-176` —
  `InstrumentationDefinition` + `defineInstrumentation` (the exact-shape guard).
- `packages/eve/src/public/instrumentation/index.ts:29-115` — `setup` context,
  `step.started` input (`session`/`turn`/`step`/`channel`/`modelInput`), and
  result (`runtimeContext`).
- `packages/eve/src/public/channels/index.ts:55-146` — `InstrumentationChannel`,
  `ChannelMetadataMap`, and `isChannel`.
- `packages/eve/src/internal/application/compiled-artifacts.ts:83-98` —
  root-only resolution of the file.
- `packages/eve/src/internal/instrumentation.ts:45-96` — best-effort
  projection (failures swallowed).

**Never invent:**

- No `isEnabled`/`enabled` field — the file's presence is the switch
  (`index.ts:133-135`, `docs:6`).
- No `name` field, no slug — it is a fixed-path singleton, one per root agent
  (`compiled-artifacts.ts:89-91`).
- The only accepted fields are `setup`, `recordInputs`, `recordOutputs`,
  `functionId`, `events` — `defineInstrumentation` rejects anything else
  (`index.ts:172-174`).
- `step.started` is the **only** event hook — there is no `step.completed`,
  `turn.*`, or `message.*` here (those are [hook](./hook.md) events)
  (`index.ts:120-128`).
- The result key is `runtimeContext`, returning a `JsonObject`; `eve.*` keys and
  non-JSON values are dropped (`index.ts:42-43,110-115`).
- You do **not** configure `$eve.*` tags or the Agent Runs dashboard here — they
  are framework-owned and automatic (`docs:118-141`). The sibling
  [`../foundations/observability.md`](../foundations/observability.md) is the
  companion reference for that surface.
