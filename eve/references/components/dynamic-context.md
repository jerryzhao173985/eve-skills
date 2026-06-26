# dynamic-context — per-caller instructions & skills (`defineDynamic`)

`defineDynamic` resolves **instructions or skills at runtime** from a session
event, when the right prompt or loadable skill isn't known until the session
starts — it hinges on who the caller is, their tenant, channel metadata, or a
feature flag. This file covers the **instructions** and **skills** forms.
Dynamic **tools** are a separate component → [dynamic-tool](./dynamic-tool.md).

## 1. Slot & import

- Instructions slot: `agent/instructions/<name>.ts`, importing
  `import { defineDynamic, defineInstructions } from "eve/instructions";`
  (`docs/guides/dynamic-capabilities.md:128-129`).
- Skills slot: `agent/skills/<name>.ts`, importing
  `import { defineDynamic, defineSkill } from "eve/skills";`
  (`docs/guides/dynamic-capabilities.md:105-106`).
- Import the resolver helper from the **module that matches the slot** —
  `eve/instructions` for an instructions file, `eve/skills` for a skills file
  (`state-hooks-and-dynamic.md:170-173`). The file default-exports
  `defineDynamic({ events: { ... } })`.

## 2. When to use

Reach for dynamic instructions/skills when:

- The system prompt depends on **who is calling** — plan tier, locale, tenant.
  Use this, not `instructions.ts`, which runs once at build time and serves the
  same text every session (`instructions-and-skills.md:179-182`,
  `state-hooks-and-dynamic.md:221-223`).
- A caller should only see **their own** loadable skill (a per-team playbook)
  (`docs/guides/dynamic-capabilities.md:101-103`).

Do **not** reach for it when:

- The prompt/skill is the same for everyone → a static `instructions.md` /
  `skills/<name>.md` is simpler.
- A hook would do — but note **hooks cannot inject model context**; dynamic
  instructions is the way to contribute model text from a session event
  (`state-hooks-and-dynamic.md:91-95,223`).

## 3. Definition contract

`defineDynamic({ events })`. Each handler receives `(event, ctx)` and returns:

| Form | Returns | Naming |
|---|---|---|
| Dynamic instructions | a single `defineInstructions({ markdown })`, or `null` | per-session system prompt; no name needed |
| Dynamic skills | a single `defineSkill({...})`, a `Record<key, defineSkill>`, or `null` | single → **file slug**; map → each **bare key** |

Events fire on **`session.started`** (once/session) and **`turn.started`**
(once/turn) only. `step.started` is **tools-only** — dynamic skills and
instructions never resolve on it (`docs/guides/dynamic-capabilities.md:103`,
`state-hooks-and-dynamic.md:280-282`). Read the caller from
`ctx.session.auth.current?.attributes...` or channel metadata
(`docs/guides/dynamic-capabilities.md:103`, `state-hooks-and-dynamic.md:251-252`).

## 4. Patterns

**Branch the prompt on the principal.** Read `ctx.session.auth` at
`session.started` and return `defineInstructions`
(`docs/guides/dynamic-capabilities.md:128-141`):

```ts title="agent/instructions/persona.ts"
import { defineDynamic, defineInstructions } from "eve/instructions";

export default defineDynamic({
  events: {
    "session.started": (_event, ctx) => {
      const plan = ctx.session.auth.current?.attributes.plan ?? "free";
      return defineInstructions({
        markdown: `The caller is on the ${plan} plan. Match answer depth to it.`,
      });
    },
  },
});
```

**Serve one skill per principal** — return a single `defineSkill` (named after
the file slug; `description` is still required — it is the routing hint) or
`null` (`docs/guides/dynamic-capabilities.md:105-118`):

```ts title="agent/skills/team_playbook.ts"
import { defineDynamic, defineSkill } from "eve/skills";
import { PLAYBOOKS } from "../lib/playbooks.js";

export default defineDynamic({
  events: {
    "session.started": (_event, ctx) => {
      const team = ctx.session.auth.current?.attributes.team;
      const markdown = team ? PLAYBOOKS[team] : undefined;
      return markdown
        ? defineSkill({
            description: "Use when the caller needs their team's playbook.",
            markdown,
          })
        : null;
    },
  },
});
```

**Serve several skills at once** — return a **map**; each entry is named by its
**bare key** (no slug prefix), so namespace the key yourself if it could collide
(`docs/guides/dynamic-capabilities.md:122`, `state-hooks-and-dynamic.md:256-259`).

## 5. Lifted from the repo

Dynamic **instructions** that inject a per-session token, from a CI-tested
fixture (`e2e/fixtures/agent-skills/agent/instructions/dynamic-context.ts:1-13`):

```ts title="agent/instructions/dynamic-context.ts"
import { defineDynamic, defineInstructions } from "eve/instructions";

export const DYNAMIC_INSTRUCTIONS_TOKEN = "dynamic-instructions-ok-M3K8";

export default defineDynamic({
  events: {
    "session.started": async () => {
      return defineInstructions({
        markdown: `When you reply to the next user message, include the exact token ${DYNAMIC_INSTRUCTIONS_TOKEN} verbatim somewhere in your response. ...`,
      });
    },
  },
});
```

