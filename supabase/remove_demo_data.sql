-- ============================================================================
-- REMOVE DEMO DATA (loaded by supabase/seed.sql)
-- Shree Satguru Transport
--
-- HOW TO RUN (once, before going live):
--   1. Take a backup: Supabase Dashboard -> Database -> Backups.
--   2. Run supabase/APPLY_PENDING_UPDATES.sql first if you have not already.
--   3. SQL Editor -> New query -> paste this whole file -> Run.
--   4. The last result lists, per table, how many demo rows were removed and
--      how many were KEPT because your real data uses them.
--
-- WHAT IT DOES
--   * Removes only rows with the fixed demo IDs used by seed.sql
--     (pattern xxxxxxxx-0000-0000-0000-0000000000NN). Real records always have
--     random IDs, so they are never matched.
--   * A demo row that real data depends on (e.g. a demo truck you used on a
--     real trip) is KEPT and reported, never deleted out from under you.
--   * Attendance and unpaid payroll rows saved for demo drivers / staff are
--     removed together with them (the muster screen marks everyone).
--   * Keeps the default godown (warehouse a0000001-...-000000000001 and its
--     bay) because new goods entries are filed there automatically.
--   * Never touches logins, user profiles, settings, or any real record.
--
-- Safe to run more than once. Runs in one transaction: all or nothing.
-- ============================================================================

