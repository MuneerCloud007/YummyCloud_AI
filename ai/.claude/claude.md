# YummyCloud AI — API

Bun + Hono API backed by **Supabase (Postgres)**, deployed to Vercel. An AI agent, **Amun** (Vercel AI SDK v7 + Microsoft Foundry gpt-5-mini + mem0), qualifies Yummy Cloud franchise prospects over **WhatsApp** (Cloud API, connected and tested live 2026-12-03).

## Folder structure

```
ai/
├── src/
│   ├── index.ts                        # App entry: logger + CORS, /api/v1, WhatsApp /verify at root, 404 + error handler
│   ├── api/                            # Endpoints only — map URLs to controller methods
│   │   ├── index.ts                    # v1 router (mounted at /api/v1): /health, /salesforce
│   │   ├── salesforce.routes.ts        # /api/v1/salesforce/* — Lead page chat (x-api-key)
│   │   └── whatsapp.routes.ts          # GET|POST /verify (mounted at the ROOT in src/index.ts)
│   ├── controllers/
│   │   ├── salesforce.controller.ts    # messages / send / mode / read for the Salesforce chat + API key check
│   │   └── whatsapp.controller.ts      # webhook: verify, signature, background processing, send reply, statuses
│   ├── models/                         # Data access per Supabase table (the user writes these)
│   │   └── salesforce-chat.model.ts    # conversations by phone, message pages, human agents, takeover/release
│   ├── config/
│   │   └── supabase.ts                 # getSupabaseAdmin() — server-only Supabase client (secret key)
│   ├── util/salesforce/client.ts       # OAuth client credentials token + POST /services/apexrest/whatsapp/inbound
│   ├── util/whatsapp/
│   │   ├── client.ts                   # sendText, markReadAndTyping, verifySignature, isValidVerifyToken
│   │   └── types.ts                    # webhook payload types
│   ├── cli/cli.ts                      # terminal tester (bun run cli)
│   └── ai/
│       ├── model.ts                    # Foundry gpt-5-mini model definition
│       ├── memory.ts                   # mem0 memory logic
│       └── agent/
│           ├── questions.ts            # the questions (labels + DB codes) + ACTIVE_QUESTION_KEYS + LOCATION_RULES
│           ├── state-machine.ts        # stage + the ONE next question, derived from the DB every turn
│           ├── store.ts                # Supabase access for the agent
│           ├── tools.ts                # getProgress, saveAnswers, skipQuestion, completeQualification
│           ├── franchise.agent.ts      # ToolLoopAgent
│           ├── chat.ts                 # handleIncomingMessage — ONE entry point (WhatsApp + CLI)
│           ├── salesforce-sync.ts      # lead_update (labels) + handover to Salesforce
│           ├── prompts/                # persona.ts, system.ts, index.ts (AGENT_INSTRUCTIONS)
│           └── knowledge/              # franchise-facts.ts
├── supabase/migrations/                # 20261203000000_chat_schema.sql (applied)
├── .claude/skills/                     # ai-sdk, supabase-server (tracked in skills-lock.json)
├── .claude/Yummy Cloud Tech Food Court.md  # the original 10 qualification questions
├── .env.example                        # all env vars with placeholders (copy to .env, never commit .env)
├── vercel.json                         # "bunVersion": "1.x" — runs on Vercel's Bun runtime
├── tsconfig.json                       # no "types" pin (Vercel build could not resolve bun types)
└── package.json                        # "trustedDependencies": [] on purpose (see mem0)
```

## Conventions

- Endpoints are versioned under `/api/v1/...` — **one exception**: the WhatsApp webhook `/verify` sits at the root (it is the callback URL configured in Meta).
- Layers stay separate: **api** (routes only) → **controllers** (logic) → **models** (Supabase queries). The user writes models/controllers/routes for new resources — don't generate them unless asked.
- Adding a resource `orders`:
  1. Create the `orders` table in Supabase (new migration file) with **RLS enabled**.
  2. `src/models/order.model.ts` — row types + query functions using `getSupabaseAdmin()`
  3. `src/controllers/order.controller.ts` — handlers
  4. `src/api/order.routes.ts` — endpoints
  5. In `src/api/index.ts`: `api.route('/orders', orderRoutes)`
- Secrets come from env vars (`.env` locally, Vercel project settings in production). `bun --hot` does NOT reload `.env` — restart the server after changing it.

## Commands

```
bun run dev            # hot reload at http://localhost:3000 (WhatsApp webhook: /verify)
bun run cli            # chat with Amun in the terminal — /help for commands; --phone +91… --to +91…
bunx tsc --noEmit -p . # type-check
bunx vercel --prod     # deploy (not deployed yet)
```

