# eval — scored checks that boot & drive a real agent

An eval is **one imperative `async test(t)` function** that boots (or targets) a
real agent server, drives sessions over the HTTP protocol, and grades what comes
back. `t` is both the driver and the assertion surface — there is no declarative
`input`/`run`/`checks`/`scores` schema (`docs/evals/overview.mdx:63`).

## 1. Slot & import

Evals live in the **app-root `evals/` directory — a SIBLING of `agent/`, NOT
inside it**. Discovery walks `evals/**/*.eval.ts`; each `.eval.ts` file is one
eval by default (`docs/evals/overview.mdx:11-12`). Identity is the file path —
no `id`/`name` (`docs/evals/overview.mdx:12`).

```text
my-agent/
├── agent/                       # the agent (evals do NOT go here)
├── evals/
│   ├── evals.config.ts          # exactly one, at evals/ root — required
│   ├── smoke.eval.ts            # id: "smoke"
│   ├── data/cases.yaml          # fixture, not an eval
│   └── weather/
│       ├── shared.ts            # helper (no .eval.ts suffix → not discovered)
│       └── brooklyn-forecast.eval.ts   # id: "weather/brooklyn-forecast"
└── package.json
```

Imports — and the only legal sources for each (`packages/eve/package.json:154-173`):

```ts
import { defineEval, defineEvalConfig } from "eve/evals";
import { includes, equals, matches, similarity } from "eve/evals/expect";
import { loadJson, loadYaml } from "eve/evals/loaders";   // fixtures only
import { Braintrust } from "eve/evals/reporters";          // optional
```

## 2. When to use

- Lock in behavior before changing a prompt or tool — the run completed, the
  right tool ran, the reply contains the right text
  (`docs/evals/overview.mdx:6`).
- A passing eval proves the agent **booted, accepted a request, and produced
  what you asserted**, so evals double as fixture-owned CI e2e suites
  (`docs/evals/overview.mdx:8`).
- Reach for `t.judge.*` (LLM-as-judge) only when nothing deterministic captures
  "good" — it burns tokens (`docs/evals/judge.mdx:55`).

## 3. Definition contract

`defineEval({ test, description?, judge?, tags?, metadata?, timeoutMs?,
reporters? })` — `test` is the only required field; `defineEval` rejects `id`,
`name`, and every legacy declarative key (`input`/`run`/`checks`/`scores`/…)
with migration guidance (`docs/evals/overview.mdx:43`, `define-eval.ts:30-90`).

`defineEvalConfig({ judge?, reporters?, maxConcurrency?, timeoutMs? })` — all
optional, but **exactly one `evals.config.ts` must exist** at the `evals/` root
(`docs/evals/overview.mdx:47`, `discover.ts:148-174`). A fully deterministic
tree may pass `{}`.

`t` drive API (`docs/evals/cases.mdx:96-108`):

- `t.send(input)` — one turn; resolves to a turn carrying `.message` and
  `.expectOk()`. Same input as `ClientSession.send()` (string or structured).
- `t.sendFile(text, path, mediaType?)` — attach a local file as a data URL.
- `t.expectInputRequests(filter?)` — assert previous turn parked on human-in-the-loop (HITL), return
  pending requests.
- `t.respond(...responses)` / `t.respondAll(optionId)` — answer pending requests,
  send as the next turn.
- `t.newSession()` — independent session, same target; its events feed the
  **same** run-level assertions.
- Read: `t.reply` (last assistant message or `null`), `t.sessionId`, `t.events`,
  `t.log(msg)`, `t.signal` (timeout `AbortSignal`).

## 4. Patterns

**Three assertion surfaces** (`docs/evals/overview.mdx:68-74`):

**(a) Run-level methods** — read the whole run, take no value, **gate by
default** (`docs/evals/assertions.mdx:8-27`):

