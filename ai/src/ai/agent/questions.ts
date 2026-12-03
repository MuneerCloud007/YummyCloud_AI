// The 10 franchise qualification questions — SINGLE SOURCE OF TRUTH.
// Source: .claude/Yummy Cloud Tech Food Court.md
//
// `code`s are what is stored in Supabase (`leads` table check constraints must match).
// `label`s are what the prospect sees. The system prompt and the tool schemas are
// generated from this file, so the prompt, the tools and the database stay in sync.

export const LOCATION_QUESTION = {
  key: 'location',
  number: 1,
  priority: 'high',
  question: 'Where are you planning to open your Yummy Cloud franchise? (city, state and preferred locality/area)',
  /** How a person would ask it on WhatsApp. */
  ask: 'Which city and area are you planning to open it in?',
  /** All three parts are required before the location counts as answered (see state-machine.ts). */
  parts: ['city', 'state', 'locality'],
} as const

/** Rules for collecting the location — shown in the system prompt. */
export const LOCATION_RULES = [
  'Location is complete only with ALL THREE parts: city, state AND preferred locality/area. Keep asking (one short question at a time) until all three are saved.',
  'If the prospect gives all parts in one message ("Baner, Pune, Maharashtra"), save all three at once.',
  'State: if the city clearly belongs to one state (Pune → Maharashtra, Jaipur → Rajasthan, Lucknow → Uttar Pradesh), fill in the state yourself and save it — do not ask. Ask for the state only when the city is ambiguous or unknown (e.g. "Aurangabad" — Maharashtra or Bihar?).',
  'Locality/area: never guess it — always ask the prospect (e.g. "Which area or locality in Pune are you looking at?").',
  'Vague or undecided area ("anywhere", "not decided", "city centre", "any good area"): do NOT save it yet. Ask ONE follow-up: which 1–2 areas they are considering or prefer (e.g. "No problem! Any areas you are leaning towards, like near a college, market or residential area?"). Only if they are still undecided after that follow-up, save location_locality as "Not decided yet" and move on.',
  'Asking for the missing location parts together in one short question is fine (e.g. "Which state is Aurangabad in, and which area?") — they count as one question.',
  'Save city, state and locality as separate fields with proper spelling and capitalisation (e.g. location_city "Pune", location_state "Maharashtra", location_locality "Baner").',
]

export const CHOICE_QUESTIONS = [
  {
    key: 'budget',
    number: 2,
    priority: 'high',
    question: 'What is your approximate investment budget for this franchise?',
    ask: 'Roughly how much are you planning to invest?',
    options: [
      { code: '3_5_lakh', label: '₹3–5 Lakhs' },
      { code: '5_15_lakh', label: '₹5–15 Lakhs' },
      { code: '15_25_lakh', label: '₹15–25 Lakhs' },
      { code: '25_50_lakh', label: '₹25–50 Lakhs' },
      { code: '50_lakh_1_crore', label: '₹50 Lakhs–1 Crore' },
      { code: 'above_1_crore', label: 'Above ₹1 Crore' },
    ],
  },
  {
    key: 'franchise_type',
    number: 3,
    priority: 'normal',
    question: 'Which type of franchise opportunity are you interested in?',
    ask: 'What kind of franchise are you thinking of — a cloud kitchen, café, food court, or something else?',
    options: [
      { code: 'single_brand', label: 'Single Brand Franchise' },
      { code: 'multi_brand_food_court', label: 'Multi-Brand Food Court' },
      { code: 'cloud_kitchen', label: 'Cloud Kitchen' },
      { code: 'cafe_qsr', label: 'Café / QSR' },
      { code: 'master_franchise', label: 'Master Franchise' },
      { code: 'not_sure', label: 'Not Sure – Need Guidance' },
    ],
  },
  {
    key: 'property_status',
    number: 4,
    priority: 'normal',
    question: 'Do you already own or have access to a commercial property for the franchise?',
    ask: 'Do you already have a place for it, or are you still looking?',
    options: [
      { code: 'own', label: 'Yes, I own a commercial property' },
      { code: 'rented', label: 'Yes, I have a rented property' },
      { code: 'searching', label: 'I am currently searching for a property' },
      { code: 'need_assistance', label: 'No, I need assistance finding a location' },
    ],
  },
  {
    key: 'space_size',
    number: 5,
    priority: 'normal',
    question: 'What is the approximate size of the available commercial space?',
    ask: 'Roughly how big is the space, in sq. ft.?',
    options: [
      { code: 'below_300', label: 'Below 300 sq. ft.' },
      { code: '300_600', label: '300–600 sq. ft.' },
      { code: '600_1000', label: '600–1,000 sq. ft.' },
      { code: '1000_2000', label: '1,000–2,000 sq. ft.' },
      { code: 'above_2000', label: 'Above 2,000 sq. ft.' },
      { code: 'not_finalized', label: 'Not yet finalized' },
    ],
  },
  {
    key: 'experience',
    number: 6,
    priority: 'normal',
    question: 'Do you have previous experience in the food, restaurant, hospitality or retail business?',
    ask: 'Have you run a food or retail business before, or would this be your first?',
    options: [
      { code: 'current_food_business', label: 'Yes, I currently operate a food business' },
      { code: 'previous_experience', label: 'Yes, I have previous experience' },
      { code: 'other_business', label: 'I have experience in another business' },
      { code: 'first_time', label: 'No, I am a first-time entrepreneur' },
    ],
  },
  {
    key: 'operating_model',
    number: 7,
    priority: 'normal',
    question: 'How would you prefer to manage your franchise operations?',
    ask: 'Would you like to run the outlet yourself, or have our team manage the daily operations for you?',
    options: [
      { code: 'fofo', label: 'FOFO – I will invest and manage daily operations' },
      { code: 'foco', label: 'FOCO – I will invest while the company manages operations' },
      { code: 'fosm', label: 'FOSM – I will invest with semi-managed operations' },
      { code: 'fico', label: 'FICO – joint investment and profit-sharing' },
      { code: 'need_help', label: 'Need help understanding the models' },
    ],
  },
  {
    key: 'timeline',
    number: 8,
    priority: 'normal',
    question: 'How soon are you planning to start your franchise?',
    ask: 'When are you hoping to get started?',
    options: [
      { code: 'within_30_days', label: 'Immediately / Within 30 days' },
      { code: '1_3_months', label: 'Within 1–3 months' },
      { code: '3_6_months', label: 'Within 3–6 months' },
      { code: '6_12_months', label: 'Within 6–12 months' },
      { code: 'exploring', label: 'Just exploring opportunities' },
    ],
  },
  {
    key: 'expansion',
    number: 9,
    priority: 'normal',
    question: 'Are you planning a single outlet or expanding into multiple locations?',
    ask: 'Are you thinking of one outlet to begin with, or more?',
    options: [
      { code: 'one_outlet', label: 'One outlet initially' },
      { code: '2_3_outlets', label: '2–3 outlets' },
      { code: '4_5_outlets', label: '4–5 outlets' },
      { code: '5_plus_outlets', label: '5+ outlets' },
      { code: 'master_rights', label: 'City/district/state-level master franchise rights' },
    ],
  },
  {
    key: 'next_step',
    number: 10,
    priority: 'normal',
    question: 'How would you like our franchise team to take this forward?',
    ask: 'What would help you most next — a brochure, a call with our team, or a meeting?',
    options: [
      { code: 'brochure', label: 'Share the detailed franchise brochure' },
      { code: 'investment_details', label: 'Share investment and profitability details' },
      { code: 'callback', label: 'Arrange a callback from the franchise team' },
      { code: 'online_meeting', label: 'Schedule an online meeting' },
      { code: 'site_visit', label: 'Arrange a site visit / in-person meeting' },
      { code: 'agreement', label: 'Ready to discuss the franchise agreement' },
    ],
  },
] as const

