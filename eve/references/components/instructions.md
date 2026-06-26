# instructions — the always-on system prompt

The agent's permanent identity. eve prepends instructions to **every** model call
in the session (`docs/instructions.mdx:6`). Use them for what must hold on every
turn: a persona, a constraint, a standing rule.

## 1. Slot & import

Three authoring forms, all path-derived (no `name` field anywhere):

- **Flat markdown:** `agent/instructions.md` — the minimum and the default.
  Whatever you write *is* the prompt. No import (`docs/instructions.mdx:10-14`).
- **TypeScript module:** `agent/instructions.ts` — default-export
  `defineInstructions({ markdown })`:

  ```ts title="agent/instructions.ts"
  import { defineInstructions } from "eve/instructions";

  export default defineInstructions({
    markdown: "You are a concise assistant. Use tools when available.",
  });
  ```

  Import from `eve/instructions` (`packages/eve/src/public/instructions/index.ts:6-9`),
  **not** `eve`.
- **Directory:** `agent/instructions/` — one or more `.md`/`.ts` entries for a
  split prompt (section 4).

The root agent **requires** instructions; subagents have their own
(`docs/reference/project-layout.md:52`, cited via `../anti-patterns.md` →
`config/missing-required`).

## 2. When to use

Instructions vs the nearest alternative, a **skill** — the difference is
*timing* (`docs/instructions.mdx:39-48`):

| | Loaded | Use for |
| --- | --- | --- |
| `instructions.md` / `.ts` | always on, every turn | permanent identity, standing rules |
| `agent/skills/*` | on demand, when the model calls `load_skill` | optional/long procedures that should not bloat every turn |

Keep instructions **short and stable**. A 200-line playbook belongs in a skill
(`./skill.md`), where it enters context only when a request matches. Instructions
never run code — for typed executable behavior use a tool
(`docs/instructions.mdx:50`). For a prompt that depends on *who is calling*, use
dynamic instructions, not `instructions.ts` (see `./dynamic-context.md`).

## 3. Definition contract

`defineInstructions` takes **exactly one** field
(`packages/eve/src/public/definitions/instructions.ts:19-21,34-39`):

| Field | Type | Req | Meaning |
| --- | --- | --- | --- |
| `markdown` | `string` | yes | The resolved prompt text. Lowers to a single `{ role: "system", content: markdown }` message (`instructions.ts:14-17`). |

There is no other field. Flat `instructions.md` needs no helper at all — the file
body is the markdown.

## 4. Patterns

**Flat markdown — the default.** Stable identity/tone/rules only:

```md title="agent/instructions.md"
You are a concise support assistant. Verify facts before replying, and say when
you used a tool.
```

**TypeScript — build-time composition.** Switch here only when you must build the
prompt from typed helpers, `lib/` code, or build-time values
(`docs/instructions.mdx:20-31`):

```ts title="agent/instructions.ts"
import { defineInstructions } from "eve/instructions";
import { buildInstructionsPrompt } from "./lib/prompts.js";

export default defineInstructions({
  markdown: buildInstructionsPrompt(),
});
```

**Directory — split across files.** Read **non-recursively**; accepts `.md` and
`.ts` modules. A flat root `instructions.md` (or `.ts`) and the directory may
coexist: the **root file comes first**, then directory entries in **alphabetical**
order by filename (`localeCompare`). Use numeric prefixes when order matters
(`docs/instructions.mdx:34-37`). Pieces combine into one system prompt block,
joined by `\n\n` (`packages/eve/src/compiler/normalize-manifest.ts:156`):

```
agent/
  instructions.md      # root file, comes FIRST
  instructions/
    01-tone.md         # then directory entries, alphabetical
    02-safety.md
```

## 5. Lifted from the repo

Verbatim from `apps/fixtures/weather-agent/agent/instructions.md` (a CI-tested
fixture) — a single stable line that establishes identity and a tool-use rule:

