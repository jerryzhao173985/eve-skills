# eve — agent-authoring skill

This skill teaches you to author a correct, idiomatic **eve agent**: a directory under `agent/` that the eve framework compiles and runs as a durable backend AI agent.

**Start at `SKILL.md`.** It is the orchestrator: it names the canonical source of truth (`packages/eve/src/public/index.ts` + `node_modules/eve/docs/**`), the public import surface, the path-derived authoring model, the Hard rules, and a routing table to the `references/` files. SKILL.md alone is insufficient for any non-trivial task — load the reference named in the routing table for the slot you are authoring.

Core stance:

- **The filesystem is the configuration.** A file's location says what it does; its path gives it a name. Never author a `name`/`id` field — eve rejects it.
- **Durable by default.** Turns checkpoint at steps; parked work resumes; an interrupted step re-runs, so gate non-idempotent side effects on approval.
- **Cite or `[VERIFY]`.** If a helper/field/import is not exported from `public/index.ts` (or documented in `docs/**`), it does not exist. Ground every API; mark anything ungroundable `[VERIFY]`.
- **Verify with `eve info` + typecheck.** Discovery diagnostics and `ExactDefinition` catch slot typos and stray fields before runtime.

Scope: authoring `agent/**` and `evals/**`. Out of scope: editing the eve framework itself (`packages/eve/**`).
