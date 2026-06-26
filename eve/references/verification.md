# Verification — proving a generated eve agent is correct

eve gives you a deterministic verification chain. Use it after authoring or
editing any agent; do not declare an agent "done" until at least steps 1–2 pass
and every `[VERIFY]` marker is resolved. This mirrors the agent-skill discipline:
the source is canonical, every claim is grounded, and a mechanical check is the
audit result — not your confidence.

## The verification oracle (in order)

### 1. `eve info` — discovery is the first audit

```bash
npx eve info          # human-readable; run this FIRST when anything is surprising
npx eve info --json   # machine-readable snapshot
```

`eve info` resolves the application and prints the discovered surface (tools,
skills, subagents, schedules, channels, connections, routes, sandbox, hooks) plus
**discovery diagnostics**. It is faster than booting the server and it is where
you confirm two things:

- **Every file you wrote was discovered in the slot you intended.** If your tool
  is missing, the file is in the wrong slot, has an illegal slug, or collides
  with another file. (`docs/reference/project-layout.md:114-116`)
- **Zero error diagnostics.** Unknown directories warn; illegal filenames and
  slot collisions (a `.md` and a `.ts` for the same slot, two modules for one
  flat slot) are *errors* that fail the build.

### 2. Typecheck — `ExactDefinition` is a compile-time guard

```bash
npx tsc --noEmit      # or: pnpm typecheck
```

The `define*` helpers wrap `ExactDefinition`, which types any key outside the
public shape as `never`. So an authored `name:`, a misspelled config key, or a
wrong `approval` return type is a **compile error**, not a silent runtime
surprise. A clean typecheck proves your definitions match the public contract.
(`packages/eve/src/public/definitions/exact.ts`; `docs/reference/typescript-api.md`)

### 3. `eve build` — the full compile + artifacts

```bash
npx eve build
```

`eve build` compiles the agent into `.eve/` and builds the host output. Even on a
partial failure it preserves inspectable artifacts:

| Artifact | Inspect it to confirm |
|---|---|
| `.eve/discovery/agent-discovery-manifest.json` | what eve found on disk |
| `.eve/discovery/diagnostics.json` | authored-shape errors/warnings |
| `.eve/compile/compiled-agent-manifest.json` | the serialized surface the runtime will load (models resolved, tools/skills/channels/connections present) |
| `.eve/compile/compile-metadata.json` | `status: "ready" \| "failed"` + sha256 of each artifact |

When `eve build` fails on discovery errors it prints the full diagnostics report
(severity, message, source path). Read it; fix the violation rather than working
around it. (`docs/reference/cli.md:56-72`, `docs/guides/deployment.md:9-16`)

### 4. Drive a real turn — behavior, not just shape

A passing typecheck proves the agent *compiles*; it does not prove it *runs*.
Drive a turn against a headless dev server:

```bash
npx eve dev --no-ui      # prints a local URL; controllable/background mode
# then, against the printed host:
curl -X POST http://127.0.0.1:3000/eve/v1/session \
  -H 'content-type: application/json' -d '{"message":"<a prompt that exercises your change>"}'
# capture the x-eve-session-id header, then:
curl http://127.0.0.1:3000/eve/v1/session/<sessionId>/stream
```

Watch the NDJSON stream for the events that prove your change ran:
`actions.requested` (the model called your tool), `action.result` (it returned),
`input.requested` (an approval/question parked), `message.completed` (the reply).
For a typed client instead of raw curl, use `eve/client` (see
`references/client-and-frontend.md`). (`docs/getting-started.mdx:111-182`)

### 5. Write an eval — the durable, repeatable proof

The strongest verification is an eval: it boots a real server, drives sessions
over the real HTTP surface, and grades the result, so a passing eval means the
agent booted, accepted a request, and produced what you asserted. Add one under
app-root `evals/` and run `eve eval`. (`references/components/eval.md`,
`docs/evals/overview.mdx`)

```ts title="evals/smoke.eval.ts"
import { defineEval } from "eve/evals";
import { includes } from "eve/evals/expect";

export default defineEval({
  async test(t) {
    await t.send("What is the weather in Brooklyn?");
    t.completed();
    t.calledTool("get_weather");
    t.check(t.reply, includes("Sunny"));
  },
});
```

## The `[VERIFY]` discipline

Any claim you cannot ground in `packages/eve/src/public/index.ts`, a `define*`
type, or `docs/**` gets a literal `[VERIFY]` marker at the point of use, with a
one-line note on what is unconfirmed. Keep a running tally. Before you call the
work done, resolve every marker by:

- reading more source/docs and grounding it, or
- downgrading the code to a grounded alternative, or
- reporting it to the user as a known limitation.

A `[VERIFY]` marker is cheap; an invented config key that silently no-ops is
expensive and surfaces in someone else's incident.

## Post-authoring checklist

Run this tick-list and paste it back so a reviewer can see the audit ran:

1. `eve info` shows every authored file in its intended slot, **zero error
   diagnostics**.
2. `tsc --noEmit` is clean (no `name` fields, no unknown config keys, approval
   return types valid).
3. No invented APIs: every import resolves to a public `eve/...` subpath; every
   helper/field is in `public/index.ts` or `docs/**`.
4. Hard rules hold (see `SKILL.md`): required slots present; side effects gated
   or idempotent; secrets not returned/leaked; `channels/`/`schedules/` only at
   root; custom channels verify constant-time and don't trust body identity;
   `placeholderAuth()` replaced for prod targets.
5. If behavior changed: a turn was driven (step 4) **or** an eval was added
   (step 5), and it passed.
6. Every `[VERIFY]` marker is resolved or explicitly reported.

If any check fails, fix it before declaring success. State plainly what was
built, what was verified and how (paste the `eve info`/typecheck/eval result),
and what remains `[VERIFY]`. Never claim an agent works without having run the
oracle against it.

## Note on the framework repo's own checks

When you are working *inside the eve framework repo* (`packages/eve/**`),
additional gates apply — `pnpm typecheck`, `pnpm lint`, `pnpm guard:invariants`
(mechanical code-invariant checks), `pnpm test`, and the docs/changeset rules in
`CLAUDE.md`. Those govern *framework development*, not *agent authoring*; for an
authored agent the chain above (`eve info` → `tsc` → `eve build` → turn/eval) is
the line of defense.

## Source references

- `docs/reference/cli.md` — `eve info`/`build`/`dev`/`eval` and the `.eve/` artifacts
- `docs/reference/project-layout.md:114-116` — "why didn't eve discover my file → run eve info"
- `docs/getting-started.mdx:111-182` — driving a turn over HTTP
- `docs/evals/overview.mdx` — evals as end-to-end proof
- `packages/eve/src/public/definitions/exact.ts` — `ExactDefinition` (the compile-time guard)