| Method | Asserts |
| --- | --- |
| `t.completed()` | Did not fail and did not park on HITL (subsumes `didNotFail`). |
| `t.didNotFail()` | No terminal failure / `turn.failed` / `step.failed` (parked runs pass). |
| `t.waiting()` | The run parked on HITL input (approval-shaped evals). |
| `t.messageIncludes(token)` | Joined assistant text contains `token` (string or RegExp). |
| `t.calledTool(name, opts?)` | A matching call happened (`input`/`output`/`isError`/`times`). |
| `t.notCalledTool(name)` / `t.usedNoTools()` | No call to `name` / no tool calls at all. |
| `t.toolOrder([...names])` | Names appear in order — others may interleave (subsequence). |
| `t.maxToolCalls(n)` | At most `n` tool calls. |
| `t.loadedSkill(skill, opts?)` | Sugar for `calledTool("load_skill", { input: { skill } })`. |
| `t.calledSubagent(name, opts?)` | A subagent delegation (`remoteUrl`/`output`). |
| `t.noFailedActions()` | No tool/subagent/skill action reported a failure. |
| `t.outputEquals(v)` / `t.outputMatches(schema)` | Deep-equality / Standard-Schema of structured output. |
| `t.event(predicate, label)` | Escape hatch over the typed event stream. |

`t.calledTool` and `t.usedNoTools` are **mutually exclusive** — assert one
(`docs/evals/assertions.mdx:37`).

**(b) `t.check(value, builder)`** — grade an explicit value
(`docs/evals/assertions.mdx:44-57`):

```ts
t.check(t.reply, includes("sunny"));            // substring — gate
t.check(parsed, equals({ city: "Brooklyn" }));  // deep equality — gate
t.check(parsed, matches(WeatherSchema));        // Standard Schema (Zod) — gate
t.check(t.reply, similarity("Sunny, 72F"));     // fuzzy 0–1 Levenshtein — soft
```

**(c) `t.judge.autoevals.*`** — LLM-as-judge, grades `t.reply` by default,
**soft by default**, uses the configured judge model (never the agent under
test) (`docs/evals/judge.mdx:6,22`):

```ts
t.judge.autoevals.factuality(expected);  // factual consistency (A–E buckets)
t.judge.autoevals.summarizes(expected);  // summary quality vs expected text
t.judge.autoevals.closedQA(criteria);    // free-form yes/no criterion, no expected
t.judge.autoevals.sql(expected);         // semantic SQL equivalence
```

Reference/criteria is positional, then `{ on, model, modelOptions }` (`on`
defaults to `t.reply`). Judge model resolves **innermost-wins**: per-call →
per-eval `defineEval({ judge })` → config `defineEvalConfig({ judge })`
(`docs/evals/judge.mdx:59-63`).

**Severity rides on the handle** (`docs/evals/assertions.mdx:90-96`):

```ts
t.completed();                                       // gate (default)
t.calledTool("get_weather").soft();                  // tracked metric, don't gate
t.check(t.reply, similarity("Sunny")).atLeast(0.8);  // soft bar (fatal under --strict)
t.judge.autoevals.factuality(ref).gate(0.8);         // promote a judge to a hard gate
```

`.gate(threshold?)` hard (default threshold 1); `.soft(threshold?)` tracked
(**no threshold = never fails**); `.atLeast(threshold)` = `.soft(threshold)`.

**Matcher mini-language** — `{ input, output, isError, times }` (tools) /
`{ remoteUrl, output }` (subagents). Each field is a literal (objects
**partial-deep** match), a RegExp, or a function (boolean = predicate; other
return = expected value) (`docs/evals/assertions.mdx:62-74`):

```ts
t.calledTool("bash", { input: { command: /^pwd/ }, isError: false, times: 1 });
t.calledSubagent("weather", { remoteUrl: () => process.env.WEATHER_AGENT_URL!, output: /72F/ });
```

**Dataset fan-out** — default-export an **array** of `defineEval(...)`; ids get a
zero-padded index (`sql/0000`, `sql/0001`). Loaders resolve relative to the app
root (`docs/evals/cases.mdx:112-134`):

```ts
const doc = await loadYaml("evals/data/cases.yaml"); // top-level await; app-root path
export default (doc.evals as { task: string; prompt: string; sql: string }[]).map((row) =>
  defineEval({ description: row.task, async test(t) {
    await t.send(row.prompt);
    t.completed();
    t.check(t.reply, equals(row.sql));
  } }),
);
```

**Run with `eve eval`** — exit `0` all gates passed, `1` any failure (gate,
execution error, strict miss), `2` config error (`docs/evals/running.mdx:26-32`):

