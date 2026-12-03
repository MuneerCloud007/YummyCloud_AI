// Qualification STATE MACHINE — decides, in code, what Amun must do next.
//
// The model does not choose the order of questions: every turn (and every tool result)
// it gets the current stage and the exact next question from here.
//
//   greeting ──► qualifying: NAME → the active questions (questions.ts ACTIVE_QUESTION_KEYS: location, budget,
//                franchise type, property, timeline — strictly top to bottom) ──► confirming ──► completed
//                     ▲  answered / declined steps are skipped                               │
//                     └────────────────── correction during confirming ◄────────────────────┘
//
// Name step: asked FIRST (in the greeting), at most MAX_NAME_ASKS (2) times. If the prospect
// still has not given it, or refuses (skipQuestion 'name'), it is never asked again. A name
// shared at ANY time is saved and closes the step.
//   closed: lead is not_interested / disqualified, or the contact opted out (no more questions).
//
// State is derived from the database (lead + contact) on every call, so it never drifts:
//   - current question = first step (in STEP_ORDER) that is neither answered nor declined
//   - how often the name was asked is counted from the AI messages' metadata.asked (chat.ts)
//   - answers given early (out of order) are saved, but the machine still asks the first open one
import { ACTIVE_QUESTION_KEYS, CHOICE_QUESTIONS, LOCATION_QUESTION, labelFor, type QuestionKey } from './questions'
import type { Lead } from './store'

export type Stage = 'greeting' | 'qualifying' | 'confirming' | 'completed' | 'closed'

/** A step of the flow: one of the active questions, or the prospect's name. */
export type StepKey = QuestionKey | 'name'

/** How many times Amun may ask for the name before giving up. */
export const MAX_NAME_ASKS = 2

export interface QuestionRef {
  key: StepKey
  number: number
  question: string
  /** How a person would ask it on WhatsApp (example wording). */
  ask: string
  /** Option labels the prospect may see (empty for the free-text location question). */
  options: string[]
}

export interface ChatState {
  stage: Stage
  /** The ONE question to ask in this reply (greeting / qualifying only). */
  currentQuestion: QuestionRef | null
  /** Open questions after the current one, in order (for information only — never ask ahead). */
  remaining: StepKey[]
  answered: Partial<Record<QuestionKey, string>>
  declined: StepKey[]
  name: string | null
  leadStatus: Lead['status']
  /** Lines for the confirmation summary, plain labels (no codes). */
  summary: string[]
  /** Location parts saved so far while the location is still incomplete (else null). */
  partialLocation: string | null
  /** Location parts still missing: city / state / locality. */
  missingLocation: LocationPart[]
}

export interface StateInput {
  lead: Lead
  contactName: string | null
  optedOut?: boolean
  /** True when Amun has not replied in this conversation yet. */
  isFirstTurn?: boolean
  /** How many times Amun has already asked for the name (store.countAsked). */
  nameAsks?: number
}

type QuestionStep = QuestionRef & { key: QuestionKey }

/** The active questions, in the order they are asked (see ACTIVE_QUESTION_KEYS). */
export const QUESTION_ORDER: QuestionStep[] = [
  {
    key: LOCATION_QUESTION.key,
    number: LOCATION_QUESTION.number,
    question: LOCATION_QUESTION.question,
    ask: LOCATION_QUESTION.ask,
    options: [],
  },
  ...CHOICE_QUESTIONS.map((q) => ({
    key: q.key as QuestionKey,
    number: q.number,
    question: q.question,
    ask: q.ask as string,
    options: q.options.map((o) => o.label),
  })),
]
  .filter((q) => (ACTIVE_QUESTION_KEYS as readonly string[]).includes(q.key))
  .sort((a, b) => ACTIVE_QUESTION_KEYS.indexOf(a.key as never) - ACTIVE_QUESTION_KEYS.indexOf(b.key as never))

const NAME_STEP: QuestionRef = {
  key: 'name',
  number: 0,
  question: 'May I know your name?',
  ask: 'May I know your name?',
  options: [],
}

/** Name step on its 2nd (last) try. */
const NAME_STEP_LAST_TRY: QuestionRef = {
  ...NAME_STEP,
  question:
    'Ask for their name ONE last time, gently, with a reason (e.g. "so our team knows how to address you"). Make it clearly optional. If they ignore it or refuse, never ask again.',
}

/** The full flow: the name first, then the active questions. */
const STEP_ORDER: QuestionRef[] = [NAME_STEP, ...QUESTION_ORDER]

