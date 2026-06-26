# platform-channel — Slack · Discord · GitHub · Linear · Telegram · Twilio · Teams

First-class channels that put your agent inside a chat/issue platform. Each
`xChannel(config)` factory wraps `defineChannel`, mounts a default webhook route
(`/eve/v1/<name>`), **verifies the platform signature in constant time**, and
owns its continuation-token format (`channels.md:91-94`).

## 1. Slot & import

- **Path:** `agent/channels/<platform>.ts` (root agent only; the file stem is the
  channel id — never add a `name` field) (`docs/channels/overview.mdx:16-18`).
- **Default export** is the channel.
- **Import the factory from its own subpath** `eve/channels/<platform>`:

```ts title="agent/channels/slack.ts"
import { slackChannel } from "eve/channels/slack";
// discordChannel / githubChannel / linearChannel /
// telegramChannel / twilioChannel / teamsChannel — same pattern
```

Factory entry points (verified): `slackChannel`
(`packages/eve/src/public/channels/slack/slackChannel.ts:489`), `discordChannel`
(`discord/discordChannel.ts:211`), `githubChannel` (`github/githubChannel.ts:217`),
`linearChannel` (`linear/linearChannel.ts:194`), `telegramChannel`
(`telegram/telegramChannel.ts:206`), `twilioChannel` (`twilio/twilioChannel.ts:279`),
`teamsChannel` (`teams/teamsChannel.ts:251`).

## 2. When to use

| You want | Use |
|---|---|
| Slack `@mentions`, DMs, buttons | `slackChannel` |
| Discord slash commands / components | `discordChannel` |
| GitHub `@mentions`, PR review with repo checkout | `githubChannel` |
| Linear issue delegation, Agent Sessions | `linearChannel` |
| Telegram bot messages | `telegramChannel` |
| SMS / speech-transcribed phone calls | `twilioChannel` |
| Microsoft Teams + Adaptive Cards | `teamsChannel` |
| A surface eve doesn't ship | [custom-channel](./custom-channel.md) (`defineChannel`) |
| HTTP/browser/SDK access | [eve-channel](./eve-channel.md) — not this |

Scaffold with `eve channels add slack` (or `eve channels add` interactive),
which also installs the dependency (`docs/channels/slack.mdx:24`,
`channels.md:108`).

## 3. Definition contract

Each factory takes a `<Platform>ChannelConfig`. **All config is optional** —
every factory has a `config = {}` default and falls back to `process.env`
(except `twilioChannel`, whose config is required: `twilio/twilioChannel.ts:279`).
The credential fields are the load-bearing part. Per-platform:

| Channel → import | Credentials / env | Signature scheme | Distinctive trait |
|---|---|---|---|
| **Slack** `slackChannel` (`eve/channels/slack`) | `credentials.botToken` + `signingSecret` → env `SLACK_BOT_TOKEN`, `SLACK_SIGNING_SECRET`; or `connectSlackCredentials(...)` → `{ botToken, webhookVerifier }` | HMAC-SHA256 signing secret | Block Kit cards; thread auto-anchor; `onAppMention`/`onDirectMessage`/`onInteraction`; human-in-the-loop (HITL) → buttons |
| **GitHub** `githubChannel` (`eve/channels/github`) | App `appId`, `privateKey`, `webhookSecret`, `installationId` → env `GITHUB_APP_ID`, `GITHUB_APP_PRIVATE_KEY`, `GITHUB_WEBHOOK_SECRET` | HMAC `x-hub-signature-256`, `timingSafeEqual` (`github/verify.ts:64,78`) | Repo **checkout into the sandbox**; PR context; `@mention` gate strips bot self-comments |
| **Linear** `linearChannel` (`eve/channels/linear`) | env `LINEAR_AGENT_ACCESS_TOKEN`, `LINEAR_WEBHOOK_SECRET` (`linear/auth.ts:31,50`) | HMAC webhook secret, `timingSafeEqual` (`linear/verify.ts:53,87`) | First-class **Agent Session** model; HITL → `elicitation`; token `agent-session:<id>` |
| **Telegram** `telegramChannel` (`eve/channels/telegram`) | env `TELEGRAM_BOT_TOKEN`, `TELEGRAM_WEBHOOK_SECRET_TOKEN` (`telegram/api.ts:90`, `telegram/verify.ts:44`) | Secret-token **header** match (no HMAC) | Private vs group / forum-topic disambiguation |
| **Twilio** `twilioChannel` (`eve/channels/twilio`) | env `TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN` (`twilio/api.ts:70`, `twilio/verify.ts:42`) | `X-Twilio-Signature` HMAC over URL+params | **TwiML** XML for SMS/voice; form-encoded body |
| **Teams** `teamsChannel` (`eve/channels/teams`) | env `MICROSOFT_APP_ID`/`TEAMS_APP_ID`, `MICROSOFT_APP_PASSWORD`, `MICROSOFT_TENANT_ID` (`teams/api.ts:145,153,160`) | Bot Connector JWT (JWKS) verify | Adaptive Cards |
| **Discord** `discordChannel` (`eve/channels/discord`) | env `DISCORD_PUBLIC_KEY`, `DISCORD_APPLICATION_ID`, `DISCORD_BOT_TOKEN` (`discord/verify.ts:41`, `discord/api.ts:75,82`) | **Ed25519** public-key verify (not HMAC) | Slash-command interactions |

