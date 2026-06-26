# Component catalog

The building blocks you compose into an `agent/` tree. Each has a file in this
directory following the eight-section contract in `../pipeline.md`. Load the one
you are authoring; do not pre-load the set.

**Reach for the lightest component that fits.** A skill before a subagent. A
tool before a connection. A built-in override before a new tool. The "Reach for
it when / Not when" column encodes those choices.

| Component | Slot | Helper (import) | Reach for it when / Not when |
|---|---|---|---|
| [agent-config](./agent-config.md) | `agent/agent.ts` | `defineAgent` (`eve`) | Set model/reasoning/compaction. Required `model` when the file exists. |
| [instructions](./instructions.md) | `agent/instructions.{md,ts}` \| `instructions/` | `defineInstructions` (`eve/instructions`) | The always-on identity/contract. Required on root. Move long procedures to a **skill** instead. |
| [tool](./tool.md) | `agent/tools/<name>.ts` | `defineTool` (`eve/tools`) | A typed action in the app runtime. Not for: pulling tools from an external server (use a **connection**). |
| [dynamic-tool](./dynamic-tool.md) | `agent/tools/<name>.ts` | `defineDynamic` (`eve/tools`) | The tool set depends on the caller/tenant/external data at session start. Not when a static tool will do. |
| [approval](./approval.md) | a tool/connection `approval` field | `always`/`once`/`never` (`eve/tools/approval`) or a policy | Gate a consequential side effect on a human. Always for irreversible/financial/external effects. |
| [skill](./skill.md) | `agent/skills/<name>.{md,ts}` \| `<name>/SKILL.md` | `defineSkill` (`eve/skills`) | An optional procedure loaded on demand. Not when the agent needs a different prompt+tools (use a **subagent**). |
| [dynamic-context](./dynamic-context.md) | `agent/{instructions,skills}/<name>.ts` | `defineDynamic` (`eve/instructions` \| `eve/skills`) | Per-caller instructions or loadable skills resolved at runtime from `ctx.session.auth`. |
| [mcp-connection](./mcp-connection.md) | `agent/connections/<name>.ts` | `defineMcpClientConnection` (`eve/connections`) | An external service already exposes an MCP server. |
| [openapi-connection](./openapi-connection.md) | `agent/connections/<name>.ts` | `defineOpenAPIConnection` (`eve/connections`) | An external service publishes an OpenAPI/Swagger doc. |
| [eve-channel](./eve-channel.md) | `agent/channels/eve.ts` | `eveChannel` (`eve/channels/eve`) + `eve/channels/auth` | Override the default HTTP channel's route auth. Mounted even with no file. |
| [platform-channel](./platform-channel.md) | `agent/channels/<platform>.ts` | `slackChannel`/`githubChannel`/… (`eve/channels/<platform>`) | Reach users on Slack/Discord/GitHub/Linear/Telegram/Twilio/Teams. |
| [custom-channel](./custom-channel.md) | `agent/channels/<name>.ts` | `defineChannel` (`eve/channels`) | A surface eve doesn't ship: an internal webhook, a WebSocket, a bespoke API. |
| [sandbox](./sandbox.md) | `agent/sandbox.ts` \| `sandbox/sandbox.ts` | `defineSandbox` (`eve/sandbox`) | Customize the isolated `/workspace` (backend, setup, network policy, seeds). A default sandbox already exists. |
| [subagent](./subagent.md) | `agent/subagents/<id>/` | `defineAgent` (`eve`) | A local specialist with its own prompt+tools, or parallel fan-out. Not when a skill would do. |
| [remote-agent](./remote-agent.md) | `agent/subagents/<name>.ts` | `defineRemoteAgent` (`eve`) + `eve/agents/auth` | Delegate to another *separately deployed* eve agent over HTTP. |
| [dynamic-workflow](./dynamic-workflow.md) | `agent/tools/workflow.ts` | `ExperimentalWorkflow` (`eve/tools`) | Let the model orchestrate its own subagents from code in one durable step (opt-in, experimental). |
| [schedule](./schedule.md) | `agent/schedules/<name>.{ts,md}` | `defineSchedule` (`eve/schedules`) | Run on a cron cadence. Root-only. |
| [hook](./hook.md) | `agent/hooks/<slug>.ts` | `defineHook` (`eve/hooks`) | Observe stream events (audit, metrics, persistence). Cannot inject model context — use `defineDynamic` for that. |
| [instrumentation](./instrumentation.md) | `agent/instrumentation.ts` | `defineInstrumentation` (`eve/instrumentation`) | Export OpenTelemetry traces to your backend. Root-only. (The Agent Runs dashboard needs none of this — see `../foundations/observability.md`.) |
| [state](./state.md) | runtime code (tools/hooks) | `defineState` (`eve/context`) | Durable per-session working memory. Not for cross-session/shared data (use a DB/connection). |
| [eval](./eval.md) | `evals/*.eval.ts` (+ `evals.config.ts`) | `defineEval`/`defineEvalConfig` (`eve/evals`) | A scored regression check over the real HTTP surface. Lives in app-root `evals/`, a sibling of `agent/`. |

## Cross-cutting (not components — always apply)

- `../foundations/project-layout.md` — where every file goes, the naming rule, what reaches the workspace.
- `../foundations/execution-and-durability.md` — sessions/turns/steps, replay, parking; the rules durable-safe code obeys.
- `../foundations/security-and-deployment.md` — the trust boundary, route auth, shipping.
- `../foundations/auth-and-route-protection.md` — the inbound auth walk + verifiers (`vercelSubject`, custom `AuthFn`), and outbound tool/connection sign-in (`ctx.getToken`, Vercel Connect).
- `../foundations/observability.md` — the zero-config Agent Runs dashboard, `$eve.*` workflow run tags, the trace hierarchy, and debugging.
- `../foundations/design-patterns.md` — the ten recurring durable-agent architecture patterns and each one's authoring consequence.

## Consuming the agent (not a building block)

- `../client-and-frontend.md` — the HTTP API, `eve/client`, and `useEveAgent` for browser UIs.
