-- ==============================================================================
-- Shree Satguru Transport - Fresh Business Start Cleanup Script
-- ==============================================================================
-- Run this script in the Supabase SQL Editor (Dashboard -> SQL Editor -> New Query).
-- 
-- WHAT THIS DOES:
-- 1. Clears all dummy test data (sample goods, dispatches, vehicles, drivers,
--    invoices, payments, expenses, etc.)
-- 2. PRESERVES your Admin login credentials (auth.users & public.profiles)
-- 3. Sets up a clean Central Godown warehouse ready for real business cargo.
--
-- !!! DESTRUCTIVE: this TRUNCATEs every business table (goods, invoices,
-- !!! payments, attendance, payroll ...). Take a database backup first and
-- !!! never run it on a database that holds real business data.
-- !!! To remove only the demo rows and keep real data, use
-- !!! supabase/remove_demo_data.sql instead.
-- ==============================================================================

-- 0. Stop with a clear message if the database update has not been applied
DO $$
BEGIN
  IF to_regclass('public.vehicle_km_logs') IS NULL OR to_regprocedure('public.generate_payroll(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Run supabase/APPLY_PENDING_UPDATES.sql first, then run this file again.';
  END IF;
END;
$$;

-- All or nothing
BEGIN;

-- 1. Truncate all transactional & operational tables with CASCADE
TRUNCATE TABLE
  public.trip_staff_allowances,
  public.trip_staff_assignments,
  public.trip_records,
  public.proof_of_delivery,
  public.delivery_status_history,
  public.deliveries,
  public.dispatch_items,
  public.dispatch_stops,
  public.dispatches,
  public.loading_unloading_staff,
  public.loading_unloading_items,
  public.loading_unloading_operations,
  public.inventory_movements,
  public.goods_items,
  public.goods_receipts,
  public.warehouse_locations,
  public.warehouses,
  public.vehicle_maintenance,
  public.vehicle_documents,
  public.vehicle_km_logs,
  public.fuel_logs,
  public.vehicles,
  public.driver_documents,
  public.driver_attendance,
  public.drivers,
  public.staff_payment_allocations,
  public.staff_payment_approvals,
  public.staff_payments,
  public.staff_deductions,
  public.staff_earnings,
  public.staff_salary_rates,
  public.staff_ledger_entries,
  public.staff_advances,
  public.staff_attendance,
  public.payroll_entries,
  public.payroll_periods,
  public.staff_members,
  public.payment_allocations,
  public.payments,
  public.invoice_items,
  public.invoices,
  public.rate_card_items,
  public.rate_cards,
  public.expenses,
  public.customer_addresses,
  public.customers,
  public.companies,
  public.notifications,
  public.audit_logs
CASCADE;

-- 2. Insert a clean default Central Godown so inward cargo receipts can be recorded immediately
-- (Column list fixed to match 00003_goods_warehouse.sql: the table has
--  address/city/capacity_sqft, not address_line1/state/pin_code.)
INSERT INTO public.warehouses (id, name, code, address, city, is_active)
VALUES
  ('a0000001-0000-0000-0000-000000000001', 'Central Godown Bhiwandi', 'BHW-01', 'Bhiwandi Logistics Hub, Maharashtra 421302', 'Bhiwandi', true)
ON CONFLICT (id) DO NOTHING;

-- (warehouse_locations has no "code" column; the bay code is kept in "section".)
INSERT INTO public.warehouse_locations (id, warehouse_id, name, section, is_active)
VALUES
  ('b0000001-0000-0000-0000-000000000001', 'a0000001-0000-0000-0000-000000000001', 'General Storage Bay A', 'BAY-A', true)
ON CONFLICT (id) DO NOTHING;

-- 3. Log initial fresh start audit log
-- (entity_id is a UUID column, so it is left NULL for this system event.)
INSERT INTO public.audit_logs (action, entity_type, entity_id, new_values)
VALUES (
  'SYSTEM_FRESH_START',
  'system',
  NULL,
  jsonb_build_object('status', 'cleaned', 'mode', 'production_ready', 'timestamp', NOW())
);

COMMIT;

-- Result: every count must be 0 except warehouses = 1 (the default godown)
SELECT
  (SELECT count(*) FROM public.goods_receipts)  AS goods,
  (SELECT count(*) FROM public.customers)       AS customers,
  (SELECT count(*) FROM public.drivers)         AS drivers,
  (SELECT count(*) FROM public.vehicles)        AS vehicles,
  (SELECT count(*) FROM public.staff_members)   AS staff,
  (SELECT count(*) FROM public.dispatches)      AS dispatches,
  (SELECT count(*) FROM public.invoices)        AS invoices,
  (SELECT count(*) FROM public.expenses)        AS expenses,
  (SELECT count(*) FROM public.warehouses)      AS warehouses,
  (SELECT count(*) FROM public.profiles)        AS user_logins_kept;
