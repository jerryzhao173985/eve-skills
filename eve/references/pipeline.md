# The authoring pipeline & discipline

This is the operating contract for building an eve agent with this skill. It
defines **the workflow** (the phases and gates you move through), **the
discipline** (grounding, anti-fabrication, the reflexive audit), and **the
structure** (what each `references/components/*.md` file contains and where
everything lives). Load this before composing anything non-trivial; it is the
spine the per-component files hang off.

The discipline is borrowed, deliberately, from the design-system extraction
meta-skill that produced this skill: *name the canonical source, ground every
claim in it, lift real code from a reference project, and verify mechanically.*
The eve analogue of a "reference project" is the repo's own **CI-tested
fixtures** (`e2e/fixtures/agent-*`, `apps/fixtures/*`); the eve analogue of a
"types file" is **`packages/eve/src/public/index.ts`**; the eve analogue of a
"render/typecheck" is **`eve info` + `tsc` + `eve eval`**.

---

## Directory structure (what lives where)

```
.claude/skills/eve/
├── SKILL.md                         # orchestrator: surface, hard rules, routing
├── AGENTS.md                        # one-screen orientation
└── references/
    ├── pipeline.md                  # THIS FILE — workflow + discipline + structure
    ├── components/                  # one disciplined file per agent building block
    │   ├── index.md                 #   the component catalog + when-to-use matrix
    │   └── <component>.md            #   tool, skill, mcp-connection, custom-channel, …
    ├── foundations/                 # cross-cutting knowledge a correct agent must respect
    │   ├── project-layout.md            #   slots, naming, what reaches the workspace
    │   ├── design-patterns.md           #   the ten reusable durable-agent architecture patterns
    │   ├── execution-and-durability.md  #   sessions/turns/steps, replay, parking
    │   ├── security-and-deployment.md   #   trust boundary, shipping, the pre-prod checklist
    │   ├── auth-and-route-protection.md #   inbound route auth + outbound tool/connection sign-in
    │   └── observability.md             #   Agent Runs dashboard, $eve.* run tags, OTel traces
    ├── examples/                    # whole-agent composition exemplars
    │   └── acme-support.md
    ├── client-and-frontend.md       # how external code CONSUMES the agent (not a building block)
    ├── anti-patterns.md             # Bad|Good|Why keyed to the Hard-rule slugs
    └── verification.md              # the verify chain (eve info → tsc → turn → eval)
```

Every reference is reachable from SKILL.md's "When to Load References" routing
table — there is no hidden or companion tier. A **component** is a thing you *drop into* the `agent/` tree and compose: a tool,
a skill, a connection, a channel, a sandbox, a subagent, a schedule, a hook, a
state slot, an approval policy, an eval. A **foundation** is a rule the whole
agent must obey regardless of which components it uses. Keep the two separate:
components answer "how do I add X"; foundations answer "what must always hold".

---

## The component-file contract (the discipline made concrete)

**Every `references/components/<name>.md` has these eight sections, in order.**
This is non-negotiable — uniform structure is what makes the catalog trustworthy
and skimmable, and it is the eve translation of the meta-skill's 8-section
component checklist (public imports / when to use / key props / accessibility /
composition examples / source refs / common mistakes / never invent).

1. **Slot & import** — the exact path under `agent/` the file lives at, the
   import line(s) from the correct `eve/...` subpath, and the default-export
   shape. (The eve translation of "public imports". Identity is path-derived —
   never a `name` field.)
2. **When to use** — when to reach for this component versus the nearest
   alternative (e.g. a skill vs a subagent; a tool vs a connection).
3. **Definition contract** — the helper's fields, each typed, required vs
   optional, with the one-line meaning. (The eve translation of "key props".)
4. **Patterns** — 2–4 minimal, idiomatic snippets that compile against the
   public API. Show the common shapes, not every shape.
5. **Lifted from the repo** — a **real snippet copied from a CI-tested fixture**
   (`e2e/fixtures/...` or `apps/fixtures/...`), with the fixture path cited
   verbatim. This is the grounding requirement: the pattern is proven to run,
   not reconstructed from memory. If no fixture covers the component, say so and
   fall back to a docs example tagged `[VERIFY: no fixture]`.
6. **Durability & safety** — how this component behaves under eve's execution
   model: does it run in the app runtime or the sandbox; can it park; does it
   re-run on replay; does it touch secrets; does it need approval. (The eve
   translation of "accessibility" — the cross-cutting correctness lens that is
   easy to get wrong and expensive to miss.)
7. **Common mistakes** — `Bad | Good` rows specific to this component, each with
   a one-line why and a cite. Cross-link the matching `anti-patterns.md` slug.
8. **Source references & never invent** — `file:line` cites into
   `packages/eve/src/public/**` and `docs/**`, then the **closed surface**: the
   fields/forms that do NOT exist for this component, so the author does not
   invent them.

