# Design patterns — the reusable architecture of a durable backend agent

eve's thesis is that **an agent has a shape**. Instead of one opaque config
object plus a pile of glue code, every concern — instructions, tools, skills,
connections, channels, sandbox, subagents, schedules — has a fixed home on disk,
and a small set of architectural decisions recur everywhere. Those decisions are
not eve trivia; they are the *generic patterns* for building any durable backend
AI-agent system: how to give capabilities identity, how to make a model→tool
loop survive a crash, how to keep secrets away from the model, how to pause for a
human for three days at zero cost, how to ship an update to a conversation that
is already a week old. This file names the ten patterns an author should
recognize, explains the problem each one solves, points at where eve implements
it in source, and states the **authoring consequence** — the thing you do
differently because the pattern is true. Read this once to build the mental
model; the component and foundation references apply each pattern in detail.

Terms used throughout (consistent with the rest of the skill): **app runtime**
(the trusted side where your Node code and secrets live), **sandbox** (the
isolated `/workspace` shell), **durable session** (the long-lived conversation),
**turn** (one user message and the work it triggers), **step** (one model call +
its tool calls, the atomic durable checkpoint), **path-derived identity** (the
file path is the name), **progressive disclosure** (advertise capabilities,
load bodies on demand).

---

## 1. The filesystem IS the interface; identity is path-derived

**Definition.** A capability's *location* declares what it is and its *path*
gives it a name. There is no `name`/`id` field and no central registry.

**Why it matters.** Agent systems accumulate dozens of tools, prompts, and
integrations. A registry you maintain by hand drifts out of sync with reality;
duplicate or stale names cause silent misrouting. Deriving identity from the path
makes the directory tree the single source of truth — adding a file *is*
registering the capability, and a rename *is* a re-identification.

**How eve implements it.** The filename slug is the model-facing tool name
verbatim, with no override and no normalization
(`packages/eve/src/discover/grammar.ts:103-107`). Authoring a `name` is rejected
twice: the compile-time `ExactDefinition` type makes any extra key a `never`
(`packages/eve/src/public/definitions/exact.ts:5-7`), and runtime normalization
rejects it through an allowlist that omits `name`
(`packages/eve/src/internal/authored-definition/core.ts:30-51`).

**Authoring consequence.** Name things by where you put them —
`tools/get_weather.ts` → tool `get_weather`, `connections/linear.ts` → connection
`linear`. Never add a `name` field; to rename, move the file. See
[`./project-layout.md`](./project-layout.md) for the full slot table and charset
rules.

---

## 2. Compile = serializable-only; resolve = live

**Definition.** The build emits a manifest holding *only* serializable metadata;
every live callback is re-imported at runtime from a generated module map.

**Why it matters.** A durable session may outlive the deployment that started it.
If behavior (a tool's `execute`, a connection's auth) were frozen into the
durable state, a week-old conversation could never adopt a bug fix. Splitting
"what is portable" from "what is live code" lets the manifest stay a clean,
versioned artifact while behavior is always the *current* deployment's.

**How eve implements it.** Normalization stores a `ModuleSourceRef`, not a
function — each tool is compiled to `sourceKind: "module"` plus its path
(`packages/eve/src/compiler/normalize-tool.ts:70,85`). The compiler generates
`module-map.mjs`, an ESM file that statically imports every authored module
(`packages/eve/src/compiler/artifacts.ts:134`, `compiler/module-map.ts`). At
runtime the resolvers re-attach the live handlers from that map — e.g. a dynamic
tool's event handlers "are not called here — they run later at runtime"
(`packages/eve/src/runtime/resolve-dynamic-tool.ts:11-17`).

**Authoring consequence.** Keep authored modules importable and side-effect-free
at load time; the compiler imports them. Treat the manifest as derived output you
never edit. This split is *why* deployment adoption works — see
[`../pipeline.md`](../pipeline.md) and
[`./execution-and-durability.md`](./execution-and-durability.md).

---

## 3. Durable step results ARE the database

**Definition.** There is no separate session store. The Workflow SDK's recorded
step output *is* the persistence boundary for all session memory.

**Why it matters.** Bolting a database onto an agent loop forces you to reconcile
two sources of truth (the in-flight loop and the saved state) and to invent your
own crash-recovery semantics. If the durable execution engine already records
each step's result, that record can *be* the memory — durability comes for free,
and replay is exact.

**How eve implements it.** Each session-mutating step returns a
`DurableSessionState`; "Workflow step results are the atomic persistence boundary
for session program memory" (`packages/eve/src/execution/durable-session-store.ts:5-6,52`).
The loop is split into a long-lived **driver**
(`packages/eve/src/execution/workflow-entry.ts:77`), a per-turn child
(`packages/eve/src/execution/turn-workflow.ts:33`), and the atomic **`turnStep`**
(`packages/eve/src/execution/workflow-steps.ts:104`). The harness owns the loop —
the AI SDK runs with `stopWhen: isStepCount(1)`
(`packages/eve/src/harness/tool-loop.ts:701`), so there is exactly **one model
call per durable step**.