Credentials are `string | (() => string | Promise<string>)` — lazy resolvers for
secret managers / rotation — with `process.env` fallbacks (`channels.md:106-108`).
`SlackChannelCredentials` (`slack/slackChannel.ts:217-235`): `botToken?`,
`signingSecret?`, `webhookVerifier?`. Common optional Slack fields:
`threadContext`, `uploadPolicy`, `route`, `onAppMention`, `events`
(`slack/slackChannel.ts:368+`).

## 4. Patterns

**a. Slack via Vercel Connect** — no `SLACK_*` env to manage
(`docs/channels/slack.mdx:30-37`):

```ts title="agent/channels/slack.ts"
import { connectSlackCredentials } from "@vercel/connect/eve";
import { slackChannel } from "eve/channels/slack";

export default slackChannel({
  credentials: connectSlackCredentials("slack/my-agent"),
});
```

`connectSlackCredentials` returns `{ botToken, webhookVerifier }`, keeping token
rotation and request verification inside Connect (`docs/channels/slack.mdx:39`).

**b. Inject thread history, only what's new** (`docs/channels/slack.mdx:61-69`):

```ts title="agent/channels/slack.ts"
export default slackChannel({
  credentials: connectSlackCredentials("slack/my-agent"),
  threadContext: { since: "last-agent-reply" },
});
```

**c. Env-based credentials (Slack without Connect):**

```ts title="agent/channels/slack.ts"
import { slackChannel } from "eve/channels/slack";

// Falls back to SLACK_BOT_TOKEN + SLACK_SIGNING_SECRET (slack/slackChannel.ts:220,225)
export default slackChannel({});
```

## 5. Lifted from the repo

No CI-tested fixture instantiates a platform channel — a repo-wide search for
`slackChannel|discordChannel|githubChannel|linearChannel|telegramChannel|twilioChannel|teamsChannel`
under `apps/` and `e2e/` matched **only** the docs integration catalog
(`apps/docs/lib/integrations/data.ts`), never an `agent/channels/*.ts`. The
fixtures that exist are the default eve channel
(`apps/frameworks/*/agent/channels/eve.ts`) and custom channels
(`e2e/fixtures/agent-channels/agent/channels/{webhook,target}.ts`).

Lifted instead from docs, verbatim `docs/channels/slack.mdx:30-37`:

```ts title="agent/channels/slack.ts"
import { connectSlackCredentials } from "@vercel/connect/eve";
import { slackChannel } from "eve/channels/slack";

export default slackChannel({
  credentials: connectSlackCredentials("slack/my-agent"),
});
```

The override shape — gate dispatch on an authored message, post the completed
reply — verbatim `docs/channels/slack.mdx:82-95`:

```ts
import { defaultSlackAuth, slackChannel } from "eve/channels/slack";
import { connectSlackCredentials } from "@vercel/connect/eve";

export default slackChannel({
  credentials: connectSlackCredentials("slack/my-agent"),
  onAppMention: (ctx, message) =>
    message.author ? { auth: defaultSlackAuth(message, ctx) } : null,
  events: {
    "message.completed"(eventData, channel, ctx) {
      if (eventData.finishReason === "tool-calls") return;
      if (eventData.message) channel.thread.post(eventData.message);
    },
  },
});
```

Event handlers receive `(eventData, channel, ctx)`, with Slack handles on
`channel.thread` / `channel.slack` (`docs/channels/slack.mdx:79`).

## 6. Durability & safety

- **Inbound verification runs in constant time, in the app runtime.** Every
  HMAC platform compares with `crypto.timingSafeEqual` (`github/verify.ts:78`,
  `linear/verify.ts:87`); Discord uses Ed25519, Telegram a secret-token header,
  Teams a Bot Connector JWT. Do not weaken this.