```bash
eve eval                       # all evals against a local dev server
eve eval weather               # one eval, or every eval under evals/weather/
eve eval --url https://<app>   # target an existing server / deployment
eve eval --strict              # soft threshold misses fail too (CI)
```

## 5. Lifted from the repo

Smoke eval — run-level only, deterministic echo, no judge
(`e2e/fixtures/agent-basic-runtime/evals/text-reply.eval.ts:10-22`):

```ts
export default defineEval({
  description: "Text-reply smoke for the eve eval CLI.",
  async test(t) {
    await t.send('Reply with exactly the text "smoke ping" and nothing else.');
    t.completed();
    t.didNotFail();
    t.messageIncludes("smoke ping");
    t.usedNoTools();
  },
});
```

The single required config — sets the default judge model
(`e2e/fixtures/agent-basic-runtime/evals/evals.config.ts:4-6`):

```ts
export default defineEvalConfig({
  judge: { model: "openai/gpt-5.5" },
});
```

Structured output + `matches` — real models choose field values, so assert
schema conformance, not an exact payload
(`e2e/fixtures/agent-basic-runtime/evals/runtime/output-schema-turn.eval.ts:5,13-38`):

```ts
const StructuredOutput = z.object({ count: z.number().int(), title: z.string() });
export default defineEval({
  description: "Session runtime smoke: output schema.",
  async test(t) {
    const structured = await t.send({
      message: "Summarize this turn as structured output.",
      outputSchema: { properties: { count: { type: "integer" }, title: { type: "string" } },
        required: ["title", "count"], type: "object" },
    });
    structured.expectOk();
    t.didNotFail();
    t.completed();
    t.check(structured.data, matches(StructuredOutput));
  },
});
```

HITL approve-then-resume — `expectInputRequests` asserts the park, `respondAll`
answers it (`e2e/fixtures/agent-tools-hitl/evals/hitl/approve-then-no-regate.eval.ts:13-41`):

```ts
await t.send('Call the guarded-echo tool with note "first-call".');
t.expectInputRequests({ toolName: "guarded-echo" });
const approved = await t.respondAll("approve");
approved.expectOk();
// ...assert it executed, then prove a once() grant does not re-park...
t.didNotFail();
t.completed();
```

Tool-output matcher function + `expectOk` on the turn handle
(`e2e/fixtures/agent-tools/evals/static-tools/structured-echo-narrowing.eval.ts:17-24`):

```ts
t.calledTool("structured-echo", {
  isError: false,
  output: (value: unknown) =>
    typeof value === "object" &&
    value !== null &&
    !Array.isArray(value) &&
    (value as Record<string, unknown>).echoed === "smoke-test",
});
```

## 6. Durability & safety

- **Parking is server-side and deterministic** — every park/resume in a HITL
  eval replays the same way; `t.completed()` keys off whether a run parked on
  unanswered HITL input (`approve-then-no-regate.eval.ts:7-8`,
  `docs/evals/assertions.mdx:10`).
- **`--url` verifies the target's name against the app `package.json` before any
  eval runs**, so a wrong deployment fails fast: the runner reads the app
  `package.json` name (`cli/eval.ts:228-239`) and rejects a target whose
  `/eve/v1/info` agent name differs (`target.ts:29-36`).
- **Dev-only routes degrade gracefully on deployed targets.** Schedule/channel
  evals must guard on `t.target.capabilities.devRoutes` and `return` early —
  deployed (Vercel) builds have no dev dispatch route
  (`schedule-dispatch.eval.ts:22-25`). Drive schedule/channel sessions with
  `t.target.dispatchSchedule(id)` + `t.target.attachSession(sessionId)`
  (`schedule-dispatch.eval.ts:27,41`).
- **A judge with a model configured but no credentials skips visibly** rather
  than failing; a judge with **no model resolved is a failed gate**
  (`docs/evals/judge.mdx:86-88`). String ids route through the Vercel AI Gateway
  (needs `AI_GATEWAY_API_KEY` or `VERCEL_OIDC_TOKEN`).
- A run reports **every** failing assertion, not just the first — order does not
  matter (`docs/evals/assertions.mdx:6`).

## 7. Common mistakes

