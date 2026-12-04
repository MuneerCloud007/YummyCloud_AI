// Salesforce client — OAuth 2.0 client credentials flow (External Client App "WhatsApp Node").
//
// Env vars (.env locally, Vercel project settings in production):
//   SALESFORCE_INSTANCE_URL   — https://manufacturing-prod-dev-ed.develop.my.salesforce.com
//   SALESFORCE_CLIENT_ID      — Consumer Key
//   SALESFORCE_CLIENT_SECRET  — Consumer Secret
//   SALESFORCE_INBOUND_PATH   — /services/apexrest/whatsapp/inbound
// Contract: .claude/salesforce-integration.md (part 1).

const TIMEOUT_MS = 15_000

export type InboundEvent =
  | {
      event: 'lead_update'
      phone: string
      name?: string
      email?: string
      product?: string
      /** AI summary of the chat → Lead.AI_Lead_Summary__c */
      summary?: string
      answers?: Partial<Record<'q1' | 'q2' | 'q3' | 'q4' | 'q5', string>>
    }
  | { event: 'handover'; phone: string }
  | { event: 'new_message'; phone: string; timestamp?: string }

export interface InboundResult {
  success: boolean
  leadId?: string
  created?: boolean
  updatedFields?: string[]
  taskId?: string | null
  chatMode?: 'Bot' | 'Agent'
  error?: string
}

export class SalesforceError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message)
  }
}

function env(name: string): string {
  const value = process.env[name]
  if (!value) throw new Error(`${name} is not set`)
  return value
}

export function isSalesforceConfigured(): boolean {
  return Boolean(process.env.SALESFORCE_INSTANCE_URL && process.env.SALESFORCE_CLIENT_ID && process.env.SALESFORCE_CLIENT_SECRET)
}

let cachedToken: { value: string; instanceUrl: string } | null = null

/** Access token for the run-as user. Cached; `refresh` forces a new one (after a 401). */
async function getToken(refresh = false): Promise<{ value: string; instanceUrl: string }> {
  if (cachedToken && !refresh) return cachedToken
  const instanceUrl = env('SALESFORCE_INSTANCE_URL').replace(/\/$/, '')
  const res = await fetch(`${instanceUrl}/services/oauth2/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'client_credentials',
      client_id: env('SALESFORCE_CLIENT_ID'),
      client_secret: env('SALESFORCE_CLIENT_SECRET'),
    }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  })
  const json = (await res.json().catch(() => ({}))) as { access_token?: string; instance_url?: string; error_description?: string }
  if (!res.ok || !json.access_token) {
    throw new SalesforceError(`Salesforce token request failed: ${json.error_description ?? res.status}`, res.status)
  }
  cachedToken = { value: json.access_token, instanceUrl: json.instance_url || instanceUrl }
  return cachedToken
}

/** POST one event to the Salesforce inbound endpoint. Retries once with a fresh token on 401. */
export async function sendInboundEvent(payload: InboundEvent): Promise<InboundResult> {
  const path = process.env.SALESFORCE_INBOUND_PATH || '/services/apexrest/whatsapp/inbound'
  for (let attempt = 0; attempt < 2; attempt++) {
    const token = await getToken(attempt > 0)
    const res = await fetch(`${token.instanceUrl}${path}`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${token.value}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    })
    if (res.status === 401 && attempt === 0) continue
    const json = (await res.json().catch(() => ({}))) as InboundResult
    if (!res.ok || json.success === false) {
      throw new SalesforceError(`Salesforce ${payload.event} failed (${res.status}): ${json.error ?? 'unknown error'}`, res.status)
    }
    return json
  }
  throw new SalesforceError('Salesforce rejected the access token twice', 401)
}
