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
