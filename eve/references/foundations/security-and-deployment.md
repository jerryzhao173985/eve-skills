# Deploying & Securing an eve Agent

Operational guidance for shipping an eve agent to production and locking it down.
eve runs the **same HTTP contract** (`/eve/v1/health`, `/session`,
`/session/:id/stream`, channels, callbacks, schedules) locally, on Vercel, and on
a self-hosted Node process — only the build output, workflow world, and sandbox
backend differ per environment.

Sources: `docs/guides/deployment.md`, `docs/concepts/security-model.md`,
`docs/tools/human-in-the-loop.md`, plus framework source under `packages/eve/src`.

---

## 1. Deploy overview — the CLI surface

`eve` is the only binary (`packages/eve/package.json` → `bin.eve`). Bare `eve`
with no command defaults to **`eve dev`** (`cli/run.ts:643`).

| Command | What it does |
| --- | --- |
| `eve init [target]` | Scaffold a new agent dir or add `agent/` to an existing project. Bare `eve init` from a coding agent just prints the setup guide. |
| `eve info [--json]` | Inspect the resolved app: roots, compile status, diagnostics, model, skills/tools/channels, artifact paths, route contract. |
| `eve build` | Compile `.eve/` artifacts + build the host output. Writes **Vercel Build Output under `.vercel/output`** when `VERCEL` is set, else **Nitro Node output under `.output/`**. |
| `eve start [--host] [--port]` | Spawn the built `.output/server/index.mjs`, health-poll `/eve/v1/health`, print the URL. Self-host entrypoint. |
| `eve dev [url]` | Local Nitro dev server (watch + HMR) + interactive TUI. A bare URL connects the TUI to a remote/deployed server. `--no-ui`/non-TTY runs headless. |
| `eve link` | Interactively pick a Vercel team+project, `vercel link`, pull env so a gateway credential lands in `.env.local`. Interactive only. |
| `eve deploy` | `vercel deploy --prod`. Links first if unlinked (interactive) or refuses with guidance (non-TTY). |
| `eve eval [ids...]` | Run discovered evals against a local dev server or a `--url` remote. Exit 0 all-pass / 1 any-fail / 2 config error. |
| `eve channels add\|list` | Scaffold/list channels under `agent/channels/`. |

**Two deploy paths, one contract** (`docs/guides/deployment.md:18-39`):

- **Vercel**: `eve build` (with `VERCEL` set) emits Vercel Build Output; the
  Workflow SDK runs on Vercel Workflow; `defaultBackend()` selects Vercel
  Sandbox. Deploy with `vercel deploy` (or push to a Git-connected project, or
  `eve deploy`).
- **Self-host**: `eve build && PORT=3000 eve start --host 0.0.0.0`. eve writes
  standard Nitro output under `.output/`; the Workflow SDK uses a **local world
  persisting under `.workflow-data`** (put that on persistent storage); you bring
  your own TLS/routing/autoscaling/log collection and your own route auth.

---

## 2. Environment variables & secrets

Set these **in the deployment environment or secret manager — never in source,
never in compiled artifacts** (`docs/guides/deployment.md:42-48`):

- **A model credential.** Pick one per your routing choice:
  - *Gateway-routed* (string model id like `"anthropic/claude-opus-4.8"`):
    Vercel project OIDC (`VERCEL_OIDC_TOKEN`, auto on a linked Vercel project),
    or `AI_GATEWAY_API_KEY` from any non-Vercel host.
  - *Direct provider* (a provider object, e.g. `anthropic("claude-opus-4-8")`):
    install the AI SDK package and set that provider's key —
    `ANTHROPIC_API_KEY` / `OPENAI_API_KEY`. Bypasses the Gateway entirely.
- **Route-auth secrets** referenced by your channel's `auth` — e.g.
  `ROUTE_AUTH_BASIC_PASSWORD`, JWT/OIDC signing keys.
- **Channel signing secrets** for any platform channel (Slack/GitHub/etc.).
- Optional: `VERCEL_AUTOMATION_BYPASS_SECRET` locally to drive a
  preview-protected deployment with `eve dev <url>`.

Route-auth secrets are **never serialized into the compiled discovery or
module-map artifacts**; the runtime re-materializes them from the authored
channel definition (`docs/guides/deployment.md:48`). The scaffold's
`.vercelignore` explicitly ignores `.env*` so a source deploy never uploads a
bare `.env`.

