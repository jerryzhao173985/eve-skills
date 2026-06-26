# openapi-connection — external OpenAPI service (`defineOpenAPIConnection`)

Turn an **OpenAPI 3.x / Swagger 2.0 document** — published by a service you do
not author — into connection tools, **one per operation**. eve fetches/parses the
spec, derives the tools, and surfaces them to the model through
`connection_search`.

## 1. Slot & import

- **Slot:** `agent/connections/<name>.ts` — one file per connection. The
  **filename is the connection name**: `agent/connections/tfl.ts` → `"tfl"`
  (`packages/eve/src/public/definitions/connections/openapi.ts:18-31`). No `name`
  field (CLAUDE.md principle 5; `../anti-patterns.md` → `naming/authored-name-field`).
- **Import + default export:**

```ts title="agent/connections/petstore.ts"
import { defineOpenAPIConnection } from "eve/connections";

export default defineOpenAPIConnection({
  spec: "https://petstore3.swagger.io/api/v3/openapi.json",
  description: "Pet store inventory and orders.",
  auth: { getToken: async () => ({ token: process.env.PETSTORE_TOKEN! }) },
});
```

Each operation becomes `<connection>__<operationId>` (e.g. `petstore__getInventory`);
an operation with no `operationId` gets a deterministic `<method>_<sanitized-path>`
name (`docs/connections/openapi.mdx:22`, `openapi.ts:27-31`). The model **never sees
`spec`, `baseUrl`, or credentials** — it discovers tools via `connection_search`
and calls `<connection>__<tool>` (`docs/connections/overview.mdx:9`). Auth/error
helpers come from the `eve/connections` barrel
(`packages/eve/src/public/connections/index.ts:20-37`); approval helpers from
`eve/tools/approval`.

## 2. When to use

- **Reach for OpenAPI** when the service publishes an OpenAPI/Swagger contract and
  you want eve to derive the model-facing tools from it
  (`docs/connections/openapi.mdx:6`).
- **Use MCP instead** (`./mcp-connection.md`) when the service exposes an MCP
  server that owns its tool schemas dynamically.
- **Write a `tool` instead** (`./tool.md`) when the call runs against your own
  code/SDK in the app runtime, not a remote contract you point at.

## 3. Definition contract

`defineOpenAPIConnection({ spec, description, baseUrl?, auth?, headers?, approval?, operations? })`
(`packages/eve/src/public/definitions/connections/openapi.ts:36-103`).

| Field | Req | Type | Meaning |
|---|---|---|---|
| `spec` | yes | `OpenAPISpecSource` = `string \| Record<string, unknown>` | An **HTTPS URL** eve fetches at runtime, or an inline parsed OpenAPI 3.x / Swagger 2.0 object (`openapi.ts:11-16,37-41`). |
| `description` | yes | `string` | Written **for the model** — shown in `connection_search` and system prompt (`openapi.ts:54-61`). |
| `baseUrl` | no | `string` | Base URL paths resolve against. Defaults to the first usable `servers` entry (3.x) or `schemes`/`host`/`basePath` (2.0); **provide it when none is derivable, or to override** (`openapi.ts:42-53`, `openapi.mdx:35`). |
| `auth` | no | `ConnectionAuthDefinition` | Token strategy; `Authorization: Bearer <token>`. Omit for public APIs (`openapi.ts:62-76`). |
| `headers` | no | `HeadersDefinition` | Non-Bearer schemes / config; stacks on `auth`; map or per-value `(ctx) =>` callback (`openapi.ts:86-93`). |
| `approval` | no | `Approval` | Gates **every** generated operation tool (`openapi.ts:77-85`). |
| `operations` | no | `ToolFilterDefinition` | Filter keyed on **`operationId`**; **exactly one of** `{ allow }` / `{ block }` (`openapi.ts:94-102`, `openapi.mdx:74`). |

**Path parameters:** declare each dynamic path segment as an OpenAPI parameter
with `in: "path"` and a `name` that **exactly matches the `{placeholder}`**. eve
exposes path/query/header/cookie params as top-level tool inputs, then substitutes
`in: "path"` values into the matching placeholder before the request. Omit the
`in: "path"` param and the generated tool has **no input** for that segment and
eve cannot fill it (`docs/connections/openapi.mdx:38-70`).

