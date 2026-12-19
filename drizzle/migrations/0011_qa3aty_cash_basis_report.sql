-- 0011_qa3aty_cash_basis_report.sql
-- The hall owner reads his report as "money that actually moved", not contract
-- value: a 10,000 booking with 3,000 collected and 5,000 spent is a 2,000
-- deficit with 7,000 still owed to him. The previous function reported
-- net_profit on the accrual basis (contracted revenue minus costs), which
-- shows a profit before a single pound is collected.
--
-- This migration keeps every existing key (so older clients keep working) and
-- adds the cash-basis keys:
--   cash_collected           payments received in the period
--   cash_wages_paid          worker payments made in the period (deductions netted out)
--   cash_operating_expenses  expenses paid in the period
--   cash_stock_purchases     inventory purchase movements paid in the period
--   cash_waste_value         value of stock wasted in the period (already paid for
--                            inside cash_stock_purchases, so it is reported for
--                            visibility and is NOT deducted a second time)
--   net_cash                 cash_collected - wages - operating expenses - stock purchases
--   net_profit               now the same cash figure, so every existing screen
--                            stops showing accrual profit
-- Safe to re-run.

CREATE OR REPLACE FUNCTION public.financial_report(
  _tenant_id UUID,
  _start_date DATE,
  _end_date DATE,
  _hall_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  report JSONB;
BEGIN
  IF _end_date < _start_date THEN
    RAISE EXCEPTION 'INVALID_REPORT_DATE_RANGE' USING ERRCODE = '22023';
  END IF;
  IF NOT public.tenant_accessible(_tenant_id) THEN
    RAISE EXCEPTION 'TENANT_ACCESS_DENIED' USING ERRCODE = '42501';
  END IF;
  IF _hall_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.halls h WHERE h.tenant_id = _tenant_id AND h.id = _hall_id
  ) THEN
    RAISE EXCEPTION 'HALL_NOT_FOUND' USING ERRCODE = '22023';
  END IF;

  WITH booked AS (
    SELECT b.id, b.hall_id, b.total_price, b.total_paid, b.remaining_balance
    FROM public.bookings b
    WHERE b.tenant_id = _tenant_id
      AND b.event_date >= _start_date AND b.event_date <= _end_date
      AND b.status <> 'cancelled'
      AND (_hall_id IS NULL OR b.hall_id = _hall_id)
  ),
  booking_revenue AS (
    SELECT COALESCE(sum(total_price),0)::NUMERIC(14,2) AS revenue,
           COALESCE(sum(remaining_balance),0)::NUMERIC(14,2) AS receivables
    FROM booked
  ),
  all_outstanding AS (
    -- Money still owed to him across every open booking, not only the ones
    -- whose event falls inside the period: an unpaid balance on next month's
    -- wedding is still money he is waiting for.
    SELECT COALESCE(sum(b.remaining_balance),0)::NUMERIC(14,2) AS total
    FROM public.bookings b
    WHERE b.tenant_id = _tenant_id
      AND b.status <> 'cancelled'
      AND b.remaining_balance > 0
      AND (_hall_id IS NULL OR b.hall_id = _hall_id)
  ),
  collected AS (
    SELECT COALESCE(sum(p.amount),0)::NUMERIC(14,2) AS collected
    FROM public.booking_payments p
    JOIN public.bookings b ON b.id = p.booking_id AND b.tenant_id = p.tenant_id
    WHERE p.tenant_id = _tenant_id AND p.status = 'confirmed'
      AND p.payment_date >= _start_date::TIMESTAMPTZ
      AND p.payment_date < (_end_date + 1)::TIMESTAMPTZ
      AND (_hall_id IS NULL OR b.hall_id = _hall_id)
  ),
  operating AS (
    SELECT COALESCE(sum(e.amount),0)::NUMERIC(14,2) AS total
    FROM public.expenses e
    LEFT JOIN public.bookings b ON b.id = e.booking_id AND b.tenant_id = e.tenant_id
    WHERE e.tenant_id = _tenant_id AND e.expense_date >= _start_date AND e.expense_date <= _end_date
      AND (_hall_id IS NULL OR COALESCE(e.hall_id,b.hall_id) = _hall_id)
  ),
  labor AS (
    SELECT (COALESCE(sum(amount) FILTER (WHERE payment_type <> 'deduction'),0)
      - COALESCE(sum(amount) FILTER (WHERE payment_type = 'deduction'),0))::NUMERIC(14,2) AS total
    FROM public.worker_payments
    WHERE tenant_id = _tenant_id AND payment_date >= _start_date AND payment_date <= _end_date
      AND _hall_id IS NULL
  ),
  event_items AS (
    SELECT COALESCE(sum(i.quantity_consumed * i.purchase_unit_price),0)::NUMERIC(14,2) AS consumed,
           COALESCE(sum(i.waste_cost),0)::NUMERIC(14,2) AS waste
    FROM public.booking_items i
    JOIN public.bookings b ON b.id = i.booking_id AND b.tenant_id = i.tenant_id
    WHERE i.tenant_id = _tenant_id AND b.event_date >= _start_date AND b.event_date <= _end_date
      AND b.status <> 'cancelled' AND i.responsibility = 'tenant'
      AND (_hall_id IS NULL OR b.hall_id = _hall_id)
  ),
  stock AS (
    SELECT COALESCE(sum(abs(m.quantity_delta) * m.unit_cost) FILTER (WHERE m.movement_type = 'consumption'),0)::NUMERIC(14,2) AS consumed,
           COALESCE(sum(abs(m.quantity_delta) * m.unit_cost) FILTER (WHERE m.movement_type = 'waste'),0)::NUMERIC(14,2) AS waste,
           COALESCE(sum(abs(m.quantity_delta) * m.unit_cost) FILTER (WHERE m.movement_type = 'purchase'),0)::NUMERIC(14,2) AS purchases
    FROM public.inventory_movements m
    LEFT JOIN public.bookings b ON b.id = m.booking_id AND b.tenant_id = m.tenant_id
    WHERE m.tenant_id = _tenant_id
      AND m.movement_date >= _start_date::TIMESTAMPTZ
      AND m.movement_date < (_end_date + 1)::TIMESTAMPTZ
      AND (_hall_id IS NULL OR b.hall_id = _hall_id)
  ),
  cash AS (
    SELECT (collected.collected - labor.total - operating.total - stock.purchases)::NUMERIC(14,2) AS net_cash
    FROM collected, labor, operating, stock
  )
  SELECT jsonb_build_object(
    'booking_revenue', booking_revenue.revenue,
    'collected_payments', collected.collected,
    'outstanding_receivables', all_outstanding.total,
    'period_receivables', booking_revenue.receivables,
    'operating_expenses', operating.total,
    'worker_costs', labor.total,
    'drinks_cake_costs', event_items.consumed,
    'inventory_costs', stock.consumed,
    'actual_waste_costs', (event_items.waste + stock.waste),
    'cash_collected', collected.collected,
    'cash_wages_paid', labor.total,
    'cash_operating_expenses', operating.total,
    'cash_stock_purchases', stock.purchases,
    'cash_waste_value', (event_items.waste + stock.waste),
    'net_cash', cash.net_cash,
    'net_profit', cash.net_cash,
    'period_start', _start_date,
    'period_end', _end_date,
    'hall_id', _hall_id
  ) INTO report
  FROM booking_revenue, all_outstanding, collected, operating, labor, event_items, stock, cash;
  RETURN report;
END;
$$;
REVOKE ALL ON FUNCTION public.financial_report(UUID, DATE, DATE, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.financial_report(UUID, DATE, DATE, UUID) TO authenticated, service_role;
