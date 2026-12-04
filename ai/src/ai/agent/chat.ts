// Chat runner: handles ONE incoming prospect message end to end.
// Channel-independent — the /chat test endpoint and (later) the WhatsApp webhook both call this.
//
//  1. contact (by phone) → open conversation → lead
//  2. save the user message (deduped by WhatsApp message id)
//  3. conversation in HUMAN mode → stop: the AI stays silent
//  4. build the transcript (user / ai / human agent / system) + state machine (stage, next question) + mem0 memories
//  5. run the agent (it saves answers through its tools)
//  6. save the AI reply, then send the exchange to mem0
//  7. sync the Lead to Salesforce in the background (salesforce-sync.ts)
import { waitUntil } from '@vercel/functions'
import { APICallError, type ModelMessage } from 'ai'
import { getMemoryContext, rememberTurn } from '../memory'
import { franchiseAgent } from './franchise.agent'
import { answersComplete, syncLeadToSalesforce } from './salesforce-sync'
import { getChatState, renderStateForPrompt } from './state-machine'
import {
  countAsked,
  getAgentNumberByPhone,
  getContact,
  getLead,
  getOrCreateLead,
  getOrOpenConversation,
  getRecentMessages,
  insertMessage,
  upsertContact,
  type StoredMessage,
} from './store'

/** How many recent messages the agent sees (older context comes from progress + mem0). */
const HISTORY_LIMIT = 40

export interface IncomingMessage {
  /** Prospect's phone number, E.164 (e.g. +919876543210). */
  from: string
  /** Our business number the message was sent to, E.164. */
  to: string
  text: string
  /** WhatsApp message id, used to ignore webhook retries. */
  whatsappMessageId?: string
}

export type ChatResult =
  | { status: 'replied'; reply: string; conversationId: string; leadStatus: string; replyMessageId: string }
  | { status: 'human_mode'; conversationId: string } // a human agent is handling this chat
  | { status: 'duplicate' } // already processed this WhatsApp message

// Sent when Azure's content filter blocks the request, or the model fails.
const FALLBACK_FILTERED =
  "Sorry, I can't help with that. I'm here for Yummy Cloud franchise enquiries — what would you like to know about the franchise?"
const FALLBACK_ERROR =
  'Sorry, I am having a technical issue right now. Please try again in a few minutes, or call our franchise team on +91 97796 66889.'