**Model routing recap** (`docs/guides/deployment.md:50-81`) — the *shape* of
`model` in `agent/agent.ts` decides the path:

```ts
// Gateway-routed (string id, dotted): OIDC on Vercel, AI_GATEWAY_API_KEY elsewhere
export default defineAgent({ model: "anthropic/claude-opus-4.8" });

// Direct provider (object, hyphenated id): reads ANTHROPIC_API_KEY, no Gateway
import { anthropic } from "@ai-sdk/anthropic";
export default defineAgent({ model: anthropic("claude-opus-4-8") });
```

`modelOptions.providerOptions.gateway.byok` still routes through the Gateway; it
only changes which upstream key the Gateway uses.

---

## 3. Sandbox backend & auth per environment

### Sandbox backend (`docs/guides/deployment.md:83-98`)

Attach a backend on the sandbox definition, or omit it and let
`defaultBackend()` pick per environment:

```ts title="agent/sandbox/sandbox.ts"
import { defineSandbox } from "eve/sandbox";
import { vercel } from "eve/sandbox/vercel";

export default defineSandbox({
  backend: vercel(), // hosted Vercel Sandbox
});
```

- `defaultBackend()` resolves on first use, in priority order: **Vercel** (when
  `process.env.VERCEL`) → **Docker** (daemon reachable) → **microsandbox** →
  **just-bash** (pure-JS fallback) — `public/sandbox/backends/default.ts`.
- One definition works in both environments. For a self-deployed process leave
  `defaultBackend()` or pin a non-Vercel backend (`docker()`/`microsandbox()`)
  or write a custom `SandboxBackend`. **Do not pin `vercel()` unless that process
  should create hosted Vercel sandboxes.**

**Build-time prewarm** (`docs/guides/deployment.md:100-112`): on hosted builds
eve prewarms reusable Vercel sandbox templates so the first session skips
cold-start. **If build-time prewarm fails, the build fails.** Prewarm runs only
when both `VERCEL` and `VERCEL_DEPLOYMENT_ID` are present; if `VERCEL` is set but
`VERCEL_DEPLOYMENT_ID` is missing, eve warns it skipped prewarming — **do not
`vercel deploy --prebuilt` that build** (its output may reference templates that
were never provisioned). Run `vercel deploy` instead.

### Auth per environment — replace `placeholderAuth()` before prod

Auth **fails closed**: routes return `401` unless an `AuthFn` in the walk admits
the request; admitting anonymous callers takes an explicit `none()`
(`docs/concepts/security-model.md:75-77`). The scaffold ships a placeholder that
rejects production browser traffic until you replace it.

The scaffolded `agent/channels/eve.ts` (imports and `auth` array from
`setup/scaffold/create/web-template.ts`; comments condensed):

```ts title="agent/channels/eve.ts (scaffold)"
import { eveChannel } from "eve/channels/eve";
import { localDev, placeholderAuth, vercelOidc } from "eve/channels/auth";

export default eveChannel({
  auth: [
    localDev(),        // open on localhost for `eve dev`/REPL; ignored in prod
    vercelOidc(),      // lets the eve TUI + your Vercel deployments reach the agent
    placeholderAuth(), // REJECTS browser requests in production — replace me
  ],
});
```

Swap `placeholderAuth()` for a real policy. Production helpers all come from
**`eve/channels/auth`** (`packages/eve/src/public/channels/auth.ts`):

```ts title="agent/channels/eve.ts (production)"
import { eveChannel } from "eve/channels/eve";
import { localDev, vercelOidc, httpBasic } from "eve/channels/auth";

export default eveChannel({
  auth: [
    localDev(),
    vercelOidc(),
    httpBasic({ username: "ops", password: process.env.ROUTE_AUTH_BASIC_PASSWORD! }),
  ],
});
```

Available `AuthFn` helpers (all from `eve/channels/auth`): `httpBasic()`,
`jwtHmac()`, `jwtEcdsa()`, `oidc()`, `vercelOidc()`, `localDev()`,
`none()` (explicit anonymous), `placeholderAuth()` (fail-closed default). Or
write a custom `AuthFn` that validates your own sessions/API keys/IdP.

