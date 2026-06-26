# sandbox — the isolated /workspace bash environment

The agent's one isolated bash environment, rooted at `/workspace`. Override it
only to add setup, seed files, pick a backend, or lock down the network — a
working sandbox already exists. Follows the eight-section contract in
`../pipeline.md`.

## 1. Slot & import

| What | Value |
|---|---|
| Slot (shorthand) | `agent/sandbox.ts` — definition only, no seeds |
| Slot (folder) | `agent/sandbox/sandbox.ts` + `agent/sandbox/workspace/**` seeds |
| Subagent slot | `agent/subagents/<id>/sandbox.ts` (its own; never inherited) |
| Helper | `defineSandbox` from `eve/sandbox` |
| Backends | `defaultBackend` from `eve/sandbox`; `vercel` from `eve/sandbox/vercel`; `docker` from `eve/sandbox/docker`; `microsandbox` from `eve/sandbox/microsandbox`; `justbash` from `eve/sandbox/just-bash` |
| Runtime handle | `await ctx.getSandbox()` inside any tool/step/model callback |

```ts
import { defaultBackend, defineSandbox } from "eve/sandbox";
import { vercel } from "eve/sandbox/vercel"; // only when pinning a backend
```

Note the import split: `defineSandbox`/`defaultBackend` come from `eve/sandbox`;
every pinned backend is a *nested* import, and `justbash()` ships from
`eve/sandbox/just-bash` (`sandbox.md:276`; `docs/sandbox.mdx:115`). Identity is
path-derived — there is **no `name` field** (`sandbox.md:106`).

## 2. When to use

A working sandbox exists by default with nothing to author; the built-in
`bash`, `read_file`, `write_file`, `glob`, `grep` tools already target it
(`docs/sandbox.mdx:6,8`). Create an `agent/sandbox*` file **only** to:

- add setup that every later session inherits (clone a repo, install a CLI),
- seed files into `/workspace`,
- pick or pin a backend,
- lock down or broker the network.

If the request is just "let the agent run shell commands," the default already
covers it — do not scaffold a sandbox (`sandbox.md:16-19`). To *use* the sandbox
from authored code, call `ctx.getSandbox()`; you never need a definition file for
that.

## 3. Definition contract

`defineSandbox(def)` is an identity helper that only attaches types
(`packages/eve/src/public/definitions/sandbox.ts:51`). Fields, all optional:

| Field | Scope | Purpose |
|---|---|---|
| `backend` | — | a factory, or `() => factory` to defer eval until env is set; omit for `defaultBackend()` (`docs/sandbox.mdx:111`; `sandbox-definition.ts:80-84`) |
| `bootstrap({ use })` | **template** | runs **once when the template builds**; only filesystem state carries forward (`docs/sandbox.mdx:166`) |
| `revalidationKey: () => string` | template | force a template rebuild; **only valid alongside `bootstrap`** — `never` otherwise (`sandbox-definition.ts:118,126`) |
| `onSession({ use, ctx })` | **session** | runs **once per session**; reads `ctx.session`; the place for network policy, per-user creds, one-time markers (`docs/sandbox.mdx:167`) |

`use(opts?)` returns a `SandboxSession`; in `onSession`, `opts` flow to the
backend's update path (e.g. `use({ networkPolicy: "deny-all" })`).

`SandboxSession` methods, relative paths anchored at `/workspace`
(`packages/eve/src/shared/sandbox-session.ts:93-144`; `docs/sandbox.mdx:47-56`):
`run({ command })` (blocks until exit), `spawn(options)` (returns a
`SandboxProcess` with `stdout`/`stderr`/`wait()`/`kill()`), `readTextFile` /
`writeTextFile`, `readBinaryFile` / `writeBinaryFile`, `readFile` / `writeFile`,
`removePath({ path, force, recursive })`, `resolvePath(path)`,
`setNetworkPolicy(policy)`. `sandbox.id` is a stable per-session id usable as a
cache key (`docs/sandbox.mdx:69`).

Backends (`docs/sandbox.mdx:117-123`): `vercel()` (hosted), `docker()` (local
container), `microsandbox()` (local VM, firewall + brokering), `justbash()`
(pure-JS, no real binaries or network), `defaultBackend()` (Vercel when
`process.env.VERCEL` → Docker → microsandbox → just-bash, cached for the
process). Network policy has three forms — `"allow-all"` (default), `"deny-all"`,
or a structured `{ allow, subnets }` — set on the factory, in `onSession`'s
`use()`, or mid-turn via `setNetworkPolicy` (`docs/sandbox.mdx:190-206`).

## 4. Patterns

**Use the sandbox from a tool** — the headline authored path:

