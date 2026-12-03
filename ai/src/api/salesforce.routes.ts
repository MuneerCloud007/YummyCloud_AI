// Salesforce → Node chat routes (mounted at /api/v1/salesforce). Every request needs x-api-key.
import { Hono } from 'hono'
import { getMessages, markRead, requireApiKey, sendMessage, setMode } from '../controllers/salesforce.controller'

const salesforceRoutes = new Hono()

salesforceRoutes.use('*', requireApiKey)
salesforceRoutes.get('/messages', getMessages)
salesforceRoutes.post('/send', sendMessage)
salesforceRoutes.post('/mode', setMode)
salesforceRoutes.post('/read', markRead)

export default salesforceRoutes
