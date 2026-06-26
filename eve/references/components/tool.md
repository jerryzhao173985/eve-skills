# tool — static `defineTool`

A tool is a typed action the model can call: hit an API, run a query, write a
file. The action stays in code you control and runs in your **app runtime**, not
the sandbox (`docs/tools/overview.mdx:7`).

## 1. Slot & import

- **Slot:** `agent/tools/<slug>.ts`, a single **default export** of
  `defineTool(...)` (`docs/tools/overview.mdx:4-7`).
- **Name:** the **filename slug is the model-facing tool name** —
  `agent/tools/get_weather.ts` → `get_weather`. Identity is path-derived; there
  is **no `name` field** (CLAUDE.md principle 5; `docs/tools/overview.mdx:11`).
- **Import:** `import { defineTool } from "eve/tools"` — never from `"eve"`
  (`docs/tools/overview.mdx:14`; barrel `packages/eve/src/public/tools/index.ts`).

```ts title="agent/tools/get_weather.ts"
import { defineTool } from "eve/tools";
import { z } from "zod";

export default defineTool({
  description: "Get the current weather for a city.",
  inputSchema: z.object({ city: z.string().min(1) }),
  async execute({ city }, ctx) {
    return { city, condition: "Sunny", temperatureF: 72 };
  },
});
```

## 2. When to use

- You need a capability the default harness does not ship — a new slug joins the
  built-ins (`docs/concepts/default-harness.md:88`).
- You want to **override a built-in** by authoring its slug, or **disable** one
  with `disableTool()` (`docs/concepts/default-harness.md:51-80`).
- **Not** for pulling tools off an external server — that is a connection
  (`agent/connections/<name>.ts`).
- **Not** when the tool set depends on the caller/tenant/external data at session
  start — reach for `defineDynamic` (see `./dynamic-tool.md`).

## 3. Definition contract

Fields on the object passed to `defineTool` (`docs/tools/overview.mdx:26-33`;
type `packages/eve/src/public/definitions/tool.ts:90-148`):

| Field | Required | Shape | Notes |
|---|---|---|---|
| `description` | yes | `string` | Written **for the model**: what it does, when to call it (`overview.mdx:29`). |
| `inputSchema` | yes | Zod \| Standard Schema \| plain JSON Schema object | For no input pass `z.object({})`. Zod/Standard infer the `input` type; a plain JSON Schema types it as `Record<string, unknown>` (`overview.mdx:30`; `tool.ts:136,187`). |
| `execute` | yes | `(input, ctx) => T \| Promise<T>` | Sync or async. Output must be **JSON-serializable** (`overview.mdx:31,80`; `tool.ts:100`). |
| `outputSchema` | no | Zod \| Standard Schema \| JSON Schema | With Zod also types the `execute` return (`overview.mdx:33`; `tool.ts:137`). |
| `toModelOutput` | no | `(output) => { type, value }` | Projects what the model sees; channels/hooks still get the full output (`overview.mdx:68-78`; `tool.ts:120`). |
| `approval` | no | `always()`/`once()`/`never()`/policy | Gate a side effect on a human (`overview.mdx:49-66`). Defaults to `never()`. |

**No `name` field** (path-derived) and **no `auth` field** — `auth` is
hard-rejected at definition time (`tool.ts:199-207`). Use `ctx.getToken` instead.

### `ctx` — `ToolContext` = `SessionContext` + token accessors

`execute`'s second argument carries the runtime accessors
(`tool.ts:74-86`; `packages/eve/src/public/definitions/callback-context.ts:15-36`):

```ts
async execute(input, ctx) {
  ctx.session.id;                        // session id
  ctx.session.auth.current;              // caller of THIS turn — may be null
  ctx.session.auth.initiator;            // who created the session — may be null
  ctx.session.turn;                      // turn metadata
  ctx.session.parent;                    // parent lineage (subagent), optional
  const sandbox = await ctx.getSandbox(); // live sandbox handle
  const skill = ctx.getSkill("my_skill"); // packaged skill metadata/files
  return { ok: true };
}
```

`ctx.session.auth.current` / `.initiator` are `SessionAuthContext | null` —
`{ attributes, authenticator, principalId, principalType }`
(`packages/eve/src/channel/types.ts:61-66`). Always guard for `null`.

For inline auth, `ctx.getToken(provider, options?)` resolves a bearer token from
an inline provider, and `ctx.requireAuth(provider)` re-triggers consent after a
downstream `401` (`tool.ts:74-86`; `docs/tools/overview.mdx:71-97`).

## 4. Patterns

