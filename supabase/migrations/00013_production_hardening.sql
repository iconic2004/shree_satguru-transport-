-- ============================================================================
-- Migration 00013: Production hardening
-- Shree Satguru Transport Management System
--
--  1. Lock internal helper functions away from anonymous callers
--  2. Read access that matches what each role's screens show
--  3. Salary data no longer readable by every logged-in user
--  4. Goods entry can create its party customer without the secret key
--  5. KM & fuel data visible to Admin / Owner only
--  6. KM-log trigger fixes (driver deletion, odometer typo correction)
--  7. Atomic dispatch workflow: plan -> start -> complete / cancel
--  8. Delivery outcome updates goods and dispatch items
--  9. One login per driver record
--
-- Requires 00012. ADDITIVE / REPLACING ONLY: no data is deleted.
-- Safe to re-run (idempotent).
-- ============================================================================

-- ============================================================================
-- 1. Helper functions: authenticated users only
--    (Supabase grants EXECUTE on public functions to anon by default, which
--    let anyone look up any user's role via /rest/v1/rpc/get_user_role.)
-- ============================================================================
REVOKE EXECUTE ON FUNCTION
  public.get_user_role(uuid),
  public.is_active_user(uuid),
  public.has_active_role(uuid, text[]),
  public.is_super_admin(uuid),
  public.is_admin_or_super(uuid),
  public.is_operational(uuid),
  public.is_accountant(uuid)
FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION
  public.is_active_user(uuid),
  public.has_active_role(uuid, text[]),
  public.is_super_admin(uuid),
  public.is_admin_or_super(uuid),
  public.is_operational(uuid),
  public.is_accountant(uuid)
TO authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.get_user_role(uuid) TO service_role;

-- ============================================================================
-- 2. Read access matching the app's view permissions
-- ============================================================================
-- Warehouse staff (VIEW_DISPATCH / VIEW_DELIVERY) and accountants (reports)
DROP POLICY IF EXISTS "Viewers read dispatches" ON public.dispatches;
CREATE POLICY "Viewers read dispatches"
  ON public.dispatches FOR SELECT TO authenticated
  USING (public.has_active_role(auth.uid(), ARRAY['warehouse_staff', 'accountant']));

DROP POLICY IF EXISTS "Viewers read deliveries" ON public.deliveries;
CREATE POLICY "Viewers read deliveries"
  ON public.deliveries FOR SELECT TO authenticated
  USING (public.has_active_role(auth.uid(), ARRAY['warehouse_staff', 'accountant']));

-- Accountants and labour supervisors (VIEW_ATTENDANCE, muster roll)
DROP POLICY IF EXISTS "Attendance viewers read driver attendance" ON public.driver_attendance;
CREATE POLICY "Attendance viewers read driver attendance"
  ON public.driver_attendance FOR SELECT TO authenticated
  USING (public.has_active_role(auth.uid(), ARRAY['accountant', 'labour_supervisor']));

-- loading_unloading_staff had RLS on and no policy at all
DROP POLICY IF EXISTS "Loading viewers read crew" ON public.loading_unloading_staff;
CREATE POLICY "Loading viewers read crew"
  ON public.loading_unloading_staff FOR SELECT TO authenticated
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'warehouse_staff', 'labour_supervisor']));

DROP POLICY IF EXISTS "Loading managers manage crew" ON public.loading_unloading_staff;
CREATE POLICY "Loading managers manage crew"
  ON public.loading_unloading_staff FOR ALL TO authenticated
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'warehouse_staff']))
  WITH CHECK (public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'warehouse_staff']));

-- Labour supervisors (VIEW_LOADING) could not see loading line items
DROP POLICY IF EXISTS "Loading viewers read items" ON public.loading_unloading_items;
CREATE POLICY "Loading viewers read items"
  ON public.loading_unloading_items FOR SELECT TO authenticated
  USING (public.has_active_role(auth.uid(), ARRAY['labour_supervisor']));

-- ============================================================================
-- 3. Salary data: no longer readable by every active user
--    Drivers see only their own record; all office roles keep access
--    (screens like dispatch, attendance and loading show driver/staff names).
-- ============================================================================
ALTER POLICY "Drivers view own record" ON public.drivers
  USING (
    public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'accountant', 'warehouse_staff', 'labour_supervisor'])
    OR (profile_id = auth.uid() AND public.is_active_user(auth.uid()))
  );

