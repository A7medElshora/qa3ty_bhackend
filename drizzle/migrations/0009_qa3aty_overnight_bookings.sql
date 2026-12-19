-- 0009_qa3aty_overnight_bookings.sql
-- The app's own booking slots run past midnight ("٨:٠٠ م – ١:٠٠ ص" is 20:00 to
-- 01:00), but the table forbade end_time <= start_time and the conflict trigger
-- compared the two times as a plain same-day interval. Both are fixed here.
-- Safe to re-run.

-- 1. Drop the "start before end" check wherever it was auto-named.
DO $$
DECLARE constraint_row record;
BEGIN
  FOR constraint_row IN
    SELECT conname
    FROM pg_constraint
    WHERE conrelid = 'public.bookings'::regclass
      AND contype = 'c'
      AND pg_get_constraintdef(oid) ILIKE '%start_time < end_time%'
  LOOP
    EXECUTE format('ALTER TABLE public.bookings DROP CONSTRAINT %I', constraint_row.conname);
  END LOOP;
END $$;

-- 2. A booking still has to have a length; equal times are meaningless.
ALTER TABLE public.bookings
  DROP CONSTRAINT IF EXISTS bookings_times_differ;
ALTER TABLE public.bookings
  ADD CONSTRAINT bookings_times_differ CHECK (start_time <> end_time);

-- 3. Conflict detection works on real timestamps, so an event that ends after
--    midnight is compared against the next morning's bookings too.
CREATE OR REPLACE FUNCTION public.check_booking_conflict()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  new_start TIMESTAMP;
  new_end TIMESTAMP;
BEGIN
  IF NEW.status IN ('pending', 'confirmed') THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(NEW.hall_id::text, 0));
    new_start := NEW.event_date + NEW.start_time;
    new_end := NEW.event_date + NEW.end_time;
    IF NEW.end_time <= NEW.start_time THEN
      new_end := new_end + INTERVAL '1 day';
    END IF;
    IF EXISTS (
      SELECT 1
      FROM public.bookings b
      WHERE b.tenant_id = NEW.tenant_id
        AND b.hall_id = NEW.hall_id
        AND b.status IN ('pending', 'confirmed')
        AND b.id <> NEW.id
        AND b.event_date BETWEEN NEW.event_date - 1 AND NEW.event_date + 1
        AND new_start < (b.event_date + b.end_time
              + CASE WHEN b.end_time <= b.start_time THEN INTERVAL '1 day' ELSE INTERVAL '0' END)
        AND new_end > (b.event_date + b.start_time)
    ) THEN
      RAISE EXCEPTION 'BOOKING_TIME_CONFLICT' USING ERRCODE = '23P01';
    END IF;
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.total_price < OLD.total_paid THEN
    RAISE EXCEPTION 'BOOKING_PRICE_BELOW_CONFIRMED_PAYMENTS' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;