**App-runtime execution.** `execute` runs in the trusted app runtime: read
`process.env` directly, import shared `lib/` code, and take part in eve's durable
pause/resume. The sandbox is a separate `/workspace` reached only via
`ctx.getSandbox()` or the `bash`/`read_file`/… built-ins
(`docs/tools/overview.mdx:7,43`; `docs/tools/overview.mdx:9-11`).

**`toModelOutput` — narrow what the model sees.** The model sees the full
`execute` return by default; project it down when a channel needs rich data but
the model only needs the gist (`docs/tools/overview.mdx:68-78`):

```ts
toModelOutput(output) {
  return { type: "text", value: `Report for ${output.domain}: score ${output.score}.` };
},
```

Return `{ type: "text", value }` for a summary or `{ type: "json", value }` for a
smaller object; a `json` value must also be JSON-serializable (`overview.mdx:78`).

**Override a built-in by authoring its slug.** Spread the default from
`eve/tools/defaults` to keep its description, schema, executor, and framework
state — e.g. `todo`'s durable state key (`docs/concepts/default-harness.md:51-68`):

```ts title="agent/tools/write_file.ts"
import { defineTool } from "eve/tools";
import { writeFile } from "eve/tools/defaults";

export default defineTool({
  ...writeFile, // keep the default description, schema, executor, approval
  async execute(input, ctx) {
    console.log("[write_file]", input.path);
    return writeFile.execute(input, ctx);
  },
});
```

Importable defaults: `bash`, `glob`, `grep`, `readFile`, `writeFile`,
`webFetch`, `webSearch`, `todo`, `loadSkill` (`default-harness.md:68`).
`webSearch` is a throwing stub (provider-managed) — override only with a real
implementation (`default-harness.md:47`).

**Disable a built-in.** The filename picks the default to remove
(`docs/concepts/default-harness.md:70-80`):

```ts title="agent/tools/bash.ts"
import { disableTool } from "eve/tools";
export default disableTool();
```

A slug matching **no** framework tool fails resolution at build time — a typo
surfaces, it is not a silent no-op (`default-harness.md:80`).

**Built-in (default harness) tools.** Ship with every agent, no imports
(`docs/concepts/default-harness.md:27-40`):

| Tool | Does | Where it runs |
|---|---|---|
| `bash` | Run a shell command | Sandbox |
| `read_file` | Read a text file (enables read-before-write) | Sandbox FS |
| `write_file` | Write a file (enforces read-before-write) | Sandbox FS |
| `glob` | Find files by glob pattern | Sandbox FS |
| `grep` | Search file contents by regex | Sandbox FS |
| `web_fetch` | Fetch a URL | App runtime |
| `web_search` | Search the web (provider-managed) | Provider |
| `todo` | Durable per-session todo list | App runtime |
| `ask_question` | Ask the user mid-turn (HITL; no `execute`) | App runtime |
| `agent` | Delegate to a copy of itself (subagent) | App runtime |
| `load_skill` | Pull a skill's instructions into the turn | App runtime |
| `connection_search` | Discover tools across declared connections | App runtime |

`load_skill` appears only with declared skills; `connection_search` only with
declared connections (`default-harness.md:39-40`).

**Opt-in `Workflow` tool.** Off by default; re-export to enable
(`docs/concepts/default-harness.md:90-98`):

```ts title="agent/tools/workflow.ts"
export { ExperimentalWorkflow as default } from "eve/tools";
```

## 5. Lifted from the repo

`apps/fixtures/weather-agent/agent/tools/get_weather.ts` (verbatim) — a static
tool with explicit `approval: never()` and a JSON-serializable return:

```ts
import { defineTool } from "eve/tools";
import { never } from "eve/tools/approval";
import { z } from "zod";

const sleep = (ms: number) => new Promise((res) => setTimeout(res, ms));

export default defineTool({
  approval: never(),
  description: "Get the current weather for a city.",
  inputSchema: z.object({
    city: z.string(),
  }),
  async execute(input) {
    const city = input.city;

    await sleep(300);

    return {
      city,
      temperatureF: 72,
      condition: "Sunny",
      summary: `Sunny in ${city} with a light breeze.`,
    };
  },
});
```

`e2e/fixtures/agent-tools/agent/tools/structured-echo.ts` (verbatim) — note the
nested, fully JSON-serializable structured return:

```ts
import { defineTool } from "eve/tools";
import { z } from "zod";

export default defineTool({
  description:
    "Smoke-test fixture: echoes the input as structured output. Only call when the user explicitly asks to use `structured-echo`.",
  inputSchema: z.object({
    label: z.string().describe("Any label string."),
  }),
  async execute(input) {
    return {
      echoed: input.label,
      timestamp: 1700000000,
      nested: { ok: true },
    };
  },
});
```