const SUMMARY_LABELS: Record<QuestionKey, string> = {
  location: 'Location',
  budget: 'Budget',
  franchise_type: 'Franchise type',
  property_status: 'Property',
  space_size: 'Space',
  experience: 'Experience',
  operating_model: 'Operating model',
  timeline: 'Timeline',
  expansion: 'Expansion',
  next_step: 'Next step',
}

type LocationPart = 'city' | 'state' | 'locality'

/** Which parts of the location are still missing (all three are required). */
export function missingLocationParts(lead: Lead): LocationPart[] {
  const missing: LocationPart[] = []
  if (!lead.location_city) missing.push('city')
  if (!lead.location_state) missing.push('state')
  if (!lead.location_locality) missing.push('locality')
  return missing
}

function locationText(lead: Lead): string {
  return [lead.location_locality, lead.location_city, lead.location_state].filter(Boolean).join(', ')
}

/** Answer of one question as plain text, or null if not (completely) answered. */
function answerOf(lead: Lead, key: QuestionKey): string | null {
  if (key === 'location') return missingLocationParts(lead).length ? null : locationText(lead)
  return labelFor(key, lead[key] as string | null)
}

/** The location question, narrowed to what is still missing. */
function locationQuestion(lead: Lead, base: QuestionRef): QuestionRef {
  const missing = missingLocationParts(lead)
  const city = lead.location_city
  let question = base.question
  if (city && missing.length === 1 && missing[0] === 'locality')
    question = `Which area or locality in ${city} are you planning to open in? (city and state are already known: ${locationText(lead)}. If they say "anywhere"/"not decided", ask once which areas they are considering before saving "Not decided yet".)`
  else if (city && missing.length === 1 && missing[0] === 'state')
    question = `Which state is ${city} in? (only ask if you cannot tell from the city — otherwise save the state yourself)`
  else if (city)
    question = `We know the city (${city}). Still needed: ${missing.join(' and ')}. If the state is obvious from the city, save it yourself; ask for the area/locality.`
  else if (lead.location_locality || lead.location_state)
    question = `Which city are you planning to open in? (known so far: ${locationText(lead)})`
  return { ...base, question }
}

/** Derive the current state from the database rows. Pure function. */
export function getChatState({
  lead,
  contactName,
  optedOut = false,
  isFirstTurn = false,
  nameAsks = 0,
}: StateInput): ChatState {
  const declined = (lead.declined_questions ?? []) as StepKey[]
  const answered: ChatState['answered'] = {}
  const open: QuestionRef[] = []

  for (const q of STEP_ORDER) {
    if (q.key === 'name') {
      // Name: open until given, refused, or asked MAX_NAME_ASKS times
      if (!contactName && !declined.includes('name') && nameAsks < MAX_NAME_ASKS)
        open.push(nameAsks >= MAX_NAME_ASKS - 1 ? NAME_STEP_LAST_TRY : NAME_STEP)
      continue
    }
    const a = answerOf(lead, q.key)
    if (a) answered[q.key] = a
    else if (!declined.includes(q.key)) open.push(q.key === 'location' ? locationQuestion(lead, q) : q)
  }
  // Partial location: show what we have, so the model never asks for it again
  const partialLocation = !answered.location && locationText(lead) ? locationText(lead) : null

  const summary = QUESTION_ORDER.filter((q) => answered[q.key]).map((q) => `${SUMMARY_LABELS[q.key]}: ${answered[q.key]}`)
  if (contactName) summary.unshift(`Name: ${contactName}`)

  const base = {
    answered,
    declined,
    name: contactName,
    leadStatus: lead.status,
    summary,
    partialLocation,
    missingLocation: missingLocationParts(lead),
  }

  let stage: Stage
  if (optedOut || lead.status === 'not_interested' || lead.status === 'disqualified') stage = 'closed'
  else if (lead.status === 'qualified') stage = 'completed'
  else if (open.length) stage = isFirstTurn ? 'greeting' : 'qualifying'
  else stage = 'confirming'

  const asking = stage === 'greeting' || stage === 'qualifying'
  return {
    ...base,
    stage,
    currentQuestion: asking ? open[0]! : null,
    remaining: asking ? open.slice(1).map((q) => q.key) : [],
  }
}

/** True when completeQualification is allowed (all steps done or closed, not yet qualified). */
export function canComplete(state: ChatState): boolean {
  return state.stage === 'confirming'
}

/** True while the name step is still open (current or later in this flow). */
function nameStepOpen(s: ChatState): boolean {
  return s.currentQuestion?.key === 'name' || s.remaining.includes('name')
}

function nameLine(s: ChatState): string {
  if (s.name) return s.name
  if (nameStepOpen(s)) return 'not known yet'
  return 'not given — NEVER ask for it again; just continue without it'
}

