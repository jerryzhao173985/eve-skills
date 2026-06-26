---
name: eve
description: Author a correct, idiomatic eve agent — a directory under agent/ that the eve framework compiles and runs as a durable backend AI agent. Use when the user asks to build, scaffold, extend, debug, or review an eve agent: a tool, skill, channel (Slack/Discord/GitHub/Linear/custom), MCP/OpenAPI connection, sandbox, subagent, schedule, hook, eval, durable state, human-in-the-loop approval, or deployment. Triggers: 'eve', 'eve agent', 'defineAgent', 'defineTool', 'eve/tools', 'agent/instructions.md', 'eve dev', 'eve init', 'durable agent'. Scope: authoring the agent/ directory and verifying it against eve's public API. Out of scope: changing the eve framework source itself (that is product work on packages/eve, not agent authoring). This file is an orchestrator — load the references/ named in the routing table; SKILL.md alone is insufficient.
---

## Mission

This skill is an **adapter** that teaches an agent how to author a correct, idiomatic, production-grade **eve agent**. It is not a copy of the eve documentation. It tells you what to read, what the public API surface is, what is authoritative, and how to verify that a generated agent actually compiles and runs the way eve expects.

eve is a **filesystem-first framework for durable backend AI agents**. You author an agent as a *directory on disk* — `agent/agent.ts`, `agent/instructions.md`, `agent/tools/`, `agent/channels/`, and so on — and eve discovers that structure, compiles it into a versioned manifest, and runs a **durable** model→tool loop that survives crashes, redeploys, and day-long pauses. The same agent runs locally, on Vercel, and on a plain Node host.

Two mental anchors govern everything you write:

1. **The filesystem is the configuration.** A file's *location* says what it does; its *path* gives it a name. You never write a `name`/`id` field — identity is derived from the path and eve *rejects* an authored `name` at both compile time and runtime. (`docs/reference/project-layout.md:9-19`; `packages/eve/src/public/definitions/exact.ts`)
2. **Durable by default.** Every turn runs as a durable workflow; completed steps never re-run, parked work (approvals, OAuth, subagents) resumes exactly where it left off, and a step interrupted mid-flight **re-runs** — so any non-idempotent side effect (a charge, an email) must be idempotent or gated behind approval. (`docs/concepts/execution-model-and-durability.md:42-51`)

In scope: authoring `agent/**` and `evals/**`, and verifying them. Out of scope: editing the eve framework itself (`packages/eve/**`) — that is framework development, not agent authoring; do not conflate the two.

## Setup

Scaffold a fresh agent (installs deps, inits Git, starts the dev UI):

```bash
npx eve@latest init my-agent          # new project in ./my-agent
npx eve@latest init .                  # add eve to an existing package.json project
npx eve@latest init my-agent --channel-web-nextjs   # also add a Next.js Web Chat app
```

The minimal runnable agent is **two files** (`docs/getting-started.mdx:68-105`):

```ts title="agent/agent.ts"
import { defineAgent } from "eve";

export default defineAgent({
  model: "anthropic/claude-sonnet-4.6", // gateway id; routes through Vercel AI Gateway
});
```

```md title="agent/instructions.md"
You are a concise assistant. Use tools when they are available.
```

`agent.ts` is optional (the default model is `anthropic/claude-sonnet-4.6`); **`instructions.md` is required on the root agent**. A model credential must be set before running: a gateway model id needs `AI_GATEWAY_API_KEY` (or `vercel link` for OIDC); a direct provider model (`anthropic("claude-opus-4-8")` from `@ai-sdk/anthropic`) needs that provider's key. (`docs/getting-started.mdx:13-18`, `docs/agent-config.md:23-44`)

Run and verify:

```bash
npx eve dev            # local HMR server + interactive terminal UI (bare `eve` == `eve dev`)
npx eve dev --no-ui    # headless/controllable mode for verification
npx eve info           # print the discovered surface + discovery diagnostics — run this FIRST when puzzled
npx eve build          # compile .eve/ artifacts + host output
```

