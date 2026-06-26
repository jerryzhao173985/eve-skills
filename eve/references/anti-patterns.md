# Anti-patterns — the canonical eve-authoring mistakes

Each entry is a `slug`, a `Bad | Good | Why`, and a source cite. The slugs are
referenced from the Hard rules in `SKILL.md`. Read this before writing or
reviewing any agent code; re-scan it as a checklist after.

The column grammar: **Bad** is the tempting wrong code, **Good** is the correct
form, **Why** is the one-sentence reason grounded in eve's behavior.

---

## naming/authored-name-field

Identity is path-derived; eve rejects an authored `name`/`id` at compile time
(`ExactDefinition` types extra keys as `never`) and at runtime.

| Bad | Good |
|---|---|
| `defineTool({ name: "get_weather", description, inputSchema, execute })` | `// file: agent/tools/get_weather.ts` → `defineTool({ description, inputSchema, execute })` |

**Why:** the filename `agent/tools/get_weather.ts` *is* the tool name
`get_weather`; adding `name` is a TypeScript error and would be rejected at
runtime anyway. Same for connections (`agent/connections/linear.ts` → `linear`),
skills, subagents. (`docs/reference/project-layout.md:9-19`)

## fabrication/invented-api

If a helper, field, config key, import path, or built-in tool is not exported
from `packages/eve/src/public/index.ts` (transitively) or documented in
`docs/**`, it does not exist.

| Bad | Good |
|---|---|
| `import { defineConnection } from "eve"` ; `defineAgent({ temperature: 0.7 })` ; `import { defineTool } from "eve"` | `import { defineMcpClientConnection } from "eve/connections"` ; `defineAgent({ model, modelOptions: { providerOptions: {...} } })` ; `import { defineTool } from "eve/tools"` |

**Why:** there is no generic `defineConnection`, no top-level `temperature`, and
`defineTool` lives at `eve/tools` not `eve`. Ground every API in the exports map;
mark anything you cannot ground `[VERIFY]` instead of guessing.
(`docs/reference/typescript-api.md:33-96`)

## config/missing-required

The root agent requires instructions; a declared subagent requires a
`description`.

| Bad | Good |
|---|---|
| an `agent/` with `agent.ts` but no `instructions.md` ; `agent/subagents/researcher/agent.ts` → `defineAgent({ model })` | add `agent/instructions.md` (the always-on prompt) ; subagent → `defineAgent({ description: "Investigate ambiguous questions.", model })` |

**Why:** the root system prompt is required; the parent reads a subagent's
`description` to decide when to delegate, so the compiler rejects a subagent that
omits it. (`docs/reference/project-layout.md:52,92-97`, `docs/subagents.mdx:38`)

## config/model-shape

`model` is required when `agent.ts` exists; the two id formats are not
interchangeable.

| Bad | Good |
|---|---|
| `defineAgent({ model: anthropic("claude-opus-4.8") })` (dotted id into a direct provider) | gateway: `defineAgent({ model: "anthropic/claude-opus-4.8" })` — OR — direct: `import { anthropic } from "@ai-sdk/anthropic"; defineAgent({ model: anthropic("claude-opus-4-8") })` |

**Why:** a bare string id is gateway-routed and uses dots
(`anthropic/claude-opus-4.8`); a direct provider model object uses the provider's
native hyphenated id (`claude-opus-4-8`) and needs that provider's package +
key. (`docs/agent-config.md:23-44`)

## tools/runtime-vs-sandbox

Tools run in the trusted app runtime; only shell/file built-ins act in the
sandbox.

| Bad | Good |
|---|---|
| assuming `process.env.STRIPE_KEY` is unavailable in a tool, or shelling out to read a sandbox file from inside `execute` | read `process.env` directly in `execute`; for sandbox files use `const sb = await ctx.getSandbox(); await sb.readTextFile({ path })` |

**Why:** a `defineTool` `execute` runs in the app runtime with full `process.env`
and `lib/` access; the sandbox is a separate isolated `/workspace` reached only
via `ctx.getSandbox()` or the built-in `bash`/`read_file`/… tools.
(`docs/concepts/security-model.md:17-21`, `docs/tools/overview.mdx:7`)

## hitl/ungated-side-effect

Omitted `approval` runs without a prompt, and an interrupted step re-runs — so an
ungated non-idempotent effect can double-fire.

| Bad | Good |
|---|---|
| `defineTool({ description: "Refund a charge.", inputSchema, async execute(i){ return refund(i) } })` | add `import { always } from "eve/tools/approval"` and `approval: always(),` — or make `refund` idempotent with an idempotency key |

**Why:** approval defaults to `never()`; a step interrupted mid-flight re-runs on
resume, so a charge/email/delete must be gated (`always()`/`once()`) or
idempotent. (`docs/tools/human-in-the-loop.md:36-39,57`, `docs/concepts/execution-model-and-durability.md:42-43`)

## security/secret-leak

Secrets live in `process.env` and never reach the sandbox or the model.

| Bad | Good |
|---|---|
| returning `{ apiKey: process.env.STRIPE_KEY }` from a tool, or writing a secret into `/workspace` | return only the result the model needs (`{ ok: true, last4 }`); keep the key in the app runtime; broker authenticated sandbox egress via network-policy `transform` |