/** What the model must do in this reply — rendered into the instructions every turn. */
export function renderStateForPrompt(s: ChatState): string {
  const answered = Object.entries(s.answered)
  const lines = [
    '# Current state (live from the database — follow it exactly)',
    `- Prospect name: ${nameLine(s)}`,
    `- Answered: ${answered.length ? answered.map(([k, v]) => `${k} = ${v}`).join('; ') : 'nothing yet'}`,
    ...(s.partialLocation
      ? [`- Location so far (INCOMPLETE): ${s.partialLocation} — still missing: ${s.missingLocation.join(', ')}`]
      : []),
    `- Declined (never ask again): ${s.declined.length ? s.declined.join(', ') : 'none'}`,
    `- Stage: ${s.stage.toUpperCase()}`,
    '',
    '## Your task for this reply',
  ]

  const q = s.currentQuestion
  const ask = q
    ? `Ask about THIS topic: ${q.question}\n` +
      `  Ask it the way a person would on WhatsApp, e.g. "${q.ask}" — vary the wording to fit the chat, connect it to what they just said, and never copy the formal text above.` +
      (q.options.length
        ? `\n  Options (for saving — map their words to one): ${q.options.join(' | ')}\n  Do NOT show these options by default. Only if the prospect is unsure, asks for options, or their answer matches none: show them as a numbered list, one per line, plus "You can just reply with the number."`
        : '')
    : ''

  switch (s.stage) {
    case 'greeting':
      // The greeting only ever asks for the name — never the location or another franchise question.
      lines.push(
        '- This is your first reply. Introduce yourself as Amun (see "First message") and answer anything they asked.',
        '- Save anything they already shared (name, answers) with saveAnswers.',
        '- The first reply NEVER asks for the location or any other qualification question — even if a tool result says nextQuestionToAsk is the location.',
        q?.key === 'name'
          ? `- If their message does NOT contain their name: ${ask}\n- If it DOES contain their name: save it, greet them by name, and end with ONE open, friendly question about their franchise interest (e.g. "Are you looking to start a Yummy Cloud franchise, or would you like to know more first?").`
          : '- They already gave their name: greet them by name and end with ONE open, friendly question about their franchise interest (e.g. "Are you looking to start a Yummy Cloud franchise, or would you like to know more first?").',
      )
      break
    case 'qualifying':
      lines.push(
        '- First save any answers in the prospect\'s latest message (saveAnswers), and answer any question they asked, briefly.',
        `- Then ${ask}`,
        '- This is the ONLY question you may ask in this reply. Do not ask any later question, even if it seems more natural.',
        '- Sound human: react to their answer in one short, specific line (vary it — not "Great!" every time, and not their name every time), then ask. Do not say "noted" or repeat their answer back.',
        '- If the latest message already answers this question, save it and the next question will come back from the tool result — ask that one instead.',
        ...(q?.key === 'name'
          ? [
              '- Name step: if they give their name, save it (saveAnswers name). If they clearly refuse ("why do you need it", "skip", "no"), call skipQuestion with "name", say no problem, and ask the next question from the tool result.',
            ]
          : []),
      )
      break
    case 'confirming':
      lines.push(
        '- All questions are done. Two cases:',
        '  a. Your previous message was NOT the summary yet → send this summary: a short intro line, then EACH item on its OWN line exactly as below (never joined with ";" or commas), then a blank line and "Is everything correct?". Do NOT call completeQualification.',
        '  b. Your previous message WAS the summary and the prospect confirmed → call completeQualification, thank them, and say the franchise team will contact them soon.',
        '  If they correct something: save the correction and send the updated summary again.',
        '- Summary:',
        ...s.summary.map((l) => `  ${l}`),
      )
      break
    case 'completed':
      lines.push(
        '- Qualification is complete. Do not ask any more qualification questions.',
        '- Answer any further questions briefly from the facts. If they want to change an answer, save it.',
      )
      break
    case 'closed':
      lines.push('- This prospect is not interested or opted out. Do not ask any questions. Reply briefly and politely.')
      break
  }
  return lines.join('\n')
}

/** Compact state for tool results, so the model knows what to ask after saving. */
export function stateForTool(s: ChatState) {
  return {
    stage: s.stage,
    nextQuestionToAsk: s.currentQuestion?.question ?? null,
    nextQuestionOptions: s.currentQuestion?.options ?? [],
    ...(s.partialLocation ? { locationSoFar: s.partialLocation, locationMissing: s.missingLocation } : {}),
    answered: s.answered,
    declined: s.declined,
    name: s.name,
    ...(s.stage === 'confirming' ? { instruction: 'Send the summary and ask "Is everything correct?".', summary: s.summary } : {}),
  }
}
