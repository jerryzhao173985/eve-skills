# skill — load-on-demand procedures (`defineSkill` / `SKILL.md`)

A skill is a model-loadable procedure that follows the `SKILL.md` convention.
It enters context **on demand** when the model calls the framework-owned
`load_skill` tool, not on every turn. Use it for optional or long procedures
whose per-turn token cost you don't want to pay until a request matches.

## 1. Slot & import

- Slot: `agent/skills/<name>.md` (flat), `agent/skills/<name>/SKILL.md`
  (packaged), or `agent/skills/<name>.ts` (TypeScript).
- Helper (only the `.ts` form): `import { defineSkill } from "eve/skills";`
  (`docs/skills.mdx:41-44`).
- The skill **id** is derived from the path — `skills/forecast.md` →
  `"forecast"`, `skills/research/SKILL.md` → `"research"`. Never add a `name`
  field (CLAUDE.md principle 5; `docs/skills.mdx:22`).
- Markdown forms need **no import**: the file content *is* the procedure.

## 2. When to use

Reach for a skill when:

- The procedure is **optional or situational** — it should only cost context
  when a request matches, unlike `instructions.md` which loads every model call
  (`instructions-and-skills.md:10-16`).
- The playbook is **long**. Don't dump a 200-line procedure into instructions;
  make it a skill (`instructions-and-skills.md:18-21`).

Do **not** reach for a skill when:

- You need a **new execution surface**. Loading a skill adds instructions, never
  a tool. Tools are visible whether or not a skill is loaded — write a `tool`
  instead (`docs/skills.mdx:18`, `instructions-and-skills.md:171-174`).
- The agent needs a different prompt **and** tool set → use a `subagent`.

## 3. Definition contract

Three authoring forms; start at the top and only descend when you hit a limit.

**Flat markdown** — `agent/skills/<name>.md`. The body is the procedure; the id
is the filename slug (`docs/skills.mdx:22-28`). `description` frontmatter is
**optional**: when omitted, eve advertises the first non-empty, non-code-fence
line of the body (leading `#`, `>`, `*`, `-` stripped), falling back to the weak
literal `Instructions for the <name> skill.` Add an explicit `description`
whenever you want intent-based routing.

**Packaged** — `agent/skills/<name>/SKILL.md` plus optional sibling dirs
`references/`, `assets/`, `scripts/`. The packaged `SKILL.md` **must** carry
`description` frontmatter — it has no filename slug to fall back on
(`docs/skills.mdx:30-39`).

**TypeScript** — `agent/skills/<name>.ts` default-exporting `defineSkill({...})`
(`docs/skills.mdx:41-56`). Fields:

| Field | Required | Notes |
|---|---|---|
| `description` | yes | The routing hint (see §4). |
| `markdown` | yes | eve generates `SKILL.md` from this. |
| `files` | no | `Record<rel-path, string>`; each becomes a package sibling. **May not include `SKILL.md`** — eve generates it (`instructions-and-skills.md:127-130`). |
| `license` / `metadata` | no | Plain data only (`instructions-and-skills.md:282`). |

## 4. Patterns

**Write `description` as the triggering task, not a label.** It is the only
thing the model sees up front and the sole basis for `load_skill` routing
(`docs/skills.mdx:12-16`, `instructions-and-skills.md:132-138`):

