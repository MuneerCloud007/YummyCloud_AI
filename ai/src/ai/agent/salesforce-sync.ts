// Keeps the Salesforce Lead in step with the bot (Node → Salesforce, part 1 of
// .claude/salesforce-integration.md). Best-effort: errors are logged, never break the chat.
//
//  The Lead is identified by its WhatsApp number (unique in Salesforce). When to sync (chat.ts):
//  - 'create'  on the first message: phone only → Salesforce creates the Franchise Lead right away.
//  - 'full'    once, when all 5 answers are saved: name + the 5 answers as LABELS + product + AI summary.
//              Salesforce fills only EMPTY fields (a real name is never overwritten) and creates the
//              follow-up Task.
//  - 'partial' on handover (notifyHandover): name + the answers so far, so the agent sees them.
//  Location is sent only when city, state AND locality are known (Salesforce never overwrites).
import { generateText } from 'ai'
import { isSalesforceConfigured, sendInboundEvent, type InboundEvent, type InboundResult } from '../../util/salesforce/client'
import { model, modelProviderOptions } from '../model'
import { labelFor } from './questions'
import { getContact, getLead, getRecentMessages, setSalesforceLeadId, type Lead } from './store'

export type SyncMode = 'create' | 'partial' | 'full'

type Answers = NonNullable<Extract<InboundEvent, { event: 'lead_update' }>['answers']>

/** Salesforce question fields (q1–q5) ↔ the bot's active questions. */
export function salesforceAnswers(lead: Lead): Answers {
  const answers: Answers = {}
  const parts = [lead.location_locality, lead.location_city, lead.location_state]
  if (parts.every((p) => typeof p === 'string' && p.trim())) answers.q1 = parts.map((p) => p!.trim()).join(', ')
  const choice = (key: 'budget' | 'franchise_type' | 'property_status' | 'timeline') =>
    labelFor(key, lead[key] as string | null) ?? undefined
  const q2 = choice('budget')
  const q3 = choice('franchise_type')
  const q4 = choice('property_status')
  const q5 = choice('timeline')
  if (q2) answers.q2 = q2
  if (q3) answers.q3 = q3
  if (q4) answers.q4 = q4
  if (q5) answers.q5 = q5
  return answers
}

/** True when all 5 Salesforce answers (q1–q5) can be sent. */
export function answersComplete(lead: Lead): boolean {
  return Object.keys(salesforceAnswers(lead)).length === 5
}

const SUMMARY_INSTRUCTIONS = `You write a short internal summary of a WhatsApp chat between Amun (Yummy Cloud's franchise
assistant) and a franchise prospect, for the sales team in Salesforce.
Plain text, no markdown, at most 8 short lines. Cover: who the prospect is, location, budget, franchise type,
property, timeline, their questions or concerns, and how interested they seem. Add one line "Next step:" with
what the team should do. Only use facts from the chat; never invent amounts or promises.`

/** AI summary of the conversation for Lead.AI_Lead_Summary__c. Null if it fails. */
export async function summarizeConversation(conversationId: string): Promise<string | null> {
  try {
    const history = await getRecentMessages(conversationId, 100)
    const transcript = history
      .map((m) => `${m.sender === 'user' ? 'Prospect' : m.sender === 'ai' ? 'Amun' : m.sender === 'human_agent' ? 'Agent' : 'System'}: ${m.content}`)
      .join('\n')
    if (!transcript) return null
    const { text } = await generateText({
      model,
      providerOptions: modelProviderOptions,
      instructions: SUMMARY_INSTRUCTIONS,
      prompt: `Chat:\n${transcript}`,
    })
    return text.trim() || null
  } catch (err) {
    console.error('[salesforce] summary failed:', (err as Error).message)
    return null
  }
}

/** Sends lead_update and stores the Salesforce Lead id. Returns null when skipped or failed. */
export async function syncLeadToSalesforce(
  leadId: string,
  contactId: string,
  mode: SyncMode = 'partial',
  conversationId?: string,
): Promise<InboundResult | null> {
  if (!isSalesforceConfigured()) return null
  try {
    const [lead, contact] = await Promise.all([getLead(leadId), getContact(contactId)])
    const payload: InboundEvent = { event: 'lead_update', phone: contact.phone_number }
    if (mode !== 'create') {
      const answers = salesforceAnswers(lead)
      payload.answers = answers
      if (contact.name) payload.name = contact.name
      if (answers.q3) payload.product = answers.q3
    }
    if (mode === 'full' && conversationId) {
      const summary = await summarizeConversation(conversationId)
      if (summary) payload.summary = summary
    }
    const result = await sendInboundEvent(payload)
    if (result.leadId && result.leadId !== lead.salesforce_lead_id) await setSalesforceLeadId(lead.id, result.leadId)
    console.log(
      `[salesforce] lead_update (${mode}) ${contact.phone_number}: ${result.created ? 'created' : 'updated'} ${result.leadId}` +
        (result.updatedFields?.length ? ` (${result.updatedFields.join(', ')})` : '') +
        (result.taskId ? ` — follow-up Task ${result.taskId}` : ''),
    )
    return result
  } catch (err) {
    console.error('[salesforce] lead_update failed:', (err as Error).message)
    return null
  }
}

/** Sends handover (after making sure the Lead exists in Salesforce). */
export async function notifyHandover(leadId: string, contactId: string): Promise<boolean> {
  if (!isSalesforceConfigured()) return false
  try {
    await syncLeadToSalesforce(leadId, contactId, 'partial')
    const contact = await getContact(contactId)
    await sendInboundEvent({ event: 'handover', phone: contact.phone_number })
    console.log(`[salesforce] handover ${contact.phone_number}`)
    return true
  } catch (err) {
    console.error('[salesforce] handover failed:', (err as Error).message)
    return false
  }
}