**Why:** the model sees tool *results*, not credentials; tool outputs must be
JSON-serializable, minimized, and redacted, and the sandbox has no `process.env`.
(`docs/concepts/security-model.md:19-21,89-96`, `docs/tools/overview.mdx:80-82`)

## subagent/root-only-slot

`channels/` and `schedules/` exist only at the root; a subagent inherits nothing.

| Bad | Good |
|---|---|
| `agent/subagents/notifier/channels/slack.ts` ; expecting a subagent to see the root's `tools/` | put channels/schedules at the root only; give the subagent its OWN `tools/`, `skills/`, `sandbox/` under `agent/subagents/<id>/` |

**Why:** discovery treats a subagent directory as its own agent root; an absent
slot falls back to the framework default, not the root's version, and
`channels/`/`schedules/` are rejected inside a subagent.
(`docs/subagents.mdx:52-70`, `docs/reference/project-layout.md:54,62`)

## skills/weak-description

A skill's `description` is the routing hint the model matches on, not a label.

| Bad | Good |
|---|---|
| `--- description: Release skill ---` | `--- description: Use when the user needs a release checklist or changelog workflow. ---` |

**Why:** eve advertises the description to the model to decide when to
`load_skill`; write it as the task that should trigger activation. A flat skill
with no description falls back to a weak first-line hint. (`docs/skills.mdx:12-18,28`)

## channels/unverified-inbound

A custom channel is the front door; authenticate the raw body in constant time.

| Bad | Good |
|---|---|
| `if (sig === computed) {…}` ; trusting `body.principalId` as the caller identity | `crypto.timingSafeEqual(Buffer.from(sig), Buffer.from(computed))` ; derive identity only from the *verified* signature/token |

**Why:** a non-constant-time compare leaks the signature via timing, and a
body-supplied principal is attacker-controlled (cross-user impersonation).
(`docs/concepts/security-model.md:56-69`, `docs/channels/custom.mdx`)

## deploy/placeholder-auth

Routes fail closed; a scaffolded `placeholderAuth()` must be replaced before
prod.

| Bad | Good |
|---|---|
| shipping `agent/channels/eve.ts` with `auth: [placeholderAuth()]` to production | `import { vercelOidc } from "eve/channels/auth"; eveChannel({ auth: [vercelOidc()] })` (or `httpBasic`/`jwtHmac`/`oidc`/a custom `AuthFn`) |

**Why:** `placeholderAuth()` keeps a half-configured app closed in production;
real traffic needs a real `AuthFn`. Verify an unauthenticated prod request gets
`401`. (`docs/concepts/security-model.md:76-96`, `docs/guides/deployment.md:114-118`)

## state/subagent-isolation

`defineState` is conversation-scoped working memory that never crosses the
subagent boundary, and it is not a cross-session store.

| Bad | Good |
|---|---|
| expecting a subagent to read the parent's `defineState` value, or using `defineState` for data that must outlive the session | pass what the child needs in the `agent` tool's `message`; put cross-session/shared data in a connection or your own DB |

**Why:** every subagent (even a built-in `agent` copy) starts with fresh state;
`defineState` lives and dies with the session. (`docs/guides/state.md:66-72`)

## dynamic/non-inline-execute

A dynamic tool's `execute` must be written inline so the bundler can reconstruct
it across replay.

| Bad | Good |
|---|---|
| `defineTool({ inputSchema, execute: makeRunner(t) })` inside a `defineDynamic` resolver | `defineTool({ inputSchema, execute: ({ sql }) => runReadOnly(t.name, sql) })` (inline arrow) |

**Why:** the bundler transform only detects an inline function expression/arrow/
method; `execute: someFn` works on the first step but does not survive a
resume/replay. (`docs/guides/dynamic-capabilities.md:36-38`)

---

## Cross-cutting traps (no Hard-rule slug, still common)

- **`web_search` has no local executor** — it is provider-managed; calling it
  against a model that can't supply it fails. Override with `defineTool` if you
  need your own. (`docs/concepts/default-harness.md:47`)
- **`disableTool()` on an unknown slug is a build error, not a no-op** — the
  filename must match a real framework tool. (`docs/concepts/default-harness.md:80`)
- **Spreading a built-in keeps its wiring** — `defineTool({ ...writeFile, async execute(i,c){…} })`
  keeps the schema and framework state; a fresh `defineTool` for `todo` loses the
  durable state key. (`docs/concepts/default-harness.md:52-68`)
- **An `Authorization` header on a connection while `auth` is also set throws** —
  use one or the other. (report `05-connections.md`; `mcp-client.ts:376-382`)
- **A markdown schedule cannot park for input** — it runs in task mode to
  completion; use the `run` handler form if it must wait. (`docs/schedules.mdx:34,86`)
- **Don't rely on concurrent sends to one session behaving like an ordered
  queue** — send one turn, wait for `session.waiting`. (`docs/concepts/execution-model-and-durability.md:54-61`)
- **Evals live in app-root `evals/`, a sibling of `agent/`, never inside it.**
  (`docs/reference/project-layout.md:43`)