Every eve app exposes the same stable HTTP API on the built-in **eve channel** (mounted even with no `agent/channels/eve.ts`): `POST /eve/v1/session` (start), `POST /eve/v1/session/:id` (follow-up with the `continuationToken`), `GET /eve/v1/session/:id/stream` (NDJSON), `GET /eve/v1/info`, `GET /eve/v1/health`. (`docs/getting-started.mdx:137-182`, `docs/channels/eve.mdx`)

## Import rules

Author against the **public subpath exports of the `eve` package only**. Each `define*` helper has one canonical import path. Never import from `eve/dist/...`, `eve/src/...`, or any internal path — the public surface is `packages/eve/src/public/index.ts` and the package `exports` map. (`docs/reference/typescript-api.md:6-8,68-96`)

| Import from | Holds |
|---|---|
| `eve` | `defineAgent`, `defineRemoteAgent`, agent config + reasoning/workflow types |
| `eve/tools` | `defineTool`, `defineDynamic`, `disableTool`, `ExperimentalWorkflow`, `toolResultFrom`, `Approval` types; the sandbox-tool factories `defineBashTool`/`defineGlobTool`/`defineGrepTool`/`defineReadFileTool`/`defineWriteFileTool` (author a custom-named, sandbox-backed tool) |
| `eve/tools/defaults` | the built-in tools as plain values (`bash`, `readFile`, `writeFile`, `glob`, `grep`, `webFetch`, `webSearch`, `todo`, `loadSkill`) — spread to wrap |
| `eve/tools/approval` | `always`, `once`, `never` |
| `eve/connections` | `defineMcpClientConnection`, `defineOpenAPIConnection`, `defineInteractiveAuthorization`, connection error classes |
| `eve/channels` | `defineChannel`, route verbs `GET`/`POST`/`PUT`/`PATCH`/`DELETE`/`WS`, `createWebSocketUpgradeServer` |
| `eve/channels/eve` | `eveChannel` (the default HTTP channel) |
| `eve/channels/<platform>` | `slackChannel`, `discordChannel`, `githubChannel`, `linearChannel`, `telegramChannel`, `twilioChannel`, `teamsChannel` |
| `eve/channels/auth` | route auth — `localDev`, `vercelOidc`, `vercelSubject`, `placeholderAuth`, `httpBasic`, `oidc`, `jwtHmac`, `jwtEcdsa`, `none`, `routeAuth`, `UnauthenticatedError`/`ForbiddenError`, `createUnauthorizedResponse`, `createIpAllowList`, the `verify*` primitives |
| `eve/agents/auth` | outbound auth for `defineRemoteAgent` — `vercelOidc`, `bearer`, `basic` |
| `eve/skills` | `defineSkill`, `defineDynamic` |
| `eve/instructions` | `defineInstructions`, `defineDynamic` |
| `eve/hooks` | `defineHook` |
| `eve/schedules` | `defineSchedule` |
| `eve/context` | `defineState`, session/state types |
| `eve/sandbox` | `defineSandbox`, `defaultBackend`; backends from `eve/sandbox/vercel`, `eve/sandbox/docker`, `eve/sandbox/microsandbox`, `eve/sandbox/just-bash` |
| `eve/instrumentation` | `defineInstrumentation`, `isChannel` |
| `eve/evals`, `eve/evals/expect`, `eve/evals/reporters`, `eve/evals/loaders` | `defineEval`, `defineEvalConfig`; `includes`/`equals`/`matches`/`similarity`; `Braintrust`/`JUnit`; `loadJson`/`loadYaml` |
| `eve/react`, `eve/vue`, `eve/svelte` | `useEveAgent` |
| `eve/next`, `eve/nuxt`, `eve/sveltekit` | framework bundler plugins (`withEve`, the Nuxt module, the SvelteKit Vite plugin) |
| `eve/client` | `Client`, `ClientSession` (typed HTTP client for scripts/server/tests) |

