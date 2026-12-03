// Amun CLI — chat with the franchise agent from your terminal.
//
// Uses the SAME code path as the WhatsApp webhook (handleIncomingMessage), against the
// real Supabase, mem0 and Foundry model. Each phone number is its own session
// (contact + conversation + lead + mem0 memory).
//
//   bun run cli                                  default test prospect
//   bun run cli --phone +919876543210            chat as a specific prospect
//   bun run cli --phone +91... --to +91...       ... on a specific business number
//
// Type /help inside the CLI for commands.
import { createInterface } from 'node:readline/promises'
import { stdin, stdout } from 'node:process'
import { handleIncomingMessage } from '../ai/agent/chat'
import { ACTIVE_CHOICE_QUESTIONS, ACTIVE_QUESTION_KEYS, labelFor } from '../ai/agent/questions'
import { getChatState } from '../ai/agent/state-machine'
import { countAsked, getContact, getOrCreateLead, getOrOpenConversation, upsertContact } from '../ai/agent/store'
import { forgetUser } from '../ai/memory'
import { getSupabaseAdmin } from '../config/supabase'

// ---------- terminal colours -------------------------------------------

const c = {
  dim: (s: string) => `\x1b[2m${s}\x1b[0m`,
  bold: (s: string) => `\x1b[1m${s}\x1b[0m`,
  cyan: (s: string) => `\x1b[36m${s}\x1b[0m`,
  green: (s: string) => `\x1b[32m${s}\x1b[0m`,
  yellow: (s: string) => `\x1b[33m${s}\x1b[0m`,
  magenta: (s: string) => `\x1b[35m${s}\x1b[0m`,
  red: (s: string) => `\x1b[31m${s}\x1b[0m`,
}

// ---------- config & state ---------------------------------------------

const DEFAULT_PHONE = '+910000000100' // test prospect
const DEFAULT_TO = '+910000000001' // test business number
const CLI_HUMAN_NAME = 'CLI Tester'
const E164 = /^\+[1-9][0-9]{7,14}$/

function argValue(flag: string): string | undefined {
  const i = process.argv.indexOf(flag)
  return i >= 0 ? process.argv[i + 1] : undefined
}

const state = {
  phone: argValue('--phone') ?? DEFAULT_PHONE,
  to: argValue('--to') ?? DEFAULT_TO,
  humanAgentId: '',
  humanAgentName: CLI_HUMAN_NAME,
  takenOver: false, // true while YOU are the human agent in this conversation
}

const db = () => getSupabaseAdmin()

function fail(msg: string): never {
  throw new Error(msg)
}

function check<T = any>(res: { data: unknown; error: { message: string } | null }, what: string): T {
  if (res.error) fail(`${what}: ${res.error.message}`)
  return res.data as T
}

// ---------- setup -------------------------------------------------------

/** Make sure the business number and the CLI human agent exist. */
async function ensureFixtures() {
  const num = check<{ id: string } | null>(await db().from('agent_numbers').select('id').eq('phone_number', state.to).maybeSingle(), 'find business number')
  if (!num) {
    check(
      await db().from('agent_numbers').insert({ phone_number: state.to, display_name: `CLI test number ${state.to}` }).select('id').single(),
      'create business number',
    )
    console.log(c.dim(`  created business number ${state.to} in agent_numbers`))
  }
  const human = check<{ id: string; name: string } | null>(
    await db().from('human_agents').select('id, name').eq('name', state.humanAgentName).maybeSingle(),
    'find CLI human agent',
  )
  state.humanAgentId = human
    ? human.id
    : check(await db().from('human_agents').insert({ name: state.humanAgentName }).select('id').single(), 'create CLI human agent').id
}

/** The current session's conversation (created if needed) + sync takeover state from the DB. */
async function currentConversation() {
  const agentNumber = check<{ id: string }>(await db().from('agent_numbers').select('id').eq('phone_number', state.to).single(), 'business number')
  const contact = await upsertContact(state.phone)
  const conversation = await getOrOpenConversation(contact.id, agentNumber.id)
  const { data } = await db().from('conversations').select('mode, assigned_human_agent_id').eq('id', conversation.id).single()
  state.takenOver = data?.mode === 'human' && data.assigned_human_agent_id === state.humanAgentId
  return { contact, conversation, humanMode: data?.mode === 'human' }
}

