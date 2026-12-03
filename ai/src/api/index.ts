// API router: register every resource here. Mounted at /api/v1 in src/index.ts.
import { Hono } from 'hono'
import salesforceRoutes from './salesforce.routes'

const api = new Hono()

// Health check does not touch the database.
api.get('/health', (c) => c.json({ ok: true }))

// Salesforce Lead page chat (x-api-key)
api.route('/salesforce', salesforceRoutes)

// Register resources below, e.g.:
//   api.route('/chat', chatRoutes)
// Database access: import { getSupabaseAdmin } from '../config/supabase'

export default api