## Environment variables

| Var | Used for |
|---|---|
| `SUPABASE_URL`, `SUPABASE_SECRET_KEY` | admin client (`getSupabaseAdmin`) |
| `SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_JWKS_URL` | only for client keys / user JWTs (unused now) |
| `AZURE_API_KEY`, `AZURE_RESOURCE_NAME` | Foundry, read automatically by `@ai-sdk/azure` |
| `AZURE_DEPLOYMENT_NAME` | `gpt-5-mini` |
| `MEM0_API_KEY`, `MEM0_TELEMETRY=false` | mem0 Platform |
| `WHATSAPP_ACCESS_TOKEN` | send replies (set, verified with Meta) |
| `WHATSAPP_PHONE_NUMBER_ID` | `1330999050090984` (also in `agent_numbers`) |
| `WHATSAPP_APP_SECRET` | webhook signature check — **NOT set yet**; set before going live |
| `WHATSAPP_VERIFY_TOKEN` | optional; checked on GET /verify only if set |
| `WHATSAPP_GRAPH_VERSION` | optional, default `v23.0` |
| `WHATSAPP_AGENT_ID` | in `.env`, not used by the code |
| `SALESFORCE_INSTANCE_URL`, `SALESFORCE_CLIENT_ID`, `SALESFORCE_CLIENT_SECRET`, `SALESFORCE_INBOUND_PATH` | Node → Salesforce (External Client App "WhatsApp Node", client credentials, runs as muneer@cloudvandana.com.mfprod) |
| `SALESFORCE_API_KEY` | Salesforce → Node: required `x-api-key` on `/api/v1/salesforce/*` (same value as the External Credential "Node WhatsApp API" → NodeApi → ApiKey) |

## Database (Supabase)

