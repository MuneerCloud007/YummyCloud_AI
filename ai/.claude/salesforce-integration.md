# Salesforce ↔ Node integration (WhatsApp chat on the Lead)

Salesforce org: `https://manufacturing-prod-dev-ed.develop.my.salesforce.com`
Salesforce stores only the **Lead** (name, phone, 5 answers, chat mode). Messages stay in Supabase; Salesforce reads them through Node.

Phone numbers are always **E.164** (`+919876543210`) in both directions. The phone number links a Salesforce Lead to a Supabase contact.

---

## Part 1 — Node → Salesforce (built and tested in Salesforce)

### 1.1 Get a token (OAuth client credentials)

```
POST {SALESFORCE_INSTANCE_URL}/services/oauth2/token
Content-Type: application/x-www-form-urlencoded

grant_type=client_credentials&client_id={SALESFORCE_CLIENT_ID}&client_secret={SALESFORCE_CLIENT_SECRET}
```
Response: `{ "access_token": "00D…", "instance_url": "…", "token_type": "Bearer", … }`

- Reuse the token. When a call returns **401**, get a new token and retry once.
- Env vars are already in `ai/.env`: `SALESFORCE_INSTANCE_URL`, `SALESFORCE_CLIENT_ID`, `SALESFORCE_CLIENT_SECRET`, `SALESFORCE_INBOUND_PATH`.

### 1.2 Send events

```
POST {SALESFORCE_INSTANCE_URL}/services/apexrest/whatsapp/inbound
Authorization: Bearer {access_token}
Content-Type: application/json
```

| `event` | When Node sends it | Body |
|---|---|---|
| `lead_update` | (1) First message: phone only → Lead created at once. (2) Once, when all 5 answers are saved: name + answers + product + `summary`. (3) On handover: name + answers so far | see below |
| `handover` | Bot wants a human (prospect asks for one, escalation) | `{ "event": "handover", "phone": "+91…" }` |
| `new_message` | Optional: on every inbound message, to keep "Last WhatsApp Message At" on the Lead | `{ "event": "new_message", "phone": "+91…", "timestamp": "<unix seconds or ISO 8601>" }` |

`lead_update` body — send **labels** (what the prospect sees), not codes:
```json
{
  "event": "lead_update",
  "phone": "+919876543210",
  "name": "Ravi Kumar",
  "email": "ravi@example.com",
  "product": "Cloud Kitchen",
  "summary": "AI summary of the chat (→ AI Lead Summary)",
  "answers": {
    "q1": "Baner, Pune, Maharashtra",
    "q2": "₹5–15 Lakhs",
    "q3": "Cloud Kitchen",
    "q4": "I am currently searching for a property",
    "q5": "Within 1–3 months"
  }
}
```

| Key | Salesforce field (label) | Supabase source |
|---|---|---|
| `name` (or `firstName` + `lastName`) | First / Last Name | `contacts.name` |
| `q1` | Location | `location_locality, location_city, location_state` joined with ", " |
| `q2` | Budget | `leads.budget` → option label |
| `q3` | Franchise Type | `leads.franchise_type` → option label |
| `q4` | Property Status | `leads.property_status` → option label |
| `q5` | Timeline | `leads.timeline` → option label |
| `product` (optional) | Product Interested | e.g. the franchise type label |

Every field is optional except `event` and `phone`. Send only what you have.

Salesforce rules:
- The Lead is found ONLY by **WhatsApp Number** (unique field; Phone/MobilePhone are ignored).
- **No Lead for the number** → creates one: owner **Atul Gupta**, record type **Franchise Lead**, Lead Source **WhatsApp**, Chat Mode **Bot**.
- **Lead exists** → fills **only empty fields**; never overwrites a value already on the Lead.
- **All 5 answers filled** → creates **one** follow-up Task (random active System Administrator, High priority, due today) and notifies the Lead owner. Never twice for the same Lead.

Responses:
```json
// lead_update
{ "success": true, "leadId": "00Q…", "created": true, "updatedFields": [], "taskId": null, "chatMode": "Bot" }
// handover / new_message
{ "success": true, "leadId": "00Q…", "chatMode": "Agent" }
// error
{ "success": false, "error": "…" }
```
| Status | Meaning |
|---|---|
| 200 | Done |
| 400 | Bad JSON, missing `event`/`phone`, unknown event, invalid value (e.g. bad email) |
| 401 | Token missing/expired → get a new token |
| 404 | `handover` / `new_message` for a phone with no Lead → send `lead_update` first |
| 500 | Unexpected Salesforce error |

Store `leadId` in `leads.salesforce_lead_id`.

---

## Part 2 — Salesforce → Node (Node routes to build)

Salesforce calls these from the Lead page chat (LWC) through the Named Credential **Node_WhatsApp_API**.

