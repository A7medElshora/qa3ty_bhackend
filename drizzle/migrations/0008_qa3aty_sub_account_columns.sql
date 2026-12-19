-- 0008_qa3aty_sub_account_columns.sql
-- Restores the two profile columns the API code already reads and writes
-- (src/routes/api/public/v1/$.ts, src/lib/api.helpers.server.ts) and relaxes the
-- tenant index so a tenant can hold more than one account.
-- Safe to re-run: every statement is idempotent.

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS is_primary BOOLEAN NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS permissions JSONB NOT NULL DEFAULT '{}'::jsonb;

-- Exactly one primary account per tenant: the earliest profile created there.
-- Sub-account inserts set is_primary = false explicitly, so the default stays true
-- for the accounts created by create_tenant_bundle and bootstrap_super_admin.
WITH ranked AS (
  SELECT user_id,
         row_number() OVER (PARTITION BY tenant_id ORDER BY created_at, user_id) AS rn
  FROM public.profiles
  WHERE tenant_id IS NOT NULL
)
UPDATE public.profiles p
   SET is_primary = (r.rn = 1),
       updated_at = now()
  FROM ranked r
 WHERE r.user_id = p.user_id;

-- 0004 allowed only one profile per tenant, which makes sub-accounts impossible.
DROP INDEX IF EXISTS public.profiles_one_admin_per_tenant_idx;

CREATE UNIQUE INDEX IF NOT EXISTS profiles_one_primary_per_tenant_idx
  ON public.profiles (tenant_id)
  WHERE tenant_id IS NOT NULL AND is_primary;

CREATE INDEX IF NOT EXISTS profiles_tenant_id_idx
  ON public.profiles (tenant_id);