export type ChoiceQuestion = (typeof CHOICE_QUESTIONS)[number]
export type ChoiceQuestionKey = ChoiceQuestion['key']
export type QuestionKey = 'location' | ChoiceQuestionKey

export const QUESTION_KEYS = [LOCATION_QUESTION.key, ...CHOICE_QUESTIONS.map((q) => q.key)] as [
  QuestionKey,
  ...QuestionKey[],
]

/** Allowed codes for one choice question, as a tuple usable by z.enum(). */
export function optionCodes<K extends ChoiceQuestionKey>(key: K) {
  const q = CHOICE_QUESTIONS.find((x) => x.key === key)!
  return q.options.map((o) => o.code) as unknown as [
    Extract<ChoiceQuestion, { key: K }>['options'][number]['code'],
    ...Extract<ChoiceQuestion, { key: K }>['options'][number]['code'][],
  ]
}

/** Display label for a stored code (falls back to the code itself). */
export function labelFor(key: ChoiceQuestionKey, code: string | null | undefined): string | null {
  if (!code) return null
  const q = CHOICE_QUESTIONS.find((x) => x.key === key)
  return q?.options.find((o) => o.code === code)?.label ?? code
}

/** The question list rendered for the system prompt: label for talking, code for saving. */
/**
 * The questions Amun ACTUALLY asks, in this order (after the name).
 * All 10 stay defined above (and in the database) — change this list to switch questions on/off.
 */
export const ACTIVE_QUESTION_KEYS = [
  'location',
  'budget',
  'franchise_type',
  'property_status',
  'timeline',
] as const satisfies readonly QuestionKey[]

export type ActiveQuestionKey = (typeof ACTIVE_QUESTION_KEYS)[number]
export type ActiveChoiceKey = Exclude<ActiveQuestionKey, 'location'>

export function isActiveQuestion(key: string): key is ActiveQuestionKey {
  return (ACTIVE_QUESTION_KEYS as readonly string[]).includes(key)
}

/** Active choice questions, in the active order. */
export const ACTIVE_CHOICE_QUESTIONS = ACTIVE_QUESTION_KEYS.filter((k) => k !== 'location').map(
  (k) => CHOICE_QUESTIONS.find((q) => q.key === k)!,
)

/** The active question list rendered for the system prompt: plain wording to ask, codes to save. */
export function renderQuestionsForPrompt(): string {
  const lines = [
    `You ask the prospect's name first, then these ${ACTIVE_QUESTION_KEYS.length} questions — no others.`,
    'The question texts are the formal version (for you). When talking, ask in plain everyday words like the "Ask naturally" examples, varied to fit the chat. Do not show the options unless the prospect needs them.',
  ]
  ACTIVE_QUESTION_KEYS.forEach((key, i) => {
    const n = i + 1
    if (key === 'location') {
      lines.push(`${n}. location — ${LOCATION_QUESTION.question}`)
      lines.push(`  Ask naturally, e.g. "${LOCATION_QUESTION.ask}"`)
      lines.push('  Save as free text in three fields: location_city, location_state, location_locality.')
      lines.push(...LOCATION_RULES.map((r) => `  - ${r}`))
      return
    }
    const q = CHOICE_QUESTIONS.find((x) => x.key === key)!
    lines.push(`${n}. ${q.key} — ${q.question}`)
    lines.push(`  Ask naturally, e.g. "${q.ask}"`)
    lines.push(`  Options (save the code): ${q.options.map((o) => `${o.code} = "${o.label}"`).join(' | ')}`)
  })
  return lines.join('\n')
}