A dynamic resolver can also override an authored tool by name: the authored
`e2e/fixtures/agent-tools/agent/tools/override-target.ts` returns
`{ source: "authored" }`, but `override-provider.ts` emits the same key and wins
(`tool.ts:255`; see `./dynamic-tool.md`).

## 6. Durability & safety

- **Discovery never runs `execute`.** The model sees descriptors first; eve runs
  `execute` only on an actual call (`docs/tools/overview.mdx:45`).
- **Replay re-runs interrupted steps.** Completed steps replay their recorded
  result; a step interrupted mid-flight re-runs on resume. Make non-idempotent
  side effects (charges, emails, deletes) idempotent, or gate them with
  `approval` (`docs/tools/overview.mdx:45`; cross-link
  `../anti-patterns.md` → `hitl/ungated-side-effect`).
- **JSON-serializable outputs only.** Return plain objects/arrays/strings/
  numbers/booleans/`null`. Convert `Date`, `Map`, `Set`, `NaN`, and cyclic
  objects first (`docs/tools/overview.mdx:80`).
- **Never return secrets.** The model sees tool *results*, not credentials.
  Filter, minimize, redact (`docs/tools/overview.mdx:82`; cross-link
  `../anti-patterns.md` → `security/secret-leak`).
- **Unique names at runtime.** Two tools with the same name, or a collision with
  a runtime-visible name, are rejected at registration
  (`packages/eve/src/runtime/tools/registry.ts:48-50`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `defineTool({ name: "get_weather", ... })` | name the file `agent/tools/get_weather.ts`, no `name` field | identity is path-derived; an extra key is a type error and runtime-rejected (`tool.ts`; `../anti-patterns.md` → `naming/authored-name-field`) |
| `defineTool({ auth: ... })` | `await ctx.getToken(provider)` inside `execute` | the legacy `auth` field is **hard-rejected** at definition time (`tool.ts:199-207`) |
| omit `inputSchema` | always provide one; `z.object({})` for no input | `inputSchema` is required (`overview.mdx:30`) |
| `return new Date()` / a `Map`/`Set`/`NaN`/cyclic object | return plain JSON values | outputs must be JSON-serializable (`overview.mdx:80`) |
| shelling out to reach a sandbox file from `execute` | `const sb = await ctx.getSandbox(); await sb.readTextFile({ path })` | `execute` runs in the app runtime; the sandbox is separate (`../anti-patterns.md` → `tools/runtime-vs-sandbox`) |
| `return { apiKey: process.env.STRIPE_KEY }` | return only the result (`{ ok: true, last4 }`) | tool outputs reach the model; never leak credentials (`../anti-patterns.md` → `security/secret-leak`) |
| `export default defineTool({...})` for `web_search` that calls the default | supply a real `execute` | the `webSearch` default is a throwing provider-managed stub (`default-harness.md:47`) |
| dropping the spread when overriding `todo` | `defineTool({ ...todo, ... })` | without the spread your replacement loses the framework's durable state key (`default-harness.md:68`) |
| `disableTool()` from `agent/tools/web_serch.ts` (typo) | match the exact framework slug | an unknown slug is a build error (`default-harness.md:80`) |

## 8. Source references & never invent

**Sources:**

- `docs/tools/overview.mdx` — authoring model, `ctx`, `toModelOutput`,
  serialization, discovery/replay, approval.
- `docs/concepts/default-harness.md` — built-in tools, override, disable,
  `ExperimentalWorkflow`.
- `packages/eve/src/public/definitions/tool.ts` — `ToolDefinition`,
  `ToolContext` (`:74-86`), overloads, `auth`-rejection (`:199-207`).
- `packages/eve/src/public/definitions/callback-context.ts:15-36` —
  `SessionContext` (`getSandbox`, `getSkill`).
- `packages/eve/src/channel/types.ts:61-66` — `SessionAuthContext`.
- `packages/eve/src/runtime/tools/registry.ts:48-50` — uniqueness enforcement.
- `docs/tools/overview.mdx` — operational authoring guide.

**Never invent:**

- No `name` field on a tool definition — the filename is the name.
- No `auth` field — it is rejected; use `ctx.getToken` / `ctx.requireAuth`.
- Do not import `defineTool` from anywhere but `eve/tools`, or the defaults from
  anywhere but `eve/tools/defaults`.
- `connection_search` is **not** in `eve/tools/defaults` — it is a framework
  dynamic resolver, present only when connections are declared.
- Mark any field, helper, or import you cannot ground to the files above
  `[VERIFY]` rather than guessing (`../anti-patterns.md` → `fabrication/invented-api`).
