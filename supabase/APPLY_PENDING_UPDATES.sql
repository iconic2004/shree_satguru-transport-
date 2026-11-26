-- ============================================================================
-- APPLY ALL PENDING DATABASE UPDATES (00011 + 00012 + 00013 + 00014) IN ONE RUN
-- Shree Satguru Transport
--
-- HOW TO RUN:
--   1. Supabase Dashboard -> open the SAME project as NEXT_PUBLIC_SUPABASE_URL
--      in .env.local -> SQL Editor -> New query.
--   2. Paste this whole file and click Run.
--   3. The last query prints one row; every column must be true.
--   4. Reload the app.
--
-- Safe to run more than once. Adds/replaces columns, policies and functions;
-- it does not delete any business data.
--
-- Generated from supabase/migrations/ — edit those files, not this one.
-- ============================================================================


-- ============================================================================
-- FILE: 00011_security_hardening.sql
-- ============================================================================

-- ============================================================================
-- Migration 00011: Security hardening & data-integrity fixes
-- Shree Satguru Transport Management System
--
-- NON-DESTRUCTIVE: replaces functions, adjusts / adds RLS policies and adds one
-- trigger. No tables, columns or rows are dropped or modified.
-- Safe to re-run (idempotent).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Fix privilege escalation in handle_new_user()
--    Previously the role was taken from raw_user_meta_data, which any caller of
--    the public auth.signUp() endpoint controls (e.g. role = 'super_admin').
--    New accounts now ALWAYS get the least-privileged role; roles are granted
--    by a Super Admin afterwards (see /api/admin/users).
--    The very first account on an empty database still becomes super_admin so
--    the system can be bootstrapped.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  is_first_user BOOLEAN;
BEGIN
  SELECT NOT EXISTS (SELECT 1 FROM public.profiles) INTO is_first_user;

  INSERT INTO public.profiles (id, full_name, avatar_url, phone, role)
  VALUES (
    NEW.id,
    COALESCE(NULLIF(NEW.raw_user_meta_data ->> 'full_name', ''), NEW.email),
    NEW.raw_user_meta_data ->> 'avatar_url',
    NEW.raw_user_meta_data ->> 'phone',
    CASE WHEN is_first_user THEN 'super_admin'::public.user_role
         ELSE 'warehouse_staff'::public.user_role END
  )
  ON CONFLICT (id) DO UPDATE
    SET full_name = EXCLUDED.full_name;   -- never touch role on conflict

  RETURN NEW;
END;
$$;

-- ----------------------------------------------------------------------------
-- 2. Pin search_path on SECURITY DEFINER helpers (prevents search_path hijack)
--    and add an "active user" helper.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_user_role(p_user_id UUID)
RETURNS TEXT LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public AS $$
  SELECT role::text FROM public.profiles WHERE id = p_user_id;
$$;

CREATE OR REPLACE FUNCTION public.is_active_user(uid UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM public.profiles WHERE id = uid AND is_active = true);
$$;

CREATE OR REPLACE FUNCTION public.has_active_role(uid UUID, roles TEXT[])
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = uid AND is_active = true AND role::text = ANY (roles)
  );
$$;