- Good: `Use when the user needs a release checklist or changelog workflow.`
- Bad: `Release skill.` (a label — the model can't route on it).

**Progressive disclosure.** eve advertises each skill as one system-prompt line
(`name`, `description`, sandbox path) and **never inlines the body**. On a match
the model calls `load_skill` with `{ skill: <id> }` and eve appends that
markdown to the active turn (`instructions-and-skills.md:160-167`,
`docs/skills.mdx:8-10`). An identical prompt preserves provider prompt caching —
the advertised line is stable across turns.

**Read packaged sibling files at runtime.** Loading a skill adds only its
`SKILL.md` body. To reach `references/`/`assets/`/`scripts/` from a tool or hook,
use `ctx.getSkill(id).file(rel).text()` (`docs/skills.mdx:62-71`):

```ts
const research = ctx.getSkill("research");
const checklist = await research.file("references/checklist.md").text();
```

The handle exposes `name` and `file(relativePath)`; `SkillFile` reads lazily via
`.text()` / `.bytes()` from the active sandbox
(`packages/eve/src/execution/skills/types.ts:4-24`).

## 5. Lifted from the repo

A flat skill whose `description` *is* the trigger phrase, from a CI-tested
fixture (`e2e/fixtures/agent-skills/agent/skills/echo-marker.md:1-11`):

```md title="agent/skills/echo-marker.md"
---
description: Use ONLY when the user asks for the smoke-test echo marker. Triggered by any message containing the literal phrase "echo marker skill".
---

# Echo Marker Skill

This skill is a fixture for the skill-auto-invocation smoke test.
...
```

This fixture is asserted via `load_skill` in
`e2e/fixtures/agent-skills/evals/skills/auto-invocation.eval.ts`.

A packaged-style skill with a sibling `files` entry, authored in TypeScript
(`e2e/fixtures/agent-skills/agent/skills/dynamic-tenant-policy.ts:8-25` — here
inside a resolver, but the `defineSkill` shape is identical for a static
`agent/skills/<name>.ts`):

```ts
defineSkill({
  description:
    'Use ONLY when the user asks for the smoke-test dynamic tenant policy skill. ...',
  markdown: ["# Dynamic Tenant Policy Skill", "", "...", DYNAMIC_SKILL_TOKEN].join("\n"),
  files: {
    "references/policy.md": "Dynamic policy reference fixture.\n",
  },
});
```

Verified loadable as `dynamic-tenant-policy` in
`e2e/fixtures/agent-skills/evals/skills/dynamic-skill.eval.ts:21-24` via
`t.loadedSkill("dynamic-tenant-policy", …)`.

## 6. Durability & safety

- **Scoped per agent.** A subagent's `skills/` are invisible to the root and
  vice versa; there is **no** shared-skill mechanism. Put shared executable
  helpers in `lib/` (`docs/skills.mdx:58-60`, `instructions-and-skills.md:155-158`).
- **Frontmatter is data, not code.** The eval-capable YAML engines are disabled;
  a `---javascript`/`---js` frontmatter throws rather than executing. Keep
  frontmatter to plain values (`instructions-and-skills.md:244-245`).
- **A `name:` frontmatter key is silently ignored** — identity is path-derived
  (`docs/skills.mdx:22`, `instructions-and-skills.md:230-231`).
- **Id collision drops the id.** Two authored sources for one id (e.g. a flat
  `foo.md` shadowing a packaged `foo/`) **drop** the id and emit a diagnostic —
  it is not first-wins (`instructions-and-skills.md:248-250`).
- **No runtime code in a skill.** A skill never executes; it only adds text. For
  typed runtime behavior use a tool (`docs/skills.mdx:18`).
- **Run-anywhere reads.** `ctx.getSkill()` only works from authored runtime
  functions (tools, hooks, channel events); it throws elsewhere
  (`packages/eve/src/context/build-callback-context.ts:42-47`).

## 7. Common mistakes

| Bad | Good |
|---|---|
| `--- description: Release skill ---` (a label) | `--- description: Use when the user needs a release checklist or changelog workflow. ---` |
| Listing `SKILL.md` in `files: { ... }` | Put only the body in `markdown`; let eve generate `SKILL.md` (`instructions-and-skills.md:127-130`) |
| Packaged `SKILL.md` with no `description` | Always add `description` — there is no slug to fall back on (`docs/skills.mdx:28-30`) |
| Writing a skill to "unlock" a tool | Instruct *when* to use an already-visible tool; the tool exists regardless (`docs/skills.mdx:18`) |
| Adding `name:`/`triggers:`/`tags:` frontmatter | Only `description` (+ optional `license`/`metadata`); id is path-derived (`instructions-and-skills.md:277-280`) |

**Why the description matters:** eve advertises it to the model to decide when
to `load_skill`; a label gives the model nothing to route on, and a missing
description falls back to a weak first-line hint. See
`../anti-patterns.md` → **skills/weak-description** (`docs/skills.mdx:12-18,28`).

## 8. Source references & never invent

**Sources:**

- `docs/skills.mdx` — flat/packaged/`defineSkill`, description-as-routing-hint,
  `ctx.getSkill`, per-agent scope, progressive disclosure.
- `instructions-and-skills.md` (this skill's reference) — three forms, routing
  hint, scope, frontmatter rules, collision behavior.
- `packages/eve/src/execution/skills/types.ts:4-24` — `SkillHandle` / `SkillFile`
  shape (`name`, `file().text()`, `file().bytes()`).
- `packages/eve/src/public/definitions/callback-context.ts:36` — `getSkill`
  on `ctx`.
- CI fixtures under `e2e/fixtures/agent-skills/agent/skills/`: `echo-marker.md`,
  `house-rules.md`, `dynamic-tenant-policy.ts`; evals under
  `e2e/fixtures/agent-skills/evals/skills/`.

**Never invent:**

- No `name`, `triggers`, or `tags` frontmatter — only `description` (required for
  packaged), optionally `license`/`metadata`. There is no `triggers` field; the
  `description` is the routing hint (`instructions-and-skills.md:277-280`).
- `defineSkill` has exactly `description`, `markdown`, and optional
  `license`/`metadata`/`files`. Do not pass `name`, `instructions`, or `prompt`.
- A skill cannot grant a tool, run code, or be shared across agents. If a
  behavior isn't in the docs above, verify against `packages/eve/src` before
  relying on it (`instructions-and-skills.md:284-286`). [VERIFY] any field or
  behavior not cited here.