## 4. Patterns

**Operation filter** — exactly one of `allow` / `block`, matched on `operationId`
(`docs/connections/openapi.mdx:74-87`):

```ts title="agent/connections/petstore.ts"
import { defineOpenAPIConnection } from "eve/connections";

export default defineOpenAPIConnection({
  spec: "https://petstore3.swagger.io/api/v3/openapi.json",
  description: "Pet store inventory and orders.",
  auth: { getToken: async () => ({ token: process.env.PETSTORE_TOKEN! }) },
  operations: { allow: ["getInventory", "placeOrder"] },
});
```

**Inline spec with a path parameter** — `baseUrl` set because an inline object has
no fetchable URL to derive `servers` from; the param `name` matches `{dynamicsegment}`
(`docs/connections/openapi.mdx:41-70`):

```ts title="agent/connections/cart.ts"
import { defineOpenAPIConnection } from "eve/connections";

export default defineOpenAPIConnection({
  baseUrl: "https://api.example.com",
  description: "Cart and checkout API.",
  spec: {
    openapi: "3.0.3",
    info: { title: "Cart API", version: "1.0.0" },
    paths: {
      "/api/{dynamicsegment}/somethingelse": {
        get: {
          operationId: "getSomethingElse",
          parameters: [
            { name: "dynamicsegment", in: "path", required: true, schema: { type: "string" } },
          ],
          responses: { "200": { description: "OK" } },
        },
      },
    },
  },
});
```

**Approval-gated** — put every generated tool behind a human (helper from
`eve/tools/approval`; see `./approval.md`):

```ts
import { defineOpenAPIConnection } from "eve/connections";
import { always } from "eve/tools/approval";
// ...
approval: always(),
```

## 5. Lifted from the repo

Real CI-tested fixtures from the `agent-openapi-swagger` e2e fixture. The base
connection, verbatim from
`e2e/fixtures/agent-openapi-swagger/agent/connections/tfl.ts:1-7`:

```ts
// e2e/fixtures/agent-openapi-swagger/agent/connections/tfl.ts
import { defineOpenAPIConnection } from "eve/connections";

export default defineOpenAPIConnection({
  spec: "https://api.tfl.gov.uk/swagger/docs/v1",
  description: "Transport for London Unified API from its public Swagger 2.0 document.",
  operations: { allow: ["Journey_Meta"] },
});
```

A sibling fixture adds an explicit `baseUrl` and an `always()` approval gate,
proving both layer onto the same Swagger 2.0 source
(`e2e/fixtures/agent-openapi-swagger/agent/connections/tfl-approval.ts:1-11`):

```ts
import { defineOpenAPIConnection } from "eve/connections";
import { always } from "eve/tools/approval";

export default defineOpenAPIConnection({
  approval: always(),
  baseUrl: "https://api.tfl.gov.uk",
  spec: "https://api.tfl.gov.uk/swagger/docs/v1",
  description:
    "Approval-gated Transport for London Unified API from its public Swagger 2.0 document.",
  operations: { allow: ["Journey_Meta"] },
});
```

Both show `operations.allow` narrowing a large public spec to a single tool
(`tfl__Journey_Meta`), and the no-`auth` form for a public API.

## 6. Durability & safety

- **OpenAPI tools return the full result (`{ status, statusText, body }`) to the
  model even for non-2xx** — HTTP errors are *not* thrown, so the model can read
  and react to them (`docs/connections/overview.mdx:126-128`). Keep that in mind when
  the model must distinguish a `404` from success.
- **Tokens resolved per step, never serialized, never to the model.** `getToken`
  runs on each attempt; the bearer is cached per step and never enters
  conversation history (`docs/connections/overview.mdx:25-29`). Set `expiresAt`
  (epoch ms) for known TTLs (`overview.mdx:25`).
- **Spec fetch happens at runtime** (URL form) or is used as-is (inline). The
  HTTPS-URL form means a network dependency on first use; an inline object removes
  it but you must supply `baseUrl` when there is no derivable server
  (`openapi.ts:42-53`).
