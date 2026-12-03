// Routes Salesforce calls from the Lead page chat (LWC "whatsappChat" → Apex WhatsAppChatController).
// Contract: .claude/salesforce-integration.md (part 2). Auth: x-api-key = SALESFORCE_API_KEY.
//
//  GET  /api/v1/salesforce/messages  — chat history + mode + 24 h window
//  POST /api/v1/salesforce/send      — agent reply → WhatsApp (human mode only)
//  POST /api/v1/salesforce/mode      — take over (human) / hand back (ai)
//  POST /api/v1/salesforce/read      — mark the prospect's messages as read
import { timingSafeEqual } from 'node:crypto'
import type { Context, Next } from 'hono'
import { markMessageFailed, markMessageSent } from '../ai/agent/store'
import {
  DbError,
  findOpenConversationByPhone,
  getOrCreateHumanAgent,
  insertAgentMessage,
  lastUserMessageAt,
  listMessages,
  markUserMessagesRead,
  releaseConversation,
  takeoverConversation,
  TEAM_AGENT_NAME,
  type ChatConversation,
} from '../models/salesforce-chat.model'
import { sendText } from '../util/whatsapp/client'

const DAY_MS = 24 * 60 * 60 * 1000
const MAX_TEXT = 4096

function fail(c: Context, status: 400 | 401 | 404 | 409 | 422 | 500 | 502, error: string, code: string) {
  return c.json({ success: false, error, code }, status)
}

/** E.164: keeps digits and a leading +. */
function normalizePhone(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const digits = raw.replace(/\D/g, '')
  if (digits.length < 8) return null
  return `+${digits}`
}

/** Middleware: x-api-key must match SALESFORCE_API_KEY. */
export async function requireApiKey(c: Context, next: Next) {
  const expected = process.env.SALESFORCE_API_KEY
  if (!expected) return fail(c, 500, 'SALESFORCE_API_KEY is not set on the server', 'not_configured')
  const given = c.req.header('x-api-key') ?? ''
  const a = Buffer.from(given)
  const b = Buffer.from(expected)
  if (a.length !== b.length || !timingSafeEqual(a, b)) return fail(c, 401, 'Invalid API key', 'unauthorized')
  await next()
}

async function readBody(c: Context): Promise<Record<string, unknown>> {
  try {
    const body = await c.req.json()
    return body && typeof body === 'object' ? (body as Record<string, unknown>) : {}
  } catch {
    return {}
  }
}

function canSendFreeText(lastUserAt: string | null): boolean {
  return lastUserAt !== null && Date.now() - new Date(lastUserAt).getTime() < DAY_MS
}

function agentFromBody(body: Record<string, unknown>) {
  const name = typeof body.agentName === 'string' && body.agentName.trim() ? body.agentName.trim() : 'Salesforce user'
  const email = typeof body.agentEmail === 'string' && body.agentEmail.trim() ? body.agentEmail.trim().toLowerCase() : null
  return { name, email }
}

/** GET /messages?phone=&limit=&before= */
export async function getMessages(c: Context) {
  const phone = normalizePhone(c.req.query('phone'))
  if (!phone) return fail(c, 400, '"phone" is required', 'bad_request')
  const limit = Math.min(Math.max(Number(c.req.query('limit')) || 50, 1), 100)
  const before = c.req.query('before') || undefined
  if (before && Number.isNaN(Date.parse(before))) return fail(c, 400, '"before" must be an ISO date', 'bad_request')

  const conversation = await findOpenConversationByPhone(phone)
  if (!conversation) {
    return c.json({
      success: true, phone, conversationId: null, mode: 'ai', assignedAgent: null,
      lastUserMessageAt: null, canSendFreeText: false, hasMore: false, messages: [],
    })
  }
  const [page, lastUserAt] = await Promise.all([
    listMessages(conversation.id, limit, before),
    lastUserMessageAt(conversation.id),
  ])
  return c.json({
    success: true,
    phone,
    conversationId: conversation.id,
    mode: conversation.mode,
    assignedAgent: conversation.mode === 'human' ? conversation.human_agents?.name ?? null : null,
    lastUserMessageAt: lastUserAt,
    canSendFreeText: canSendFreeText(lastUserAt),
    hasMore: page.hasMore,
    messages: page.messages.map((m) => ({
      id: m.id,
      sender: m.sender,
      text: m.content,
      status: m.status,
      createdAt: m.created_at,
      agentName: m.human_agents?.name ?? null,
    })),
  })
}