CREATE OR REPLACE FUNCTION public.is_super_admin(uid UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public AS $$
  SELECT public.has_active_role(uid, ARRAY['super_admin']);
$$;

CREATE OR REPLACE FUNCTION public.is_admin_or_super(uid UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public AS $$
  SELECT public.has_active_role(uid, ARRAY['super_admin', 'admin']);
$$;

CREATE OR REPLACE FUNCTION public.is_operational(uid UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public AS $$
  SELECT public.has_active_role(uid, ARRAY['super_admin', 'admin', 'operations_manager']);
$$;

CREATE OR REPLACE FUNCTION public.is_accountant(uid UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public AS $$
  SELECT public.has_active_role(uid, ARRAY['super_admin', 'admin', 'accountant']);
$$;

-- ----------------------------------------------------------------------------
-- 3. Deactivated users must lose access.
--    Policies that only checked "auth.uid() IS NOT NULL" now require an
--    active profile.
-- ----------------------------------------------------------------------------
ALTER POLICY "Staff can view companies"                     ON public.companies                    USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff can view customers"                     ON public.customers                    USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff can view customer addresses"            ON public.customer_addresses           USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view active rate cards"                 ON public.rate_cards                   USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view rate card items"                   ON public.rate_card_items              USING (public.is_active_user(auth.uid()));
ALTER POLICY "All authenticated staff view goods receipts"  ON public.goods_receipts               USING (public.is_active_user(auth.uid()));
ALTER POLICY "All authenticated staff view goods items"     ON public.goods_items                  USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view inventory movements"               ON public.inventory_movements          USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view warehouses"                        ON public.warehouses                   USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view warehouse locations"               ON public.warehouse_locations          USING (public.is_active_user(auth.uid()));
ALTER POLICY "Drivers view own record"                      ON public.drivers                      USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view vehicles"                          ON public.vehicles                     USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view own attendance"                    ON public.staff_attendance             USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view staff members"                     ON public.staff_members                USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view dispatch stops"                    ON public.dispatch_stops               USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view dispatch items"                    ON public.dispatch_items               USING (public.is_active_user(auth.uid()));
ALTER POLICY "All authenticated staff view proof of delivery" ON public.proof_of_delivery          USING (public.is_active_user(auth.uid()));
ALTER POLICY "Staff view loading operations"                ON public.loading_unloading_operations USING (public.is_active_user(auth.uid()));

-- Inline role checks that ignored is_active
ALTER POLICY "Warehouse & Operations manage goods receipts" ON public.goods_receipts
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin','admin','operations_manager','warehouse_staff']));
ALTER POLICY "Warehouse & Operations manage goods items" ON public.goods_items
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin','admin','operations_manager','warehouse_staff']));
ALTER POLICY "Operations manage inventory movements" ON public.inventory_movements
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin','admin','operations_manager','warehouse_staff']));
ALTER POLICY "Supervisors and Operations manage staff attendance" ON public.staff_attendance
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin','admin','operations_manager','labour_supervisor']));
ALTER POLICY "Warehouse staff & Operations manage loading operations" ON public.loading_unloading_operations
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin','admin','operations_manager','warehouse_staff','labour_supervisor']));
ALTER POLICY "Staff manage loading items" ON public.loading_unloading_items
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin','admin','operations_manager','warehouse_staff']));

-- ----------------------------------------------------------------------------
-- 4. Close anonymous / forged writes
--    These INSERT policies previously applied to PUBLIC (including anon).
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "System can insert audit logs" ON public.audit_logs;
DROP POLICY IF EXISTS "Users insert own audit logs" ON public.audit_logs;
CREATE POLICY "Users insert own audit logs"
  ON public.audit_logs FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid() AND public.is_active_user(auth.uid()));

DROP POLICY IF EXISTS "Drivers and Operations submit proof of delivery" ON public.proof_of_delivery;
CREATE POLICY "Drivers and Operations submit proof of delivery"
  ON public.proof_of_delivery FOR INSERT TO authenticated
  WITH CHECK (
    captured_by = auth.uid() AND (
      public.is_operational(auth.uid())
      OR EXISTS (
        SELECT 1 FROM public.deliveries d
        JOIN public.drivers dr ON dr.id = d.driver_id
        WHERE d.id = delivery_id AND dr.profile_id = auth.uid()
      )
    )
  );

-- Expense INSERT for operations must be attributed to the caller
DROP POLICY IF EXISTS "Operations create trip expenses" ON public.expenses;
CREATE POLICY "Operations create trip expenses"
  ON public.expenses FOR INSERT TO authenticated
  WITH CHECK (public.is_operational(auth.uid()) AND entered_by = auth.uid());

-- ----------------------------------------------------------------------------
-- 5. application_settings had RLS enabled but no policies -> unusable.
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Active users read settings" ON public.application_settings;
CREATE POLICY "Active users read settings"
  ON public.application_settings FOR SELECT TO authenticated
  USING (public.is_active_user(auth.uid()));

DROP POLICY IF EXISTS "Admins manage settings" ON public.application_settings;
CREATE POLICY "Admins manage settings"
  ON public.application_settings FOR ALL TO authenticated
  USING (public.is_admin_or_super(auth.uid()))
  WITH CHECK (public.is_admin_or_super(auth.uid()));

-- ----------------------------------------------------------------------------
-- 6. Apply customer payments to invoices atomically.
--    Previously a payment "allocated" to an invoice never changed the
--    invoice's paid / outstanding amounts. Over-payment is rejected and the
--    whole INSERT rolls back.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.apply_payment_to_invoice()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  inv RECORD;
  new_paid NUMERIC(15, 2);
BEGIN
  IF NEW.invoice_id IS NULL OR NEW.status <> 'completed' THEN
    RETURN NEW;
  END IF;

  SELECT * INTO inv FROM public.invoices WHERE id = NEW.invoice_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invoice % not found', NEW.invoice_id;
  END IF;

  IF inv.status IN ('cancelled', 'credited') THEN
    RAISE EXCEPTION 'Cannot record a payment against a % invoice', inv.status;
  END IF;

  new_paid := inv.paid_amount + NEW.amount;
  IF new_paid > inv.total_amount THEN
    RAISE EXCEPTION 'Payment of % exceeds outstanding amount % on invoice %',
      NEW.amount, inv.outstanding_amount, inv.invoice_number
      USING ERRCODE = 'check_violation';
  END IF;

  UPDATE public.invoices
     SET paid_amount = new_paid,
         outstanding_amount = total_amount - new_paid,
         status = CASE WHEN total_amount - new_paid <= 0 THEN 'paid'::public.invoice_status
                       ELSE 'partially_paid'::public.invoice_status END
   WHERE id = NEW.invoice_id;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_apply_payment_to_invoice ON public.payments;
CREATE TRIGGER trg_apply_payment_to_invoice
  AFTER INSERT ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public.apply_payment_to_invoice();

-- ----------------------------------------------------------------------------
-- 7. Recommended (manual) Supabase dashboard settings — cannot be set via SQL:
--    * Authentication -> Providers -> Email: disable "Allow new users to sign up"
--      (accounts are created by a Super Admin from /admin/users).
--    * Authentication -> URL Configuration: add
--      https://<your-domain>/auth/callback to "Redirect URLs".
-- ----------------------------------------------------------------------------


-- ============================================================================
-- FILE: 00012_goods_entry_types_fuel_km.sql
-- ============================================================================

-- ============================================================================
-- Migration 00012: SALES / ARA goods entry, customer labels,
--                  daily KM & fuel log with odometer photos
-- Shree Satguru Transport Management System
--
-- ADDITIVE ONLY: no table, column or row is dropped or deleted.
-- Safe to re-run (idempotent).
-- ============================================================================

-- ============================================================================
-- 1. GOODS ENTRY: SALES (bulk order to a receiver company) / ARA (exchange or
--    return from an individual person)
-- ============================================================================
ALTER TABLE public.goods_receipts
  ADD COLUMN IF NOT EXISTS entry_type   TEXT NOT NULL DEFAULT 'sales',
  ADD COLUMN IF NOT EXISTS party_name   TEXT,
  ADD COLUMN IF NOT EXISTS model_number TEXT;

DO $$ BEGIN
  ALTER TABLE public.goods_receipts
    ADD CONSTRAINT chk_goods_receipts_entry_type CHECK (entry_type IN ('sales', 'ara'));
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ARA entries have no invoice and no consignor company.
ALTER TABLE public.goods_receipts ALTER COLUMN invoice_number DROP NOT NULL;
ALTER TABLE public.goods_receipts ALTER COLUMN consignor_company_id DROP NOT NULL;

-- Existing records are SALES entries; copy the receiver (or consignor) name
-- into party_name so the register keeps showing a party for old rows.
UPDATE public.goods_receipts g
   SET party_name = COALESCE(
         (SELECT c.name FROM public.customers c WHERE c.id = g.consignee_customer_id),
         (SELECT co.name FROM public.companies co WHERE co.id = g.consignor_company_id))
 WHERE g.party_name IS NULL;

UPDATE public.goods_receipts
   SET model_number = product_name
 WHERE model_number IS NULL AND product_name IS NOT NULL;

-- New SALES entries are not linked to a consignor company, so the old
-- (invoice_number, consignor_company_id) unique key no longer catches
-- duplicates. Enforce one invoice number per receiver for those rows.
CREATE UNIQUE INDEX IF NOT EXISTS uq_goods_receipts_invoice_receiver
  ON public.goods_receipts (lower(invoice_number), consignee_customer_id)
  WHERE consignor_company_id IS NULL AND invoice_number IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_goods_receipts_entry_type ON public.goods_receipts(entry_type);

COMMENT ON COLUMN public.goods_receipts.entry_type IS 'sales = bulk order for a receiver company; ara = exchange/return from an individual person';
COMMENT ON COLUMN public.goods_receipts.party_name IS 'SALES: receiver company name. ARA: individual person name';

-- ============================================================================
-- 2. CUSTOMERS: label each customer as SALES or ARA (all kept together)
-- ============================================================================
ALTER TABLE public.customers
  ADD COLUMN IF NOT EXISTS customer_type TEXT NOT NULL DEFAULT 'sales',
  ADD COLUMN IF NOT EXISTS model_number  TEXT;

DO $$ BEGIN
  ALTER TABLE public.customers
    ADD CONSTRAINT chk_customers_customer_type CHECK (customer_type IN ('sales', 'ara'));
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

CREATE INDEX IF NOT EXISTS idx_customers_customer_type ON public.customers(customer_type);

COMMENT ON COLUMN public.customers.customer_type IS 'Label only: sales = bulk receiver company, ara = individual exchange/return customer';

-- ============================================================================
-- 3. DAILY KM & FUEL LOG (one row per truck per day)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.vehicle_km_logs (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  vehicle_id          UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE CASCADE,
  driver_id           UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  log_date            DATE NOT NULL,
  opening_km          NUMERIC(12, 1) NOT NULL,
  closing_km          NUMERIC(12, 1),
  distance_km         NUMERIC(12, 1) GENERATED ALWAYS AS (closing_km - opening_km) STORED,
  diesel_litres       NUMERIC(8, 2) NOT NULL DEFAULT 0,
  fuel_amount         NUMERIC(15, 2) NOT NULL DEFAULT 0,
  opening_photo_path  TEXT,
  closing_photo_path  TEXT,
  fuel_log_id         UUID REFERENCES public.fuel_logs(id) ON DELETE SET NULL,
  expense_id          UUID REFERENCES public.expenses(id) ON DELETE SET NULL,
  remarks             TEXT,
  created_by          UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT uq_vehicle_km_logs_vehicle_date UNIQUE (vehicle_id, log_date),
  CONSTRAINT chk_vehicle_km_logs_opening CHECK (opening_km >= 0),
  CONSTRAINT chk_vehicle_km_logs_closing CHECK (closing_km IS NULL OR closing_km >= opening_km),
  CONSTRAINT chk_vehicle_km_logs_diesel CHECK (diesel_litres >= 0),
  CONSTRAINT chk_vehicle_km_logs_amount CHECK (fuel_amount >= 0)
);

COMMENT ON TABLE public.vehicle_km_logs IS 'Daily opening/closing odometer, diesel and fuel cost per truck, with odometer photo proof';

CREATE INDEX IF NOT EXISTS idx_vehicle_km_logs_vehicle ON public.vehicle_km_logs(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_vehicle_km_logs_date ON public.vehicle_km_logs(log_date);

DROP TRIGGER IF EXISTS set_vehicle_km_logs_updated_at ON public.vehicle_km_logs;
CREATE TRIGGER set_vehicle_km_logs_updated_at
  BEFORE UPDATE ON public.vehicle_km_logs
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- Keep fuel_logs, expenses and the vehicle odometer in step with each daily
-- log, atomically. Fuel cost lands in expenses as 'diesel_fuel' so the
-- Expenses page, dashboard and P&L include it without double entry.
CREATE OR REPLACE FUNCTION public.sync_vehicle_km_log()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- An update that only touches the link columns (e.g. the FK's ON DELETE
  -- SET NULL when someone deletes the linked expense on the Expenses page)
  -- must not re-sync or re-create anything.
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
    -- Unlink only; the AFTER trigger deletes the orphaned row. Deleting it
    -- here would fire the FK's SET NULL against this row mid-update.
    NEW.fuel_log_id := NULL;
  END IF;

  -- expenses: expenses.amount must be > 0
  IF NEW.fuel_amount > 0 THEN
    IF NEW.expense_id IS NULL THEN
      INSERT INTO public.expenses (expense_date, category, amount, payment_method, vehicle_id, driver_id, description, entered_by)
      VALUES (NEW.log_date, 'diesel_fuel', NEW.fuel_amount, 'cash', NEW.vehicle_id, NEW.driver_id,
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

  -- Odometer only moves forward
  UPDATE public.vehicles
     SET current_odometer = GREATEST(COALESCE(current_odometer, 0), COALESCE(NEW.closing_km, NEW.opening_km))
   WHERE id = NEW.vehicle_id;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_vehicle_km_log ON public.vehicle_km_logs;
CREATE TRIGGER trg_sync_vehicle_km_log
  BEFORE INSERT OR UPDATE ON public.vehicle_km_logs
  FOR EACH ROW EXECUTE FUNCTION public.sync_vehicle_km_log();

CREATE OR REPLACE FUNCTION public.cleanup_vehicle_km_log()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- On DELETE remove both linked rows; on UPDATE remove whichever link the
  -- BEFORE trigger cleared (the row no longer references it, so the FK
  -- action has nothing to touch).
  IF OLD.expense_id IS NOT NULL
     AND (TG_OP = 'DELETE' OR NEW.expense_id IS DISTINCT FROM OLD.expense_id) THEN
    DELETE FROM public.expenses WHERE id = OLD.expense_id;
  END IF;
  IF OLD.fuel_log_id IS NOT NULL
     AND (TG_OP = 'DELETE' OR NEW.fuel_log_id IS DISTINCT FROM OLD.fuel_log_id) THEN
    DELETE FROM public.fuel_logs WHERE id = OLD.fuel_log_id;
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_cleanup_vehicle_km_log ON public.vehicle_km_logs;
CREATE TRIGGER trg_cleanup_vehicle_km_log
  AFTER UPDATE OR DELETE ON public.vehicle_km_logs
  FOR EACH ROW EXECUTE FUNCTION public.cleanup_vehicle_km_log();

-- RLS: Admin / Owner write; reporting roles read.
ALTER TABLE public.vehicle_km_logs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Reporting roles view km logs" ON public.vehicle_km_logs;
CREATE POLICY "Reporting roles view km logs"
  ON public.vehicle_km_logs FOR SELECT TO authenticated
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'accountant']));

DROP POLICY IF EXISTS "Admins manage km logs" ON public.vehicle_km_logs;
CREATE POLICY "Admins manage km logs"
  ON public.vehicle_km_logs FOR ALL TO authenticated
  USING (public.is_admin_or_super(auth.uid()))
  WITH CHECK (public.is_admin_or_super(auth.uid()));

-- fuel_logs had RLS enabled but no policies (unused until now): let the same
-- roles read it. Writes happen only through the trigger above.
DROP POLICY IF EXISTS "Reporting roles view fuel logs" ON public.fuel_logs;
CREATE POLICY "Reporting roles view fuel logs"
  ON public.fuel_logs FOR SELECT TO authenticated
  USING (public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'accountant']));