```ts title="agent/tools/run_analysis.ts"
import { defineTool } from "eve/tools";
import { z } from "zod";

export default defineTool({
  description: "Run a Python analysis script and return its output.",
  inputSchema: z.object({ script: z.string() }),
  async execute({ script }, ctx) {
    const sandbox = await ctx.getSandbox();
    await sandbox.writeTextFile({ path: "analysis/run.py", content: script });
    const result = await sandbox.run({ command: "python analysis/run.py" });
    return { stdout: result.stdout };
  },
});
```

**Bootstrap (once) vs onSession (per session)** — provision shared tooling in
`bootstrap`, derive per-user state in `onSession` from `ctx.session`:

```ts title="agent/sandbox/sandbox.ts"
import { defineSandbox } from "eve/sandbox";
import { vercel } from "eve/sandbox/vercel";

export default defineSandbox({
  backend: vercel({ runtime: "node24", resources: { vcpus: 2 } }),
  revalidationKey: () => "repo-bootstrap-v1", // only valid with bootstrap
  async bootstrap({ use }) {
    const sandbox = await use();
    await sandbox.run({ command: "apt-get install -y jq" });
  },
  async onSession({ use, ctx }) {
    const sandbox = await use({ networkPolicy: "deny-all" });
    const user = ctx.session.auth.current;
    if (user === null) return;
    await sandbox.writeTextFile({ path: "SESSION_USER.txt", content: `${user.principalId}\n` });
  },
});
```

**Seed `/workspace`** (folder layout only): files under
`agent/sandbox/workspace/**` mirror into `/workspace/...` at session start, and
eve lists the top-level entries to the model (`docs/sandbox.mdx:73-85`).
`agent/sandbox/workspace/skills/...` is **rejected** — `/workspace/skills/` is
reserved; put skills under `agent/skills/`.

**Open-then-lock network**: leave the factory `allow-all` so `bootstrap` can
`git clone`, then `deny-all` in `onSession` (`docs/sandbox.mdx:204`). Broker
credentials at the firewall with a per-domain `transform` so the secret never
enters the sandbox; the `"*": []` catch-all keeps general egress open
(`docs/sandbox.mdx:208-225`).

## 5. Lifted from the repo

Real CI-tested fixture, `agent-tools-sandbox`. The definition uses
`defaultBackend()` so it runs locally (Docker) and on Vercel, with both lifecycle
hooks (`e2e/fixtures/agent-tools-sandbox/agent/sandbox/sandbox.ts:61-87`):

```ts
export default defineSandbox({
  backend,
  // Bump when the bootstrap output changes so the reusable template snapshot
  // is rebuilt rather than served stale.
  revalidationKey: () => "agent-tools-sandbox-bootstrap-v2",
  async bootstrap({ use }) {
    const sandbox = await use();
    await sandbox.writeTextFile({ path: SANDBOX_MARKER_PATH, content: SANDBOX_MARKER_TOKEN });
    await sandbox.writeTextFile({ path: SANDBOX_CLI_PATH, content: CLI_SCRIPT });
    const chmod = await sandbox.run({ command: `chmod +x ${SANDBOX_CLI_PATH}` });
    if (chmod.exitCode !== 0) throw new Error(`bootstrap: chmod of ${SANDBOX_CLI_PATH} failed: ${chmod.stderr}`);
  },
  async onSession({ use }) {
    const sandbox = await use();
    await sandbox.writeTextFile({ path: SANDBOX_SESSION_MARKER_PATH, content: SANDBOX_SESSION_MARKER_TOKEN });
  },
});
```

The matching tool exercises `getSandbox` + `writeTextFile` + `resolvePath` +
`run`, and checks `exitCode`
(`e2e/fixtures/agent-tools-sandbox/agent/tools/run_python.ts:21-36`):

```ts
const sandbox = await ctx.getSandbox();
await sandbox.writeTextFile({ path: scriptPath, content: script });
const result = await sandbox.run({ command: `python ${sandbox.resolvePath(scriptPath)}` });
if (result.exitCode !== 0) throw new Error(`run_python: python exited ${result.exitCode}: ${result.stderr}`);
return { sum: Number.parseInt(result.stdout.trim(), 10) };
```

Mid-turn `setNetworkPolicy` is exercised by the sibling probe, which flips to
`deny-all` then proves egress is blocked
(`e2e/fixtures/agent-tools-sandbox/agent/tools/network-probe.ts:20-29`):

```ts
const sandbox = await ctx.getSandbox();
await sandbox.setNetworkPolicy("deny-all");
const result = await sandbox.run({ command: "curl -sS --max-time 5 -o /dev/null https://example.com" });
return { blocked: result.exitCode !== 0, exitCode: result.exitCode, stderr: result.stderr };
```