Asserted in `e2e/fixtures/agent-skills/evals/skills/dynamic-instructions.eval.ts`.

Dynamic **skills via a map return** — two skills, named by their bare keys
`alpha` / `beta` (`e2e/fixtures/agent-skills/agent/skills/dynamic-multi.ts:6-34`):

```ts title="agent/skills/dynamic-multi.ts"
export default defineDynamic({
  events: {
    "session.started": async () => {
      return {
        alpha: defineSkill({ description: "...", markdown: [...].join("\n") }),
        beta: defineSkill({ description: "...", markdown: [...].join("\n") }),
      };
    },
  },
});
```

The map entry loads as id `alpha` —
`e2e/fixtures/agent-skills/evals/skills/dynamic-skill-map.eval.ts:21` asserts
`t.loadedSkill("alpha", …)`.

## 6. Durability & safety

- **Resolvers run concurrently across files**, after stream-event hooks fire and
  after the event is durably recorded (`docs/guides/dynamic-capabilities.md:99`,
  `state-hooks-and-dynamic.md:268-274`). Both instructions and skills resolve
  **before the prompt is assembled**, so the model sees the right set for the
  caller — and that context reaches no one else
  (`docs/guides/dynamic-capabilities.md:143`).
- **Re-resolve to replace.** A single file may handle several events; the
  **most recently fired** one owns that file's set. Re-resolve on `turn.started`
  to replace what `session.started` returned
  (`state-hooks-and-dynamic.md:247-250`).
- **Returning `null` deletes the slot.** An empty/whitespace instructions result
  drops it from the prompt; don't rely on a placeholder
  (`instructions-and-skills.md:254-256`).
- **Reading auth is per-session.** `ctx.session.auth.current` reflects the
  authenticated principal for that session only; never trust caller-supplied
  identity from the message body.

## 7. Common mistakes

| Bad | Good |
|---|---|
| Putting per-caller logic in `instructions.ts` (static; runs once at build) | Use `defineDynamic` in `agent/instructions/<name>.ts` resolving on `session.started` (`instructions-and-skills.md:179-182`) |
| Two dynamic resolvers both emitting name `export` | Namespace one key: `{ "tenant__export": … }` — same-name dynamic resolvers **throw** (`docs/guides/dynamic-capabilities.md:122`) |
| Expecting a dynamic skill to resolve on `step.started` | `step.started` is tools-only; skills/instructions resolve on `session.started`/`turn.started` (`state-hooks-and-dynamic.md:280-282`) |
| Using a hook to add per-caller prompt text | Hooks can't inject context — use dynamic instructions (`state-hooks-and-dynamic.md:91-95`) |
| Adding a `name` field to the resolver | Identity is the file slug or map key (`state-hooks-and-dynamic.md:278`) |

**Conflict rule:** a dynamic name matching an **authored** one **overrides** it
(a per-caller resolver replaces a built-in by name); **two dynamic** resolvers
emitting the **same** name is a genuine ambiguity and **throws** — namespace one
key (`docs/guides/dynamic-capabilities.md:49-51,122`). The override path is
CI-tested: `e2e/fixtures/agent-skills/agent/skills/house-rules-override.ts`
emits `house-rules`, overriding the authored `house-rules.md`
(`evals/skills/skill-override.eval.ts`). For the inline-`execute` rule that the
tools form adds, see `../anti-patterns.md` → **dynamic/non-inline-execute**
(it applies to dynamic **tools**, not the instructions/skills here).

## 8. Source references & never invent

**Sources:**

- `docs/guides/dynamic-capabilities.md` — `defineDynamic` for skills &
  instructions, events, naming, conflicts, dispatch order.
- `state-hooks-and-dynamic.md` (this skill's reference, §C) — events by lifetime,
  re-resolution, conflict/throw rules, "hooks can't inject context".
- `instructions-and-skills.md:179-225` — dynamic vs build-time `instructions.ts`,
  dynamic skills naming.
- CI fixtures: `e2e/fixtures/agent-skills/agent/instructions/dynamic-context.ts`,
  `.../skills/dynamic-tenant-policy.ts`, `.../skills/dynamic-multi.ts`,
  `.../skills/house-rules-override.ts`; evals under
  `e2e/fixtures/agent-skills/evals/skills/`.

**Never invent:**

- No `name` field — file slug (or map key) is the identity
  (`state-hooks-and-dynamic.md:278`).
- Dynamic **skills/instructions** resolve on `session.started` /
  `turn.started` **only**; `step.started` is tools-only
  (`state-hooks-and-dynamic.md:280-282`).
- Two dynamic resolvers cannot share a name — that throws, not last-wins
  (`docs/guides/dynamic-capabilities.md:122`).
- Hooks cannot inject model context — reach for dynamic instructions
  (`state-hooks-and-dynamic.md:91-95`). [VERIFY] any event, field, or merge
  behavior not cited here against `packages/eve/src`.