**Authoring consequence.** Don't stand up your own DB for conversation state; use
`defineState`, which rides in the snapshot. And because an interrupted step
re-runs, make external side effects idempotent or approval-gate them — the core
durability rule covered in
[`./execution-and-durability.md`](./execution-and-durability.md).

---

## 4. The app-runtime ↔ sandbox trust boundary

**Definition.** A hard line separates the trusted app runtime (your code,
`process.env`, secrets) from the isolated sandbox (shell, `/workspace`); secrets
never cross it, and the model never holds a credential.

**Why it matters.** A model that can run shell commands is a model that can be
prompt-injected into exfiltrating whatever it can reach. Putting secrets and
network on the *trusted* side and giving the model only an isolated shell + tool
results contains that blast radius structurally, not by hoping the prompt holds.

**How eve implements it.** Tools, model calls, connections, state, and durable
execution run in the app runtime; only shell commands run in the sandbox. Even
`bash`/`write_file` live in the app runtime and *proxy* into the sandbox; the
model "sees tool definitions and results, never your secrets"
(`docs/concepts/security-model.md`). Connection credentials are brokered at the
sandbox firewall so they never enter `/workspace`.

**Authoring consequence.** Read secrets from `process.env` inside a tool's
`execute` and return only the result the model needs; never echo a credential
into a tool output or a sandbox file. See
[`./security-and-deployment.md`](./security-and-deployment.md) and
[`../components/sandbox.md`](../components/sandbox.md).

---

## 5. Progressive disclosure + prompt-cache stability

**Definition.** Skills advertise a one-line description in the system prompt;
their bodies load on demand via `load_skill`. The system prompt stays **identical
across the session** so the provider prompt cache holds.

**Why it matters.** Inlining every procedure into the system prompt bloats it,
buries the relevant instruction, and — worst for cost/latency — changes the
prompt every turn, busting the prompt cache. Advertising descriptions and
delivering bodies as tool results keeps the cached prefix stable while still
giving the model deep capability when it asks.

**How eve implements it.** The prompt is composed "without flattening skills into
always-on instructions" (`packages/eve/src/runtime/prompt/compose.ts:28`). Each
skill is advertised as one line —
`- <name>: <description> (path: /workspace/skills/<name>/SKILL.md)`
(`packages/eve/src/execution/skills/instructions.ts:40-41`) — and the model pulls
a body in with the built-in `load_skill` tool
(`packages/eve/src/runtime/framework-tools/skill.ts:71`). Loaded bodies arrive as
tool results, not prompt edits.

**Authoring consequence.** Write a sharp, trigger-rich one-line `description` on
each skill (it is all the model sees up front), and keep the body in `SKILL.md`.
Never try to force a skill body into `instructions.md`. See
[`../components/skill.md`](../components/skill.md).

---

## 6. Protocol-named definitions over a protocol-agnostic core

**Definition.** Authors choose a factory named for the protocol they target; one
shared client/auth/approval spine sits behind all of them.

**Why it matters.** "Define a connection" hides which protocol you are speaking
and forces a discriminator field the type system can't check well. Naming the
factory for the protocol makes the author's intent explicit and lets the *core*
stay protocol-agnostic, so auth, approval, and tool surfacing are written once.

**How eve implements it.** `defineMcpClientConnection`
(`packages/eve/src/public/definitions/connections/mcp.ts:93`) and
`defineOpenAPIConnection`
(`packages/eve/src/public/definitions/connections/openapi.ts:113`) each stamp the
protocol via a symbol, defaulting to MCP
(`packages/eve/src/public/definitions/connections/protocol.ts:11,32-39`). The only
other protocol-aware seam is `registry.getClient`, which picks
`McpConnectionClient` vs `OpenApiConnectionClient`
(`packages/eve/src/runtime/connections/registry.ts:26-40`); everything else flows
through the shared `ConnectionClient` interface
(`packages/eve/src/runtime/connections/types.ts:432`).

**Authoring consequence.** Pick the factory by protocol — never reach for a
generic "connection." This generalizes (CLAUDE.md principle 6): name a definition
for what it targets (`defineMcpClientConnection`, not `defineConnection`). See
[`../components/mcp-connection.md`](../components/mcp-connection.md) and
[`../components/openapi-connection.md`](../components/openapi-connection.md).

---

## 7. Fail-closed defaults

**Definition.** When configuration is missing or replay is ambiguous, eve chooses
the *safe* outcome — deny, require approval, reject — not the permissive one.