## 6. Durability & safety

- **Trust boundary.** Tools/steps run in the **app runtime** with full
  `process.env`; only sandbox commands run isolated. Keep secrets in the tool,
  never write them into `/workspace`; broker authenticated egress at the firewall
  (`sandbox.md:21-23`; `docs/concepts/security-model.md:17-21`).
- **`/workspace` survives between turns** for the same session on every backend.
  Vercel VMs idle out (~30 min) but eve resumes the filesystem on the next
  message, even days later (`docs/sandbox.mdx:186`).
- **`bootstrap` is template-scoped.** Only filesystem state survives into
  sessions — network policy and other config do **not**; per-session config
  belongs in `onSession` (`docs/sandbox.mdx:166-169`).
- **Non-idempotent side effects can re-run.** A step interrupted mid-flight
  re-executes on resume, so make sandbox actions with external side effects
  idempotent or gate them behind approval
  (`docs/concepts/execution-model-and-durability.md:42-43`).
- **Backend policy limits.** Domain allow-lists + brokering work on `vercel()`
  and `microsandbox()`; Docker honors only `allow-all`/`deny-all`; just-bash
  **rejects `setNetworkPolicy`** (`docs/sandbox.mdx:206`).
- **Subagents get their own sandbox**, independent of the parent
  (`docs/sandbox.mdx:229`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `defineSandbox({ name: "main", backend })` | drop `name` — identity is path-derived | extra keys typed `never`; rejected at compile + runtime (`sandbox.md:106`) → see `../anti-patterns.md` `naming/authored-name-field` |
| `import { docker } from "eve/sandbox"` | `import { docker } from "eve/sandbox/docker"` | backends are nested imports; only `defineSandbox`/`defaultBackend` live on `eve/sandbox` (`docs/sandbox.mdx:115`) → `fabrication/invented-api` |
| `defineSandbox({ revalidationKey: () => "v1" })` with no `bootstrap` | add `bootstrap`, or drop the key | the type is `never` without `bootstrap` (`sandbox-definition.ts:126`) → `fabrication/invented-api` |
| setting `networkPolicy` only inside `bootstrap` and expecting it to persist | set it on the factory or in `onSession` | bootstrap config does not carry into sessions (`docs/sandbox.mdx:169`) |
| reading `process.env.STRIPE_KEY` from inside a `sandbox.run` command | read it in `execute`, or broker via network-policy `transform` | the sandbox has no `process.env`; doing so crosses the trust boundary (`docs/concepts/security-model.md:19-21`) → `tools/runtime-vs-sandbox`, `security/secret-leak` |
| `await ctx.getSandbox(opts)` | `await ctx.getSandbox()` | it takes **no** arguments and is async (`docs/sandbox.mdx:41`) → `fabrication/invented-api` |
| seeding `agent/sandbox/workspace/skills/playbook.md` | put it under `agent/skills/` | `/workspace/skills/` is reserved for skill discovery and rejected (`docs/sandbox.mdx:85`) |
| firing a non-idempotent `curl POST` from a tool with no approval | gate with `approval` or add an idempotency key | an interrupted step re-runs on resume (`docs/concepts/execution-model-and-durability.md:42-43`) → `hitl/ungated-side-effect` |

## 8. Source references & never invent

**Sources:**

- `docs/sandbox.mdx` — authoring spec: tools, seeding, backends, lifecycle,
  network policy, brokering.
- `docs/sandbox.mdx` — the deep reference this component summarizes.
- `packages/eve/src/public/definitions/sandbox.ts` — `defineSandbox`, exported
  option/session types.
- `packages/eve/src/shared/sandbox-definition.ts` — `bootstrap`/`onSession`
  shapes, `revalidationKey` union, deferred-factory form.
- `packages/eve/src/shared/sandbox-session.ts` — `SandboxSession` methods.
- `e2e/fixtures/agent-tools-sandbox/agent/**` — the CI-tested fixture above.

**Never invent:**

- No `name`/`id` field, nor any key outside `{ backend, description, bootstrap,
  revalidationKey, onSession }`.
- No wrong import path — `justbash()` is `eve/sandbox/just-bash`, not
  `eve/sandbox`.
- No `revalidationKey` without `bootstrap`; no expectation that `onSession`
  config persists into the template.
- No arguments to `ctx.getSandbox()`; no `SandboxSession` method beyond §3.
- No reading `process.env` or app secrets from inside a sandbox command. [VERIFY]
  any backend option not shown in `docs/sandbox.mdx` before using it.