`zod` and `ai` are normal project dependencies the scaffold installs; provider packages (`@ai-sdk/anthropic`, `@ai-sdk/openai`) are installed only when you import a direct provider model.

## Source-of-truth rules

Joint-read **code and docs**; on any conflict, **code wins** and you log the divergence.

- **Canonical public API (code, wins on conflict):** `packages/eve/src/public/index.ts` is the *only* public contract — every exported helper, type, and re-export. If a name is not exported there (transitively), **it is not public and you may not import it**. The package also ships its full docs at `node_modules/eve/docs/**` once installed — read those locally rather than guessing. (`docs/reference/typescript-api.md:6-8`)
- **Authoring slots (code):** `packages/eve/src/discover/grammar.ts` + `packages/eve/src/discover/filesystem.ts` are the source of truth for *which directory/file names are legal* and the slug charset for each slot. `docs/reference/project-layout.md` is the readable mirror.
- **Runtime config shape (code):** `packages/eve/src/public/definitions/agent.ts` (`AgentDefinition`) and `packages/eve/src/shared/agent-definition.ts` define exactly what `defineAgent` accepts.
- **Built-in tools + harness (code+docs):** `packages/eve/src/runtime/framework-tools/index.ts` lists every built-in tool; `docs/concepts/default-harness.md` is the readable list and override/disable contract.
- **Docs (prose, cited not invented):** `docs/**` (or `node_modules/eve/docs/**`) — read for "when to use", semantics, and worked examples. A docs claim that contradicts the exports map or a `define*` type is a docs bug; trust the code.
- **Verification oracle:** `eve info` (the discovered surface + diagnostics), `tsc`/`pnpm typecheck`, and the `.eve/` build artifacts (`.eve/compile/compiled-agent-manifest.json`, `.eve/discovery/diagnostics.json`). See `references/verification.md`.

## The `define*` surface (the authoring slate)

Every authored file has the **same shape**: import a `define*` helper, default-export the result. Identity comes from the path — **no `name` field, ever.**

| Slot (path) | Helper / import | What it is |
|---|---|---|
| `agent/agent.ts` | `defineAgent` from `eve` | model + runtime config (root requires `model`; subagents require `description`) |
| `agent/instructions.md` \| `.ts` \| `instructions/` | `defineInstructions` from `eve/instructions` | the always-on system prompt (required on root) |
| `agent/tools/<name>.ts` | `defineTool` / `defineDynamic` from `eve/tools` | a typed action the model can call (app runtime) |
| `agent/skills/<name>.md` \| `<name>/SKILL.md` \| `<name>.ts` | `defineSkill` from `eve/skills` | a load-on-demand procedure (progressive disclosure) |
| `agent/connections/<name>.ts` | `defineMcpClientConnection` / `defineOpenAPIConnection` from `eve/connections` | external MCP/OpenAPI server surfaced as tools |
| `agent/channels/<name>.ts` | `defineChannel` / `eveChannel` / `slackChannel` … from `eve/channels[/<platform>]` | an inbound/outbound platform adapter (root-only) |
| `agent/sandbox.ts` \| `agent/sandbox/sandbox.ts` | `defineSandbox` from `eve/sandbox` | the agent's one isolated `/workspace` bash env |
| `agent/hooks/<slug>.ts` | `defineHook` from `eve/hooks` | observe-only stream-event subscribers |
| `agent/schedules/<name>.ts` \| `<name>.md` | `defineSchedule` from `eve/schedules` | a cron job (root-only) |
| `agent/subagents/<id>/` | `defineAgent` / `defineRemoteAgent` | a specialist child agent (inherits nothing) |
| `agent/instrumentation.ts` | `defineInstrumentation` from `eve/instrumentation` | OTel/telemetry (root-only, runs first) |
| `agent/lib/**` | (plain modules) | shared import-only code; never mounted to the workspace |
| anywhere in runtime code | `defineState` from `eve/context` | typed durable per-session memory |
| `evals/*.eval.ts` + `evals/evals.config.ts` | `defineEval` / `defineEvalConfig` from `eve/evals` | scored checks (app-root `evals/`, *sibling* of `agent/`) |

