// Supabase (Postgres) access for the server.
//
// We use the ADMIN client (secret key): this backend reads/writes leads on its own behalf.
// Prospects are not Supabase Auth users, so there is no per-user client here.
// The admin client BYPASSES Row Level Security — only ever use it on the server, never expose
// the secret key, and keep RLS enabled on every table so the publishable key can't read them.
//
// Env vars (see .env.example):
//   SUPABASE_URL         — always required
//   SUPABASE_SECRET_KEY  — required for the admin client (sb_secret_...)
//
// Typed queries: generate types with
//   bunx supabase gen types typescript --project-id kdbzbatcmncjnrrvvahb > src/types/database.types.ts
// then replace `UntypedDatabase` below with the generated `Database` type.
import { createAdminClient } from '@supabase/server/core'

type UntypedDatabase = any

let admin: ReturnType<typeof createAdminClient<UntypedDatabase>> | null = null

export function getSupabaseAdmin() {
  admin ??= createAdminClient<UntypedDatabase>()
  return admin
}
