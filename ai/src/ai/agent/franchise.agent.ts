// The Yummy Cloud franchise qualification agent.
//
// Static:   model (gpt-5-mini on Foundry), persona + system prompt + franchise facts, tools.
// Per call: the prospect's ids (for tools), the state machine's stage + next question, and mem0 memories,
//           injected by prepareCall so every turn starts from the current database state.
import { isStepCount, ToolLoopAgent } from 'ai'
import { z } from 'zod'
import { model, modelProviderOptions } from '../model'
import { AGENT_INSTRUCTIONS } from './prompts'
import { franchiseTools } from './tools'

// Safety cap on tool-call rounds per reply (a normal turn uses 1–3 steps).
const MAX_STEPS = 6

// Required by the constructor, but always replaced per call in prepareCall
// (callOptionsSchema makes `options` mandatory). The nil UUID matches no lead.
const NO_LEAD = { leadId: '00000000-0000-0000-0000-000000000000', contactId: '00000000-0000-0000-0000-000000000000' }

export const franchiseAgent = new ToolLoopAgent({
  model,
  providerOptions: modelProviderOptions,
  instructions: AGENT_INSTRUCTIONS,
  tools: franchiseTools,
  stopWhen: isStepCount(MAX_STEPS),
  toolsContext: {
    getProgress: NO_LEAD,
    saveAnswers: NO_LEAD,
    skipQuestion: NO_LEAD,
    completeQualification: NO_LEAD,
    requestHumanAgent: NO_LEAD,
  },
  callOptionsSchema: z.object({
    leadId: z.string().uuid(),
    contactId: z.string().uuid(),
    /** Rendered state machine output (state-machine.renderStateForPrompt). */
    progress: z.string(),
    /** Rendered mem0 context (memory.getMemoryContext) — may be empty. */
    memoryContext: z.string(),
  }),
  prepareCall: ({ options, ...settings }) => {
    const ids = { leadId: options.leadId, contactId: options.contactId }
    return {
      ...settings,
      instructions: [AGENT_INSTRUCTIONS, options.progress, options.memoryContext].filter(Boolean).join('\n\n'),
      toolsContext: {
        getProgress: ids,
        saveAnswers: ids,
        skipQuestion: ids,
        completeQualification: ids,
        requestHumanAgent: ids,
      },
    }
  },
})