**Why it matters.** A half-configured agent is the normal state during
development and the dangerous state in production. Defaults that fail *open* turn
an unfinished auth setup or a dropped approval record into a silent security hole.
Defaults that fail *closed* turn the same gap into a loud, obvious 401 or an
approval prompt.

**How eve implements it.** Route auth walks the `AuthFn` list and, if none
admits the request, returns a 401 `www-authenticate` challenge rather than
allowing through (`packages/eve/src/public/channels/auth.ts:524`); `placeholderAuth()`
deliberately throws a 401 in production so a scaffold can't serve real users
unguarded (`auth.ts:539`). A dynamic tool replayed without its registered
approval step function defaults to requiring approval —
`return () => "user-approval"`
(`packages/eve/src/context/build-dynamic-tools.ts:77`). An unknown channel adapter
kind throws on rehydration instead of guessing
(`packages/eve/src/runtime/channels/registry.ts:127-128`).

**Authoring consequence.** Expect 401s until you wire real route auth; replace
`placeholderAuth()` before production. Trust that a missing approval gate denies
rather than slips through. See
[`./auth-and-route-protection.md`](./auth-and-route-protection.md) and
[`../components/approval.md`](../components/approval.md).

---

## 8. Durable pause/resume as a first-class primitive

**Definition.** Waiting — for a human approval, an `ask_question`, an interactive
OAuth sign-in, a subagent — is a structured *park*: the workflow suspends with
zero compute, durably, for seconds or days, then resumes exactly where it left
off.

**Why it matters.** Most agent frameworks treat human-in-the-loop as an
afterthought: hold a request open, poll, or lose the conversation if the process
dies. Modeling the wait as a durable park makes "ask a person and continue
tomorrow" a normal control-flow operation rather than an infrastructure problem.

**How eve implements it.** Every wait collapses to the same shape — the harness
step returns `next: null` and stamps typed pending state onto `session.state`
(`packages/eve/src/harness/tool-loop.ts`, `handleStepResult`). The driver rotates
the resume handle (continuation token) per turn, claiming the new park hook before
releasing the old (`rekeyHook`,
`packages/eve/src/execution/workflow-entry.ts:225-248`). Approvals,
`ask_question`, connection OAuth, and subagent dispatch all ride this one
park-and-resume path.

**Authoring consequence.** Never poll, sleep, or hold a socket open waiting for a
human or a child. Author the tool that *requests* input (or delegates) and
return; the turn parks and your code re-enters on the next step with the answer
drained in. See [`./execution-and-durability.md`](./execution-and-durability.md),
[`../components/approval.md`](../components/approval.md), and
[`../components/subagent.md`](../components/subagent.md).

---

## 9. Dynamic per-caller resolution

**Definition.** Tools, skills, and instructions can be resolved *per session*
from the caller's identity and channel metadata, instead of being fixed at build.

**Why it matters.** A single agent often serves many principals — different
users, tenants, or permission tiers. Static capability lists force either a
lowest-common-denominator agent or a separate deployment per audience.
Resolving capabilities from the authenticated caller lets one agent present the
right surface to each one.

**How eve implements it.** `defineDynamic`
(`packages/eve/src/public/definitions/tool.ts:258`) marks a slot whose resolver
runs on session/turn/step lifecycle events and reads `ctx.session.auth`. The
runtime re-resolves these each step — `resolve-dynamic-tool.ts`,
`resolve-dynamic-skill.ts`, `resolve-dynamic-instructions.ts` — reattaching live
handlers (pattern 2). A dynamic `execute` must be an inline function so the
bundler can reconstruct it across replay.

**Authoring consequence.** When capability depends on *who is calling*, reach for
`defineDynamic` and branch on `ctx.session.auth.current`, rather than shipping a
god-tool that checks permissions inside `execute`. See
[`../components/dynamic-tool.md`](../components/dynamic-tool.md) and
[`../components/dynamic-context.md`](../components/dynamic-context.md).

---

## 10. Wrap third-party deps; one runtime dependency (nitro)

**Definition.** Every external library is hidden behind an eve-owned surface; the
published package declares exactly one runtime dependency.

**Why it matters.** An agent framework that re-exports a vendor's API inherits
that vendor's churn, its supply-chain risk, and its breaking changes as *your*
public API. Wrapping each dependency lets internals change freely and keeps
installs small and auditable — fewer un-pinned nested packages to be hijacked.

**How eve implements it.** `packages/eve/package.json` lists a single runtime
`dependency`: `nitro`. The AI SDK models, the Workflow SDK, the vendored
`@ai-sdk/mcp` client, `jose` (JWT/OIDC verification), and `gray-matter`
(frontmatter) are all wrapped behind eve definitions and never surfaced as eve's
public API (CLAUDE.md principle 3) — e.g. the connection `ConnectionClient`
interface fronts MCP/OpenAPI, and `defineMcpClientConnection` fronts `@ai-sdk/mcp`
(pattern 6).

