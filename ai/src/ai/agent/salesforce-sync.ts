// Keeps the Salesforce Lead in step with the bot (Node → Salesforce, part 1 of
// .claude/salesforce-integration.md). Best-effort: errors are logged, never break the chat.
//
//  - syncLeadToSalesforce: name + the 5 answers as LABELS. Salesforce fills only EMPTY fields and
//    creates the follow-up Task once all 5 are filled. Location is sent only when city, state AND
//    locality are known (a partial location would be locked in, because Salesforce never overwrites).
//  - notifyHandover: tells Salesforce a human is needed (Chat Mode = Agent, owner notified).
import { isSalesforceConfigured, sendInboundEvent, type InboundEvent, type InboundResult } from '../../util/salesforce/client'
import { labelFor } from './questions'
import { getContact, getLead, setSalesforceLeadId, type Lead } from './store'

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

/** Sends lead_update and stores the Salesforce Lead id. Returns null when skipped or failed. */
export async function syncLeadToSalesforce(leadId: string, contactId: string): Promise<InboundResult | null> {
  if (!isSalesforceConfigured()) return null
  try {
    const [lead, contact] = await Promise.all([getLead(leadId), getContact(contactId)])
    const answers = salesforceAnswers(lead)
    const payload: InboundEvent = { event: 'lead_update', phone: contact.phone_number, answers }
    if (contact.name) payload.name = contact.name
    if (answers.q3) payload.product = answers.q3
    const result = await sendInboundEvent(payload)
    if (result.leadId && result.leadId !== lead.salesforce_lead_id) await setSalesforceLeadId(lead.id, result.leadId)
    console.log(
      `[salesforce] lead_update ${contact.phone_number}: ${result.created ? 'created' : 'updated'} ${result.leadId}` +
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
    await syncLeadToSalesforce(leadId, contactId)
    const contact = await getContact(contactId)
    await sendInboundEvent({ event: 'handover', phone: contact.phone_number })
    console.log(`[salesforce] handover ${contact.phone_number}`)
    return true
  } catch (err) {
    console.error('[salesforce] handover failed:', (err as Error).message)
    return false
  }
}
