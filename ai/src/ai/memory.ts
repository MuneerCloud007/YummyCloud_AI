// Long-term memory for the agent, backed by mem0 Platform (hosted).
//
// mem0 holds SOFT CONTEXT about a prospect (background, concerns, preferences, language,
// best time to call). The 10 qualification answers live in Supabase as exact option values —
// never rely on mem0 for those.
//
// Per turn:
//   1. before the agent runs → getMemoryContext(userId, message)  → add the result to the prompt
//   2. after the reply       → rememberTurn(userId, message, reply)
//
// userId = conversation ID for now, the WhatsApp phone number later.
// Memory is best-effort: if mem0 fails, the chat continues without it (errors are logged).
//
// Env vars:
//   MEM0_API_KEY    — required (https://app.mem0.ai/dashboard/api-keys)
//   MEM0_TELEMETRY  — set to "false" to stop the SDK sending usage events to PostHog
import MemoryClient, { type Memory } from 'mem0ai'

// Tags every memory we write, so this app's memories can be told apart in the mem0 project.
const APP_ID = 'yummycloud-franchise-agent'

// Tells mem0 what is worth remembering from a franchise chat — and what must not be stored.
const MEMORY_INSTRUCTIONS = `
Remember facts about the prospect that help a franchise consultant in future conversations:
their name, city/area, background and current business, food or brand preferences,
concerns and objections (e.g. staffing, ROI, location), family/partner involvement,
preferred language style (English or Hinglish), and preferred contact time or channel.
Do NOT store: payment or bank details, Aadhaar, PAN, passwords or OTPs,
or anything the assistant said about Yummy Cloud policies, prices or fees.
`.trim()

const SEARCH_LIMIT = 5

let client: MemoryClient | null = null

function getClient(): MemoryClient {
  if (client) return client
  const apiKey = process.env.MEM0_API_KEY
  if (!apiKey) throw new Error('MEM0_API_KEY is not set')
  client = new MemoryClient({ apiKey })
  return client
}

/** Memories about this user that are relevant to their latest message. */
export async function searchMemories(userId: string, query: string): Promise<Memory[]> {
  try {
    const { results } = await getClient().search(query, {
      filters: { user_id: userId }, // sent as-is to the API, so the key must be snake_case
      topK: SEARCH_LIMIT,
    })
    return results ?? []
  } catch (err) {
    console.error('[memory] search failed:', err)
    return []
  }
}

/**
 * Ready-to-use prompt block with what we remember about the user,
 * or an empty string when there is nothing relevant.
 */
export async function getMemoryContext(userId: string, message: string): Promise<string> {
  const memories = await searchMemories(userId, message)
  const lines = memories.map((m) => m.memory?.trim()).filter(Boolean)
  if (lines.length === 0) return ''
  return [
    '# What you remember about this prospect (from earlier conversations)',
    'Use this to personalise the chat. Do not repeat it back word for word, and do not treat it as confirmed qualification answers.',
    ...lines.map((l) => `- ${l}`),
  ].join('\n')
}

/**
 * Sends one exchange to mem0; mem0 decides what is worth remembering.
 * On Vercel, await this or hand it to waitUntil() — unawaited work may be cut off after the response.
 */
export async function rememberTurn(
  userId: string,
  userMessage: string,
  assistantReply: string,
  metadata?: Record<string, unknown>,
): Promise<void> {
  try {
    await getClient().add(
      [
        { role: 'user', content: userMessage },
        { role: 'assistant', content: assistantReply },
      ],
      {
        userId,
        appId: APP_ID,
        customInstructions: MEMORY_INSTRUCTIONS,
        metadata,
      },
    )
  } catch (err) {
    console.error('[memory] add failed:', err)
  }
}

/** Deletes everything remembered about a user (e.g. when a prospect asks to be forgotten). */
export async function forgetUser(userId: string): Promise<void> {
  await getClient().deleteAll({ userId })
}
