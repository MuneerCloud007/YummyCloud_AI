// Builds the agent's full instructions: persona → system rules → franchise facts.
import { FRANCHISE_FACTS } from '../knowledge/franchise-facts'
import { PERSONA_PROMPT } from './persona'
import { SYSTEM_PROMPT } from './system'

export const AGENT_INSTRUCTIONS = [PERSONA_PROMPT, SYSTEM_PROMPT, FRANCHISE_FACTS].join('\n\n')