// ---------- display helpers --------------------------------------------

function prompt() {
  return state.takenOver
    ? c.magenta(`[${state.phone}] you (as ${state.humanAgentName}) > `)
    : c.cyan(`[${state.phone}] you > `)
}

async function progressLine(contactId: string): Promise<string> {
  const lead = await getOrCreateLead(contactId)
  const contact = await getContact(contactId)
  const nameAsks = await countAsked(contactId, 'name')
  const s = getChatState({ lead, contactName: contact.name, optedOut: contact.opted_out, nameAsks })
  const next = s.currentQuestion ? ` · next: ${s.currentQuestion.key}` : ''
  return `state: ${s.stage}${next} · ${Object.keys(s.answered).length}/${ACTIVE_QUESTION_KEYS.length} answered${s.name ? ` · name: ${s.name}` : ''}`
}

async function printLead() {
  const { contact } = await currentConversation()
  const lead = await getOrCreateLead(contact.id)
  const fresh = await getContact(contact.id)
  const loc = [lead.location_locality, lead.location_city, lead.location_state].filter(Boolean).join(', ')
  console.log(c.bold(`\n  Lead for ${state.phone}`) + c.dim(`  (status: ${lead.status}${lead.qualified_at ? `, qualified ${lead.qualified_at}` : ''})`))
  console.log(`  ${'name'.padEnd(16)} ${fresh.name ?? c.dim('—')}`)
  console.log(`  ${'location'.padEnd(16)} ${loc || c.dim('—')}`)
  for (const q of ACTIVE_CHOICE_QUESTIONS) {
    const code = lead[q.key] as string | null
    console.log(`  ${q.key.padEnd(16)} ${code ? `${labelFor(q.key, code)} ${c.dim(`(${code})`)}` : c.dim('—')}`)
  }
  if (lead.declined_questions.length) console.log(`  ${'declined'.padEnd(16)} ${lead.declined_questions.join(', ')}`)
  console.log()
}

async function printHistory() {
  const { conversation } = await currentConversation()
  const rows = check(
    await db()
      .from('messages')
      .select('sender, content, created_at, human_agents(name)')
      .eq('conversation_id', conversation.id)
      .order('created_at')
      .order('id'),
    'history',
  ) as unknown as { sender: string; content: string; created_at: string; human_agents: { name: string } | null }[]
  if (!rows.length) return console.log(c.dim('  (no messages yet)\n'))
  console.log()
  for (const m of rows) {
    const time = c.dim(new Date(m.created_at).toLocaleTimeString())
    const who =
      m.sender === 'user' ? c.cyan('user ') : m.sender === 'ai' ? c.green('Amun ') : m.sender === 'human_agent' ? c.magenta(`${m.human_agents?.name ?? 'human'} `) : c.yellow('system')
    console.log(`  ${time} ${who} ${m.sender === 'system' ? c.yellow(m.content) : m.content}`)
  }
  console.log()
}

async function printSessions() {
  const rows = check(
    await db()
      .from('contacts')
      .select('phone_number, name, leads(status), conversations(mode, last_message_at)')
      .order('created_at', { ascending: false })
      .limit(30),
    'sessions',
  ) as unknown as {
    phone_number: string
    name: string | null
    leads: { status: string } | { status: string }[] | null
    conversations: { mode: string; last_message_at: string | null }[]
  }[]
  if (!rows.length) return console.log(c.dim('  (no sessions yet)\n'))
  console.log(c.bold('\n  Sessions (latest 30)'))
  for (const r of rows) {
    const lead = Array.isArray(r.leads) ? r.leads[0] : r.leads
    const last = r.conversations.map((x) => x.last_message_at).filter(Boolean).sort().pop()
    const mode = r.conversations.some((x) => x.mode === 'human') ? c.magenta(' [human mode]') : ''
    const marker = r.phone_number === state.phone ? c.green('●') : ' '
    console.log(
      `  ${marker} ${r.phone_number.padEnd(15)} ${(r.name ?? '—').padEnd(14)} ${(lead?.status ?? '—').padEnd(12)} ${c.dim(last ? new Date(last).toLocaleString() : 'no messages')}${mode}`,
    )
  }
  console.log()
}