**Authoring consequence.** Import from `eve` subpaths (`eve/tools`,
`eve/connections`, `eve/channels`), never from the wrapped vendor packages — the
eve surface is the stable contract and the vendor underneath may change. See
[`./security-and-deployment.md`](./security-and-deployment.md).

---

## How the patterns reinforce each other

These are not ten independent rules — they compose into one coherent system:

- **Path-derived identity** (1) makes the manifest a pure function of the tree,
  which is what lets **compile-serializable / resolve-live** (2) re-import
  behavior by path.
- **Resolve-live** (2) is what makes **step-results-as-database** (3) able to
  adopt a new deployment: the snapshot omits everything re-derivable from the
  current code.
- **Step-results-as-database** (3) is what makes **durable pause/resume** (8)
  cost zero compute — a park is just a recorded step that hasn't continued.
- **The trust boundary** (4) and **fail-closed defaults** (7) are the same
  instinct applied to space (secrets) and to time (missing config/replay).
- **Progressive disclosure** (5) and **dynamic resolution** (9) are two ways to
  keep the model's surface minimal and situational without rebuilding the agent.
- **Protocol-named factories** (6) and **wrapping deps** (10) both keep eve's
  public API honest about intent while the implementation stays free to change.

When you author an agent, you are not memorizing API calls — you are placing
files into a shape these patterns already understand.

---

## Source references

- `packages/eve/src/discover/grammar.ts:103-107` — filename slug *is* the model
  tool name; no `name` override (pattern 1).
- `packages/eve/src/public/definitions/exact.ts:5-7` — `ExactDefinition` rejects
  extra keys at compile time (pattern 1).
- `packages/eve/src/internal/authored-definition/core.ts:30-51` — runtime
  allowlist omits `name` (pattern 1).
- `packages/eve/src/compiler/normalize-tool.ts:70,85` — tools compiled to a
  `ModuleSourceRef` (pattern 2).
- `packages/eve/src/compiler/artifacts.ts:134`, `compiler/module-map.ts` —
  generated `module-map.mjs` (pattern 2).
- `packages/eve/src/runtime/resolve-dynamic-tool.ts:11-17` — live handlers
  reattached at runtime (patterns 2, 9).
- `packages/eve/src/execution/durable-session-store.ts:5-6,52` — step results are
  the atomic persistence boundary (pattern 3).
- `packages/eve/src/harness/tool-loop.ts:701` — `stopWhen: isStepCount(1)`, one
  model call per durable step (pattern 3).
- `packages/eve/src/execution/workflow-entry.ts:77,225-248` — driver loop and
  `rekeyHook` (patterns 3, 8).
- `packages/eve/src/execution/turn-workflow.ts:33`,
  `execution/workflow-steps.ts:104` — turn child and atomic `turnStep` (pattern 3).
- `docs/concepts/security-model.md` — app-runtime ↔ sandbox trust boundary
  (pattern 4).
- `packages/eve/src/runtime/prompt/compose.ts:28` — skills not flattened into the
  prompt (pattern 5).
- `packages/eve/src/execution/skills/instructions.ts:40-41` — skill advertise line
  (pattern 5).
- `packages/eve/src/runtime/framework-tools/skill.ts:71` — `load_skill` tool
  (pattern 5).
- `packages/eve/src/public/definitions/connections/mcp.ts:93`,
  `connections/openapi.ts:113`, `connections/protocol.ts:11,32-39` —
  protocol-named factories + default-MCP stamp (pattern 6).
- `packages/eve/src/runtime/connections/registry.ts:26-40`,
  `connections/types.ts:432` — `getClient` seam over a shared `ConnectionClient`
  (pattern 6).
- `packages/eve/src/public/channels/auth.ts:524,539` — route auth 401 fallthrough
  and `placeholderAuth` (pattern 7).
- `packages/eve/src/context/build-dynamic-tools.ts:77` — dynamic-tool replay
  defaults to required approval (pattern 7).
- `packages/eve/src/runtime/channels/registry.ts:127-128` — unknown adapter kind
  rejects (pattern 7).
- `packages/eve/src/public/definitions/tool.ts:258` — `defineDynamic` (pattern 9).
- `packages/eve/package.json` — `nitro` as the lone runtime dependency
  (pattern 10).

Related foundations: [`./project-layout.md`](./project-layout.md),
[`./execution-and-durability.md`](./execution-and-durability.md),
[`./security-and-deployment.md`](./security-and-deployment.md),
[`./auth-and-route-protection.md`](./auth-and-route-protection.md).