/** POST /send { phone, text, agentName, agentEmail } */
export async function sendMessage(c: Context) {
  const body = await readBody(c)
  const phone = normalizePhone(body.phone)
  const text = typeof body.text === 'string' ? body.text.trim() : ''
  if (!phone) return fail(c, 400, '"phone" is required', 'bad_request')
  if (!text) return fail(c, 400, '"text" is required', 'bad_request')
  if (text.length > MAX_TEXT) return fail(c, 400, `Message is longer than ${MAX_TEXT} characters`, 'bad_request')

  const conversation = await findOpenConversationByPhone(phone)
  if (!conversation) return fail(c, 404, `No open WhatsApp conversation for ${phone}`, 'no_conversation')
  if (conversation.mode !== 'human') return fail(c, 409, 'The bot is handling this chat. Take over first.', 'not_human_mode')
  if (!canSendFreeText(await lastUserMessageAt(conversation.id))) {
    return fail(c, 422, 'The customer last wrote more than 24 hours ago', 'outside_24h_window')
  }
  const phoneNumberId = conversation.agent_numbers?.whatsapp_phone_number_id
  if (!phoneNumberId) return fail(c, 500, 'This business number is not connected to WhatsApp', 'not_configured')

  const { name, email } = agentFromBody(body)
  const agent = await getOrCreateHumanAgent(name, email)
  const messageId = await insertAgentMessage(conversation.id, agent.id, text)
  try {
    const wamid = await sendText(phoneNumberId, phone, text)
    await markMessageSent(messageId, wamid)
    return c.json({ success: true, messageId, whatsappMessageId: wamid, status: 'sent' })
  } catch (err) {
    const message = String((err as Error).message ?? err)
    await markMessageFailed(messageId, message)
    return fail(c, 502, message, 'whatsapp_send_failed')
  }
}

/** POST /mode { phone, mode: 'human' | 'ai', agentName, agentEmail, reason?, note? } */
export async function setMode(c: Context) {
  const body = await readBody(c)
  const phone = normalizePhone(body.phone)
  const mode = body.mode
  if (!phone) return fail(c, 400, '"phone" is required', 'bad_request')
  if (mode !== 'human' && mode !== 'ai') return fail(c, 400, '"mode" must be "human" or "ai"', 'bad_request')

  const conversation = await findOpenConversationByPhone(phone)
  if (!conversation) return fail(c, 404, `No open WhatsApp conversation for ${phone}`, 'no_conversation')
  const { name, email } = agentFromBody(body)

  if (mode === 'human') {
    const agent = await getOrCreateHumanAgent(name, email)
    const reason = typeof body.reason === 'string' && body.reason.trim() ? body.reason.trim() : null
    const held = conversation.mode === 'human' ? conversation.human_agents : null
    if (held && held.id !== agent.id) {
      // The bot handed over to the team placeholder: the first real agent takes it from there.
      if (held.name !== TEAM_AGENT_NAME) {
        return fail(c, 409, `${held.name} is already handling this chat`, 'held_by_other_agent')
      }
      await releaseConversation(conversation.id, held.id, `Picked up by ${agent.name} in Salesforce`)
    }
    try {
      await takeoverConversation(conversation.id, agent.id, reason)
    } catch (err) {
      if (err instanceof DbError && err.code === '55P03') {
        return fail(c, 409, 'Another agent is already handling this chat', 'held_by_other_agent')
      }
      throw err
    }
    return c.json({ success: true, mode: 'human', assignedAgent: agent.name })
  }

  // Hand back to the bot: whoever holds the chat (any Salesforce user may hand it back).
  if (conversation.mode === 'human' && conversation.assigned_human_agent_id) {
    const note = typeof body.note === 'string' && body.note.trim() ? body.note.trim() : null
    const by = name === conversation.human_agents?.name ? note : [`Handed back by ${name}.`, note].filter(Boolean).join(' ')
    await releaseConversation(conversation.id, conversation.assigned_human_agent_id, by)
  }
  return c.json({ success: true, mode: 'ai', assignedAgent: null })
}

/** POST /read { phone } */
export async function markRead(c: Context) {
  const body = await readBody(c)
  const phone = normalizePhone(body.phone)
  if (!phone) return fail(c, 400, '"phone" is required', 'bad_request')
  const conversation: ChatConversation | null = await findOpenConversationByPhone(phone)
  if (!conversation) return c.json({ success: true, marked: 0 })
  return c.json({ success: true, marked: await markUserMessagesRead(conversation.id) })
}
