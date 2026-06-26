# agent-config — `defineAgent` runtime config

The `agent/agent.ts` block. Chooses the model and tunes reasoning, compaction,
packaging, and a few experimental knobs. It holds **no** instructions, tools, or
channels — those are their own slots.

## 1. Slot & import

- **Slot:** `agent/agent.ts` (root), or `agent/subagents/<id>/agent.ts` (child).
- **Import:** `import { defineAgent } from "eve";` — the bare package, **not**
  `eve/agent` or `eve/config` (`packages/eve/src/public/index.ts` re-exports it;
  helper at `packages/eve/src/public/definitions/agent.ts:36-40`).
- **Default export:** the object `defineAgent(...)` returns unchanged.
  `defineAgent` is a typed identity function — it exists only to enforce the
  shape (`agent.ts:36-40`).
- **Identity is path-derived.** The compiler reads `manifest.agentId` (package
  name or app-root basename); an authored `name`/`id` is a compile error
  (`agent.ts:18-24`, `exact.ts:5-7`). Never write a `name` field.

```ts title="agent/agent.ts"
import { defineAgent } from "eve";

export default defineAgent({
  model: "anthropic/claude-opus-4.8",
});
```

If you omit `agent.ts` entirely, eve synthesizes a config with the default model
`anthropic/claude-sonnet-4.6` (`shared/default-agent-model.ts:5`). The moment the
file exists, **`model` becomes required** (`core.ts:52-53`).

## 2. When to use

Author `agent.ts` whenever you want a model other than the default, or any
non-default runtime behavior (reasoning, compaction, packaging). For the
*always-on prompt* use `instructions.md` (see `./instructions.md`); for typed
actions use a tool (`./tool.md`). Per-tool approval and channel auth live in
their own slots, never here (`docs/agent-config.md:119-127`).

## 3. Definition contract

All fields optional except `model` (when the file exists)
(`docs/agent-config.md:105-117`, `shared/agent-definition.ts:174-215`):

| Field | Type | Req | Meaning |
| --- | --- | --- | --- |
| `model` | gateway id `string` \| AI-SDK `LanguageModel` | yes (when file present) | Turn model. String → gateway-routed; object → direct provider. |
| `description` | `string` | no | Subagent purpose; the parent reads it to delegate. Unused on root (`agent-definition.ts:176-180`). |
| `reasoning` | enum | no | Provider-agnostic reasoning effort (`agent-definition.ts:204-207`). |
| `modelOptions` | `{ providerOptions?: … }` | no | Provider-native option overrides forwarded to the model call (`core.ts:194`). |
| `modelContextWindowTokens` | `number` | no | Escape hatch when the gateway catalog has no window for the model. |
| `compaction` | `{ model?, modelContextWindowTokens?, thresholdPercent? }` | no | Summarize older turns; `thresholdPercent` default `0.9` (`agent-definition.ts:71-96`). |
| `experimental` | `{ workflow?: { world?: string } }` | no | Unstable. `workflow.world` is **root-only** (`normalize-manifest.ts:64-66`). |
| `outputSchema` | Standard Schema \| JSON Schema object | no | Task-mode return shape only (`agent-definition.ts:214`, `core.ts:87-88`). |
| `build` | `{ externalDependencies?: string[] }` | no | Packaging-only: keep listed packages external in hosted output (`core.ts:129-132`). |

`reasoning` is a closed enum: `"provider-default" | "none" | "minimal" | "low" |
"medium" | "high" | "xhigh"` — anything else throws (`core.ts:104-116`).

## 4. Patterns

**Direct provider — call the provider, not the gateway.** Pass a
provider-authored `LanguageModel`; install the AI-SDK provider package first
(`eve init` ships `ai`, not every provider) (`docs/agent-config.md:25-42`):

```ts title="agent/agent.ts"
import { anthropic } from "@ai-sdk/anthropic";
import { defineAgent } from "eve";

export default defineAgent({
  model: anthropic("claude-opus-4-8"), // hyphens: provider-native id
});
```

**Reasoning effort** — provider-agnostic enum forwarded to turn calls
(`docs/agent-config.md:47-61`):

```ts title="agent/agent.ts"
import { defineAgent } from "eve";

export default defineAgent({
  model: "openai/gpt-5.5",
  reasoning: "high",
});
```

**Compaction** — on by default; `thresholdPercent` is a fraction in `[0,1]`,
default `0.9`. Lower it to summarize sooner (`core.ts:223-235`):

```ts title="agent/agent.ts"
import { defineAgent } from "eve";

export default defineAgent({
  model: "anthropic/claude-opus-4.8",
  compaction: { thresholdPercent: 0.75 }, // 0.75, not 75
});
```