function printHelp() {
  console.log(`
${c.bold('Chat')}
  <text>              send as the prospect (or as the human agent while you have taken over)
  /user <text>        send as the prospect while you have taken over (Amun stays silent)

${c.bold('Sessions')}  (one phone number = one prospect: own chat, lead and memory)
  /phone <+91...>     switch to a prospect — new number = new session, old number = resume
  /new                start a fresh session with a random test number
  /sessions           list prospects with lead status and last message
  /to <+91...>        switch the business number (created if missing)

${c.bold('Inspect')}
  /lead               show the answers + status for this prospect
  /history            show the stored chat (user / Amun / human / system)

${c.bold('Human handoff')}
  /takeover [reason]  you become the human agent "${state.humanAgentName}" — Amun goes silent
  /release [note]     hand the chat back to Amun with a note

${c.bold('Other')}
  /reset              delete this prospect's chat, lead and mem0 memory, and start clean
  /help               this help
  /exit               quit
`)
}

// ---------- actions -----------------------------------------------------

async function sendAsProspect(text: string) {
  const t = Date.now()
  process.stdout.write(c.dim('  Amun is typing…'))
  try {
    const r = await handleIncomingMessage({ from: state.phone, to: state.to, text })
    process.stdout.write('\r\x1b[K')
    if (r.status === 'duplicate') return console.log(c.dim('  (duplicate message ignored)\n'))
    const { contact } = await currentConversation()
    if (r.status === 'human_mode') {
      return console.log(c.magenta(`  (human mode — Amun stays silent; reply as the human, or /release)`) + c.dim(`  ${await progressLine(contact.id)}\n`))
    }
    const { data: last } = await db()
      .from('messages')
      .select('metadata')
      .eq('conversation_id', r.conversationId)
      .eq('sender', 'ai')
      .order('created_at', { ascending: false })
      .limit(1)
      .single()
    const meta = (last?.metadata ?? {}) as { tools?: string[]; fallback?: string }
    const tools = meta.fallback ? c.red(`fallback: ${meta.fallback}`) : `tools: ${meta.tools?.length ? meta.tools.join(', ') : '–'}`
    console.log(`${c.green(c.bold('Amun >'))} ${r.reply}`)
    console.log(c.dim(`        (${((Date.now() - t) / 1000).toFixed(1)}s · ${tools} · ${await progressLine(contact.id)})\n`))
  } catch (err) {
    process.stdout.write('\r\x1b[K')
    console.log(c.red(`  error: ${(err as Error).message}\n`))
  }
}

async function sendAsHuman(text: string) {
  const { conversation } = await currentConversation()
  if (!state.takenOver) return console.log(c.red('  You have not taken over this chat. Use /takeover first.\n'))
  check(
    await db()
      .from('messages')
      .insert({ conversation_id: conversation.id, sender: 'human_agent', human_agent_id: state.humanAgentId, content: text, status: 'sent' })
      .select('id')
      .single(),
    'send human message',
  )
  console.log(c.dim(`        (sent as ${state.humanAgentName})\n`))
}

async function takeover(reason?: string) {
  const { conversation } = await currentConversation()
  check(
    await db().rpc('takeover_conversation', { p_conversation_id: conversation.id, p_human_agent_id: state.humanAgentId, p_reason: reason || null }),
    'takeover',
  )
  state.takenOver = true
  console.log(c.magenta(`  You are now the human agent "${state.humanAgentName}". Amun is silent.`))
  console.log(c.dim(`  Type to reply as the human · /user <text> to write as the prospect · /release <note> to hand back\n`))
}

async function release(note?: string) {
  const { conversation } = await currentConversation()
  check(
    await db().rpc('release_conversation', { p_conversation_id: conversation.id, p_human_agent_id: state.humanAgentId, p_note: note || null }),
    'release',
  )
  state.takenOver = false
  console.log(c.green(`  Handed back to Amun${note ? ` with note: "${note}"` : ''}. Your next message (as the prospect) shows how he resumes.\n`))
}

