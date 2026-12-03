import { Hono } from 'hono'
import { cors } from 'hono/cors'
import { logger } from 'hono/logger'
import api from './api'
import whatsappRoutes from './api/whatsapp.routes'

const app = new Hono()

app.use('*', logger())
app.use('*', cors())

app.get('/', (c) => c.json({ name: 'yummycloud-ai', status: 'ok' }))

// All versioned endpoints live under /api/v1
app.route('/api/v1', api)

// WhatsApp webhook at /verify (the callback URL configured in Meta)
app.route('/', whatsappRoutes)

app.notFound((c) => c.json({ error: 'Not found' }, 404))

// Supabase queries return { data, error } instead of throwing — handle those in controllers.
// This catches anything unexpected that was thrown.
app.onError((err, c) => {
  console.error(err)
  return c.json({ error: 'Internal server error' }, 500)
})

// Vercel (and Bun locally) both pick up the default export
export default app