**Workflow world (root-only) + packaging.** Selects the Workflow SDK world
package backing durable session state; keep it external and put credentials in
env, not here (`docs/agent-config.md:79-103`):

```ts title="agent/agent.ts"
import { defineAgent } from "eve";

export default defineAgent({
  model: "anthropic/claude-opus-4.8",
  experimental: { workflow: { world: "@workflow/world-postgres" } },
  build: { externalDependencies: ["@workflow/world-postgres"] },
});
```

## 5. Lifted from the repo

Verbatim from `e2e/fixtures/agent-basic-runtime/agent/agent.ts` (a CI-tested
e2e fixture) — gateway string id plus the reasoning enum:

```ts
import { defineAgent } from "eve";

export default defineAgent({
  model: "openai/gpt-5.5",
  reasoning: "high",
});
```

Verbatim from `apps/fixtures/weather-agent/agent/agent.ts` — same gateway model,
with provider-native knobs routed through `modelOptions.providerOptions`:

```ts
import { defineAgent } from "eve";

export default defineAgent({
  model: "openai/gpt-5.5",
  modelOptions: {
    providerOptions: {
      openai: {
        reasoningEffort: "high",
        reasoningSummary: "auto",
      },
    },
  },
});
```

## 6. Durability & safety

- **App runtime, build-time capture.** `agent.ts` resolves at compile time; its
  values are baked into the compiled manifest. It is config, not an execution
  surface — it never parks and is not re-run per turn.
- **Re-run on replay:** nothing to replay here; the chosen `model` and
  `compaction` shape every turn's context, and `experimental.workflow.world`
  selects the durable backend that *stores* sessions (root-only).
- **Secrets:** provider API keys (and world credentials) live in
  `process.env`/runtime env vars, never in `agent.ts`
  (`docs/agent-config.md:101-103`). A `LanguageModel` is configured in code but
  still reads its key from the provider's env var.
- **Approval / outputSchema:** `outputSchema` only constrains task-mode runs
  (subagent, schedule, remote job); interactive turns ignore it unless the
  client supplies a per-message schema (`docs/agent-config.md:114`).

## 7. Common mistakes

| Bad | Good | Why |
| --- | --- | --- |
| `anthropic("claude-opus-4.8")` (dotted into a direct provider) | gateway `"anthropic/claude-opus-4.8"` **or** direct `anthropic("claude-opus-4-8")` | string id is gateway-routed and uses dots; a `LanguageModel` uses the provider's hyphenated native id (`docs/agent-config.md:40-42`). See `../anti-patterns.md` → `config/model-shape`. |
| `agent.ts` present, no `model` | add `model`, or delete the file to accept the default | the compiler throws once the file exists (`core.ts:52-53`). See `../anti-patterns.md` → `config/missing-required`. |
| `compaction: { thresholdPercent: 75 }` | `thresholdPercent: 0.75` | it is a fraction in `[0,1]`; `75` throws (`core.ts:223-235`). |
| `defineAgent({ name: "weather", temperature: 0.7 })` | drop `name`; use `modelOptions.providerOptions` for native knobs | identity is path-derived and extra keys are typed `never` (`exact.ts:5-7`). See `../anti-patterns.md` → `naming/authored-name-field`, `fabrication/invented-api`. |
| `experimental.workflow.world` on a subagent | author it only on the root `agent.ts` | the world is root-only (`normalize-manifest.ts:64-66`). See `../anti-patterns.md` → `subagent/root-only-slot`. |

## 8. Source references & never invent

- `docs/agent-config.md` — every field, gateway-vs-direct id, model routing.
- `packages/eve/src/public/definitions/agent.ts:36-40` — `defineAgent` identity helper.
- `packages/eve/src/shared/default-agent-model.ts:5` — `DEFAULT_AGENT_MODEL_ID = "anthropic/claude-sonnet-4.6"`.
- `packages/eve/src/internal/authored-definition/core.ts:52-53,104-116,194,211-235` — required `model`, reasoning enum, `modelOptions`/`compaction` validation.
- `packages/eve/src/shared/agent-definition.ts:174-215` — the full `PublicAgentDefinition` field shape.
- `packages/eve/src/public/definitions/exact.ts:5-7` — extra keys typed `never`.
- `packages/eve/src/compiler/normalize-manifest.ts:64-66` — `experimental.workflow` is rejected on subagents (root-only).

**Closed surface — do NOT invent.** `defineAgent` accepts only the fields in
section 3 (`ExactDefinition` makes any other key a compile error). There is **no**
top-level `temperature`, `maxTokens`, `apiKey`, `provider`, `tools`,
`instructions`, `channels`, `prompt`, `name`, or `id`. There is exactly one
`experimental` key today (`workflow.world`); treat it as unstable. Import
`defineAgent` from `eve`, never `eve/agent`.