**Self-host caveat**: do not rely on `vercelOidc()` as the only production
authenticator off Vercel — your host cannot verify it. Use Basic auth,
JWT/OIDC verification for your IdP, or a custom verifier
(`docs/guides/deployment.md:118`, `:146`).

---

## 4. Security trust boundary & credential handling

The agent runs across **two contexts** with a trust boundary between them
(`docs/concepts/security-model.md:8-21`):

| | App runtime (trusted) | Sandbox (isolated) |
| --- | --- | --- |
| `process.env` / secrets | Yes | **No** |
| Your Node.js code | Yes | **No** |
| Network | Unrestricted | **Controlled by policy** |
| Filesystem | App's own | Isolated `/workspace` |

- **Tools, model calls, connections, state, and durable execution all run in the
  trusted app runtime** (full `process.env`, Node). On Vercel this is a Vercel
  Function. Only **shell commands** execute in the sandbox; even the built-in
  `bash`/`read_file`/`write_file`/`glob`/`grep` tools live in the app runtime and
  *proxy* into the sandbox.
- **Secrets never reach the sandbox or the model.** Trace: a `charge_card` tool's
  `execute` runs in the app runtime, reads `process.env.STRIPE_KEY`, calls
  Stripe, returns `{ ok: true }`. The model sees only `{ ok: true }` — it drives
  work through tool **results**, never by holding a credential
  (`docs/concepts/security-model.md:19-21`).
- **Credential brokering** gives the model *authenticated* sandbox egress (e.g.
  `git clone` of a private repo) by injecting auth headers at the sandbox
  firewall for matching domains. The secret stays in the app runtime; the sandbox
  process only sees the response (`docs/concepts/security-model.md:47-49`).
- **Connection tokens** (MCP/OpenAPI) are resolved per step from `getToken()` or
  OAuth, injected into every outbound request, **cached per step and never
  serialized to durable state** — and never reach the model
  (`docs/concepts/security-model.md:52-53`).
- **Channels verify signatures in constant time** and **never trust
  body-supplied identity.** Platform channels (Slack/GitHub/Telegram/Twilio)
  HMAC-verify the raw body with a constant-time compare; derive the caller from a
  *verified* signature/token, never from a `principalId` the body claims. Any
  custom channel must do the same (`docs/concepts/security-model.md:56-69`).
- **Authored skill/schedule markdown frontmatter is data.** The eval-capable
  fence engines (`---js` / `---javascript`) are **disabled** and throw rather than
  running; frontmatter must parse to a plain YAML object
  (`docs/concepts/security-model.md:71-73`).
- **Approval gates make non-idempotent side effects replay-safe.** A step
  interrupted mid-flight re-runs (durable replay), so a charge/email behind an
  `always()` approval can't re-fire from a re-run step without a fresh human
  decision. Omitting `approval` runs without a prompt — gate sensitive,
  irreversible, financial, or regulated actions explicitly
  (`docs/tools/human-in-the-loop.md:36-57`).

---

## 5. Pre-production checklist

From `docs/concepts/security-model.md:79-96` and `docs/guides/deployment.md:195-204`:

- [ ] Replace `placeholderAuth()` in `agent/channels/eve.ts` with a real
      `AuthFn` (`vercelOidc()`, `httpBasic()`, `oidc()`, or your own). **Verify an
      unauthenticated production request gets `401`.**
- [ ] Verify channel signatures. Each platform channel needs its signing secret
      set; custom channels must verify signatures in constant time and never trust
      body-supplied identity.
- [ ] Keep secrets in `process.env`, never in compiled artifacts, never passed
      into the sandbox. Route privileged calls through tools or connections.
- [ ] Scope connection tokens to the least privilege the agent needs; they reach
      hosts but never the model.
- [ ] Set a sandbox network policy tighter than `allow-all` if the model
      shouldn't have open egress; use credential brokering for authenticated egress.
- [ ] Don't surface untrusted text as markup — escape model-/user-controlled
      strings rendered into a channel UI.