export async function handleIncomingMessage(msg: IncomingMessage): Promise<ChatResult> {
  const text = msg.text.trim()
  if (!text) throw new Error('Empty message')

  // 1. Who is talking, on which number, in which conversation
  const agentNumber = await getAgentNumberByPhone(msg.to)
  if (!agentNumber) throw new Error(`Unknown business number ${msg.to} — add it to agent_numbers`)
  const contact = await upsertContact(msg.from)
  const conversation = await getOrOpenConversation(contact.id, agentNumber.id)
  const lead = await getOrCreateLead(contact.id)

  // 2. Save the incoming message (null = WhatsApp retry we already handled)
  const saved = await insertMessage({
    conversationId: conversation.id,
    sender: 'user',
    content: text,
    whatsappMessageId: msg.whatsappMessageId,
  })
  if (!saved) return { status: 'duplicate' }

  // 3. A human is handling this chat: the AI stays silent
  if (conversation.mode === 'human') return { status: 'human_mode', conversationId: conversation.id }

  // 4. Context for the agent
  const [history, memoryContext, nameAsks] = await Promise.all([
    getRecentMessages(conversation.id, HISTORY_LIMIT),
    getMemoryContext(contact.phone_number, text),
    countAsked(contact.id, 'name'),
  ])
  // 4b. Salesforce: create the Lead right away on the first message (phone only), in the background
  if (!lead.salesforce_lead_id) waitUntil(syncLeadToSalesforce(lead.id, contact.id, 'create'))

  // State machine: stage + the exact next question (derived from the database every turn)
  const state = getChatState({
    lead,
    contactName: contact.name,
    optedOut: contact.opted_out,
    isFirstTurn: !history.some((m) => m.sender === 'ai'),
    nameAsks,
  })
  const progress = renderStateForPrompt(state)

  // 5. Run the agent
  let reply: string
  let metadata: Record<string, unknown> = {}
  try {
    const result = await franchiseAgent.generate({
      messages: toModelMessages(history),
      options: { leadId: lead.id, contactId: contact.id, progress, memoryContext },
    })
    reply = result.text.trim() || FALLBACK_ERROR
    metadata = {
      tools: result.steps.flatMap((s) => s.toolCalls.map((t) => t.toolName)),
      usage: result.totalUsage,
    }
  } catch (err) {
    if (isContentFilterError(err)) {
      reply = FALLBACK_FILTERED
      metadata = { fallback: 'content_filter' }
    } else {
      console.error('[chat] agent failed:', err)
      reply = FALLBACK_ERROR
      metadata = { fallback: 'error', error: String((err as Error)?.message ?? err).slice(0, 500) }
    }
  }

  // 6. Which step did this reply ask? Re-derive the state after the agent's saves:
  //    its current question is the one the model was told to ask last. Stored in
  //    metadata.asked, so the state machine can count tries (name: max 2).
  if (!metadata.fallback) {
    const [leadAfter, contactAfter] = await Promise.all([getLead(lead.id), getContact(contact.id)])
    const after = getChatState({ lead: leadAfter, contactName: contactAfter.name, optedOut: contactAfter.opted_out, nameAsks })
    metadata.stage = after.stage
    if (after.currentQuestion) metadata.asked = after.currentQuestion.key
  }

  // 7. Save the reply, then update long-term memory
  const savedReply = await insertMessage({ conversationId: conversation.id, sender: 'ai', content: reply, metadata })
  if (!metadata.fallback) await rememberTurn(contact.phone_number, text, reply, { conversationId: conversation.id })

  // 8. Salesforce, after the reply (never blocks it): one full update — name, the 5 answers, product and
  //    the AI summary — on the turn the last answer was saved. Salesforce fills only empty fields and
  //    creates the follow-up Task. (The Lead itself was created on the first message, step 4b.)
  const latestLead = await getLead(lead.id)
  if (!answersComplete(lead) && answersComplete(latestLead)) {
    waitUntil(syncLeadToSalesforce(lead.id, contact.id, 'full', conversation.id))
  }

  return {
    status: 'replied',
    reply,
    conversationId: conversation.id,
    leadStatus: latestLead.status,
    replyMessageId: savedReply!.id, // AI replies have no WhatsApp id yet, so never a duplicate
  }
}

/**
 * Stored transcript → model messages.
 *   user → user | ai → assistant | human_agent → assistant "[Human agent <name>] …" | system → user "[System] …"
 * The system prompt explains these labels (section "When a human team member has chatted").
 */
export function toModelMessages(rows: StoredMessage[]): ModelMessage[] {
  return rows.map((m): ModelMessage => {
    switch (m.sender) {
      case 'user':
        return { role: 'user', content: m.content }
      case 'ai':
        return { role: 'assistant', content: m.content }
      case 'human_agent':
        return { role: 'assistant', content: `[Human agent ${m.human_agents?.name ?? 'team member'}] ${m.content}` }
      case 'system':
        return { role: 'user', content: `[System] ${m.content}` }
    }
  })
}

/** Azure Foundry rejects some prompts (e.g. jailbreak attempts) with a content-filter error. */
function isContentFilterError(err: unknown): boolean {
  const text = [
    (err as Error)?.message,
    APICallError.isInstance(err) ? err.responseBody : undefined,
    (err as { cause?: Error })?.cause?.message,
  ]
    .filter(Boolean)
    .join(' ')
  return /content management policy|content_filter|ResponsibleAIPolicyViolation/i.test(text)
}
