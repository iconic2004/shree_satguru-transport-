-- ============================================================================
-- Migration 00014: Loading/unloading operations and monthly payroll
-- Shree Satguru Transport Management System
--
--  1. create_loading_operation / complete_loading_operation (atomic)
--  2. Payroll workflow: generate_payroll -> approve_payroll -> settle
--     (cancel_payroll_period for draft/review periods)
--
-- Requires 00013. Functions run AS THE CALLER (RLS still applies) and check
-- the caller's role themselves. Safe to re-run (idempotent).
-- ============================================================================

-- ============================================================================
-- 1. Loading / unloading
-- ============================================================================
CREATE OR REPLACE FUNCTION public.create_loading_operation(
  p_operation_type TEXT,
  p_operation_date DATE,
  p_vehicle_id     UUID,
  p_driver_id      UUID DEFAULT NULL,
  p_warehouse_id   UUID DEFAULT NULL,
  p_dispatch_id    UUID DEFAULT NULL,
  p_remarks        TEXT DEFAULT NULL,
  p_goods          UUID[] DEFAULT '{}',
  p_staff          UUID[] DEFAULT '{}'
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_id    UUID;
  v_found INTEGER := 0;
  g       RECORD;
BEGIN
  IF NOT public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'warehouse_staff']) THEN
    RAISE EXCEPTION 'You do not have permission to create loading operations' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_operation_type NOT IN ('loading', 'unloading') THEN
    RAISE EXCEPTION 'Operation type must be loading or unloading' USING ERRCODE = 'check_violation';
  END IF;
  IF p_vehicle_id IS NULL THEN
    RAISE EXCEPTION 'Select the vehicle' USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO public.loading_unloading_operations
    (operation_type, operation_date, vehicle_id, driver_id, warehouse_id, dispatch_id, status, remarks,
     responsible_employee, created_by)
  VALUES
    (p_operation_type::public.operation_type, COALESCE(p_operation_date, (now() AT TIME ZONE 'Asia/Kolkata')::date),
     p_vehicle_id, p_driver_id, p_warehouse_id, p_dispatch_id, 'scheduled', NULLIF(btrim(COALESCE(p_remarks, '')), ''),
     auth.uid(), auth.uid())
  RETURNING id INTO v_id;

  FOR g IN SELECT * FROM public.goods_receipts WHERE id = ANY (COALESCE(p_goods, '{}'::UUID[])) LOOP
    v_found := v_found + 1;
    INSERT INTO public.loading_unloading_items
      (operation_id, goods_receipt_id, invoice_number, challan_number, expected_quantity, weight_kg)
    VALUES (v_id, g.id, g.invoice_number, g.challan_number, COALESCE(g.quantity, 0), COALESCE(g.weight_kg, 0));
  END LOOP;
  IF v_found <> (SELECT count(DISTINCT x) FROM unnest(COALESCE(p_goods, '{}'::UUID[])) AS x) THEN
    RAISE EXCEPTION 'Some selected goods could not be found' USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO public.loading_unloading_staff (operation_id, staff_member_id, role)
  SELECT v_id, s.id, CASE WHEN p_operation_type = 'loading' THEN 'loader' ELSE 'unloader' END
    FROM public.staff_members s
   WHERE s.id = ANY (COALESCE(p_staff, '{}'::UUID[]));

  RETURN v_id;
END;
$$;

-- p_actuals: [{"item_id": "...", "actual_quantity": 10, "damaged_quantity": 0}, ...]
CREATE OR REPLACE FUNCTION public.complete_loading_operation(p_operation_id UUID, p_actuals JSONB DEFAULT '[]')
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  op  RECORD;
  a   JSONB;
  v_actual  NUMERIC;
  v_damaged NUMERIC;
  v_expected NUMERIC;