-- ============================================================================
-- 4. STORAGE: private bucket for odometer photos (images, max 5 MB)
-- ============================================================================
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('odometer-photos', 'odometer-photos', false, 5242880,
        ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/heif'])
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "Reporting roles view odometer photos" ON storage.objects;
CREATE POLICY "Reporting roles view odometer photos"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'odometer-photos'
         AND public.has_active_role(auth.uid(), ARRAY['super_admin', 'admin', 'operations_manager', 'accountant']));

DROP POLICY IF EXISTS "Admins upload odometer photos" ON storage.objects;
CREATE POLICY "Admins upload odometer photos"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'odometer-photos' AND public.is_admin_or_super(auth.uid()));

DROP POLICY IF EXISTS "Admins update odometer photos" ON storage.objects;
CREATE POLICY "Admins update odometer photos"
  ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'odometer-photos' AND public.is_admin_or_super(auth.uid()));

DROP POLICY IF EXISTS "Admins delete odometer photos" ON storage.objects;
CREATE POLICY "Admins delete odometer photos"
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'odometer-photos' AND public.is_admin_or_super(auth.uid()));

-- ============================================================================
-- 5. Make the Supabase API see the new columns / table immediately
-- ============================================================================
NOTIFY pgrst, 'reload schema';


-- ============================================================================
-- FILE: 00013_production_hardening.sql
-- ============================================================================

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


-- ============================================================================
-- FILE: 00014_operations_payroll.sql
-- ============================================================================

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


-- ============================================================================
-- CHECK: every column below must be true
-- ============================================================================
SELECT
  to_regprocedure('public.has_active_role(uuid,text[])') IS NOT NULL                                                   AS update_00011_ok,
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='goods_receipts' AND column_name='entry_type')   AS goods_sales_ara_ok,
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='customers' AND column_name='customer_type')     AS customers_type_ok,
  to_regclass('public.vehicle_km_logs') IS NOT NULL                                                                     AS fuel_km_table_ok,
  EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'odometer-photos')                                                   AS photo_bucket_ok,
  to_regprocedure('public.plan_dispatch(text,uuid,uuid,numeric,numeric,numeric,numeric,text[],uuid[])') IS NOT NULL     AS update_00013_ok,
  to_regprocedure('public.create_loading_operation(text,date,uuid,uuid,uuid,uuid,text,uuid[],uuid[])') IS NOT NULL    AS loading_ops_ok,
  to_regprocedure('public.generate_payroll(uuid)') IS NOT NULL                                                          AS payroll_ok;
