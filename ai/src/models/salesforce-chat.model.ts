// Data access for the Salesforce chat routes (/api/v1/salesforce/*) and the bot's handover.
// Tables: contacts, conversations, messages, human_agents, agent_numbers (see the chat schema migration).
import { getSupabaseAdmin } from '../config/supabase'

const db = () => getSupabaseAdmin()

/** Placeholder human agent that holds a chat after the bot asks for a human, until a real agent takes over. */
export const TEAM_AGENT_NAME = 'Franchise Team'

export interface ChatConversation {
  id: string
  contact_id: string
  mode: 'ai' | 'human'
  assigned_human_agent_id: string | null
  agent_numbers: { phone_number: string; whatsapp_phone_number_id: string | null } | null
  human_agents: { id: string; name: string; email: string | null } | null
}

export interface ChatMessageRow {
  id: string
  sender: 'user' | 'ai' | 'human_agent' | 'system'
  content: string
  status: string | null
  created_at: string
  human_agents: { name: string } | null
}

export interface HumanAgent {
  id: string
  name: string
  email: string | null
}

export class DbError extends Error {
  constructor(
    message: string,
    readonly code?: string,
  ) {
    super(message)
  }
}

function check<T>(res: { data: T | null; error: { message: string; code?: string } | null }, what: string): T {
  if (res.error) throw new DbError(`${what}: ${res.error.message}`, res.error.code)
  return res.data as T
}

const CONVERSATION_COLUMNS =
  'id, contact_id, mode, assigned_human_agent_id, agent_numbers(phone_number, whatsapp_phone_number_id), human_agents(id, name, email)'

/** The most recent OPEN conversation of the prospect with this phone number, or null. */
export async function findOpenConversationByPhone(phone: string): Promise<ChatConversation | null> {
  const contact = check(
    await db().from('contacts').select('id').eq('phone_number', phone).maybeSingle(),
    'find contact',
  ) as { id: string } | null
  if (!contact) return null
  return findOpenConversationByContact(contact.id)
}

export async function findOpenConversationByContact(contactId: string): Promise<ChatConversation | null> {
  const rows = check(
    await db()
      .from('conversations')
      .select(CONVERSATION_COLUMNS)
      .eq('contact_id', contactId)
      .eq('status', 'open')
      .order('created_at', { ascending: false })
      .limit(1),
    'find open conversation',
  ) as unknown as ChatConversation[]
  return rows[0] ?? null
}

/** One page of messages, newest page first (optionally older than `before`); returned oldest → newest. */
export async function listMessages(
  conversationId: string,
  limit: number,
  before?: string,
): Promise<{ messages: ChatMessageRow[]; hasMore: boolean }> {
  let query = db()
    .from('messages')
    .select('id, sender, content, status, created_at, human_agents(name)')
    .eq('conversation_id', conversationId)
    .order('created_at', { ascending: false })
    .order('id', { ascending: false })
    .limit(limit + 1)
  if (before) query = query.lt('created_at', before)
  const rows = check(await query, 'list messages') as unknown as ChatMessageRow[]
  const hasMore = rows.length > limit
  return { messages: rows.slice(0, limit).reverse(), hasMore }
}

/** Time of the prospect's last message in this conversation (for WhatsApp's 24-hour window). */
export async function lastUserMessageAt(conversationId: string): Promise<string | null> {
  const row = check(
    await db()
      .from('messages')
      .select('created_at')
      .eq('conversation_id', conversationId)
      .eq('sender', 'user')
      .order('created_at', { ascending: false })
      .limit(1)
      .maybeSingle(),
    'last user message',
  ) as { created_at: string } | null
  return row?.created_at ?? null
}

/** A Salesforce user as a human agent, matched by email (created on first use). */
export async function getOrCreateHumanAgent(name: string, email: string | null): Promise<HumanAgent> {
  if (email) {
    const found = check(
      await db().from('human_agents').select('id, name, email, is_active').eq('email', email).maybeSingle(),
      'find human agent',
    ) as (HumanAgent & { is_active: boolean }) | null
    if (found) {
      if (!found.is_active || found.name !== name) {
        await db().from('human_agents').update({ is_active: true, name }).eq('id', found.id)
      }
      return { id: found.id, name, email }
    }
  } else {
    const found = check(
      await db().from('human_agents').select('id, name, email').eq('name', name).is('email', null).limit(1).maybeSingle(),
      'find human agent by name',
    ) as HumanAgent | null
    if (found) return found
  }
  return check(
    await db().from('human_agents').insert({ name, email }).select('id, name, email').single(),
    'create human agent',
  ) as HumanAgent
}

export function getTeamAgent(): Promise<HumanAgent> {
  return getOrCreateHumanAgent(TEAM_AGENT_NAME, null)
}

/** Atomic mode switches (SQL functions in the chat schema). Errors carry the Postgres code (55P03 = held by another human). */
export async function takeoverConversation(conversationId: string, humanAgentId: string, reason: string | null): Promise<void> {
  check(
    await db().rpc('takeover_conversation', {
      p_conversation_id: conversationId,
      p_human_agent_id: humanAgentId,
      p_reason: reason,
    }),
    'takeover conversation',
  )
}

export async function releaseConversation(conversationId: string, humanAgentId: string, note: string | null): Promise<void> {
  check(
    await db().rpc('release_conversation', {
      p_conversation_id: conversationId,
      p_human_agent_id: humanAgentId,
      p_note: note,
    }),
    'release conversation',
  )
}

/** Saves an agent reply before sending it (status queued). */
export async function insertAgentMessage(conversationId: string, humanAgentId: string, content: string): Promise<string> {
  const row = check(
    await db()
      .from('messages')
      .insert({
        conversation_id: conversationId,
        sender: 'human_agent',
        human_agent_id: humanAgentId,
        content,
        status: 'queued',
        metadata: { source: 'salesforce' },
      })
      .select('id')
      .single(),
    'insert agent message',
  ) as { id: string }
  return row.id
}

/** Marks the prospect's unread messages as read. Returns how many changed. */
export async function markUserMessagesRead(conversationId: string): Promise<number> {
  const rows = check(
    await db()
      .from('messages')
      .update({ status: 'read' })
      .eq('conversation_id', conversationId)
      .eq('sender', 'user')
      .eq('status', 'received')
      .select('id'),
    'mark messages read',
  ) as { id: string }[]
  return rows.length
}