BEGIN
  IF NOT public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'warehouse_staff']) THEN
    RAISE EXCEPTION 'You do not have permission to complete loading operations' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO op FROM public.loading_unloading_operations WHERE id = p_operation_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Operation not found'; END IF;
  IF op.status <> 'in_progress' THEN
    RAISE EXCEPTION 'Only an operation in progress can be completed (this one is %)', op.status USING ERRCODE = 'check_violation';
  END IF;

  FOR a IN SELECT * FROM jsonb_array_elements(COALESCE(p_actuals, '[]'::JSONB)) LOOP
    v_actual  := COALESCE((a->>'actual_quantity')::NUMERIC, 0);
    v_damaged := COALESCE((a->>'damaged_quantity')::NUMERIC, 0);
    IF v_actual < 0 OR v_damaged < 0 THEN
      RAISE EXCEPTION 'Quantities cannot be negative' USING ERRCODE = 'check_violation';
    END IF;
    SELECT expected_quantity INTO v_expected FROM public.loading_unloading_items
     WHERE id = (a->>'item_id')::UUID AND operation_id = p_operation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Item does not belong to this operation'; END IF;
    UPDATE public.loading_unloading_items
       SET actual_quantity  = v_actual,
           damaged_quantity = v_damaged,
           missing_quantity = GREATEST(v_expected - v_actual, 0),
           excess_quantity  = GREATEST(v_actual - v_expected, 0)
     WHERE id = (a->>'item_id')::UUID;
  END LOOP;

  UPDATE public.loading_unloading_operations
     SET status = 'completed',
         completion_time = (now() AT TIME ZONE 'Asia/Kolkata')::time
   WHERE id = p_operation_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_loading_operation(text, date, uuid, uuid, uuid, uuid, text, uuid[], uuid[]) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.complete_loading_operation(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_loading_operation(text, date, uuid, uuid, uuid, uuid, text, uuid[], uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.complete_loading_operation(uuid, jsonb) TO authenticated;

-- ============================================================================
-- 2. Payroll
--    draft  --generate-->  review  --approve-->  approved  --settle (per entry)
--    draft/review --cancel--> cancelled
-- ============================================================================

-- Outstanding (approved, not yet recovered) advance balance of one person
CREATE OR REPLACE FUNCTION public.outstanding_advances(p_driver_id UUID, p_staff_id UUID, p_until DATE)
RETURNS NUMERIC
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  SELECT COALESCE(SUM(COALESCE(remaining_amount, amount - applied_amount)), 0)
    FROM public.staff_advances
   WHERE approval_status = 'approved'
     AND advance_date <= p_until
     AND ((p_driver_id IS NOT NULL AND driver_id = p_driver_id)
       OR (p_staff_id IS NOT NULL AND staff_member_id = p_staff_id))
     AND COALESCE(remaining_amount, amount - applied_amount) > 0;
$$;

CREATE OR REPLACE FUNCTION public.generate_payroll(p_period_id UUID)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  per        RECORD;
  p          RECORD;
  v_days     INTEGER;
  v_present  NUMERIC;
  v_half     NUMERIC;
  v_unpaid   NUMERIC;
  v_trips    INTEGER;
  v_gross    NUMERIC;
  v_adv      NUMERIC;
  v_basis    TEXT;
  v_count    INTEGER := 0;
BEGIN
  IF NOT public.is_accountant(auth.uid()) THEN
    RAISE EXCEPTION 'Only accounts staff can generate payroll' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO per FROM public.payroll_periods WHERE id = p_period_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll period not found'; END IF;
  IF per.status NOT IN ('draft', 'review') THEN
    RAISE EXCEPTION 'Payroll for this period is already % and cannot be regenerated', per.status USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM public.payroll_entries WHERE payroll_period_id = p_period_id AND amount_paid > 0) THEN
    RAISE EXCEPTION 'Some salaries in this period are already paid' USING ERRCODE = 'check_violation';
  END IF;

  DELETE FROM public.payroll_entries WHERE payroll_period_id = p_period_id;
  v_days := per.end_date - per.start_date + 1;

  -- Drivers
  FOR p IN SELECT * FROM public.drivers WHERE employment_status IN ('active', 'on_leave') LOOP
    SELECT COALESCE(SUM(CASE WHEN status = 'present' THEN 1 ELSE 0 END), 0),
           COALESCE(SUM(CASE WHEN status = 'half_day' THEN 1 ELSE 0 END), 0),
           COALESCE(SUM(CASE WHEN status IN ('absent', 'leave') THEN 1 WHEN status = 'half_day' THEN 0.5 ELSE 0 END), 0)
      INTO v_present, v_half, v_unpaid
      FROM public.driver_attendance
     WHERE driver_id = p.id AND attendance_date BETWEEN per.start_date AND per.end_date;

    IF p.salary_type = 'monthly' THEN
      v_gross := GREATEST(round(COALESCE(p.monthly_salary, 0) - COALESCE(p.monthly_salary, 0) / v_days * v_unpaid, 2), 0);
      v_basis := 'Monthly ' || COALESCE(p.monthly_salary, 0) || CASE WHEN v_unpaid > 0 THEN ' less ' || v_unpaid || ' unpaid day(s)' ELSE '' END;
    ELSIF p.salary_type = 'daily' THEN
      v_gross := round(COALESCE(p.daily_wage, 0) * (v_present + 0.5 * v_half), 2);
      v_basis := 'Daily ' || COALESCE(p.daily_wage, 0) || ' x ' || (v_present + 0.5 * v_half) || ' day(s)';
    ELSIF p.salary_type = 'trip_based' THEN
      SELECT count(*) INTO v_trips FROM public.dispatches
       WHERE driver_id = p.id AND status = 'completed' AND dispatch_date BETWEEN per.start_date AND per.end_date;
      v_gross := round(COALESCE(p.trip_rate, 0) * v_trips, 2);
      v_basis := 'Trip rate ' || COALESCE(p.trip_rate, 0) || ' x ' || v_trips || ' completed trip(s)';
    ELSE
      v_gross := 0;
      v_basis := 'Custom pay: enter manually';
    END IF;

    v_adv := LEAST(public.outstanding_advances(p.id, NULL, per.end_date), v_gross);
    IF v_gross > 0 OR p.salary_type = 'custom' THEN
      INSERT INTO public.payroll_entries (payroll_period_id, driver_id, staff_type, gross_earnings, total_advances_applied,
                                          total_deductions, net_payable, outstanding_amount, payment_status, remarks)
      VALUES (p_period_id, p.id, 'driver', v_gross, v_adv, 0, v_gross - v_adv, v_gross - v_adv, 'unpaid', v_basis);
      v_count := v_count + 1;
    END IF;
  END LOOP;

  -- Other staff (paid by daily wage)
  FOR p IN SELECT * FROM public.staff_members WHERE employment_status IN ('active', 'on_leave') LOOP
    SELECT COALESCE(SUM(CASE WHEN status = 'present' THEN 1 ELSE 0 END), 0),
           COALESCE(SUM(CASE WHEN status = 'half_day' THEN 1 ELSE 0 END), 0)
      INTO v_present, v_half
      FROM public.staff_attendance
     WHERE staff_member_id = p.id AND attendance_date BETWEEN per.start_date AND per.end_date;
    v_gross := round(COALESCE(p.daily_wage, 0) * (v_present + 0.5 * v_half), 2);
    IF v_gross > 0 THEN
      v_adv := LEAST(public.outstanding_advances(NULL, p.id, per.end_date), v_gross);
      INSERT INTO public.payroll_entries (payroll_period_id, staff_member_id, staff_type, gross_earnings, total_advances_applied,
                                          total_deductions, net_payable, outstanding_amount, payment_status, remarks)
      VALUES (p_period_id, p.id, p.staff_type, v_gross, v_adv, 0, v_gross - v_adv, v_gross - v_adv, 'unpaid',
              'Daily ' || COALESCE(p.daily_wage, 0) || ' x ' || (v_present + 0.5 * v_half) || ' day(s)');
      v_count := v_count + 1;
    END IF;
  END LOOP;

  UPDATE public.payroll_periods SET status = 'review' WHERE id = p_period_id;
  RETURN v_count;
END;
$$;

-- Adjust one entry while its period is under review
CREATE OR REPLACE FUNCTION public.adjust_payroll_entry(p_entry_id UUID, p_gross NUMERIC, p_deductions NUMERIC, p_remarks TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  e   RECORD;
  v_status public.payroll_status;
  v_adv NUMERIC;
  v_net NUMERIC;
BEGIN
  IF NOT public.is_accountant(auth.uid()) THEN
    RAISE EXCEPTION 'Only accounts staff can adjust payroll' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO e FROM public.payroll_entries WHERE id = p_entry_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll entry not found'; END IF;
  SELECT status INTO v_status FROM public.payroll_periods WHERE id = e.payroll_period_id;
  IF v_status NOT IN ('draft', 'review') THEN
    RAISE EXCEPTION 'This payroll is already approved and cannot be changed' USING ERRCODE = 'check_violation';
  END IF;
  IF p_gross < 0 OR p_deductions < 0 THEN
    RAISE EXCEPTION 'Amounts cannot be negative' USING ERRCODE = 'check_violation';
  END IF;

  IF p_deductions > p_gross THEN
    RAISE EXCEPTION 'Deductions cannot be more than the gross pay' USING ERRCODE = 'check_violation';
  END IF;

  -- Recover outstanding advances from what is left after deductions
  v_adv := LEAST(p_gross - p_deductions,
                 public.outstanding_advances(e.driver_id, e.staff_member_id,
                   (SELECT end_date FROM public.payroll_periods WHERE id = e.payroll_period_id)));
  v_net := p_gross - p_deductions - v_adv;

  UPDATE public.payroll_entries
     SET gross_earnings = round(p_gross, 2),
         total_deductions = round(p_deductions, 2),
         total_advances_applied = round(v_adv, 2),
         net_payable = round(v_net, 2),
         outstanding_amount = round(v_net, 2),
         remarks = COALESCE(NULLIF(btrim(COALESCE(p_remarks, '')), ''), e.remarks)
   WHERE id = p_entry_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.approve_payroll(p_period_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  per   RECORD;
  e     RECORD;
  a     RECORD;
  v_left NUMERIC;
  v_take NUMERIC;
  v_rem  NUMERIC;
BEGIN
  IF NOT public.is_accountant(auth.uid()) THEN
    RAISE EXCEPTION 'Only accounts staff can approve payroll' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO per FROM public.payroll_periods WHERE id = p_period_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll period not found'; END IF;
  IF per.status <> 'review' THEN
    RAISE EXCEPTION 'Generate the payroll before approving it (this period is %)', per.status USING ERRCODE = 'check_violation';
  END IF;

  -- Recover advances, oldest first
  FOR e IN SELECT * FROM public.payroll_entries WHERE payroll_period_id = p_period_id AND total_advances_applied > 0 LOOP
    v_left := e.total_advances_applied;
    FOR a IN
      SELECT * FROM public.staff_advances
       WHERE approval_status = 'approved'
         AND advance_date <= per.end_date
         AND ((e.driver_id IS NOT NULL AND driver_id = e.driver_id)
           OR (e.staff_member_id IS NOT NULL AND staff_member_id = e.staff_member_id))
         AND COALESCE(remaining_amount, amount - applied_amount) > 0
       ORDER BY advance_date, created_at
       FOR UPDATE
    LOOP
      EXIT WHEN v_left <= 0;
      v_rem  := COALESCE(a.remaining_amount, a.amount - a.applied_amount);
      v_take := LEAST(v_rem, v_left);
      UPDATE public.staff_advances
         SET applied_amount   = applied_amount + v_take,
             remaining_amount = v_rem - v_take,
             status = CASE WHEN v_rem - v_take <= 0 THEN 'fully_applied'::public.advance_status
                           ELSE 'partially_applied'::public.advance_status END
       WHERE id = a.id;
      v_left := v_left - v_take;
    END LOOP;
    IF v_left > 0 THEN
      -- Advances changed since generation: recover only what is left
      UPDATE public.payroll_entries
         SET total_advances_applied = total_advances_applied - v_left,
             net_payable = net_payable + v_left,
             outstanding_amount = outstanding_amount + v_left
       WHERE id = e.id;
    END IF;
  END LOOP;

  -- Nothing to pay -> settled
  UPDATE public.payroll_entries SET payment_status = 'paid'
   WHERE payroll_period_id = p_period_id AND outstanding_amount <= 0;

  UPDATE public.payroll_periods SET status = 'approved', approved_by = auth.uid() WHERE id = p_period_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_payroll_period(p_period_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  per RECORD;
BEGIN
  IF NOT public.is_accountant(auth.uid()) THEN
    RAISE EXCEPTION 'Only accounts staff can cancel payroll' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO per FROM public.payroll_periods WHERE id = p_period_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll period not found'; END IF;
  IF per.status NOT IN ('draft', 'review') THEN
    RAISE EXCEPTION 'An approved payroll cannot be cancelled' USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM public.payroll_entries WHERE payroll_period_id = p_period_id;
  UPDATE public.payroll_periods SET status = 'cancelled' WHERE id = p_period_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.outstanding_advances(uuid, uuid, date) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.generate_payroll(uuid), public.approve_payroll(uuid), public.cancel_payroll_period(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.adjust_payroll_entry(uuid, numeric, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.outstanding_advances(uuid, uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.generate_payroll(uuid), public.approve_payroll(uuid), public.cancel_payroll_period(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.adjust_payroll_entry(uuid, numeric, numeric, text) TO authenticated;

-- Periods for the same dates must not overlap (cancelled ones excepted)
CREATE OR REPLACE FUNCTION public.check_payroll_period_overlap()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.status <> 'cancelled' AND EXISTS (
    SELECT 1 FROM public.payroll_periods
     WHERE id <> NEW.id AND status <> 'cancelled'
       AND daterange(start_date, end_date, '[]') && daterange(NEW.start_date, NEW.end_date, '[]')
  ) THEN
    RAISE EXCEPTION 'Another payroll period already covers some of these dates' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_check_payroll_period_overlap ON public.payroll_periods;
CREATE TRIGGER trg_check_payroll_period_overlap
  BEFORE INSERT OR UPDATE OF start_date, end_date, status ON public.payroll_periods
  FOR EACH ROW EXECUTE FUNCTION public.check_payroll_period_overlap();

-- Salaries can only be paid once their period is approved
CREATE OR REPLACE FUNCTION public.check_payroll_payment_allowed()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_status public.payroll_status;
BEGIN
  IF NEW.amount_paid IS DISTINCT FROM OLD.amount_paid THEN
    SELECT status INTO v_status FROM public.payroll_periods WHERE id = NEW.payroll_period_id;
    IF v_status NOT IN ('approved', 'finalized') THEN
      RAISE EXCEPTION 'Approve the payroll period before settling salaries' USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_check_payroll_payment_allowed ON public.payroll_entries;
CREATE TRIGGER trg_check_payroll_payment_allowed
  BEFORE UPDATE OF amount_paid ON public.payroll_entries
  FOR EACH ROW EXECUTE FUNCTION public.check_payroll_payment_allowed();

NOTIFY pgrst, 'reload schema';
