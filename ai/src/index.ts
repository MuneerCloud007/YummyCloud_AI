// Entry point for Vercel and Bun. Loads the real app from ./app.
// If loading fails (e.g. a module can't be resolved on Vercel), every request answers
// with the startup error instead of crashing the function, so the cause is visible.
import { Hono } from 'hono'

let app: Hono
try {
  app = (await import('./app')).default
} catch (e: any) {
  const message = [
    `${e?.name ?? 'Error'}: ${e?.message ?? String(e)}`,
    e?.specifier && `specifier=${e.specifier}`,
    e?.referrer && `referrer=${e.referrer}`,
  ].filter(Boolean).join(' | ')
  console.error('[startup]', message)
  app = new Hono()
  app.all('*', (c) => c.json({ startupError: message }, 500))
}

export default app