ALTER POLICY "Staff view staff members" ON public.staff_members
  USING (
    public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'accountant', 'warehouse_staff', 'labour_supervisor'])
    OR (profile_id = auth.uid() AND public.is_active_user(auth.uid()))
  );

-- ============================================================================
-- 4. Goods roles may create the party customer of a goods entry
--    (otherwise warehouse / operations staff get "permission denied" when
--    the server has no SUPABASE_SECRET_KEY).
-- ============================================================================
DROP POLICY IF EXISTS "Goods roles create customers" ON public.customers;
CREATE POLICY "Goods roles create customers"
  ON public.customers FOR INSERT TO authenticated
  WITH CHECK (public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'warehouse_staff']));

-- ============================================================================
-- 5. KM & fuel log: Admin / Owner only (as specified by the business owner)
-- ============================================================================
DROP POLICY IF EXISTS "Reporting roles view km logs" ON public.vehicle_km_logs;
DROP POLICY IF EXISTS "Reporting roles view fuel logs" ON public.fuel_logs;
DROP POLICY IF EXISTS "Admins view fuel logs" ON public.fuel_logs;
CREATE POLICY "Admins view fuel logs"
  ON public.fuel_logs FOR SELECT TO authenticated
  USING (public.is_admin_or_super(auth.uid()));
-- ("Admins manage km logs" from 00012 already covers SELECT for admins.)

DROP POLICY IF EXISTS "Reporting roles view odometer photos" ON storage.objects;
DROP POLICY IF EXISTS "Admins view odometer photos" ON storage.objects;
CREATE POLICY "Admins view odometer photos"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'odometer-photos' AND public.is_admin_or_super(auth.uid()));