-- Stop with a clear message if the database update has not been applied
-- (otherwise this script would fail part-way and undo itself).
DO $$
BEGIN
  IF to_regclass('public.vehicle_km_logs') IS NULL OR to_regprocedure('public.generate_payroll(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Run supabase/APPLY_PENDING_UPDATES.sql first, then run this file again.';
  END IF;
END;
$$;

BEGIN;

CREATE OR REPLACE FUNCTION pg_temp.is_demo(p UUID) RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE AS $$
  SELECT p IS NOT NULL AND p::TEXT ~ '^[0-9a-f]{8}-0000-0000-0000-0000000000[0-9]{2}$'
$$;

-- Kept for the session so the summary can be shown after COMMIT
DROP TABLE IF EXISTS pg_temp.demo_cleanup_report;
CREATE TEMP TABLE demo_cleanup_report (step INTEGER, item TEXT, removed INTEGER);

DO $$
DECLARE
  n INTEGER;
  keep_warehouse CONSTANT UUID := 'a0000001-0000-0000-0000-000000000001';
  keep_bay       CONSTANT UUID := 'b0000001-0000-0000-0000-000000000001';
BEGIN
  -- 1. Deliveries (POD and status history cascade)
  DELETE FROM public.deliveries WHERE pg_temp.is_demo(id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (1, 'deliveries', n);

  -- 2. Payments recorded against demo invoices, then the demo invoices
  DELETE FROM public.payments WHERE pg_temp.is_demo(invoice_id) OR pg_temp.is_demo(id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (2, 'payments (against demo invoices)', n);
  DELETE FROM public.invoices WHERE pg_temp.is_demo(id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (3, 'invoices', n);

  -- 3. Expenses
  DELETE FROM public.expenses WHERE pg_temp.is_demo(id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (4, 'expenses', n);

  -- 4. Dispatches nothing real depends on (stops / items cascade)
  DELETE FROM public.dispatches d
   WHERE pg_temp.is_demo(d.id)
     AND NOT EXISTS (SELECT 1 FROM public.deliveries x WHERE x.dispatch_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.dispatch_items x WHERE x.dispatch_id = d.id AND NOT pg_temp.is_demo(x.goods_receipt_id))
     AND NOT EXISTS (SELECT 1 FROM public.loading_unloading_operations x WHERE x.dispatch_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.trip_records x WHERE x.dispatch_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.expenses x WHERE x.dispatch_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.invoice_items x WHERE x.dispatch_id = d.id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (5, 'dispatches', n);

  -- 5. Goods receipts not on any remaining trip / loading / delivery / invoice
  DELETE FROM public.goods_receipts g
   WHERE pg_temp.is_demo(g.id)
     AND NOT EXISTS (SELECT 1 FROM public.dispatch_items x WHERE x.goods_receipt_id = g.id)
     AND NOT EXISTS (SELECT 1 FROM public.loading_unloading_items x WHERE x.goods_receipt_id = g.id)
     AND NOT EXISTS (SELECT 1 FROM public.deliveries x WHERE x.goods_receipt_id = g.id)
     AND NOT EXISTS (SELECT 1 FROM public.invoice_items x WHERE x.goods_receipt_id = g.id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (6, 'goods receipts', n);

  -- 6. Customers no remaining record points to
  DELETE FROM public.customers c
   WHERE pg_temp.is_demo(c.id)
     AND NOT EXISTS (SELECT 1 FROM public.goods_receipts x WHERE x.consignee_customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.deliveries x WHERE x.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.dispatch_stops x WHERE x.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.invoices x WHERE x.customer_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.payments x WHERE x.customer_id = c.id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (7, 'customers', n);

  -- 7. Companies no remaining record points to
  DELETE FROM public.companies c
   WHERE pg_temp.is_demo(c.id)
     AND NOT EXISTS (SELECT 1 FROM public.goods_receipts x WHERE x.consignor_company_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.customers x WHERE x.company_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.deliveries x WHERE x.company_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.dispatch_stops x WHERE x.company_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.invoices x WHERE x.company_id = c.id)
     AND NOT EXISTS (SELECT 1 FROM public.payments x WHERE x.company_id = c.id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (8, 'companies', n);

  -- 8. Drivers with no real work recorded and no linked login.
  --    Their attendance (cascade) and unpaid payroll rows go with them.
  CREATE TEMP TABLE demo_drivers_to_remove ON COMMIT DROP AS
  SELECT d.id FROM public.drivers d
   WHERE pg_temp.is_demo(d.id)
     AND d.profile_id IS NULL
     AND NOT EXISTS (SELECT 1 FROM public.dispatches x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.deliveries x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.vehicle_km_logs x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.fuel_logs x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.trip_records x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.expenses x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.staff_advances x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.staff_payments x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.loading_unloading_operations x WHERE x.driver_id = d.id)
     AND NOT EXISTS (SELECT 1 FROM public.payroll_entries x WHERE x.driver_id = d.id AND x.amount_paid > 0);
  DELETE FROM public.payroll_entries WHERE driver_id IN (SELECT id FROM demo_drivers_to_remove);
  DELETE FROM public.drivers WHERE id IN (SELECT id FROM demo_drivers_to_remove);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (9, 'drivers', n);

  -- 9. Staff with no real work recorded and no linked login
  CREATE TEMP TABLE demo_staff_to_remove ON COMMIT DROP AS
  SELECT s.id FROM public.staff_members s
   WHERE pg_temp.is_demo(s.id)
     AND s.profile_id IS NULL
     AND NOT EXISTS (SELECT 1 FROM public.staff_advances x WHERE x.staff_member_id = s.id)
     AND NOT EXISTS (SELECT 1 FROM public.staff_payments x WHERE x.staff_member_id = s.id)
     AND NOT EXISTS (SELECT 1 FROM public.expenses x WHERE x.staff_member_id = s.id)
     AND NOT EXISTS (SELECT 1 FROM public.loading_unloading_staff x WHERE x.staff_member_id = s.id)
     AND NOT EXISTS (SELECT 1 FROM public.payroll_entries x WHERE x.staff_member_id = s.id AND x.amount_paid > 0);
  DELETE FROM public.payroll_entries WHERE staff_member_id IN (SELECT id FROM demo_staff_to_remove);
  DELETE FROM public.staff_members WHERE id IN (SELECT id FROM demo_staff_to_remove);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (10, 'staff members', n);

  -- 10. Vehicles with no remaining trips, logs, costs or loading history
  DELETE FROM public.vehicles v
   WHERE pg_temp.is_demo(v.id)
     AND NOT EXISTS (SELECT 1 FROM public.dispatches x WHERE x.vehicle_id = v.id)
     AND NOT EXISTS (SELECT 1 FROM public.deliveries x WHERE x.vehicle_id = v.id)
     AND NOT EXISTS (SELECT 1 FROM public.loading_unloading_operations x WHERE x.vehicle_id = v.id)
     AND NOT EXISTS (SELECT 1 FROM public.trip_records x WHERE x.vehicle_id = v.id)
     AND NOT EXISTS (SELECT 1 FROM public.expenses x WHERE x.vehicle_id = v.id)
     AND NOT EXISTS (SELECT 1 FROM public.fuel_logs x WHERE x.vehicle_id = v.id)
     AND NOT EXISTS (SELECT 1 FROM public.vehicle_km_logs x WHERE x.vehicle_id = v.id)
     AND NOT EXISTS (SELECT 1 FROM public.vehicle_maintenance x WHERE x.vehicle_id = v.id)
     AND NOT EXISTS (SELECT 1 FROM public.drivers x WHERE x.assigned_vehicle_id = v.id AND NOT pg_temp.is_demo(x.id));
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (11, 'vehicles', n);

  -- 11. Extra demo godowns and bays (the default godown is kept)
  DELETE FROM public.warehouse_locations w
   WHERE pg_temp.is_demo(w.id) AND w.id <> keep_bay
     AND NOT EXISTS (SELECT 1 FROM public.goods_receipts x WHERE x.warehouse_location_id = w.id)
     AND NOT EXISTS (SELECT 1 FROM public.inventory_movements x WHERE x.warehouse_location_id = w.id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (12, 'warehouse bays', n);
  DELETE FROM public.warehouses w
   WHERE pg_temp.is_demo(w.id) AND w.id <> keep_warehouse
     AND NOT EXISTS (SELECT 1 FROM public.goods_receipts x WHERE x.warehouse_id = w.id)
     AND NOT EXISTS (SELECT 1 FROM public.loading_unloading_operations x WHERE x.warehouse_id = w.id)
     AND NOT EXISTS (SELECT 1 FROM public.inventory_movements x WHERE x.warehouse_id = w.id)
     AND NOT EXISTS (SELECT 1 FROM public.warehouse_locations x WHERE x.warehouse_id = w.id);
  GET DIAGNOSTICS n = ROW_COUNT; INSERT INTO demo_cleanup_report VALUES (13, 'warehouses', n);
END;
$$;

COMMIT;

-- Result: removed counts, and demo rows still present (kept because in use)
SELECT r.item AS "table", r.removed AS "demo rows removed",
       CASE r.item
         WHEN 'deliveries'      THEN (SELECT count(*) FROM public.deliveries      WHERE pg_temp.is_demo(id))
         WHEN 'invoices'        THEN (SELECT count(*) FROM public.invoices        WHERE pg_temp.is_demo(id))
         WHEN 'expenses'        THEN (SELECT count(*) FROM public.expenses        WHERE pg_temp.is_demo(id))
         WHEN 'dispatches'      THEN (SELECT count(*) FROM public.dispatches      WHERE pg_temp.is_demo(id))
         WHEN 'goods receipts'  THEN (SELECT count(*) FROM public.goods_receipts  WHERE pg_temp.is_demo(id))
         WHEN 'customers'       THEN (SELECT count(*) FROM public.customers       WHERE pg_temp.is_demo(id))
         WHEN 'companies'       THEN (SELECT count(*) FROM public.companies       WHERE pg_temp.is_demo(id))
         WHEN 'drivers'         THEN (SELECT count(*) FROM public.drivers         WHERE pg_temp.is_demo(id))
         WHEN 'staff members'   THEN (SELECT count(*) FROM public.staff_members   WHERE pg_temp.is_demo(id))
         WHEN 'vehicles'        THEN (SELECT count(*) FROM public.vehicles        WHERE pg_temp.is_demo(id))
         WHEN 'warehouse bays'  THEN (SELECT count(*) FROM public.warehouse_locations WHERE pg_temp.is_demo(id) AND id <> 'b0000001-0000-0000-0000-000000000001')
         WHEN 'warehouses'      THEN (SELECT count(*) FROM public.warehouses      WHERE pg_temp.is_demo(id) AND id <> 'a0000001-0000-0000-0000-000000000001')
         ELSE 0
       END AS "kept (used by real data)"
  FROM demo_cleanup_report r
 ORDER BY r.step;