- **Never trust body-supplied identity.** Derive `auth` from the *verified*
  signature/token (`defaultSlackAuth(message, ctx)`,
  `docs/channels/slack.mdx:87`), never from a `userId`/`principalId` field in the
  parsed JSON — that is attacker-controlled (`channels.md:287-290`).
- **The channel owns its continuation-token format**; the framework only
  prepends the channel name. Use the shipped helper
  (`slackContinuationToken` `slack/api.ts:45`, `linearContinuationToken`
  `linear/inbound.ts:91`, etc.) — do not hand-build the namespaced string
  (`channels.md:210-227`).
- **`events` handlers are side-effect-only and fault-isolated:** throwers are
  logged and swallowed so a delivery failure never corrupts the event stream
  (`channels.md:197-208`). `session.failed` receives only `(eventData, channel)`
  — no `ctx`.
- **HITL maps to the platform's native affordance:** Slack → buttons/selects,
  Linear → `elicitation` (`channels.md:98-100`, `docs/channels/slack.mdx:98-112`).
- **Secrets stay in env / a resolver**, never in source. Credentials accept a
  `() => string | Promise<string>` resolver for rotation (`channels.md:106`).

## 7. Common mistakes

| Bad | Good | Why |
|---|---|---|
| `if (sig === computed) {…}`; trust `body.user.id` as the caller | `crypto.timingSafeEqual(...)`; derive identity from the verified token | Non-constant-time leaks the signature; a body principal is forgeable (`github/verify.ts:78`). See `../anti-patterns.md` → `channels/unverified-inbound` |
| `import { slackChannel } from "eve/channels"` | `import { slackChannel } from "eve/channels/slack"` | Each platform is its own subpath (`slack/slackChannel.ts:489`) |
| Hardcode `SLACK_BOT_TOKEN` value in the file | `credentials: connectSlackCredentials(...)` or env fallback | Secret in source leaks; see `../anti-patterns.md` → `security/secret-leak` |
| `slackChannel({ name: "slack" })` | Let the stem `slack.ts` be the id | Identity is path-derived; see `../anti-patterns.md` → `naming/authored-name-field` |
| Build the namespaced token `"slack:C123:..."` by hand | `slackContinuationToken("C123", ts)` | The framework owns the `slack:` prefix; only the channel writes the raw token (`channels.md:210-227`) |
| Put `slack.ts` in a subagent's `channels/` | Root agent's `agent/channels/` only | Subagents do not declare channels (`docs/channels/overview.mdx:18`); see `../anti-patterns.md` → `subagent/root-only-slot` |

## 8. Source references & never invent

**Sources:** factory entry points `slack/slackChannel.ts:489`,
`discord/discordChannel.ts:211`, `github/githubChannel.ts:217`,
`linear/linearChannel.ts:194`, `telegram/telegramChannel.ts:206`,
`twilio/twilioChannel.ts:279`, `teams/teamsChannel.ts:251`;
`SlackChannelConfig` `slack/slackChannel.ts:368`, `SlackChannelCredentials`
`slack/slackChannel.ts:217-235`; env fallbacks
`slack/slackChannel.ts:220,225`, `github/auth.ts:61,71,83`,
`linear/auth.ts:31,50`, `telegram/{api.ts:90,verify.ts:44}`,
`twilio/{api.ts:70,verify.ts:42}`, `teams/api.ts:145,153,160`,
`discord/{verify.ts:41,api.ts:75,82}`; constant-time verify `github/verify.ts:78`,
`linear/verify.ts:87`; token helpers `slack/api.ts:45`, `linear/inbound.ts:91`,
…; docs `docs/channels/slack.mdx:7,24,30-37,61-95,98-116`,
`docs/channels/overview.mdx:16-18,45-58`.

**Never invent:**

- Use only the seven factories above; eve ships no `whatsappChannel`,
  `messengerChannel`, etc. — those are [custom-channel](./custom-channel.md) work.
- Do not invent config field names. Read `<Platform>ChannelConfig` in
  `packages/eve/src/public/channels/<platform>/<platform>Channel.ts` before
  adding any key (`channels.md:328-331`).
- Do not invent env var names — the verified set is exactly the table in §3.
- Do not fabricate a continuation-token scheme for a platform that ships an
  `x...ContinuationToken(...)` helper.
- Do not add a `name` field, place the file outside the root `agent/channels/`,
  or give a channel to a subagent.