- [ ] `eve build` succeeds, and writes `.vercel/output` when `VERCEL` is set.
- [ ] Provider keys and route-auth secrets are set in the deployment environment.
- [ ] The sandbox backend matches the environment (`vercel()` or `defaultBackend()`).
- [ ] On Vercel, build-time prewarm reused or built templates without failing.
- [ ] `vercel deploy` succeeds, or your self-hosted process starts with `eve start`.
- [ ] The health, session, and stream routes respond on the deployment URL.

**Verify the live deployment** (`docs/guides/deployment.md:153-181`):

```bash
curl https://<your-app>/eve/v1/health
curl -X POST https://<your-app>/eve/v1/session \
  -H 'content-type: application/json' -d '{"message":"Hello from production"}'
curl https://<your-app>/eve/v1/session/<sessionId>/stream
eve dev https://<your-app>   # interactive smoke test (set VERCEL_AUTOMATION_BYPASS_SECRET if preview-protected)
```

---

## 6. Rules & gotchas

- **Auth fails closed.** `placeholderAuth()` and the framework default both reject
  production browser traffic; anonymous access requires an explicit `none()`
  (`docs/concepts/security-model.md:75-77`).
- **`VERCEL_TEAM_ID` must NOT be set at build.** Stable Vercel sandbox template
  scopes key on `VERCEL_PROJECT_ID` — the only id present at both build-time
  prewarm and deployed runtime. A build-only id (like team id) would make the
  prewarmed template "not provisioned" at runtime
  (`runtime/sandbox/keys.ts:138-166`; enforced by CLAUDE.md / e2e guidance).
- **Build prewarm failure aborts the build** (`docs/guides/deployment.md:110`);
  `VERCEL` without `VERCEL_DEPLOYMENT_ID` skips prewarm and warns — don't
  `vercel deploy --prebuilt` such a build.
- **Schedules need a task runner off Vercel.** The default
  `eve build && eve start` path starts Nitro's schedule runner; Vercel wires
  schedules to Vercel Cron automatically. A custom HTTP-only host must also run
  Nitro scheduled tasks or trigger the same work from its own scheduler
  (`docs/guides/deployment.md:148`).
- **Self-host explicit choices**: persist `.workflow-data`, use a direct provider
  model or `AI_GATEWAY_API_KEY`, replace `vercelOidc()`, and pick a non-Vercel
  sandbox backend. Treat Vercel Cron, Sandbox prewarm, Deployment Protection
  bypass, and the Agent Runs dashboard as Vercel-only conveniences
  (`docs/guides/deployment.md:141-149`).
- **Direct vs gateway model ids differ.** Direct Anthropic ids use hyphens
  (`claude-opus-4-8`); the dotted form (`anthropic/claude-opus-4.8`) is the
  Gateway id (`docs/guides/deployment.md:81`).
- **Same HTTP contract everywhere.** Health/session/stream/channel/tool/subagent
  routes are identical local, on Vercel, and self-hosted — any client that can
  reach and authenticate to those routes can talk to the agent.

---

## 7. Source references

| Topic | Source |
| --- | --- |
| Build paths (Vercel Build Output vs Nitro `.output/`) | `docs/guides/deployment.md:8-39`; `packages/eve/src/internal/nitro/host/build-application.ts` |
| Env, secrets, model routing | `docs/guides/deployment.md:41-81` |
| Sandbox backend per env + prewarm | `docs/guides/deployment.md:83-112`; `packages/eve/src/public/sandbox/backends/default.ts` |
| Auth helpers (`httpBasic`/`jwtHmac`/`jwtEcdsa`/`oidc`/`vercelOidc`/`localDev`/`none`/`placeholderAuth`) | `packages/eve/src/public/channels/auth.ts` (export `eve/channels/auth`) |
| Scaffolded channel + placeholder | `packages/eve/src/setup/scaffold/create/web-template.ts` |
| Self-host (`eve start`, `.workflow-data`, schedules) | `docs/guides/deployment.md:130-151` |
| Trust boundary table, credential brokering, channel verification, markdown-is-data, fail-closed | `docs/concepts/security-model.md:8-96` |
| Approval gates / replay safety | `docs/tools/human-in-the-loop.md:36-57` |
| `VERCEL_TEAM_ID` build caveat | `packages/eve/src/runtime/sandbox/keys.ts:138-166` |
| CLI surface | `packages/eve/src/cli/run.ts`; `cli/commands/{init,info,deploy,link,channels}.ts` |
