# eve-skills

[![validate](https://github.com/jerryzhao173985/eve-skills/actions/workflows/validate.yml/badge.svg)](https://github.com/jerryzhao173985/eve-skills/actions/workflows/validate.yml)

A [Claude Code](https://docs.claude.com/en/docs/claude-code) **agent skill** for authoring
[**eve**](https://eve.dev) agents — Vercel's filesystem-first framework for durable backend AI
agents.

The skill teaches an AI coding agent how to build a correct, idiomatic eve agent: a directory under
`agent/` (tools, skills, channels, connections, sandbox, subagents, schedules, hooks, evals, durable
state, human-in-the-loop approvals, observability, deployment) and how to verify it against eve's
public API. It is an **adapter, not a copy of the docs**: it names the authoritative source, grounds
every claim in `file:line` cites, lifts real code from eve's CI-tested fixtures, and tells the model
how to prove the result compiles and runs.

## What's inside

The skill lives under [`eve/`](./eve). It is an *orchestrator*: [`eve/SKILL.md`](./eve/SKILL.md)
carries the public-API import surface, the path-derived authoring model, the hard rules, and a
routing table; the depth lives in `eve/references/`.

```
eve/
├── SKILL.md                     # orchestrator: surface, hard rules, routing table
├── AGENTS.md                    # one-screen orientation
└── references/
    ├── pipeline.md              # the authoring workflow + grounding discipline + the file contract
    ├── components/              # one disciplined file per building block (21 + an index)
    │   ├── index.md             #   catalog + "reach for the lightest component" matrix
    │   ├── tool · dynamic-tool · approval · skill · dynamic-context · instructions · agent-config
    │   ├── mcp-connection · openapi-connection · eve-channel · platform-channel · custom-channel
    │   ├── sandbox · subagent · remote-agent · dynamic-workflow · schedule · hook · state
    │   └── instrumentation · eval
    ├── foundations/             # cross-cutting rules a correct agent must obey
    │   ├── design-patterns.md   #   the ten reusable durable-agent architecture patterns
    │   ├── project-layout.md · execution-and-durability.md · security-and-deployment.md
    │   └── auth-and-route-protection.md · observability.md
    ├── examples/acme-support.md # a complete, annotated worked agent
    ├── client-and-frontend.md   # consuming the agent (HTTP API, eve/client, useEveAgent)
    ├── anti-patterns.md         # Bad | Good | Why, keyed to the hard-rule slugs
    └── verification.md          # the proof chain: eve info → tsc → drive a turn → eval
```

Each `components/*.md` follows a fixed eight-section contract (*Slot & import · When to use ·
Definition contract · Patterns · Lifted from the repo · Durability & safety · Common mistakes ·
Source references & never invent*), and every code example is verified to compile against eve's
public API.

## Install

The skill directory is [`eve/`](./eve). Drop it into a Claude Code skills directory.

**Per project** (committed alongside your repo, the recommended path):

```bash
git clone https://github.com/jerryzhao173985/eve-skills.git
cp -R eve-skills/eve .claude/skills/eve
```

**Per user** (available in every project on your machine):

```bash
git clone https://github.com/jerryzhao173985/eve-skills.git
cp -R eve-skills/eve ~/.claude/skills/eve
```

Claude Code reads `eve/SKILL.md`'s frontmatter and auto-loads the skill when a request matches its
triggers (`eve`, `eve agent`, `defineTool`, `agent/instructions.md`, `eve dev`, `eve init`, durable
agent, …). For the framework itself and the canonical docs, see
[eve.dev/docs](https://eve.dev/docs) (also bundled at `node_modules/eve/docs` once `eve` is
installed).

## How it works

- **The filesystem is the configuration.** A file's location says what it does; its path gives it a
  name. The skill enforces eve's invariant — identity is path-derived, never a `name` field.
- **Progressive disclosure.** `SKILL.md` routes; you load only the reference for the slot you are
  authoring. `references/pipeline.md` is the spine (the four-phase workflow + the discipline).
- **Cite or `[VERIFY]`.** If a helper, field, or import path is not exported from
  `packages/eve/src/public/index.ts` (or documented in eve's docs), it does not exist. Every claim is
  grounded; anything ungroundable is marked.
- **Verify, don't assert.** The skill ends every authoring task with `eve info` → `tsc` → a driven
  turn or an eval.

## Validate

The repo validates itself — routing resolution, relative-link integrity, and structural cleanliness —
and runs the same check in CI on every push:

```bash
bash scripts/check.sh
```

## Scope

In scope: authoring the `agent/` directory and `evals/`, and verifying it against eve's public API.
Out of scope: changing the eve framework source itself (that is product work on the framework, not
agent authoring).

## Acknowledgements

[**eve**](https://github.com/vercel/eve) is built by [Vercel](https://vercel.com) and licensed under
Apache-2.0. This skill documents eve's public authoring surface; the small illustrative code snippets
labeled "Lifted from the repo" are drawn from eve's public documentation and CI-tested fixtures and
are cited inline to their source. All framework credit belongs to the eve authors.

## License

[MIT](./LICENSE) © 2026 Jerry Zhao. (The eve framework it documents is Apache-2.0, Vercel.)
