// Tools the franchise agent can call.
// Each tool receives { leadId, contactId } through tool context (set per call in
// franchise.agent.ts → prepareCall). The model never sees or chooses these ids,
// so it can only ever read/write the current prospect's lead.
import { tool } from 'ai'
import { z } from 'zod'
import { ACTIVE_QUESTION_KEYS, isActiveQuestion, optionCodes, type ActiveChoiceKey } from './questions'
import { canComplete, getChatState, stateForTool } from './state-machine'
import {
  addDeclinedQuestion,
  countAsked,
  getContact,
  getLead,
  markLeadQualified,
  setContactName,
  updateLeadAnswers,
  type LeadAnswers,
} from './store'
import { notifyHandover } from './salesforce-sync'
import { findOpenConversationByContact, getTeamAgent, takeoverConversation } from '../../models/salesforce-chat.model'

const leadContext = z.object({
  leadId: z.string().uuid(),
  contactId: z.string().uuid(),
})

/** Live state from the state machine (stage + the next question to ask). */
async function currentState(leadId: string, contactId: string) {
  const [lead, contact, nameAsks] = await Promise.all([
    getLead(leadId),
    getContact(contactId),
    countAsked(contactId, 'name'),
  ])
  return getChatState({ lead, contactName: contact.name, optedOut: contact.opted_out, nameAsks })
}

/** "muneer khan" → "Muneer Khan" (names are saved neatly, whatever the prospect typed). */
function toTitleCase(text: string): string {
  return text
    .trim()
    .replace(/\s+/g, ' ')
    .toLowerCase()
    .replace(/(^|[\s-])(\p{L})/gu, (_m, sep: string, ch: string) => sep + ch.toUpperCase())
}

// Answer fields for every choice question; only the ACTIVE ones (questions.ts) are given to the model.
const ALL_CHOICE_FIELDS = {
  budget: z.enum(optionCodes('budget')).optional(),
  franchise_type: z.enum(optionCodes('franchise_type')).optional(),
  property_status: z.enum(optionCodes('property_status')).optional(),
  space_size: z.enum(optionCodes('space_size')).optional(),
  experience: z.enum(optionCodes('experience')).optional(),
  operating_model: z.enum(optionCodes('operating_model')).optional(),
  timeline: z.enum(optionCodes('timeline')).optional(),
  expansion: z.enum(optionCodes('expansion')).optional(),
  next_step: z.enum(optionCodes('next_step')).optional(),
}
const ACTIVE_CHOICE_FIELDS = Object.fromEntries(
  Object.entries(ALL_CHOICE_FIELDS).filter(([key]) => isActiveQuestion(key)),
) as Pick<typeof ALL_CHOICE_FIELDS, ActiveChoiceKey>

export const getProgress = tool({
  description:
    'Get the live state for this prospect: stage, the next question to ask, answered and declined questions.',
  inputSchema: z.object({}),
  contextSchema: leadContext,
  execute: async (_input, { context }) => stateForTool(await currentState(context.leadId, context.contactId)),
})

export const saveAnswers = tool({
  description:
    "Save one or more answers the prospect has clearly given (several at once is fine). Use the option CODES from the question list, mapping the prospect's words to the closest option (e.g. \"around 10 lakh\" → budget 5_15_lakh). Only include fields the prospect actually answered. Also save the prospect's name when they tell you. The result says which question to ask next.",
  inputSchema: z.object({
    name: z.string().min(1).max(100).optional().describe("Prospect's name"),
    location_city: z.string().min(1).max(100).optional().describe('City, e.g. "Pune"'),
    location_state: z
      .string()
      .min(1)
      .max(100)
      .optional()
      .describe('Indian state, e.g. "Maharashtra". Fill it in yourself when the city clearly belongs to one state.'),
    location_locality: z
      .string()
      .min(1)
      .max(150)
      .optional()
      .describe('Preferred area/locality within the city, e.g. "Baner". Only what the prospect said — never guess.'),
    ...ACTIVE_CHOICE_FIELDS,
  }),
  contextSchema: leadContext,
  execute: async ({ name, ...answers }, { context }) => {
    const toSave = Object.fromEntries(
      Object.entries(answers).filter(([, v]) => v !== undefined),
    ) as LeadAnswers
    if (name) await setContactName(context.contactId, toTitleCase(name))
    if (Object.keys(toSave).length) await updateLeadAnswers(context.leadId, toSave)
    return { saved: [...(name ? ['name'] : []), ...Object.keys(toSave)], state: stateForTool(await currentState(context.leadId, context.contactId)) }
  },
})

export const skipQuestion = tool({
  description:
    'Record that the prospect does not want to answer a question (or does not want to share their name: "name"), so it is never asked again.',
  inputSchema: z.object({
    question: z.enum([...ACTIVE_QUESTION_KEYS, 'name']),
  }),
  contextSchema: leadContext,
  execute: async ({ question }, { context }) => {
    await addDeclinedQuestion(context.leadId, question)
    return { skipped: question, state: stateForTool(await currentState(context.leadId, context.contactId)) }
  },
})

export const completeQualification = tool({
  description:
    'Mark the lead as qualified and ready for the franchise team. Call ONCE, only in the confirming stage, after the prospect has confirmed your summary.',
  inputSchema: z.object({}),
  contextSchema: leadContext,
  execute: async (_input, { context }) => {
    const state = await currentState(context.leadId, context.contactId)
    if (state.stage === 'completed') return { status: 'already_qualified' }
    if (!canComplete(state))
      return { status: 'not_allowed', reason: 'Qualification is not finished yet.', state: stateForTool(state) }
    await markLeadQualified(context.leadId)
    return { status: 'qualified', message: 'The franchise team will contact the prospect.' }
  },
})

export const requestHumanAgent = tool({
  description:
    'Hand this chat to the franchise team: a team member will reply in this WhatsApp chat and you stop replying. Use it when the prospect asks for a human, or in the other escalation cases. Call ONCE, then tell the prospect a team member will reply here shortly.',
  inputSchema: z.object({
    reason: z.string().min(1).max(300).describe('Short reason for the team, e.g. "Prospect asked to talk to a person"'),
  }),
  contextSchema: leadContext,
  execute: async ({ reason }, { context }) => {
    const conversation = await findOpenConversationByContact(context.contactId)
    if (!conversation) return { status: 'no_conversation' }
    if (conversation.mode === 'human') return { status: 'already_with_team' }
    const team = await getTeamAgent()
    await takeoverConversation(conversation.id, team.id, `Requested by Amun: ${reason}`)
    const salesforceNotified = await notifyHandover(context.leadId, context.contactId)
    return { status: 'handed_over', salesforceNotified }
  },
})

export const franchiseTools = { getProgress, saveAnswers, skipQuestion, completeQualification, requestHumanAgent }