```md
You are a weather-focused assistant. Be concise, accurate, and explicit about when you are using the local weather tool.
```

Verbatim from `e2e/fixtures/agent-skills/agent/instructions.md` (a CI-tested e2e
fixture) — a heading plus one persona line; deliberately tiny so the long
procedures live in skills, not here:

```md
# Identity

You are a helpful assistant.
```

## 6. Durability & safety

- **Static = once at build time.** A module-backed `instructions.ts` (and any
  static directory entry) **runs once at build time**; eve captures the resulting
  markdown into the compiled manifest and serves the same text every session — it
  **never re-runs per session** (`docs/instructions.mdx:31`,
  `instructions.ts:10-12`). So `instructions.ts` is for build-time composition,
  not per-caller logic.
- **Re-run on replay:** there is nothing to replay — the captured markdown is
  constant across turns and resumes.
- **No parking, no secrets, no approval.** Instructions are text fed to the model,
  not an execution surface; do not embed credentials (the model sees the prompt).
  For per-caller text resolved from `ctx.session.auth`, use a `defineDynamic`
  resolver (`./dynamic-context.md`), which *does* fire per session
  (`docs/instructions.mdx:52-54`).
- **Legal disclosure** (e.g. "you are interacting with an AI") is the deployer's
  job and is **not** automatic; put it in your instructions or channel responses
  (`docs/instructions.mdx:56-60`).

## 7. Common mistakes

| Bad | Good | Why |
| --- | --- | --- |
| both `agent/instructions.md` **and** `agent/instructions.ts` at the root | author **one** root form (or root + `instructions/` dir) | the `.md`+`.ts` pairing at root is a build error (`docs/instructions.mdx:37`). See `../anti-patterns.md` → `fabrication/invented-api`. |
| `defineInstructions({ name, prompt, markdown })` | `defineInstructions({ markdown })` | the only field is `markdown`; extra keys are typed `never` (`instructions.ts:19-21`, `exact.ts:5-7`). See `../anti-patterns.md` → `naming/authored-name-field`. |
| expecting `instructions.ts` to re-run per caller | use `defineDynamic` for per-session prompts | static instructions run once at build and are captured (`docs/instructions.mdx:31`). See `../anti-patterns.md` → `dynamic/non-inline-execute`. |
| dumping a 200-line procedure into `instructions.md` | move it to `agent/skills/<name>.md` | always-on text costs every turn; skills load on demand (`docs/instructions.mdx:46-48`). See `../anti-patterns.md` → `skills/weak-description`. |
| nesting `instructions/sub/x.md` and expecting it read | keep entries flat; order with `01-`/`02-` prefixes | the directory is non-recursive and alphabetical (`docs/instructions.mdx:35`). |

## 8. Source references & never invent

- `docs/instructions.mdx` — flat md, md-vs-ts, directory ordering, static-once,
  dynamic pointer, disclosure.
- `packages/eve/src/public/definitions/instructions.ts:19-21,34-39` —
  `InstructionsDefinition { markdown }` and the `defineInstructions` helper.
- `packages/eve/src/public/instructions/index.ts:6-9` — the `eve/instructions`
  export surface (`defineInstructions`, `defineDynamic`).
- `packages/eve/src/public/definitions/exact.ts:5-7` — extra keys typed `never`.
- `docs/reference/project-layout.md:52` — root agent requires instructions
  ("Required on the root, optional on subagents").

**Closed surface — do NOT invent.** `defineInstructions` has **exactly one**
field, `markdown` — no `name`, `id`, `prompt`, `instructions`, `triggers`,
`role`, or frontmatter knobs. Instructions produce **system** messages only; for
user-role context use a channel `context`, not instructions
(`instructions.ts:14-17`). Import from `eve/instructions`, never `eve`. Do not
assume `instructions.ts` re-runs per session, or that the `instructions/`
directory is recursive.
