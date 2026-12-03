// Supabase data access used by the agent and the chat orchestrator.
// Tables: see supabase/migrations/20261203000000_chat_schema.sql
// Uses the admin client (secret key) — server only.
import { getSupabaseAdmin } from '../../config/supabase'
import { type ChoiceQuestionKey, type QuestionKey } from './questions'

export type MessageSender = 'user' | 'ai' | 'human_agent' | 'system'

export interface Contact {
  id: string
  phone_number: string
  name: string | null
  opted_out: boolean
}

export interface Conversation {
  id: string
  contact_id: string
  agent_number_id: string
  mode: 'ai' | 'human'
  status: 'open' | 'closed'
}

export interface Lead {
  id: string
  contact_id: string
  status: 'in_progress' | 'qualified' | 'not_interested' | 'disqualified'
  location_city: string | null
  location_state: string | null
  location_locality: string | null
  declined_questions: string[]
  qualified_at: string | null
  salesforce_lead_id: string | null
  [column: string]: unknown
}

export interface StoredMessage {
  id: string
  sender: MessageSender
  content: string
  created_at: string
  human_agents: { name: string } | null
}

/** Answer fields the agent may write (column name → value). */
export type LeadAnswers = Partial<
  { location_city: string; location_state: string; location_locality: string } & Record<
    ChoiceQuestionKey,
    string
  >
>

function check<T>(res: { data: T | null; error: { message: string; code?: string } | null }, what: string): T {
  if (res.error) throw new Error(`[store] ${what}: ${res.error.message}`)
  return res.data as T
}

const db = () => getSupabaseAdmin()

// ---------- agent numbers / contacts / conversations / leads -----------

export async function getAgentNumberByPhone(phone: string): Promise<{ id: string } | null> {
  return check(
    await db().from('agent_numbers').select('id').eq('phone_number', phone).eq('is_active', true).maybeSingle(),
    'get agent number',
  )
}

/** Finds the contact by phone number, creating it on first contact. */
export async function upsertContact(phone: string): Promise<Contact> {
  return check(
    await db()
      .from('contacts')
      .upsert({ phone_number: phone }, { onConflict: 'phone_number', ignoreDuplicates: false })
      .select('id, phone_number, name, opted_out')
      .single(),
    'upsert contact',
  )
}

/** The OPEN conversation for this contact + business number, opening one if needed. */
export async function getOrOpenConversation(contactId: string, agentNumberId: string): Promise<Conversation> {
  const cols = 'id, contact_id, agent_number_id, mode, status'
  const existing = check(
    await db()
      .from('conversations')
      .select(cols)
      .eq('contact_id', contactId)
      .eq('agent_number_id', agentNumberId)
      .eq('status', 'open')
      .maybeSingle(),
    'find conversation',
  )
  if (existing) return existing as Conversation

  const created = await db()
    .from('conversations')
    .insert({ contact_id: contactId, agent_number_id: agentNumberId })
    .select(cols)
    .single()
  // Lost a race with a parallel request (unique open-conversation index): read the winner.
  if (created.error?.code === '23505') return getOrOpenConversation(contactId, agentNumberId)
  return check(created, 'open conversation') as Conversation
}

/** The lead for this contact, creating an empty one on first contact. */
export async function getOrCreateLead(contactId: string): Promise<Lead> {
  return check(
    await db()
      .from('leads')
      .upsert({ contact_id: contactId }, { onConflict: 'contact_id', ignoreDuplicates: false })
      .select('*')
      .single(),
    'get or create lead',
  )
}

export async function getLead(leadId: string): Promise<Lead> {
  return check(await db().from('leads').select('*').eq('id', leadId).single(), 'get lead')
}

export async function updateLeadAnswers(leadId: string, answers: LeadAnswers): Promise<Lead> {
  return check(
    await db()
      .from('leads')
      .update({ ...answers, last_updated_by: 'ai' })
      .eq('id', leadId)
      .select('*')
      .single(),
    'update lead answers',
  )
}

export async function addDeclinedQuestion(leadId: string, question: QuestionKey | 'name'): Promise<Lead> {
  const lead = await getLead(leadId)
  if (lead.declined_questions.includes(question)) return lead
  return check(
    await db()
      .from('leads')
      .update({ declined_questions: [...lead.declined_questions, question], last_updated_by: 'ai' })
      .eq('id', leadId)
      .select('*')
      .single(),
    'add declined question',
  )
}

export async function markLeadQualified(leadId: string): Promise<Lead> {
  return check(
    await db()
      .from('leads')
      .update({ status: 'qualified', qualified_at: new Date().toISOString(), last_updated_by: 'ai' })
      .eq('id', leadId)
      .select('*')
      .single(),
    'mark lead qualified',
  )
}

