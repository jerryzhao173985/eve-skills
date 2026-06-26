# Project layout — where each authored file goes

## What it is / when you need it

An eve agent **is a directory**. You author it under `agent/`, and eve walks
that tree, classifies each path into a fixed **slot**, and compiles it into a
runnable agent. There is no central registry, no `register()` call, no manifest
you maintain by hand: a file's location is its meaning, and its path is usually
its name (`docs/introduction.mdx:38-61`). Read this file before you create,
move, or rename anything under `agent/` — putting a file in the wrong slot, or
giving it an illegal filename, is the most common authoring mistake. The
classifier `classifyAgentRootEntry`
(`packages/eve/src/discover/filesystem.ts:116-187`) is the single source of
truth for which names are legal; anything it does not recognize is classified
`"unknown"` and produces a **warning**, not a hard error
(`packages/eve/src/discover/grammar.ts:503-526`), so a misplaced file silently
does nothing.

## Authoring

The recommended **nested** layout — app root holds project files, `agent/`
holds the authored surface (`docs/reference/project-layout.md:23-41`):

```text
my-agent/
├── package.json          # name here = root agent name (npm scope stripped)
├── tsconfig.json
├── agent/
│   ├── agent.ts          # runtime config — defineAgent (see agent-config.md)
│   ├── instructions.md   # always-on system prompt (REQUIRED on root)
│   ├── instrumentation.ts# telemetry; root-only; runs before agent code
│   ├── channels/         # HTTP / Slack / Discord entrypoints (root-only)
│   ├── connections/      # external MCP / OpenAPI services
│   ├── hooks/            # lifecycle + stream-event subscribers
│   ├── skills/           # on-demand procedures (mounted to /workspace/skills)
│   ├── lib/              # import-only shared code (never mounted)
│   ├── sandbox/          # sandbox.ts + workspace/** seed files
│   ├── tools/            # typed executable integrations
│   ├── schedules/        # recurring jobs (root-only)
│   └── subagents/        # specialist child agents
└── evals/                # eve eval suites — sibling of agent/, NOT inside it
```

Start with only `agent/instructions.md` and `agent/agent.ts`; add the other
slots as the agent needs them (`docs/introduction.mdx:36`). Every authored
module follows one shape: import a `define*` helper and **default-export** its
result.

## Patterns

**Path-derived identity — never author a `name`.** The path *is* the name
(`docs/reference/project-layout.md:9-19`):

```text
agent/tools/get_weather.ts          → tool "get_weather"
agent/connections/linear.ts         → connection "linear"
agent/skills/summarize.md           → skill "summarize"
agent/subagents/researcher/agent.ts → subagent "researcher"
```

The root agent's name comes from `package.json` `"name"` (npm scope stripped,
`"@org/my-agent"` → `"my-agent"`), falling back to the app-root directory
basename (`packages/eve/src/discover/discover-agent.ts:208-227`).

**A subagent is a self-contained agent.** It lives under `subagents/<id>/`
and uses the **same `agent.ts` shape as the root**, discovering its own slots
(`docs/reference/project-layout.md:74-97`):

```text
agent/subagents/researcher/
├── agent.ts        # REQUIRED, and must declare `description`
├── instructions.md # optional here (required on the root)
├── connections/    ├── hooks/   ├── skills/
├── lib/            ├── sandbox/ ├── tools/
└── subagents/      # nested subagents allowed
```

A subagent **inherits nothing** from the root — not its model, tools,
connections, or instructions. `channels/` and `schedules/` are **not** valid
inside a subagent (`docs/reference/project-layout.md:96`).

**Flat layout (supported, discouraged).** The app root *is* the agent root
(`docs/reference/project-layout.md:99-112`):

```text
my-agent/
├── package.json
├── agent.ts
├── instructions.md
├── tools/
└── skills/
```

Prefer nested. A flat root is only detected if it contains a recognized
non-`lib` agent entry — a directory with *only* `lib/` is not treated as an
agent root (`01-core-concepts-compiler.md:500-504`).

## Slot table

The **Subagents** column says whether a local subagent may author the slot
(`docs/reference/project-layout.md:49-63`).

| Path | What it is | In subagent? | Notes |
| --- | --- | --- | --- |
| `agent.ts` | Runtime config | Yes | `defineAgent`. Model/compaction/build/experimental. See agent-config.md. |
| `instructions.md` / `.ts` / `instructions/` | Always-on system prompt | Optional | Flat file or directory; static sources compose at build. **Required on root, optional on subagent.** |
| `instrumentation.ts` | Telemetry config | No | Root-only; runs before agent code. |
| `channels/` | HTTP / messaging entrypoints | **No** | Root-only. |
| `connections/` | External MCP / OpenAPI services | Yes | One connection per file; name from filename. |
| `hooks/` | Lifecycle / stream-event subscribers | Yes | Module-backed only; recursive dirs OK. |
| `skills/` | On-demand procedures / capability packs | Yes | Markdown, module-backed, or packaged. Seeded into `/workspace/skills/...`. |
| `lib/` | Shared helper code | Yes | Import-only; **never mounted** to the workspace. |
| `sandbox.ts` or `sandbox/sandbox.ts` | The single sandbox | Yes | `sandbox.ts` = definition-only override; `sandbox/sandbox.ts` + `sandbox/workspace/**` also seeds files. |
| `sandbox/workspace/**` | Files seeded into the sandbox | Yes | Mirrored to `/workspace/...` at session bootstrap. |
| `tools/` | Typed executable integrations | Yes | Module-backed only. |
| `schedules/` | Recurring jobs | **No** | `<name>.ts` (`defineSchedule`) or `<name>.md` (frontmatter `cron:` + body). Root-only. |
| `subagents/` | Specialist child agents | Yes | Each child is its own package under `subagents/<id>/`; nesting OK. |