| Bad | Good | Why |
| --- | --- | --- |
| `evals/` nested inside `agent/` | `evals/` as a sibling of `agent/` at the app root | Discovery only walks the app-root `evals/` tree (`docs/evals/overview.mdx:11`). |
| `defineEval({ id, name })` or `{ input, checks, scores }` | Rely on the file path; use `test(t)` | Those keys throw with migration guidance (`define-eval.ts:30-90`) — see [../anti-patterns.md#fabricationinvented-api](../anti-patterns.md). |
| No `evals.config.ts`, or two of them | Exactly one at the `evals/` root | Discovery requires precisely one (`discover.ts:148-161`) — see [../anti-patterns.md#configmissing-required](../anti-patterns.md). |
| `t.calledTool(...)` + `t.usedNoTools()` together | Assert one or the other | Mutually exclusive (`docs/evals/assertions.mdx:37`). |
| `judge: { model: someInstance, temperature }` flat | `{ model, modelOptions }` | Judge override is `{ model, modelOptions }` (`docs/evals/judge.mdx:34`) — see [../anti-patterns.md#configmodel-shape](../anti-patterns.md). |
| `t.judge.*` with no judge configured anywhere | Set `defineEvalConfig({ judge })` or per-eval/per-call `model` | Unresolved judge model = failed gate (`docs/evals/judge.mdx:86`) — see [../anti-patterns.md#hitlungated-side-effect](../anti-patterns.md) for related HITL gating. |
| `equals(...)` / `outputEquals(...)` when extra keys exist | Partial-deep matcher (`calledTool({ input })`) for subsets | `equals` requires **exact** key sets (`match.ts:121-137`). |
| Asserting on a deployed target's dev route | Guard `t.target.capabilities.devRoutes`, `return` early | Deployed builds lack dev routes (`schedule-dispatch.eval.ts:22-25`). |

## 8. Source references & never invent

- `docs/evals/overview.mdx` — `defineEval`, `evals.config.ts`, `t`, surfaces,
  gate vs soft, `eve eval`, exit codes.
- `docs/evals/cases.mdx` — single/multi-turn, drive API, dataset fan-out, loaders.
- `docs/evals/assertions.mdx` — run-level table, `t.check` builders, matcher
  mini-language, severity.
- `docs/evals/judge.mdx` — graders, `on`, judge model resolution, credentials.
- `e2e/fixtures/agent-basic-runtime/evals/` — `text-reply.eval.ts`,
  `evals.config.ts`, `runtime/output-schema-turn.eval.ts`.
- `e2e/fixtures/agent-tools/evals/static-tools/structured-echo-narrowing.eval.ts`,
  `e2e/fixtures/agent-tools-hitl/evals/hitl/approve-then-no-regate.eval.ts`,
  `e2e/fixtures/agent-subagents/evals/local-delegation.eval.ts`,
  `e2e/fixtures/agent-schedules/evals/schedule-dispatch.eval.ts`.

**Never invent:**

- No `id`/`name` field; no `input`/`run`/`checks`/`scores`/`expected`/
  `thresholds`/`cases` keys — all rejected (`define-eval.ts:30-90`).
- Import `defineEval`/`defineEvalConfig` only from `eve/evals`, expect builders
  only from `eve/evals/expect`, loaders only from `eve/evals/loaders`, reporters
  only from `eve/evals/reporters` (`packages/eve/package.json:154-173`).
- Judges live only under `t.judge.autoevals.*` (`factuality`/`summarizes`/
  `closedQA`/`sql`) — no other grader names (`docs/evals/judge.mdx:24-29`).
- Severity is only `.gate`/`.soft`/`.atLeast` on the handle — no separate
  thresholds map (`docs/evals/assertions.mdx:92`).
- The judge model is never the agent under test (`docs/evals/judge.mdx:6`).
- `evals.config.ts` is the only config file — there is no per-directory config.
- `defineEval`'s optional fields are exactly `description`, `judge`, `tags`,
  `metadata`, `timeoutMs`, and `reporters` (plus the required `test`) — the
  `EveEvalInput`/`EveEvalBase` shape (`types.ts:363-397`,
  `docs/evals/overview.mdx:43`). No other top-level key is accepted.