/** Salesforce Lead id returned by the inbound API (see salesforce-sync.ts). */
export async function setSalesforceLeadId(leadId: string, salesforceLeadId: string): Promise<void> {
  check(
    await db().from('leads').update({ salesforce_lead_id: salesforceLeadId }).eq('id', leadId).select('id').single(),
    'set salesforce lead id',
  )
}

export async function setContactName(contactId: string, name: string): Promise<void> {
  check(await db().from('contacts').update({ name }).eq('id', contactId).select('id').single(), 'set contact name')
}

export async function getContact(contactId: string): Promise<Contact> {
  return check(
    await db().from('contacts').select('id, phone_number, name, opted_out').eq('id', contactId).single(),
    'get contact',
  )
}

// ---------- messages ----------------------------------------------------

/**
 * Saves a message. Returns null if this WhatsApp message id was already stored
 * (webhook retry) so the caller can skip it.
 */
export async function insertMessage(msg: {
  conversationId: string
  sender: MessageSender
  content: string
  status?: 'received' | 'queued' | 'sent' | 'failed'
  whatsappMessageId?: string
  metadata?: Record<string, unknown>
}): Promise<{ id: string } | null> {
  const res = await db()
    .from('messages')
    .insert({
      conversation_id: msg.conversationId,
      sender: msg.sender,
      content: msg.content,
      status: msg.status ?? (msg.sender === 'user' ? 'received' : 'queued'),
      whatsapp_message_id: msg.whatsappMessageId ?? null,
      metadata: msg.metadata ?? {},
    })
    .select('id')
    .single()
  if (res.error?.code === '23505' && msg.whatsappMessageId) return null // duplicate delivery
  return check(res, 'insert message')
}

/** Our reply was handed to WhatsApp: store its WhatsApp id (wamid) so delivery statuses can find it. */
export async function markMessageSent(messageId: string, whatsappMessageId: string): Promise<void> {
  check(
    await db().from('messages').update({ status: 'sent', whatsapp_message_id: whatsappMessageId }).eq('id', messageId),
    'mark message sent',
  )
}

/** Sending our reply failed. */
export async function markMessageFailed(messageId: string, error: string): Promise<void> {
  const { data } = await db().from('messages').select('metadata').eq('id', messageId).maybeSingle()
  check(
    await db()
      .from('messages')
      .update({ status: 'failed', metadata: { ...(data?.metadata ?? {}), send_error: error.slice(0, 500) } })
      .eq('id', messageId),
    'mark message failed',
  )
}

/**
 * WhatsApp delivery status for one of our messages (sent → delivered → read, or failed).
 * Never moves backwards (statuses can arrive out of order).
 */
export async function updateMessageStatusByWhatsappId(
  whatsappMessageId: string,
  status: 'sent' | 'delivered' | 'read' | 'failed',
): Promise<void> {
  const before: Record<typeof status, string[]> = {
    sent: ['queued'],
    delivered: ['queued', 'sent'],
    read: ['queued', 'sent', 'delivered'],
    failed: ['queued', 'sent'],
  }
  check(
    await db()
      .from('messages')
      .update({ status })
      .eq('whatsapp_message_id', whatsappMessageId)
      .in('status', before[status]),
    'update message status',
  )
}

/** Business number registered for a WhatsApp phone number id (Meta), if any. */
export async function getAgentNumberByWhatsappId(phoneNumberId: string): Promise<{ id: string; phone_number: string } | null> {
  return check(
    await db()
      .from('agent_numbers')
      .select('id, phone_number')
      .eq('whatsapp_phone_number_id', phoneNumberId)
      .eq('is_active', true)
      .maybeSingle(),
    'get agent number by whatsapp id',
  )
}

/** The most recent messages of a conversation, oldest first. Replies that failed to send are left out. */
export async function getRecentMessages(conversationId: string, limit: number): Promise<StoredMessage[]> {
  const rows = check(
    await db()
      .from('messages')
      .select('id, sender, content, created_at, human_agents(name)')
      .eq('conversation_id', conversationId)
      .neq('status', 'failed') // never reached the prospect — the agent must not think it was said
      .order('created_at', { ascending: false })
      .order('id', { ascending: false })
      .limit(limit),
    'get recent messages',
  ) as unknown as StoredMessage[]
  return rows.reverse()
}

/**
 * How many AI replies (across this contact's conversations) asked a given step.
 * chat.ts stores the step in messages.metadata.asked — used to stop asking for the name after 2 tries.
 */
export async function countAsked(contactId: string, step: string): Promise<number> {
  const { count, error } = await db()
    .from('messages')
    .select('id, conversations!inner(contact_id)', { count: 'exact', head: true })
    .eq('conversations.contact_id', contactId)
    .eq('sender', 'ai')
    .neq('status', 'failed') // a reply that failed to send was never seen, so it doesn't count as asked
    .eq('metadata->>asked', step)
  if (error) throw new Error(`[store] count asked: ${error.message}`)
  return count ?? 0
}

// Qualification progress / what to ask next: see state-machine.ts