## Authoring pipeline & discipline

For any non-trivial agent, work the pipeline in `references/pipeline.md`: **(1)
Frame & scaffold → (2) Compose components → (3) Wire & make durable → (4)
Verify**, with a gate at each boundary (`eve info` clean → `tsc` clean → Hard
rules hold → eval/turn passes). `pipeline.md` also defines the **discipline**
(source-first grounding, cite-or-`[VERIFY]`, the reflexive audit) and the
**structure** every reference follows. Read it first when building something
real; it is the spine the component files hang off.

The reference tree:

- `references/pipeline.md` — the workflow + discipline + the component-file contract.
- `references/components/` — one disciplined file per building block (start at `components/index.md`, the catalog + "reach for the lightest" matrix).
- `references/foundations/` — cross-cutting rules a correct agent must always obey.
- `references/examples/` — whole-agent composition exemplars.
- `references/client-and-frontend.md` — consuming the agent (HTTP API, `eve/client`, `useEveAgent`).
- `references/anti-patterns.md` and `references/verification.md` — the canonical mistakes and the proof chain.

## When to Load References

Progressive disclosure is the contract. **Load a reference only at the gate it serves**; do not pre-load. SKILL.md routes; the references carry the manual.

| When you are… | Load |
|---|---|
| Building anything non-trivial — the workflow, gates, grounding discipline, and file structure | `references/pipeline.md` |
| Choosing which building block to use (the catalog + lightest-fit matrix) | `references/components/index.md` |
| Authoring `agent.ts` (model, reasoning, compaction, workflow world, task `outputSchema`) | `references/components/agent-config.md` |
| Writing the always-on system prompt | `references/components/instructions.md` |
| Writing a tool (`inputSchema`, `execute(ctx)`, `outputSchema`, `toModelOutput`, overriding/disabling a built-in) | `references/components/tool.md` |
| A tool set that depends on the caller/tenant/external data at runtime | `references/components/dynamic-tool.md` |
| Gating a tool/connection on a human, or `ask_question`; approval policies, pause/resume, replay-safety | `references/components/approval.md` |
| On-demand procedures: flat/packaged/`defineSkill`, progressive disclosure, `load_skill`, `ctx.getSkill` | `references/components/skill.md` |
| Per-caller instructions or loadable skills resolved at runtime (`defineDynamic`) | `references/components/dynamic-context.md` |
| Wiring an MCP server (auth, Vercel Connect, interactive OAuth, filters, `requireAuth`) | `references/components/mcp-connection.md` |
| Wiring an OpenAPI/Swagger service (operations, path params, baseUrl, auth, approval) | `references/components/openapi-connection.md` |
| Overriding the default HTTP channel's route auth | `references/components/eve-channel.md` |
| Reaching Slack/Discord/GitHub/Linear/Telegram/Twilio/Teams | `references/components/platform-channel.md` |
| Building a custom channel (`defineChannel`: routes/events/send/receive/metadata/fetchFile/WS) | `references/components/custom-channel.md` |
| Configuring the sandbox (backends, `bootstrap`/`onSession`, network policy, seeding, `ctx.getSandbox()`) | `references/components/sandbox.md` |
| Delegating: the built-in `agent` tool, declared subagents, fan-out | `references/components/subagent.md` |
| Calling another *deployed* eve agent as a subagent (`defineRemoteAgent`, `eve/agents/auth`) | `references/components/remote-agent.md` |
| Letting the model orchestrate its subagents from code (the opt-in experimental `Workflow` tool) | `references/components/dynamic-workflow.md` |
| Running on a cron cadence (`markdown` vs `run`, UTC cron, dev dispatch) | `references/components/schedule.md` |
| Observing stream events (audit, metrics, persistence) | `references/components/hook.md` |
| Exporting OpenTelemetry traces from the agent (`agent/instrumentation.ts`: `defineInstrumentation`) | `references/components/instrumentation.md` |
| Durable per-session memory (`defineState`) | `references/components/state.md` |
| Writing/running evals (`defineEval(test(t))`, three assertion surfaces, judges, severity) | `references/components/eval.md` |
| Deciding what file goes where, flat vs nested, the subagent boundary, what reaches the workspace | `references/foundations/project-layout.md` |
| Securing inbound routes (the auth walk, verifiers, `vercelSubject`) and outbound tool/connection sign-in (`ctx.getToken`, Vercel Connect) | `references/foundations/auth-and-route-protection.md` |
| Observing the agent: the zero-config Agent Runs dashboard, `$eve.*` workflow run tags, the trace hierarchy, debugging | `references/foundations/observability.md` |
| Building the mental model of eve's durable-agent architecture — the ten recurring design patterns and each one's authoring consequence | `references/foundations/design-patterns.md` |
| Reasoning about sessions/turns/steps, replay, parked work, continuation tokens, compaction | `references/foundations/execution-and-durability.md` |
| Shipping: `eve build`/`start`/`deploy`, env/secrets, sandbox backend per env, route auth, trust boundary, pre-prod checklist | `references/foundations/security-and-deployment.md` |
| Calling the agent from a script/server (`eve/client`) or a browser (`useEveAgent` + Next/Nuxt/SvelteKit); stream events | `references/client-and-frontend.md` |
| About to write or review any agent code — the canonical mistakes and their fixes | `references/anti-patterns.md` |
| Confirming a generated agent is correct (`eve info`, typecheck, manifest, `[VERIFY]` discipline) | `references/verification.md` |
| Wanting a complete, annotated end-to-end agent to model after | `references/examples/acme-support.md` |