-- ============================================================================
-- 6. KM-log trigger fixes
--    a) Cascaded updates (e.g. deleting a driver sets driver_id = NULL, or
--       deleting the linked expense) must not hit the Admin check or re-sync.
--    b) Correcting a mistyped reading must be able to LOWER the odometer
--       that the mistake raised.
-- ============================================================================
CREATE OR REPLACE FUNCTION public.recalc_vehicle_odometer(
  p_vehicle_id UUID, p_exclude_log UUID, p_candidate NUMERIC, p_old_reading NUMERIC,
  p_floor NUMERIC  -- fallback when no other reading exists (opening KM of a removed log)
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  current_reading NUMERIC;
  others NUMERIC;
BEGIN
  SELECT current_odometer INTO current_reading FROM public.vehicles WHERE id = p_vehicle_id FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  SELECT MAX(COALESCE(closing_km, opening_km)) INTO others
    FROM public.vehicle_km_logs
   WHERE vehicle_id = p_vehicle_id AND (p_exclude_log IS NULL OR id <> p_exclude_log);

  IF p_old_reading IS NOT NULL AND current_reading = p_old_reading
     AND (p_candidate IS NULL OR p_candidate < p_old_reading) THEN
    -- The odometer came from the reading being corrected / removed:
    -- recompute from what remains (GREATEST ignores NULLs). Only when no
    -- other reading exists fall back to the removed log's opening KM, then
    -- to the current value.
    UPDATE public.vehicles
       SET current_odometer = COALESCE(GREATEST(others, p_candidate), p_floor, current_reading)
     WHERE id = p_vehicle_id;
  ELSIF p_candidate IS NOT NULL THEN
    UPDATE public.vehicles
       SET current_odometer = GREATEST(COALESCE(current_reading, 0), p_candidate)
     WHERE id = p_vehicle_id;
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.recalc_vehicle_odometer(uuid, uuid, numeric, numeric, numeric) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.sync_vehicle_km_log()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- (a) Called from another trigger / FK action: only link columns changed.
  IF pg_trigger_depth() > 1 THEN
    RETURN NEW;
  END IF;

  -- An update that only touches the link columns must not re-sync anything.
  IF TG_OP = 'UPDATE'
     AND (NEW.vehicle_id, NEW.driver_id, NEW.log_date, NEW.opening_km, NEW.closing_km,
          NEW.diesel_litres, NEW.fuel_amount, NEW.opening_photo_path, NEW.closing_photo_path, NEW.remarks)
         IS NOT DISTINCT FROM
         (OLD.vehicle_id, OLD.driver_id, OLD.log_date, OLD.opening_km, OLD.closing_km,
          OLD.diesel_litres, OLD.fuel_amount, OLD.opening_photo_path, OLD.closing_photo_path, OLD.remarks)
  THEN
    RETURN NEW;
  END IF;

  IF NOT public.is_admin_or_super(auth.uid()) THEN
    RAISE EXCEPTION 'Only Admin / Owner can record daily KM and fuel logs'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- fuel_logs: one row per daily log that has any diesel recorded
  IF NEW.diesel_litres > 0 OR NEW.fuel_amount > 0 THEN
    IF NEW.fuel_log_id IS NULL THEN
      INSERT INTO public.fuel_logs (vehicle_id, driver_id, log_date, fuel_type, quantity_liters, amount, odometer_reading, created_by)
      VALUES (NEW.vehicle_id, NEW.driver_id, NEW.log_date, 'diesel', NEW.diesel_litres, NEW.fuel_amount,
              COALESCE(NEW.closing_km, NEW.opening_km), NEW.created_by)
      RETURNING id INTO NEW.fuel_log_id;
    ELSE
      UPDATE public.fuel_logs
         SET vehicle_id = NEW.vehicle_id, driver_id = NEW.driver_id, log_date = NEW.log_date,
             quantity_liters = NEW.diesel_litres, amount = NEW.fuel_amount,
             odometer_reading = COALESCE(NEW.closing_km, NEW.opening_km)
       WHERE id = NEW.fuel_log_id;
    END IF;
  ELSE
    NEW.fuel_log_id := NULL; -- unlink; deleted by the AFTER trigger
  END IF;

  -- expenses: expenses.amount must be > 0
  IF NEW.fuel_amount > 0 THEN
    IF NEW.expense_id IS NULL THEN
      INSERT INTO public.expenses (expense_date, category, amount, payment_method, vehicle_id, driver_id, vendor, description, entered_by)
      VALUES (NEW.log_date, 'diesel_fuel', NEW.fuel_amount, 'cash', NEW.vehicle_id, NEW.driver_id, 'Fuel & KM Log',
              'Daily fuel log: ' || NEW.diesel_litres || ' L', NEW.created_by)
      RETURNING id INTO NEW.expense_id;
    ELSE
      UPDATE public.expenses
         SET expense_date = NEW.log_date, amount = NEW.fuel_amount, vehicle_id = NEW.vehicle_id,
             driver_id = NEW.driver_id, description = 'Daily fuel log: ' || NEW.diesel_litres || ' L'
       WHERE id = NEW.expense_id;
    END IF;
  ELSE
    NEW.expense_id := NULL; -- unlink; deleted by the AFTER trigger
  END IF;

  -- (b) Odometer: advances normally, and can come back down when the
  --     reading that set it is corrected.
  IF TG_OP = 'UPDATE' AND OLD.vehicle_id IS DISTINCT FROM NEW.vehicle_id THEN
    PERFORM public.recalc_vehicle_odometer(OLD.vehicle_id, OLD.id, NULL, COALESCE(OLD.closing_km, OLD.opening_km), OLD.opening_km);
  END IF;
  PERFORM public.recalc_vehicle_odometer(
    NEW.vehicle_id,
    NEW.id,
    COALESCE(NEW.closing_km, NEW.opening_km),
    CASE WHEN TG_OP = 'UPDATE' AND OLD.vehicle_id = NEW.vehicle_id THEN COALESCE(OLD.closing_km, OLD.opening_km) END,
    NEW.opening_km
  );

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.cleanup_vehicle_km_log()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF OLD.expense_id IS NOT NULL
     AND (TG_OP = 'DELETE' OR NEW.expense_id IS DISTINCT FROM OLD.expense_id) THEN
    DELETE FROM public.expenses WHERE id = OLD.expense_id;
  END IF;
  IF OLD.fuel_log_id IS NOT NULL
     AND (TG_OP = 'DELETE' OR NEW.fuel_log_id IS DISTINCT FROM OLD.fuel_log_id) THEN
    DELETE FROM public.fuel_logs WHERE id = OLD.fuel_log_id;
  END IF;
  IF TG_OP = 'DELETE' THEN
    PERFORM public.recalc_vehicle_odometer(OLD.vehicle_id, OLD.id, NULL, COALESCE(OLD.closing_km, OLD.opening_km), OLD.opening_km);
  END IF;
  RETURN NULL;
END;
$$;

-- ============================================================================
-- 7. Dispatch workflow (atomic; runs as the caller, so RLS still applies)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.plan_dispatch(
  p_dispatch_number     TEXT,
  p_vehicle_id          UUID,
  p_driver_id           UUID,
  p_cargo_weight_kg     NUMERIC,
  p_capacity_pct        NUMERIC,
  p_planned_distance_km NUMERIC,
  p_planned_cost        NUMERIC,
  p_stops               TEXT[] DEFAULT '{}',
  p_goods               UUID[] DEFAULT '{}'
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_id     UUID;
  v_city   TEXT;
  v_seq    INTEGER := 0;
  v_stop   UUID;
  v_found  INTEGER := 0;
  g        RECORD;
BEGIN
  IF NOT public.is_operational(auth.uid()) THEN
    RAISE EXCEPTION 'Only operations staff can plan dispatches' USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- One open trip per truck and per driver
  IF EXISTS (SELECT 1 FROM public.dispatches WHERE vehicle_id = p_vehicle_id AND status IN ('planned', 'loading', 'in_transit')) THEN
    RAISE EXCEPTION 'This truck already has an open trip. Complete or cancel it first.' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM public.dispatches WHERE driver_id = p_driver_id AND status IN ('planned', 'loading', 'in_transit')) THEN
    RAISE EXCEPTION 'This driver already has an open trip. Complete or cancel it first.' USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO public.dispatches (dispatch_number, dispatch_date, vehicle_id, driver_id, cargo_weight_kg,
                                 capacity_utilization_pct, planned_distance_km, planned_cost, status, created_by)
  VALUES (btrim(p_dispatch_number), (now() AT TIME ZONE 'Asia/Kolkata')::date, p_vehicle_id, p_driver_id,
          COALESCE(p_cargo_weight_kg, 0), COALESCE(p_capacity_pct, 0), COALESCE(p_planned_distance_km, 0),
          COALESCE(p_planned_cost, 0), 'planned', auth.uid())
  RETURNING id INTO v_id;

  FOREACH v_city IN ARRAY COALESCE(p_stops, '{}'::TEXT[]) LOOP
    IF btrim(COALESCE(v_city, '')) <> '' THEN
      v_seq := v_seq + 1;
      INSERT INTO public.dispatch_stops (dispatch_id, stop_sequence, city) VALUES (v_id, v_seq, btrim(v_city));
    END IF;
  END LOOP;

  FOR g IN
    SELECT * FROM public.goods_receipts WHERE id = ANY (COALESCE(p_goods, '{}'::UUID[])) FOR UPDATE
  LOOP
    v_found := v_found + 1;
    IF g.status <> 'available' THEN
      RAISE EXCEPTION 'Goods % is no longer available for dispatch', COALESCE(g.invoice_number, g.party_name, g.id::TEXT)
        USING ERRCODE = 'check_violation';
    END IF;

    -- Stop for the consignment's city (added at the end if not on the route)
    SELECT id INTO v_stop FROM public.dispatch_stops
     WHERE dispatch_id = v_id AND lower(COALESCE(city, '')) = lower(COALESCE(g.delivery_city, ''))
     ORDER BY stop_sequence LIMIT 1;
    IF v_stop IS NULL THEN
      v_seq := v_seq + 1;
      INSERT INTO public.dispatch_stops (dispatch_id, stop_sequence, city, delivery_address, customer_id)
      VALUES (v_id, v_seq, g.delivery_city, g.delivery_address, g.consignee_customer_id)
      RETURNING id INTO v_stop;
    END IF;

    INSERT INTO public.dispatch_items (dispatch_id, dispatch_stop_id, goods_receipt_id, quantity, weight_kg)
    VALUES (v_id, v_stop, g.id, COALESCE(g.quantity, 0), COALESCE(g.weight_kg, 0));

    INSERT INTO public.deliveries (dispatch_id, dispatch_stop_id, driver_id, vehicle_id, customer_id,
                                   destination_address, destination_city, goods_receipt_id, remaining_quantity, status)
    VALUES (v_id, v_stop, p_driver_id, p_vehicle_id, g.consignee_customer_id,
            g.delivery_address, g.delivery_city, g.id, COALESCE(g.quantity, 0), 'assigned');

    UPDATE public.goods_receipts SET status = 'reserved' WHERE id = g.id;
  END LOOP;

  IF v_found <> (SELECT count(DISTINCT x) FROM unnest(COALESCE(p_goods, '{}'::UUID[])) AS x) THEN
    RAISE EXCEPTION 'Some selected goods could not be found' USING ERRCODE = 'check_violation';
  END IF;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.start_dispatch(p_dispatch_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  d RECORD;
BEGIN
  IF NOT public.is_operational(auth.uid()) THEN
    RAISE EXCEPTION 'Only operations staff can start a trip' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO d FROM public.dispatches WHERE id = p_dispatch_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Dispatch not found'; END IF;
  IF d.status NOT IN ('planned', 'loading') THEN
    RAISE EXCEPTION 'Only a planned trip can be started (this one is %)', d.status USING ERRCODE = 'check_violation';
  END IF;

  UPDATE public.dispatches SET status = 'in_transit', actual_departure = now() WHERE id = p_dispatch_id;
  UPDATE public.deliveries SET status = 'in_transit'
   WHERE dispatch_id = p_dispatch_id AND status IN ('pending', 'assigned', 'loaded');
  UPDATE public.dispatch_items SET status = 'in_transit'
   WHERE dispatch_id = p_dispatch_id AND status IN ('assigned', 'loaded');
  UPDATE public.goods_receipts SET status = 'dispatched'
   WHERE id IN (SELECT goods_receipt_id FROM public.dispatch_items WHERE dispatch_id = p_dispatch_id)
     AND status IN ('reserved', 'available', 'partially_dispatched');
  UPDATE public.vehicles SET status = 'on_trip'
   WHERE id = d.vehicle_id AND status IN ('available', 'assigned');
END;
$$;

CREATE OR REPLACE FUNCTION public.complete_dispatch(p_dispatch_id UUID)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  d RECORD;
  v_open INTEGER;
BEGIN
  IF NOT public.is_operational(auth.uid()) THEN
    RAISE EXCEPTION 'Only operations staff can complete a trip' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO d FROM public.dispatches WHERE id = p_dispatch_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Dispatch not found'; END IF;
  IF d.status <> 'in_transit' THEN
    RAISE EXCEPTION 'Only a trip that is in transit can be completed (this one is %)', d.status USING ERRCODE = 'check_violation';
  END IF;

  -- Anything not delivered is marked failed so it can be rescheduled from
  -- the Deliveries page (which returns the goods to the godown).
  UPDATE public.deliveries
     SET status = 'failed',
         failure_reason = COALESCE(failure_reason, 'Not delivered on trip ' || d.dispatch_number)
   WHERE dispatch_id = p_dispatch_id AND status IN ('pending', 'assigned', 'loaded', 'in_transit');
  GET DIAGNOSTICS v_open = ROW_COUNT;

  UPDATE public.dispatches SET status = 'completed', actual_arrival = now() WHERE id = p_dispatch_id;
  UPDATE public.vehicles SET status = 'available' WHERE id = d.vehicle_id AND status = 'on_trip';
  RETURN v_open;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_dispatch(p_dispatch_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  d RECORD;
BEGIN
  IF NOT public.is_operational(auth.uid()) THEN
    RAISE EXCEPTION 'Only operations staff can cancel a trip' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO d FROM public.dispatches WHERE id = p_dispatch_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Dispatch not found'; END IF;
  IF d.status NOT IN ('draft', 'planned', 'loading') THEN
    RAISE EXCEPTION 'Only a trip that has not started can be cancelled (this one is %)', d.status USING ERRCODE = 'check_violation';
  END IF;

  -- Return reserved goods to the godown, then drop the planned deliveries.
  UPDATE public.goods_receipts SET status = 'available'
   WHERE id IN (SELECT goods_receipt_id FROM public.dispatch_items WHERE dispatch_id = p_dispatch_id)
     AND status = 'reserved';
  DELETE FROM public.deliveries WHERE dispatch_id = p_dispatch_id AND status IN ('pending', 'assigned', 'loaded');
  DELETE FROM public.dispatch_items WHERE dispatch_id = p_dispatch_id;
  UPDATE public.dispatches SET status = 'cancelled' WHERE id = p_dispatch_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.plan_dispatch(text, uuid, uuid, numeric, numeric, numeric, numeric, text[], uuid[]) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.start_dispatch(uuid), public.complete_dispatch(uuid), public.cancel_dispatch(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.plan_dispatch(text, uuid, uuid, numeric, numeric, numeric, numeric, text[], uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_dispatch(uuid), public.complete_dispatch(uuid), public.cancel_dispatch(uuid) TO authenticated;

-- ============================================================================
-- 8. Delivery outcome -> goods + dispatch item status
--    (SECURITY DEFINER: a driver recording POD may not update goods directly)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.apply_delivery_outcome()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status IS NOT DISTINCT FROM OLD.status OR NEW.goods_receipt_id IS NULL THEN
    RETURN NULL;
  END IF;

  -- A delivered status that is undone (e.g. the POD save failed and the
  -- screen rolled the delivery back) puts the goods back on the truck.
  IF OLD.status = 'delivered' AND NEW.status IN ('pending', 'assigned', 'loaded', 'in_transit') THEN
    UPDATE public.goods_receipts SET status = 'dispatched'
     WHERE id = NEW.goods_receipt_id AND status = 'delivered';
    UPDATE public.dispatch_items SET status = 'in_transit'
     WHERE dispatch_id = NEW.dispatch_id AND goods_receipt_id = NEW.goods_receipt_id AND status = 'delivered';
  ELSIF NEW.status = 'delivered' THEN
    UPDATE public.goods_receipts SET status = 'delivered' WHERE id = NEW.goods_receipt_id;
    UPDATE public.dispatch_items SET status = 'delivered'
     WHERE dispatch_id = NEW.dispatch_id AND goods_receipt_id = NEW.goods_receipt_id;
  ELSIF NEW.status = 'failed' THEN
    UPDATE public.dispatch_items SET status = 'failed'
     WHERE dispatch_id = NEW.dispatch_id AND goods_receipt_id = NEW.goods_receipt_id;
  ELSIF NEW.status = 'returned' THEN
    UPDATE public.dispatch_items SET status = 'returned'
     WHERE dispatch_id = NEW.dispatch_id AND goods_receipt_id = NEW.goods_receipt_id;
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_apply_delivery_outcome ON public.deliveries;
CREATE TRIGGER trg_apply_delivery_outcome
  AFTER UPDATE OF status ON public.deliveries
  FOR EACH ROW EXECUTE FUNCTION public.apply_delivery_outcome();

-- ============================================================================
-- 9. A login can be linked to at most one driver record
-- ============================================================================
CREATE UNIQUE INDEX IF NOT EXISTS uq_drivers_profile_id
  ON public.drivers (profile_id) WHERE profile_id IS NOT NULL;

-- ============================================================================
-- 10. Keep driver <-> vehicle assignment consistent on both tables
--     (the Drivers page writes drivers.assigned_vehicle_id; the Vehicles page
--     reads vehicles.assigned_driver_id). One truck -> one driver.
-- ============================================================================
CREATE OR REPLACE FUNCTION public.sync_driver_vehicle_assignment()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.assigned_vehicle_id IS NOT DISTINCT FROM OLD.assigned_vehicle_id THEN
    RETURN NULL;
  END IF;

  -- Release the truck this driver had before
  IF TG_OP = 'UPDATE' AND OLD.assigned_vehicle_id IS NOT NULL THEN
    UPDATE public.vehicles SET assigned_driver_id = NULL
     WHERE id = OLD.assigned_vehicle_id AND assigned_driver_id = NEW.id;
  END IF;

  IF NEW.assigned_vehicle_id IS NOT NULL THEN
    -- The truck now belongs to this driver only
    UPDATE public.drivers SET assigned_vehicle_id = NULL
     WHERE assigned_vehicle_id = NEW.assigned_vehicle_id AND id <> NEW.id;
    UPDATE public.vehicles SET assigned_driver_id = NEW.id
     WHERE id = NEW.assigned_vehicle_id;
  END IF;
  RETURN NULL;
END;
$$;

-- One-off backfill for assignments made before this trigger existed (if two
-- drivers point at the same truck, the most recently updated one wins).
UPDATE public.vehicles v
   SET assigned_driver_id = d.id
  FROM (SELECT DISTINCT ON (assigned_vehicle_id) id, assigned_vehicle_id
          FROM public.drivers
         WHERE assigned_vehicle_id IS NOT NULL
         ORDER BY assigned_vehicle_id, updated_at DESC) d
 WHERE d.assigned_vehicle_id = v.id
   AND v.assigned_driver_id IS DISTINCT FROM d.id;

DROP TRIGGER IF EXISTS trg_sync_driver_vehicle_assignment ON public.drivers;
CREATE TRIGGER trg_sync_driver_vehicle_assignment
  AFTER INSERT OR UPDATE OF assigned_vehicle_id ON public.drivers
  FOR EACH ROW EXECUTE FUNCTION public.sync_driver_vehicle_assignment();

-- Make the Supabase API pick up the new functions immediately
NOTIFY pgrst, 'reload schema';
