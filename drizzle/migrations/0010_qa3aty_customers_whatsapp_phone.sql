-- 0010_qa3aty_customers_whatsapp_phone.sql
-- The API searches and stores a WhatsApp number for customers
-- (src/routes/api/public/v1/$.ts: customerSchema, the /customers search filter,
-- the create and update payloads), but no migration ever created the column.
-- The search filter therefore failed with a 500 the moment a hall typed a phone
-- number at booking time. Safe to re-run.

ALTER TABLE public.customers
  ADD COLUMN IF NOT EXISTS whatsapp_phone TEXT;

CREATE INDEX IF NOT EXISTS customers_whatsapp_phone_idx
  ON public.customers (tenant_id, whatsapp_phone);
