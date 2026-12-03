// WhatsApp Cloud API (Meta) — sending messages and verifying webhooks.
//
// Env vars (.env locally, Vercel project settings in production):
//   WHATSAPP_ACCESS_TOKEN   — permanent System User token with whatsapp_business_messaging permission
//   WHATSAPP_APP_SECRET     — Meta app secret (App settings → Basic), verifies webhook signatures
//   WHATSAPP_VERIFY_TOKEN   — any string you choose; enter the same one in the Meta webhook settings
//   WHATSAPP_GRAPH_VERSION  — Graph API version, default v23.0
import { createHmac, timingSafeEqual } from 'node:crypto'

const GRAPH_VERSION = process.env.WHATSAPP_GRAPH_VERSION || 'v23.0'

/** WhatsApp's limit for one text message body. */
const MAX_TEXT_LENGTH = 4096

function accessToken(): string {
  const token = process.env.WHATSAPP_ACCESS_TOKEN
  if (!token) throw new Error('WHATSAPP_ACCESS_TOKEN is not set')
  return token
}

async function postMessages(phoneNumberId: string, body: Record<string, unknown>): Promise<unknown> {
  const res = await fetch(`https://graph.facebook.com/${GRAPH_VERSION}/${phoneNumberId}/messages`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${accessToken()}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ messaging_product: 'whatsapp', ...body }),
  })
  const json = (await res.json().catch(() => ({}))) as { error?: { message?: string; code?: number } }
  if (!res.ok) {
    throw new Error(`WhatsApp API ${res.status}: ${json.error?.message ?? 'unknown error'} (code ${json.error?.code ?? '-'})`)
  }
  return json
}

/**
 * Send a text message. `to` = the prospect's number, digits only or E.164 (+ is stripped).
 * Returns the WhatsApp message id (wamid) of the sent message.
 */
export async function sendText(phoneNumberId: string, to: string, text: string): Promise<string> {
  const body = text.length > MAX_TEXT_LENGTH ? `${text.slice(0, MAX_TEXT_LENGTH - 1)}…` : text
  const res = (await postMessages(phoneNumberId, {
    recipient_type: 'individual',
    to: to.replace(/^\+/, ''),
    type: 'text',
    text: { preview_url: false, body },
  })) as { messages?: { id: string }[] }
  const id = res.messages?.[0]?.id
  if (!id) throw new Error('WhatsApp API: no message id in response')
  return id
}

/**
 * Mark the prospect's message as read (blue ticks) and show "typing…" while Amun thinks.
 * The typing indicator disappears when we reply (or after ~25 s). Best-effort: never throws.
 */
export async function markReadAndTyping(phoneNumberId: string, messageId: string): Promise<void> {
  try {
    await postMessages(phoneNumberId, {
      status: 'read',
      message_id: messageId,
      typing_indicator: { type: 'text' },
    })
  } catch (err) {
    console.warn('[whatsapp] mark read / typing failed:', (err as Error).message)
  }
}

/**
 * Verify Meta's X-Hub-Signature-256 header: HMAC-SHA256 of the RAW request body with the app secret.
 * Must run on the raw body, before JSON parsing.
 */
export function verifySignature(rawBody: string, signatureHeader: string | undefined): boolean {
  const secret = process.env.WHATSAPP_APP_SECRET
  if (!secret) throw new Error('WHATSAPP_APP_SECRET is not set')
  if (!signatureHeader?.startsWith('sha256=')) return false
  const expected = createHmac('sha256', secret).update(rawBody, 'utf8').digest()
  const given = Buffer.from(signatureHeader.slice('sha256='.length), 'hex')
  return given.length === expected.length && timingSafeEqual(given, expected)
}

/** The webhook verification handshake: Meta sends hub.verify_token, we echo hub.challenge. */
export function isValidVerifyToken(token: string | undefined): boolean {
  const expected = process.env.WHATSAPP_VERIFY_TOKEN
  if (!expected) throw new Error('WHATSAPP_VERIFY_TOKEN is not set')
  return token === expected
}
