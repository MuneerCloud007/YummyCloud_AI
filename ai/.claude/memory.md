# Project memory

Decision log for the YummyCloud AI project (full technical reference: `.claude/claude.md`). All dates 2026-12-03 unless noted.

## Stack decisions
- Runtime **Bun** (locally and on Vercel via `"bunVersion": "1.x"`); framework **Hono** (`export default app`).
- Database **Supabase (Postgres)** — replaced MongoDB Atlas/Mongoose. Project ref `kdbzbatcmncjnrrvvahb`. Server uses `getSupabaseAdmin()` (secret key, bypasses RLS); RLS on for every table. Use the `supabase-server` skill for `@supabase/server` code.
- Architecture: api (routes) → controllers (logic) → models (Supabase). Endpoints under `/api/v1`, except the WhatsApp webhook `/verify` at the root.
- The user writes models, controllers and routes for new resources themselves — don't generate them unless asked.
- AI: **Vercel AI SDK v7** (`ToolLoopAgent`) — always use the `ai-sdk` skill and `node_modules/ai/docs/`.
- Model: **Microsoft Foundry** via `@ai-sdk/azure` (chosen over Vercel AI Gateway). Resource `cvfilesrag-resource`, deployment **gpt-5-mini**, `{ modelId: 'gpt-5-mini' }`, no temperature, reasoningEffort **`medium`** (user request; `minimal` leaks internals).
- Memory: **mem0 Platform (hosted)** via `mem0ai` (`src/ai/memory.ts`), `user_id` = phone number. Soft context only; answers live in Supabase.
- WhatsApp: **WhatsApp Cloud API** (Meta), webhook `/verify` following the user's Express endpoint (`.claude/whatsapp.md`).

## Agent (Amun) decisions
- Name **Amun** (masculine), introduces himself in the first message. The greeting comes from the persona prompt — the user did NOT want a hard-coded welcome in code.
- Prompts kept as separate files: persona (`persona.ts`), system with Guardrails (`system.ts`), facts (`franchise-facts.ts`).
- Language: **English ONLY** — Hinglish removed (user request). Hindi/Hinglish input is understood, answered in English.
- **State machine** (`state-machine.ts`) decides what to ask, in code, from the database every turn (user request "maintain the state machine").
- Questions: **name + 5 only** (user request) — name → location → budget → franchise type → property → timeline (`ACTIVE_QUESTION_KEYS`), strictly top to bottom, then summary + confirmation → qualified → conversation ends. Other 5 questions stay defined/in DB, not asked.
- Greeting asks **only the name** (never location). Name asked max **2 times**; refusal or no answer → never again; a name given anytime is saved.
- Prospect may answer out of order or several at once — all saved; the machine continues with the first open question.
- Location must be **complete**: city + state (inferred if obvious) + locality (always asked, never guessed).
- Prospect can ask questions **from any angle** — Amun answers first, then returns to the current question.
- Tone: **natural, not robotic** — plain everyday questions, react to answers, varied openers, option lists only when the prospect is unsure, clean WhatsApp formatting.
- Knowledge: facts from yummycloud.in, but **no investment amounts / prices / space sizes / profit splits** (user request) — the team shares those in writing.
- Contact number Amun shares: **office +91 97796 66889 only**. The site's WhatsApp number removed; Amun's own number not in the knowledge base.

## WhatsApp setup
- Amun's WhatsApp (AI agent) number: **+91 78279 61763** — `agent_numbers`, `whatsapp_phone_number_id` 1330999050090984, Meta verified name "CloudVandana".
- `.env` has `WHATSAPP_ACCESS_TOKEN`, `WHATSAPP_PHONE_NUMBER_ID`, `WHATSAPP_AGENT_ID` (unused). Token verified with Meta.
- Tested live from the user's phone: replies delivered and read. Fixed: failed sends are ignored by history / greeting / name count.
- Restart `bun run dev` after editing `.env` (`--hot` doesn't reload it).

## Testing
- CLI tester `bun run cli` (`src/cli/cli.ts`): one phone number = one session; `/reset` wipes a prospect (chat, lead, mem0). Scripted tests use piped input with throwaway numbers `+9100000001xx`, reset afterwards.

## Open items
- Set `WHATSAPP_APP_SECRET` (webhook signature check) before going live.
- Deploy to Vercel (not done yet); set env vars there; Meta callback `https://<domain>/verify`.
- Human agents can't reply via WhatsApp yet; no message batching; no opt-out keywords; brochure/callback requests not stored.
- mem0 extraction fails on the user's mem0 account ("The configured LLM provider rejected the request") — fix in the mem0 dashboard; our code needs no change.
- Website contradictions to confirm with the business: royalty, ROI/break-even, FOSM, single-brand investment, list of franchise models.

## Notes
- Use `@types/bun` (not `bun-types`); tsconfig `types: ["bun"]`.
- `package.json` has `"trustedDependencies": []` on purpose: blocks `better-sqlite3`'s native build (mem0ai peer dep, only for `mem0ai/oss`). Import the hosted client from `mem0ai`, never `mem0ai/oss`.
- The skills CLI (`npx skills add ...`) needs Node 22+; local Node is 20, so run `npx -y -p node@22 -p skills@latest -c "skills add ..."`.
- The user shares keys in chat on purpose: put them in `.env` (never in code or notes), no rotation warnings.
