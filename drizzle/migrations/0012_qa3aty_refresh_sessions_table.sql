-- 0012_qa3aty_refresh_sessions_table.sql
-- Why: the app signs the user out about an hour after he stops using it.
-- /auth/refresh is the only way to renew the 1-hour access token, and it
-- answered 401 to a token minted seconds earlier. The refresh sessions lived in
-- a module-level Map (src/lib/session.server.ts) with a best-effort copy into
-- auth user_metadata written with `void persist(...)`. On Cloudflare Workers
-- each request can land on a different isolate, the map is empty there, and the
-- fire-and-forget write is dropped when the response returns - so the session
-- was never found, the client saw "انتهت جلسة الدخول" and cleared its tokens.
--
-- This table is the durable store. It is service-role only: RLS is on and no
-- policy grants access to anyone, so the anon and authenticated roles cannot
-- read token hashes. Safe to re-run.

CREATE TABLE IF NOT EXISTS public.refresh_sessions (
  session_id UUID PRIMARY KEY,
  family_id UUID NOT NULL,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id UUID,
  token_hash TEXT NOT NULL,
  active_token_secret TEXT NOT NULL,
  supabase_refresh_token TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL,
  last_used_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  is_revoked BOOLEAN NOT NULL DEFAULT false,
  revoked_reason TEXT,
  rotated_hashes JSONB NOT NULL DEFAULT '[]'::jsonb
);

CREATE INDEX IF NOT EXISTS refresh_sessions_user_idx ON public.refresh_sessions (user_id);
CREATE INDEX IF NOT EXISTS refresh_sessions_family_idx ON public.refresh_sessions (family_id);
CREATE INDEX IF NOT EXISTS refresh_sessions_expires_idx ON public.refresh_sessions (expires_at);

ALTER TABLE public.refresh_sessions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.refresh_sessions FROM anon, authenticated;
GRANT ALL ON TABLE public.refresh_sessions TO service_role;