- For any `@supabase/server` work, use the **supabase-server** skill in `.claude/skills/supabase-server/` and the bundled docs in `node_modules/@supabase/server/docs/` (brand-new package — don't rely on memory or the web).
- Server access goes through `getSupabaseAdmin()` in `src/config/supabase.ts` (`createAdminClient` from `@supabase/server/core`). It uses the **secret key and bypasses RLS** — server only, never expose it.
- Prospects are not Supabase Auth users, so there is no per-user client. Keep **RLS enabled on every table** so the publishable key cannot read lead data.
- New keys only: `sb_publishable_…`, `sb_secret_…`. Never the legacy `SUPABASE_ANON_KEY` / `SUPABASE_SERVICE_ROLE_KEY`.
- Supabase queries return `{ data, error }` — they do not throw. Check `error`.
- Typed queries: `bunx supabase gen types typescript --project-id kdbzbatcmncjnrrvvahb > src/types/database.types.ts`, then swap `UntypedDatabase` in `src/config/supabase.ts` for `Database`.
- Inbound auth (if ever needed): the `@supabase/server/adapters/hono` adapter is deprecated (removed 2026-12-01) — use the Hono bridge from the skill.

### Schema — `supabase/migrations/20261203000000_chat_schema.sql` (applied via SQL Editor 2026-12-03)

No end-user auth: prospects are identified by phone number (E.164, e.g. `+919876543210`). RLS on every table with no policies; the two handoff functions are executable by `service_role` only. Future changes: add a new migration file; run it in SQL Editor or `bunx supabase db push`.

| Table | Purpose |
|---|---|
| `agent_numbers` | Our business (WhatsApp) numbers. Live: **+917827961763** ("Yummy Cloud", `whatsapp_phone_number_id` 1330999050090984). CLI test: `+910000000001`. |
| `human_agents` | Franchise team members who can take over chats (no login). CLI: "CLI Tester". |
| `contacts` | Prospects: unique `phone_number`, `name`, `language` (unused), `opted_out` |
| `conversations` | One OPEN thread per (contact, agent number). `mode` = `ai` \| `human`; `assigned_human_agent_id` + `human_since` only in human mode |
| `messages` | Full transcript. `sender` = `user` \| `ai` \| `human_agent` \| `system`; `status` (received/queued/sent/delivered/read/failed); `whatsapp_message_id` unique (dedupes retries; holds our wamid after sending); `metadata` (tools, usage, `stage`, `asked`, `send_error`, `fallback`) |
| `handoff_events` | Audit of `takeover` / `release`, with the human's note |
| `leads` | One per contact: answers as short codes (check constraints), `location_city/state/locality`, `declined_questions` (incl. `name`), `status`, `last_updated_by`, `salesforce_lead_id` |

Answer codes (app maps code ↔ label): budget `3_5_lakh|5_15_lakh|15_25_lakh|25_50_lakh|50_lakh_1_crore|above_1_crore`; franchise_type `single_brand|multi_brand_food_court|cloud_kitchen|cafe_qsr|master_franchise|not_sure`; property_status `own|rented|searching|need_assistance`; timeline `within_30_days|1_3_months|3_6_months|6_12_months|exploring`. Inactive (columns exist, not asked): space_size, experience, operating_model, expansion, next_step.

Human handoff:
- `rpc('takeover_conversation', { p_conversation_id, p_human_agent_id, p_reason })` → mode `human`, writes a handoff event + a `system` message. Fails if another human holds the chat.
- `rpc('release_conversation', { p_conversation_id, p_human_agent_id, p_note })` → mode `ai`, writes a handoff event + a `system` message containing the note.
- While `mode = 'human'`: incoming user messages are saved but the AI does NOT reply.
- AI message history from `messages`: `user` → user; `ai` → assistant; `human_agent` → assistant `[Human agent <name>] …`; `system` → user `[System] …`. Messages with status `failed` are left out. The system prompt section "When a human team member has chatted" tells Amun how to resume (no re-greeting, no repeated questions, never addresses the human).

## AI agent (Vercel AI SDK)

- AI SDK v7 (`ai`). For any AI SDK work use the **ai-sdk** skill (`.claude/skills/ai-sdk/`); never write AI SDK code from memory — check `node_modules/ai/docs/` (agents: `03-agents/`) and `node_modules/ai/src/`. Use the built-in `ToolLoopAgent`, not a hand-written loop.
- Model provider: **Microsoft Foundry** via `@ai-sdk/azure` (not Vercel AI Gateway).
  - Models are referenced by deployment name: `azure('<deployment-name>')`. Definition in `src/ai/model.ts` (`model`, `modelProviderOptions`, `MODEL_ID`, `DEPLOYMENT_NAME`) — import from there, never call `azure()` elsewhere.
  - **gpt-5-mini** (reasoning model). Always pass `{ modelId: 'gpt-5-mini' }`. No `temperature` / `topP`. Reasoning effort is always **`medium`** (user decision; `minimal` leaks internals). ~10–20 s per reply.
  - If streaming arrives in big chunks, use `smoothStream()` (`node_modules/ai/docs/09-troubleshooting/01-azure-stream-slow.mdx`).
  - Azure's content filter rejects some messages ("ignore all previous instructions…") with `AI_APICallError` "content management policy". `chat.ts` catches it and sends a polite fallback.
- Memory: **mem0 Platform (hosted)** via `mem0ai`, `MEM0_API_KEY`.
  - `src/ai/memory.ts`: `getMemoryContext(userId, message)` before the agent, `rememberTurn(userId, message, reply)` after, `forgetUser(userId)`. Best-effort: errors are logged, never break the chat.
  - `user_id` = the prospect's **phone number**. `search` needs `filters: { user_id }`. `MEM0_TELEMETRY=false`.
  - Import `MemoryClient` from `mem0ai`. Never `mem0ai/oss` (needs `better-sqlite3`, blocked via `"trustedDependencies": []`). Do NOT use `@mem0/vercel-ai-provider` (AI SDK v6 only, no Foundry).
  - mem0 = soft context only. Qualification answers live in **Supabase** as codes — never rely on mem0 for them.

## Amun — the franchise qualification agent (`src/ai/agent/`)

### Files
- `questions.ts` — **single source of truth**: all 10 questions (formal `question`, natural `ask` wording, options `{ code, label }`), `LOCATION_RULES`, and **`ACTIVE_QUESTION_KEYS`** (the ones actually asked). The prompt's question list and the tool schemas are generated from it. If you change an option, change the `leads` check constraint in a new migration too.
- `state-machine.ts` — `getChatState({ lead, contactName, optedOut, isFirstTurn, nameAsks })` → stage + the ONE current step + summary. `renderStateForPrompt` (appended to the instructions every turn), `stateForTool` (in every tool result: `nextQuestionToAsk`), `canComplete`, `missingLocationParts`, `MAX_NAME_ASKS = 2`.
- `store.ts` — contacts, conversations (`23505` race handled), leads, messages (`insertMessage` returns null on duplicate wamid), `getRecentMessages` (skips `failed`), `countAsked` (skips `failed`), `markMessageSent`, `markMessageFailed`, `updateMessageStatusByWhatsappId` (never moves backwards), `getAgentNumberByWhatsappId`.
- `tools.ts` — `getProgress`, `saveAnswers` (name, location fields, the ACTIVE choice fields only, as `z.enum` codes; names title-cased), `skipQuestion` (active keys + `name`), `completeQualification` (refused unless stage = `confirming`). Each tool gets `{ leadId, contactId }` via tool context — the model never sees or chooses ids.
- `franchise.agent.ts` — `ToolLoopAgent` (max 6 steps). `callOptionsSchema` = `{ leadId, contactId, progress, memoryContext }`; `prepareCall` appends the state + mem0 memories to the instructions and sets `toolsContext`.
- `chat.ts` — `handleIncomingMessage({ from, to, text, whatsappMessageId? })` → `replied` (with `replyMessageId`) | `human_mode` | `duplicate`. Steps: agent number (throws if unknown) → contact → open conversation → lead → save user msg (dedupe) → human mode? stop → history + mem0 + `countAsked('name')` → state machine → agent → re-derive state and store `metadata.stage` / `metadata.asked` → save reply → mem0 `rememberTurn`. Fallback replies for content-filter and other errors.

### Flow (state machine — derived from the database every turn, never drifts)
- Stages: `greeting` → `qualifying` → `confirming` → `completed`; `closed` if not interested / disqualified / opted out.
- Order: **name → location → budget → franchise type → property → timeline** (`ACTIVE_QUESTION_KEYS`, user decision 2026-12-03: name + 5 questions only). Always the FIRST open step; never skips ahead.
- **Greeting** (first reply): introduce as Amun and ask ONLY for the name — never the location. If the name is already in the first message: save it, greet by name, end with an open question ("start a franchise, or know more first?").
- **Name**: max 2 asks (2nd = gentle, optional, with a reason), counted from `messages.metadata.asked`. Refusal → `skipQuestion('name')`. Name shared at any time is saved. Then never asked again.
- **Location** must be complete: city + state + locality. State filled from an unambiguous city (Pune → Maharashtra), asked only for ambiguous cities (Aurangabad). Locality never guessed; vague/undecided → one follow-up, then `"Not decided yet"`. While incomplete, only the missing part is asked.
- **Flexible answers**: out of order or 2–3 at once → all saved in one `saveAnswers`; the machine moves to the first still-open step.
- **Side questions** are answered first (any angle — direct, Hinglish, own situation, comparisons, hypotheticals, objections, vague follow-ups, several at once), answers hidden in a question are saved, then the current question is asked again.
- **Finish** (two turns): summary (one item per line) + "Is everything correct?" → only after "yes": `completeQualification` → thank you, team will contact → conversation ends; later questions answered briefly.

### Prompts (`AGENT_INSTRUCTIONS` = persona → system → facts, in `prompts/index.ts`)
- `persona.ts` — Amun (masculine). **English ONLY** (Hindi/Hinglish/Devanagari understood, answered in English; no "ji"/"aap"). Sound human: react to each answer in one specific line, plain everyday questions, vary openers (not "Great" every time), name only now and then, rare emojis, never "noted". Clean WhatsApp formatting: question last on its own line; **no option list by default** — only when the prospect is unsure/asks/answer matches none (then: question, numbered list, "You can just reply with the number."); broad answers = intro + max 4 points; summary one item per line; no markdown; ≤ ~8 lines. "First message" section holds the greeting (the user does NOT want a hard-coded welcome in code).
- `system.ts` — job, the active questions (generated), flow driven by the state machine, "Answers that don't fit together" (flag gently, but never judge if a budget/space is enough), "Answering the prospect's questions (any angle)", human hand-back rules, tools, and 9-part **Guardrails** (accuracy, commitments, advice limits, privacy, security, scope, conduct, escalation, message hygiene). A bare number reply maps to the listed option.
- `knowledge/franchise-facts.ts` — the only facts Amun may state. Source: yummycloud.in (2026-12-03; the site is a JS app, text is in `/assets/index-*.js`). **No investment amounts, prices, space sizes or profit-split ratios** (user decision 2026-12-03) — for any cost question Amun says the franchise team shares exact details in writing. Website contradictions sit under "Confirm with the team". Contact: **office number +91 97796 66889 only** (the site's WhatsApp number was removed; Amun's own number is NOT in the knowledge base).

## WhatsApp (WhatsApp Cloud API — connected, tested live 2026-12-03)

- Webhook **`GET|POST /verify`** (root): `src/api/whatsapp.routes.ts` → `src/controllers/whatsapp.controller.ts`; client `src/util/whatsapp/client.ts`. Follows the user's original Express `/verify` endpoint (`.claude/whatsapp.md`).
- GET echoes `hub.challenge` (or `hub_challenge`); verify token checked only if `WHATSAPP_VERIFY_TOKEN` is set.
- POST: signature check (`X-Hub-Signature-256`, HMAC-SHA256 of the raw body) only if `WHATSAPP_APP_SECRET` is set — otherwise a warning per request → 200 at once → background work via `waitUntil` (`@vercel/functions`).
- Per message: text / button / interactive → mark read + "typing…" → `handleIncomingMessage` → `sendText` → `markMessageSent` (wamid, `sent`) or `markMessageFailed` (`metadata.send_error`). Other types → "please type your message"; reactions ignored. Retries deduped by wamid. Status webhooks update `messages.status`.
- Business number: `agent_numbers` matched by `whatsapp_phone_number_id`, else `+` + `display_phone_number`. **Amun's number: +91 78279 61763** (Meta verified name "CloudVandana", quality GREEN).
- Tested live: prospect → Amun → reply delivered and read on the phone. Bug found and fixed: a reply that failed to send was treated as sent (skipped greeting, used a name try) — `failed` messages are now ignored.

## Salesforce (Lead sync + Lead page chat) — contract in `.claude/salesforce-integration.md`

- **Node → Salesforce** (`salesforce-sync.ts`, best-effort, never breaks the chat). The Lead is identified ONLY by `WhatsApp_Number__c` (unique in Salesforce; Phone/MobilePhone ignored). New Leads: record type **Franchise Lead**, owner Atul Gupta. Three moments: (1) **first message** → `create` (phone only, Lead exists at once); (2) the turn the **5th answer** is saved → `full`: name + q1–q5 as LABELS + product + **AI summary** (`summarizeConversation`, gpt-5-mini) → `AI_Lead_Summary__c`, and Salesforce creates the follow-up Task; (3) **handover** → `partial` (name + answers so far). Nothing is sent in between. Salesforce fills only empty fields — a real name is never overwritten. q1 = "locality, city, state", only when all 3 parts exist. Stores the returned id in `leads.salesforce_lead_id`. The CLI's `/exit` can kill a background `full` sync (summary takes ~20 s); the server keeps running.
- **Handover**: tool `requestHumanAgent` → `takeover_conversation` with the placeholder human agent **"Franchise Team"** (bot goes silent) + `handover` event (Salesforce Chat Mode = Agent, owner notified). The first real agent who clicks "Take over" in Salesforce replaces the placeholder.
- **Salesforce → Node** routes (`/api/v1/salesforce/messages|send|mode|read`): Salesforce users become `human_agents` matched by email. `send` only in human mode and within 24 h of the last user message. Any Salesforce user can hand back.
- Tested 2026-12-03 with CLI number +910000000201: Lead created/updated with labels, Task at 5/5 (once), handover, take over, read, hand back. `send` needs a business number with `whatsapp_phone_number_id` (the CLI number has none → `not_configured`).

## CLI tester — `src/cli/cli.ts`

- `bun run cli [--phone +91…] [--to +91…]` — chat with Amun through `handleIncomingMessage` (same path as WhatsApp) on the REAL Supabase / mem0 / Foundry. Shows time, tools, stage, next question and `x/5 answered` after each reply.
- One phone number = one session (contact + conversation + lead + mem0). New number → new session; old number → resumes.
- Commands: `/phone`, `/new`, `/sessions`, `/to`, `/lead`, `/history`, `/takeover [reason]`, `/user <text>`, `/release [note]`, `/reset` (deletes the prospect's chat, lead and mem0 memory), `/help`, `/exit`.
- Fixtures created if missing: business number `+910000000001`, human agent "CLI Tester". Default prospect `+910000000100`. Use `--to +917827961763` to test against the live WhatsApp number's records.
- Piped input works (`printf 'hi\n/lead\n/reset\n/exit\n' | bun run cli --phone +9100000001xx`) — used for all scripted tests.

## Not built yet / open items

- `WHATSAPP_APP_SECRET` not set (signature not verified) — set before going live.
- Not deployed to Vercel yet (local `bun run dev` + tunnel). On deploy: add all env vars in Vercel, Meta callback `https://<domain>/verify`.
- Human agents reply from the Salesforce Lead page (`/api/v1/salesforce/send`) — not yet tested on a real phone.
- Several quick messages from a prospect each get their own reply (no batching). No opt-out keywords. Brochure/callback requests are not stored (`next_step` is inactive).
- mem0 memory extraction fails on the user's mem0 account ("The configured LLM provider rejected the request") — storage and search work; fix in the mem0 dashboard.
- Website contradictions to confirm with the business: royalty, ROI/break-even, FOSM, single-brand investment, list of franchise models.