## What actually reaches the runtime workspace

eve does **not** mount your whole tree into the sandbox. Only two sources land
in `/workspace` (`docs/reference/project-layout.md:65-72`,
`01-core-concepts-compiler.md:540-544`):

- `agent/skills/**` → `/workspace/skills/...`
- `agent/sandbox/workspace/**` → `/workspace/...` (at session bootstrap)

Everything in `lib/` stays **import-only** TypeScript source: import it from
tools/channels/hooks, but it never appears as a file the running agent can read.
If you want the agent to read a file at runtime, put it under
`sandbox/workspace/`, not `lib/`.

## Rules & gotchas

- **Never write a `name`/`id` field on any `define*`.** Enforced twice: the
  `ExactDefinition` type makes any extra key a compile error
  (`packages/eve/src/public/definitions/exact.ts:5-7`), and runtime
  normalization rejects it via an allowlist that omits `name`
  (`packages/eve/src/internal/authored-definition/core.ts:30-51`). Identity is
  the path.
- **Tool filenames: `^[a-zA-Z][a-zA-Z0-9_-]{0,63}$`.** The filename *is* the
  model-facing tool name with no normalization, and the 64-char cap matches the
  most restrictive provider limit (`grammar.ts:99-107`,
  `01-core-concepts-compiler.md:526-531`). Bad: `agent/tools/2fa.ts` (leading
  digit) | Good: `agent/tools/verify_2fa.ts`.
- **Connection filenames are lowercase kebab-case** (`CONNECTION_SLUG_PATTERN`,
  `grammar.ts:114`). **Channel** filenames additionally allow a leading dot
  (`.well-known`) and bracket params (`[sessionId]`) (`grammar.ts:119`).
- **Slot collision is a hard error.** Both a `.md` and a `.ts` for the same
  slot, or two module files for one flat slot, fail the compile
  (`grammar.ts:275-338`, `01-core-concepts-compiler.md:522-524`). Don't ship
  both `instructions.md` and `instructions.ts`.
- **`instructions/` directory composes; multiple files join with `"\n\n"`**
  (`01-core-concepts-compiler.md:514-520`). A flat `instructions.md` and an
  `instructions/` directory may coexist.
- **`system.md` / `system.ts` is the deprecated alias** for instructions. It
  still resolves but emits a rename warning — author `instructions.md` instead
  (`grammar.ts:222-246`, `01-core-concepts-compiler.md:514-520`).
- **`channels/` and `schedules/` are root-only.** Inside a subagent they are
  invalid: `classifyLocalSubagentEntry` maps `schedules` to
  `"invalid-schedules-directory"` (`filesystem.ts:253-255`,
  `01-core-concepts-compiler.md:426-432`).
- **A subagent's `agent.ts` is required and must declare `description`** — the
  parent reads it on the lowered subagent tool to decide when to delegate
  (`docs/reference/project-layout.md:93`).
- **Schedule: markdown XOR run.** A `.md` schedule supplies a prompt; a `.ts`
  schedule supplies a `run` handler — exactly one, never both
  (`01-core-concepts-compiler.md:546-549`).
- **`evals/` is a sibling of `agent/`, at the app root** — not inside `agent/`
  (`docs/reference/project-layout.md:43`).

## "Why didn't eve discover my file?"

Run **`eve info`**. It lists the discovered surface and prints discovery
diagnostics (`docs/reference/project-layout.md:114-116`). Then check: (1) the
file is in the correct slot per the table above; (2) the filename matches the
slot's charset; (3) the root-vs-subagent boundary is respected. eve also writes
inspectable artifacts under `.eve/` (`.eve/discovery/diagnostics.json`,
`.eve/compile/compiled-agent-manifest.json`) — these exist even when a compile
fails (`01-core-concepts-compiler.md:258-276, 551-554`).

## Source references

- `docs/reference/project-layout.md` — slot table, naming rule, subagent/flat layout, workspace mounting
- `docs/introduction.mdx:38-61` — "the files are the interface"; no registry
- `packages/eve/src/discover/filesystem.ts:116-187` — `classifyAgentRootEntry` (legal names)
- `packages/eve/src/discover/grammar.ts:99-119` — per-slot slug charset patterns
- `packages/eve/src/public/definitions/exact.ts:5-7` — compile-time `name` rejection
- `packages/eve/src/internal/authored-definition/core.ts:30-51` — runtime `name` rejection
- `01-core-concepts-compiler.md` — distilled compiler report (discovery → compile → artifacts)

## Never invent

The **slot names are a closed set** — only the directories/files in the slot
table are recognized. eve does not support: a top-level `config/`, `prompts/`,
`agents/` (it is `subagents/`), `commands/`, `mcp/`, or a `name`/`id` field. New
top-level names are classified `"unknown"` and ignored with a warning. Do not
invent slots, do not add a `name` field, and do not put `channels/` or
`schedules/` inside a subagent.