- Base URL: `https://rubag-app.switzerlandnorth.cloudapp.azure.com/yummyAi` (Azure VM, nginx strips `/yummyAi` and proxies to the app on port 6060). Set in Setup → Named Credentials.
- Every request carries:
  - `x-api-key: <key>` — Node must check it against an env var, e.g. `SALESFORCE_API_KEY`. The same value goes into Setup → Named Credentials → External Credentials → **Node WhatsApp API** → principal **NodeApi** → parameter **ApiKey**.
  - `ngrok-skip-browser-warning: true`
  - `Content-Type: application/json`
- Suggested prefix (project convention): `/api/v1/salesforce/...`
- Errors: `{ "success": false, "error": "<message>", "code": "<short_code>" }` with a matching HTTP status. 401 for a bad API key.
- Mode names: Salesforce **Bot / Agent** = Supabase `conversations.mode` **ai / human**.

### 2.1 Get messages
```
GET /api/v1/salesforce/messages?phone=%2B919876543210&limit=50&before=2026-12-03T10:00:00Z
```
`before` is optional (load older messages); `limit` default 50, max 100. Newest page first; messages inside the page oldest → newest.

```json
{
  "success": true,
  "phone": "+919876543210",
  "conversationId": "uuid",
  "mode": "ai",
  "assignedAgent": null,
  "lastUserMessageAt": "2026-12-03T09:58:00Z",
  "canSendFreeText": true,
  "hasMore": false,
  "messages": [
    { "id": "uuid", "sender": "user", "text": "Hi", "status": "read", "createdAt": "2026-12-03T09:50:00Z", "agentName": null },
    { "id": "uuid", "sender": "ai", "text": "Hi! I'm Amun…", "status": "delivered", "createdAt": "2026-12-03T09:50:20Z", "agentName": null },
    { "id": "uuid", "sender": "human_agent", "text": "Hello Ravi…", "status": "sent", "createdAt": "…", "agentName": "Atul Gupta" },
    { "id": "uuid", "sender": "system", "text": "Atul Gupta took over the chat", "status": null, "createdAt": "…", "agentName": null }
  ]
}
```
- `canSendFreeText` = last `user` message is less than 24 hours old (WhatsApp rule).
- No conversation for the phone → `200` with `"messages": []`, `"conversationId": null`.

### 2.2 Send a message (agent reply)
```
POST /api/v1/salesforce/send
{ "phone": "+919876543210", "text": "Hello Ravi, this is Atul…",
  "agentName": "Atul Gupta", "agentEmail": "atul@…", "salesforceUserId": "005…" }
```
Node: save as `messages.sender = 'human_agent'`, send through WhatsApp, update the status.
```json
{ "success": true, "messageId": "uuid", "whatsappMessageId": "wamid…", "status": "sent" }
```
| Status | `code` | When |
|---|---|---|
| 409 | `not_human_mode` | Chat is in `ai` mode — the agent must take over first |
| 422 | `outside_24h_window` | Last user message is older than 24 h (templates not supported yet) |
| 404 | `no_conversation` | No conversation for the phone |
| 502 | `whatsapp_send_failed` | Meta rejected the message (`error` holds Meta's message) |

### 2.3 Take over / hand back
```
POST /api/v1/salesforce/mode
{ "phone": "+919876543210", "mode": "human", "agentName": "Atul Gupta", "agentEmail": "atul@…", "reason": "Taking over from Salesforce" }
{ "phone": "+919876543210", "mode": "ai",    "agentName": "Atul Gupta", "agentEmail": "atul@…", "note": "Customer will visit on Monday" }
```
Node: find or create the `human_agents` row by `agentEmail`, then `rpc('takeover_conversation')` for `human` or `rpc('release_conversation')` for `ai`.
```json
{ "success": true, "mode": "human", "assignedAgent": "Atul Gupta" }
```
| Status | `code` | When |
|---|---|---|
| 409 | `held_by_other_agent` | Another human already holds the chat |
| 404 | `no_conversation` | No conversation for the phone |

### 2.4 Mark as read
```
POST /api/v1/salesforce/read
{ "phone": "+919876543210" }
```
Node: mark the conversation's unread `user` messages as read in Supabase (optionally send a WhatsApp read receipt for the latest one).
```json
{ "success": true, "marked": 3 }
```

---

## Checklist

Node:
- [ ] Token helper (cache + refresh on 401) and calls for `lead_update` / `handover` (/ `new_message`)
- [ ] Map answer codes → labels for `q2`–`q5`; join the location parts for `q1`
- [ ] Save `leadId` into `leads.salesforce_lead_id`
- [ ] Routes 2.1–2.4 with the `x-api-key` check (`SALESFORCE_API_KEY` env var)

Salesforce (admin):
- [ ] Put the same API key into External Credential **Node WhatsApp API** → principal **NodeApi** → parameter **ApiKey**
- [ ] Update the Named Credential URL whenever the ngrok URL changes