- **Interactive auth** (`auth: defineInteractiveAuthorization({...})` or
  `connect(...)`) parks the turn durably and pins `principalType: "user"`,
  identical to MCP (`docs/connections/overview.mdx:129-182`; see
  `./mcp-connection.md` §6).
- **Approval gates every operation tool**; with `auth` + `approval` the user sees
  **approve, then sign in** with no double prompt (`overview.mdx:231`).
- **Revoked token mid-call:** in an authored tool that calls the API directly, map
  a downstream `401` to `ctx.requireAuth(provider)` so eve evicts the dead token
  and re-challenges (`overview.mdx:202-227`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `defineOpenAPIConnection({ name: "tfl", spec, description })` | `// agent/connections/tfl.ts` → drop `name` | Filename is the name; an authored `name` is rejected (`openapi.ts:18-25`; → `naming/authored-name-field`). |
| `operations: { allow: ["a"], block: ["b"] }` | `operations: { allow: ["a"] }` *or* `{ block: ["b"] }` | Exactly one of allow/block (`openapi.ts:94-102`, `openapi.mdx:74`; → `fabrication/invented-api`). |
| path `"/items/{id}"` with no `in: "path"` param named `id` | add `{ name: "id", in: "path", required: true, schema: {…} }` | Without it the tool has no input for the segment and eve can't fill it (`openapi.mdx:70`). |
| inline `spec` object, no `baseUrl`, no `servers` | set `baseUrl` (as `tfl-approval.ts` does) | eve throws when no base URL is derivable (`openapi.ts:42-53`, `openapi.mdx:35`). |
| `headers: { Authorization: "Bearer …" }` while `auth` set | let `auth` own the bearer; `headers` only for non-Bearer | An `Authorization` header with `auth` set throws (`docs/connections/overview.mdx:230-232`; → cross-cutting trap, `anti-patterns.md:194`). |
| ungated `operations.allow` of a write/POST operation | add `approval: always()` (as `tfl-approval.ts` does) | A consequential remote effect should be gated on a human (`tfl-approval.ts:5`; → `hitl/ungated-side-effect`). |

## 8. Source references & never invent

**Sources:**
- `packages/eve/src/public/definitions/connections/openapi.ts:36-103` — the
  `OpenAPIConnectionDefinition` interface (every field).
- `packages/eve/src/public/definitions/connections/openapi.ts:11-16` — `OpenAPISpecSource`
  (`string | Record<string, unknown>`).
- `packages/eve/src/public/definitions/connections/openapi.ts:113-125` — `defineOpenAPIConnection`.
- `packages/eve/src/public/connections/index.ts:20-37` — `eve/connections` barrel.
- `docs/connections/openapi.mdx:6-97` — spec source, naming, `baseUrl`, path params, `operations` filter.
- `docs/connections/overview.mdx:9,25-29,202-231` — model-facing names, per-step tokens, revoked-token handling.
- `e2e/fixtures/agent-openapi-swagger/agent/connections/tfl.ts:1-7` and `tfl-approval.ts:1-11` — lifted fixtures.

**Never invent:**
- No generic `defineConnection` — only `defineOpenAPIConnection` (`openapi.ts:113`).
- No `name`/`id` identity field — filename is the name (`openapi.ts:18-25`).
- No `url` field (that is MCP); OpenAPI takes `spec` + optional `baseUrl`
  (`openapi.ts:36-53`).
- `operations` filters on **`operationId`**, never on path or method; never both
  `allow` and `block`; no `operations: string[]` array form (`openapi.ts:94-102`).
- No per-operation `auth`/`approval`/`description` overrides — `auth`, `headers`,
  `approval` apply connection-wide; `description` is the connection's, not an
  operation's (`openapi.ts:36-103`).
- The model never receives `spec`, `baseUrl`, tokens, or headers — none are
  serialized to it (`overview.mdx:29`).
- Imports: factory + error classes from `eve/connections`; approval helpers from
  `eve/tools/approval`; `connect` from `@vercel/connect/eve`. Do not invent other
  module paths.