## Hard rules

These are load-bearing invariants. Violating one produces an agent that won't compile, won't run, or leaks. Each links an anti-pattern slug in `references/anti-patterns.md`.

- **Never author a `name`/`id` field on any `define*`.** Identity is path-derived; eve rejects extra keys at compile time (`ExactDefinition`) and runtime. `agent/tools/get_weather.ts` *is* the tool `get_weather`; the filename must be a legal slug (tools: `^[a-zA-Z][a-zA-Z0-9_-]{0,63}$`). — `naming/authored-name-field` (`docs/reference/project-layout.md:9-19`)
- **If it is not exported from `packages/eve/src/public/index.ts`, it does not exist.** Do not invent helpers, fields, config keys, or import paths. Ground every API you use in the exports map or a `define*` type; mark anything you cannot ground `[VERIFY]`. — `fabrication/invented-api`
- **`instructions.md` (or `.ts`/`instructions/`) is required on the root agent; a declared subagent's `agent.ts` must export a `description`.** — `config/missing-required`
- **Tools run in the app runtime, not the sandbox.** A `defineTool` `execute` has full `process.env` and `lib/` access; only `bash`/`read_file`/`write_file`/`glob`/`grep` (and the sandbox handle) act inside `/workspace`. Never assume a tool runs sandboxed. — `tools/runtime-vs-sandbox` (`docs/concepts/security-model.md:17-21`)
- **Gate every consequential side effect on approval, or make it idempotent.** Omitted `approval` defaults to `never()` (runs without a prompt). A step that re-runs on resume will re-fire a non-idempotent effect; put charges/emails/deletes behind `always()`/`once()` or an idempotency key. — `hitl/ungated-side-effect` (`docs/tools/human-in-the-loop.md:36-39,57`)
- **Secrets stay in `process.env`, never passed to the sandbox or returned to the model.** Route privileged calls through tools/connections; the model sees tool *results*, never credentials. Tool outputs must be JSON-serializable and minimized/redacted. — `security/secret-leak` (`docs/concepts/security-model.md`)
- **`model` is required when `agent.ts` exists.** A bare string id (`"anthropic/claude-opus-4.8"`) is gateway-routed; a provider `LanguageModel` instance is direct. Don't mix the two id formats (gateway uses `anthropic/claude-opus-4.8`; direct Anthropic uses `claude-opus-4-8`). — `config/model-shape` (`docs/agent-config.md:20-44`)
- **`channels/` and `schedules/` are root-only.** Declared subagents cannot author them, and a subagent inherits *nothing* from the root. — `subagent/root-only-slot` (`docs/subagents.mdx:52-68`)
- **A skill's `description` is a routing hint, not a label.** Write it as the task that should trigger activation. Skill bodies load on demand via `load_skill`; they add instructions, never a new execution surface. — `skills/weak-description` (`docs/skills.mdx:12-18`)
- **A custom channel must verify inbound signatures in constant time and never trust body-supplied identity.** — `channels/unverified-inbound` (`docs/concepts/security-model.md:56-69`)
- **Replace `placeholderAuth()` before production.** Routes fail closed (401) by default; a half-configured app must stay closed. — `deploy/placeholder-auth` (`docs/concepts/security-model.md:76-96`)
- **`defineState` never crosses the subagent boundary**, and dynamic-tool `execute` **must be an inline function** (the bundler reconstructs it across replay; `execute: myFn` silently breaks on resume). — `state/subagent-isolation`, `dynamic/non-inline-execute` (`docs/guides/state.md:66-69`, `docs/guides/dynamic-capabilities.md:36-38`)