async function switchPhone(phone: string) {
  if (!E164.test(phone)) return console.log(c.red('  Phone must be E.164, e.g. +919876543210\n'))
  state.phone = phone
  await announceSession()
}

async function reset() {
  const phone = state.phone
  check(await db().from('contacts').delete().eq('phone_number', phone).select('id'), 'reset')
  try {
    await forgetUser(phone)
  } catch (err) {
    console.log(c.dim(`  (mem0 forget failed: ${(err as Error).message})`))
  }
  state.takenOver = false
  console.log(c.yellow(`  Deleted all data for ${phone} (chat, lead, memory). Next message starts a fresh session.\n`))
}

async function announceSession() {
  const { contact, conversation, humanMode } = await currentConversation()
  const { count } = await db().from('messages').select('*', { count: 'exact', head: true }).eq('conversation_id', conversation.id)
  const status = count ? `resuming — ${count} messages · ${await progressLine(contact.id)}` : 'new session'
  console.log(c.bold(`\n  Prospect ${state.phone} → business ${state.to}`) + c.dim(`  (${status})`))
  if (humanMode && !state.takenOver) console.log(c.magenta('  This chat is in human mode with another human agent — Amun will stay silent.'))
  if (state.takenOver) console.log(c.magenta(`  You (${state.humanAgentName}) have taken over this chat. /release to hand back.`))
  console.log()
}

// ---------- main loop ---------------------------------------------------

async function main() {
  if (!E164.test(state.phone) || !E164.test(state.to)) fail('Phone numbers must be E.164, e.g. +919876543210')
  console.log(c.bold(c.green('\n  Amun CLI')) + c.dim(' — Yummy Cloud franchise agent · /help for commands'))
  await ensureFixtures()
  await announceSession()

  const rl = createInterface({ input: stdin, output: stdout })
  rl.on('SIGINT', () => {
    console.log(c.dim('\n  bye'))
    process.exit(0)
  })

  // Async iteration queues lines typed (or piped) while Amun is still replying.
  const showPrompt = () => {
    rl.setPrompt(prompt())
    rl.prompt()
  }
  showPrompt()
  for await (const raw of rl) {
    const line = raw.trim()
    if (!stdin.isTTY && line) console.log(line) // echo piped input so transcripts are readable
    if (!line) {
      showPrompt()
      continue
    }
    const [cmd, ...rest] = line.split(' ')
    const arg = rest.join(' ').trim()

    try {
      switch (cmd) {
        case '/exit':
        case '/quit':
          rl.close()
          return
        case '/help':
          printHelp()
          break
        case '/phone':
          await switchPhone(arg)
          break
        case '/new':
          await switchPhone(`+9100000${String(Math.floor(Math.random() * 1e5)).padStart(5, '0')}`)
          break
        case '/to':
          if (!E164.test(arg)) console.log(c.red('  Business number must be E.164\n'))
          else {
            state.to = arg
            await ensureFixtures()
            await announceSession()
          }
          break
        case '/sessions':
          await printSessions()
          break
        case '/lead':
          await printLead()
          break
        case '/history':
          await printHistory()
          break
        case '/takeover':
          await takeover(arg)
          break
        case '/release':
          await release(arg)
          break
        case '/user':
          if (!arg) console.log(c.red('  Usage: /user <text>\n'))
          else await sendAsProspect(arg)
          break
        case '/reset':
          await reset()
          break
        default:
          if (cmd.startsWith('/')) console.log(c.red(`  Unknown command ${cmd} — /help\n`))
          else if (state.takenOver) await sendAsHuman(line)
          else await sendAsProspect(line)
      }
    } catch (err) {
      console.log(c.red(`  error: ${(err as Error).message}\n`))
    }
    showPrompt()
  }
}

main()
  .then(() => process.exit(0))
  .catch((err) => {
    console.error(c.red(`\n  ${(err as Error).message}`))
    process.exit(1)
  })
