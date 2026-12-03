// WhatsApp webhook. Callback URL in Meta: https://<your-domain>/verify
//   GET  /verify — verification handshake (returns hub.challenge)
//   POST /verify — incoming messages + delivery statuses
// Mounted at the root in src/index.ts (not under /api/v1) to match the URL configured in Meta.
import { Hono } from 'hono'
import { receiveWebhook, verifyWebhook } from '../controllers/whatsapp.controller'

const whatsappRoutes = new Hono()

whatsappRoutes.get('/verify', verifyWebhook)
whatsappRoutes.post('/verify', receiveWebhook)

export default whatsappRoutes