## Anti-fabrication rules

- **Verify before you assert.** Prop names, config keys, import paths, tool names, stream-event names — ground each in `public/index.ts`, a `define*` type, or `docs/**`. The source is the types file, not your memory of "how frameworks usually work."
- **Mark unverifiable facts `[VERIFY]` and report blockers** rather than guessing. A `[VERIFY]` marker is cheap; an invented config key that silently no-ops is expensive.
- **Joint-read code and docs; code wins on conflict.** Log the divergence so it can be fixed.
- **Prefer the public surface over internals.** The agent you author can only import what the `eve` package exports; never reach into `dist/` or `src/` internals.
- **Do not invent slots, fields, variants, or built-in tools.** If `grammar.ts` does not recognize the directory, or `public/index.ts` does not export the helper, it does not exist.

## Final checks

After authoring or editing an eve agent:

1. **Run `eve info`** (or `eve build`) and read the diagnostics. Confirm every file you wrote was discovered in the slot you intended and that there are zero error diagnostics. Discovery surfaces typos and slot collisions faster than booting the server. (`docs/reference/project-layout.md:114-116`)
2. **Typecheck** (`tsc --noEmit` / `pnpm typecheck`). `ExactDefinition` turns a stray `name:` or unknown config key into a compile error.
3. **Cite each non-obvious choice** to its source (`packages/eve/src/public/...:line` or `docs/...:line`), and **list every open `[VERIFY]` marker** with what could not be grounded.
4. **Re-check the Hard rules** against what you wrote: no `name` fields, required slots present, side effects gated or idempotent, secrets not leaked, `channels/`/`schedules/` only at root, signatures verified on custom channels.
5. If you exercised behavior, **drive a real turn** (`eve dev --no-ui` → `POST /eve/v1/session` → stream) or **write an eval** (`references/components/eval.md`); a passing eval proves the agent booted, accepted a request, and produced the asserted result.

State plainly what was built, what was verified and how, and what remains `[VERIFY]`. Never claim an agent works without having run `eve info`/typecheck (and ideally a turn) against it.