Citations are mandatory: every field claim, every "never accepts", and every
lifted snippet carries a `file:line` or `fixture-path` cite. A claim with no
citation is a hallucination waiting to land in someone's agent — mark it
`[VERIFY]` or drop it.

---

## The authoring pipeline (the workflow)

Authoring an eve agent runs through four phases. Each phase closes with a gate
you must pass before the next. This is a single-session workflow (unlike the DS
meta-skill's multi-session handoffs) — there is nothing durable to stage between
phases, so the gates are checks, not stops.

### Phase 1 — Frame & scaffold

Establish the skeleton and confirm discovery before adding capability.

- Scaffold (`npx eve@latest init <name>`) or confirm an existing `agent/` layout
  against `foundations/project-layout.md`.
- Write the two required files: `agent/agent.ts` (`components/agent-config.md`)
  and `agent/instructions.md` (`components/instructions.md`).
- **Gate:** `eve info` shows the agent resolving with zero error diagnostics.

### Phase 2 — Compose components

Add capability one building block at a time, each grounded in its component file.

- For each capability the agent needs, open the matching `components/<name>.md`,
  author the file in its slot following that component's contract, and **ground
  every field** in the component file's "Definition contract"/"Source
  references". Mark anything you cannot ground `[VERIFY]`.
- Reach for the **lightest** component that fits: a skill before a subagent; a
  tool before a connection; a built-in tool override before a new tool. The
  `components/index.md` matrix encodes these choices.
- **Gate:** `tsc --noEmit` is clean (`ExactDefinition` rejects stray fields and a
  `name:` at compile time), and `eve info` lists every new file in the slot you
  intended.

### Phase 3 — Wire & make durable

Connect the agent to the outside world and make it correct under durability.

- Wire channels/connections/auth (`components/{eve,platform,custom}-channel.md`,
  `components/{mcp,openapi}-connection.md`), set durable state
  (`components/state.md`), and respect the execution model
  (`foundations/execution-and-durability.md`).
- **Apply the durability discipline:** gate every consequential side effect on
  approval or make it idempotent; never return secrets to the model or pass them
  to the sandbox; verify inbound channel signatures in constant time; replace
  `placeholderAuth()` before production.
- **Gate:** re-read the Hard rules in `SKILL.md`; every one holds.

### Phase 4 — Verify

Prove it, do not assert it.

- Run the full chain in `verification.md`: `eve info` → `tsc` → drive a real turn
  (`eve dev --no-ui` + the HTTP API) → write an eval (`components/eval.md`).
- **Gate:** the eval passes (or the driven turn shows the expected stream
  events), and every `[VERIFY]` marker is resolved or explicitly reported.

---

## Grounding rules (where truth comes from)

Precedence, highest first. On any conflict, the higher source wins and you log
the divergence.

1. **`packages/eve/src/public/index.ts` and the `define*` types** — the public
   API. If a helper, field, or import path is not exported here (transitively),
   it does not exist.
2. **The CI-tested fixtures** (`e2e/fixtures/agent-*`, `apps/fixtures/*`) — proven
   runnable patterns. Lift real code from here (section 5 of every component
   file). The fixture is the eve "reference project".
3. **`docs/**`** (or `node_modules/eve/docs/**`) — semantics, "when to use",
   worked examples. Cited, not invented; a docs claim that contradicts the
   exports map is a docs bug.
4. **Web search** — last resort, for ecosystem context (Vercel AI Gateway,
   Workflow SDK, Vercel Sandbox) the repo does not document. Never let a web
   source override the source tree or the fixtures; if you use one, say so.

This skill was built source-first: the components are grounded in the public
surface and the fixtures, not in a web crawl. Keep it that way.

---

## The reflexive audit (the skill checks itself)

Two mechanisms, mirroring the meta-skill's pre-emit tick-list and post-emit
script.

**Pre-write tick-list** — before writing any agent file, confirm and paste back:

1. The slot and filename are legal for this component (slug charset per
   `foundations/project-layout.md`); identity is path-derived, no `name` field.
2. Every field used appears in the component file's "Definition contract" or is
   cited to the public surface; nothing invented.
3. Side effects are gated or idempotent; secrets stay in the app runtime; the
   app-runtime-vs-sandbox boundary is respected.
4. The component is the lightest one that fits the need.

**Post-write verification** — run `verification.md`'s chain (`eve info` → `tsc` →
turn/eval) and surface every open `[VERIFY]`. The mechanical result — not your
confidence — is the audit. Never declare an agent done before `eve info` and
`tsc` pass.

---

## When this skill itself is extended

If you add or change a component file, keep the eight-section contract, lift from
a real fixture, cite `file:line`, and update both `components/index.md` (the
catalog) and the `SKILL.md` routing table so the new file is reachable. An
orphaned component file (not in the routing table) is invisible; a routing row
pointing at a missing file is a broken promise. Re-run the routing-resolution
check (`verification.md`) after any structural change.
