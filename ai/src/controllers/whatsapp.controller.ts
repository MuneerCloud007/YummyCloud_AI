// WhatsApp webhook controller (WhatsApp Cloud API).
//
//  GET  /verify  — Meta's verification handshake (once, when you save the webhook URL)
//  POST /verify  — incoming messages + delivery statuses
//
// POST flow: verify Meta's signature → answer 200 at once → process in the background
// (waitUntil keeps the Vercel function alive). Amun takes 10–20 s; Meta retries webhooks
// that are slow to answer, and retries are ignored anyway (messages.whatsapp_message_id is unique).
import { waitUntil } from '@vercel/functions'
import type { Context } from 'hono'
import { handleIncomingMessage } from '../ai/agent/chat'
import {
  getAgentNumberByWhatsappId,
  markMessageFailed,
  markMessageSent,
  updateMessageStatusByWhatsappId,
} from '../ai/agent/store'
import { isValidVerifyToken, markReadAndTyping, sendText, verifySignature } from '../util/whatsapp/client'
import type { ChangeValue, IncomingWhatsAppMessage, MessageStatus, WebhookPayload } from '../util/whatsapp/types'

const UNSUPPORTED_REPLY =
  "Sorry, I can only read text messages right now. Could you please type your message? 🙏"

/**
 * GET — Meta calls this once with hub.mode=subscribe, hub.verify_token and hub.challenge; we echo the challenge.
 * The verify token is checked only when WHATSAPP_VERIFY_TOKEN is set.
 */
export function verifyWebhook(c: Context) {
  const challenge = c.req.query('hub.challenge') ?? c.req.query('hub_challenge')
  const token = c.req.query('hub.verify_token') ?? c.req.query('hub_verify_token')
  if (!challenge) return c.text('Missing hub.challenge', 400)
  if (process.env.WHATSAPP_VERIFY_TOKEN && !isValidVerifyToken(token)) return c.text('Forbidden', 403)
  return c.text(challenge, 200)
}

/** POST — incoming events. Always answers fast; the work happens in the background. */
export async function receiveWebhook(c: Context) {
  const raw = await c.req.text()
  // Meta signs every webhook with the app secret. Without WHATSAPP_APP_SECRET anyone who knows
  // the URL could post fake messages — set it in production.
  if (process.env.WHATSAPP_APP_SECRET) {
    if (!verifySignature(raw, c.req.header('x-hub-signature-256'))) {
      console.warn('[whatsapp] rejected webhook: bad signature')
      return c.text('Invalid signature', 401)
    }
  } else {
    console.warn('[whatsapp] WHATSAPP_APP_SECRET not set — webhook signature NOT verified')
  }
  console.log('------------- New WhatsApp event received -------------')

  let payload: WebhookPayload
  try {
    payload = JSON.parse(raw)
  } catch {
    return c.text('Bad request', 400)
  }
  if (payload.object !== 'whatsapp_business_account') return c.text('Ignored', 200)
  

  const work = processPayload(payload).catch((err) => console.error('[whatsapp] processing failed:', err))
  waitUntil(work) // on Vercel: keep running after the response; locally the promise just runs
  return c.text('EVENT_RECEIVED', 200)
}

async function processPayload(payload: WebhookPayload): Promise<void> {
  const tasks: Promise<void>[] = []
  for (const entry of payload.entry ?? []) {
    for (const change of entry.changes ?? []) {
      if (change.field !== 'messages') continue
      const value = change.value
      for (const status of value.statuses ?? []) tasks.push(handleStatus(status))
      for (const message of value.messages ?? []) tasks.push(handleMessage(value, message))
    }
  }
  await Promise.all(tasks)
}

/** Delivery status of one of OUR messages: sent → delivered → read, or failed. */
async function handleStatus(status: MessageStatus): Promise<void> {
  if (!['sent', 'delivered', 'read', 'failed'].includes(status.status)) return
  if (status.status === 'failed') console.warn('[whatsapp] message failed:', status.id, status.errors)
  await updateMessageStatusByWhatsappId(status.id, status.status as 'sent' | 'delivered' | 'read' | 'failed')
}

/** One prospect message → Amun → reply on WhatsApp. */
async function handleMessage(value: ChangeValue, message: IncomingWhatsAppMessage): Promise<void> {
  const phoneNumberId = value.metadata.phone_number_id
  const from = `+${message.from}`

  const text = messageText(message)
  if (text === null) {
    if (message.type === 'reaction') return // emoji reactions need no reply
    await sendText(phoneNumberId, from, UNSUPPORTED_REPLY)
    return
  }

  // Our business number: the agent_numbers row linked to this phone number id, else the display number
  const agentNumber = await getAgentNumberByWhatsappId(phoneNumberId)
  const to = agentNumber?.phone_number ?? `+${value.metadata.display_phone_number.replace(/\D/g, '')}`

  await markReadAndTyping(phoneNumberId, message.id)

  const result = await handleIncomingMessage({ from, to, text, whatsappMessageId: message.id })
  if (result.status !== 'replied') return // duplicate delivery, or a human is handling this chat

  try {
    const wamid = await sendText(phoneNumberId, from, result.reply)
    await markMessageSent(result.replyMessageId, wamid)
  } catch (err) {
    console.error('[whatsapp] send failed:', err)
    await markMessageFailed(result.replyMessageId, String((err as Error).message ?? err))
  }
}

/** The text of a message we can understand, or null (images, audio, stickers…). */
function messageText(m: IncomingWhatsAppMessage): string | null {
  switch (m.type) {
    case 'text':
      return m.text?.body?.trim() || null
    case 'button':
      return m.button?.text?.trim() || null
    case 'interactive':
      return (m.interactive?.button_reply?.title ?? m.interactive?.list_reply?.title)?.trim() || null
    default:
      return null
  }
}
