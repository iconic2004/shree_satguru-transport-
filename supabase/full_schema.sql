-- ============================================================================
-- FILE: 00001_initial_schema.sql
-- ============================================================================

-- ============================================================================
-- Migration 00001: Initial Schema - Core Infrastructure
-- Shree Satguru Transport Management System
-- ============================================================================

-- Enable required extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- Set default timezone
ALTER DATABASE postgres SET timezone TO 'Asia/Kolkata';

-- ============================================================================
-- Helper: updated_at trigger function
-- ============================================================================
CREATE OR REPLACE FUNCTION public.handle_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION public.handle_updated_at() IS 'Automatically sets updated_at to current timestamp on row update';

-- ============================================================================
-- ENUM: User roles
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.user_role AS ENUM (
    'super_admin',
    'admin',
    'operations_manager',
    'accountant',
    'warehouse_staff',
    'driver',
    'labour_supervisor'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: profiles
-- Extends Supabase auth.users with application-specific fields
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.profiles (
  id            UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name     TEXT NOT NULL,
  avatar_url    TEXT,
  phone         TEXT,
  role          public.user_role NOT NULL DEFAULT 'warehouse_staff',
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.profiles IS 'User profiles extending Supabase auth, storing role and contact info';
COMMENT ON COLUMN public.profiles.role IS 'Application role controlling access permissions';

CREATE INDEX IF NOT EXISTS idx_profiles_role ON public.profiles(role);
CREATE INDEX IF NOT EXISTS idx_profiles_is_active ON public.profiles(is_active);
CREATE INDEX IF NOT EXISTS idx_profiles_phone ON public.profiles(phone);

CREATE TRIGGER set_profiles_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: application_settings
-- Key-value configuration store
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.application_settings (
  key         TEXT PRIMARY KEY,
  value       TEXT NOT NULL,
  description TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.application_settings IS 'Application-wide configuration settings (key-value store)';

CREATE TRIGGER set_application_settings_updated_at
  BEFORE UPDATE ON public.application_settings
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: notifications
-- In-app notification system
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.notifications (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id         UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  title           TEXT NOT NULL,
  message         TEXT NOT NULL,
  type            TEXT NOT NULL DEFAULT 'info',
  is_read         BOOLEAN NOT NULL DEFAULT FALSE,
  related_entity  TEXT,          -- e.g. 'dispatch', 'delivery', 'invoice'
  related_id      UUID,          -- ID of the related entity
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.notifications IS 'In-app notifications for users';
COMMENT ON COLUMN public.notifications.related_entity IS 'Entity type the notification references (e.g. dispatch, delivery)';
COMMENT ON COLUMN public.notifications.related_id IS 'UUID of the referenced entity';

CREATE INDEX IF NOT EXISTS idx_notifications_user_id ON public.notifications(user_id);
CREATE INDEX IF NOT EXISTS idx_notifications_user_unread ON public.notifications(user_id) WHERE is_read = FALSE;
CREATE INDEX IF NOT EXISTS idx_notifications_created_at ON public.notifications(created_at DESC);

-- ============================================================================
-- Table: audit_logs
-- Comprehensive audit trail for all data changes
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.audit_logs (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  action      TEXT NOT NULL,        -- e.g. 'INSERT', 'UPDATE', 'DELETE', 'LOGIN'
  entity_type TEXT NOT NULL,        -- e.g. 'goods_receipt', 'dispatch'
  entity_id   UUID,
  old_values  JSONB,
  new_values  JSONB,
  ip_address  INET,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.audit_logs IS 'Audit trail capturing all significant data changes';
COMMENT ON COLUMN public.audit_logs.old_values IS 'JSON snapshot of the row before modification';
COMMENT ON COLUMN public.audit_logs.new_values IS 'JSON snapshot of the row after modification';

CREATE INDEX IF NOT EXISTS idx_audit_logs_user_id ON public.audit_logs(user_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_entity ON public.audit_logs(entity_type, entity_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_action ON public.audit_logs(action);
CREATE INDEX IF NOT EXISTS idx_audit_logs_created_at ON public.audit_logs(created_at DESC);

-- ============================================================================
-- Helper function: get_user_role
-- Used by RLS policies to determine the current user's role
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_user_role(p_user_id UUID)
RETURNS TEXT AS $$
  SELECT role::TEXT FROM public.profiles WHERE id = p_user_id;
$$ LANGUAGE sql SECURITY DEFINER STABLE;

COMMENT ON FUNCTION public.get_user_role(UUID) IS 'Returns the role of a user by their profile ID; used in RLS policies';

-- ============================================================================
-- Helper function: auto-create profile on auth.users insert
-- Automatically grants super_admin to the first registered user
-- ============================================================================
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
DECLARE
  is_first_user BOOLEAN;
  assigned_role public.user_role;
BEGIN
  -- If this is the first profile being created, assign super_admin
  SELECT (COUNT(*) = 0) INTO is_first_user FROM public.profiles;

  IF is_first_user THEN
    assigned_role := 'super_admin'::public.user_role;
  ELSE
    BEGIN
      assigned_role := (NEW.raw_user_meta_data ->> 'role')::public.user_role;
    EXCEPTION WHEN OTHERS THEN
      assigned_role := 'warehouse_staff'::public.user_role;
    END;
  END IF;

  INSERT INTO public.profiles (id, full_name, avatar_url, phone, role)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data ->> 'full_name', NEW.email),
    NEW.raw_user_meta_data ->> 'avatar_url',
    NEW.raw_user_meta_data ->> 'phone',
    COALESCE(assigned_role, 'warehouse_staff'::public.user_role)
  )
  ON CONFLICT (id) DO UPDATE
  SET full_name = EXCLUDED.full_name,
      role = CASE WHEN public.profiles.role = 'super_admin' THEN 'super_admin' ELSE EXCLUDED.role END;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Only create trigger if it doesn't exist
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger WHERE tgname = 'on_auth_user_created'
  ) THEN
    CREATE TRIGGER on_auth_user_created
      AFTER INSERT ON auth.users
      FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();
  END IF;
END $$;


-- ============================================================================
-- FILE: 00002_companies_customers.sql
-- ============================================================================

-- ============================================================================
-- Migration 00002: Companies, Customers, Rate Cards
-- Shree Satguru Transport Management System
-- ============================================================================

-- ============================================================================
-- ENUM: Company type
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.company_type AS ENUM (
    'client',
    'consignor',
    'consignee',
    'supplier'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- ENUM: Address type
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.address_type AS ENUM (
    'billing',
    'pickup',
    'delivery'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- ENUM: Service type for rate cards
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.service_type AS ENUM (
    'per_trip',
    'per_delivery',
    'per_pickup',
    'per_km',
    'fixed_monthly',
    'custom'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: companies
-- Client, consignor, consignee, and supplier companies
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.companies (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name            TEXT NOT NULL,
  company_type    public.company_type NOT NULL,
  contact_person  TEXT,
  phone           TEXT,
  email           TEXT,
  billing_address TEXT,
  city            TEXT,
  area            TEXT,
  pin_code        TEXT,
  gstin           TEXT,
  billing_terms   TEXT,
  credit_limit    NUMERIC(15, 2) DEFAULT 0,
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_companies_credit_limit CHECK (credit_limit >= 0)
);

COMMENT ON TABLE public.companies IS 'Master record for all business entities: clients, consignors, consignees, suppliers';

CREATE INDEX IF NOT EXISTS idx_companies_name ON public.companies(name);
CREATE INDEX IF NOT EXISTS idx_companies_type ON public.companies(company_type);
CREATE INDEX IF NOT EXISTS idx_companies_city ON public.companies(city);
CREATE INDEX IF NOT EXISTS idx_companies_gstin ON public.companies(gstin);
CREATE INDEX IF NOT EXISTS idx_companies_is_active ON public.companies(is_active);

CREATE TRIGGER set_companies_updated_at
  BEFORE UPDATE ON public.companies
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: customers
-- Customers linked to a parent company
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.customers (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id      UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  name            TEXT NOT NULL,
  contact_person  TEXT,
  phone           TEXT,
  email           TEXT,
  city            TEXT,
  area            TEXT,
  pin_code        TEXT,
  gstin           TEXT,
  billing_terms   TEXT,
  credit_limit    NUMERIC(15, 2) DEFAULT 0,
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_customers_credit_limit CHECK (credit_limit >= 0)
);

COMMENT ON TABLE public.customers IS 'Individual customers, optionally linked to a parent company';

CREATE INDEX IF NOT EXISTS idx_customers_company_id ON public.customers(company_id);
CREATE INDEX IF NOT EXISTS idx_customers_name ON public.customers(name);
CREATE INDEX IF NOT EXISTS idx_customers_city ON public.customers(city);
CREATE INDEX IF NOT EXISTS idx_customers_is_active ON public.customers(is_active);

CREATE TRIGGER set_customers_updated_at
  BEFORE UPDATE ON public.customers
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: customer_addresses
-- Multiple addresses per customer (billing, pickup, delivery)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.customer_addresses (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id    UUID NOT NULL REFERENCES public.customers(id) ON DELETE CASCADE,
  address_type   public.address_type NOT NULL DEFAULT 'billing',
  address_line1  TEXT NOT NULL,
  address_line2  TEXT,
  city           TEXT NOT NULL,
  area           TEXT,
  pin_code       TEXT,
  is_default     BOOLEAN NOT NULL DEFAULT FALSE,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.customer_addresses IS 'Multiple addresses per customer: billing, pickup, and delivery locations';

CREATE INDEX IF NOT EXISTS idx_customer_addresses_customer_id ON public.customer_addresses(customer_id);
CREATE INDEX IF NOT EXISTS idx_customer_addresses_type ON public.customer_addresses(address_type);

CREATE TRIGGER set_customer_addresses_updated_at
  BEFORE UPDATE ON public.customer_addresses
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: rate_cards
-- Pricing agreements with customers
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.rate_cards (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id     UUID NOT NULL REFERENCES public.customers(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  effective_from  DATE NOT NULL,
  effective_to    DATE,
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_rate_cards_date_range CHECK (effective_to IS NULL OR effective_to >= effective_from)
);

COMMENT ON TABLE public.rate_cards IS 'Pricing agreements / rate cards for customers';

CREATE INDEX IF NOT EXISTS idx_rate_cards_customer_id ON public.rate_cards(customer_id);
CREATE INDEX IF NOT EXISTS idx_rate_cards_active ON public.rate_cards(is_active) WHERE is_active = TRUE;

CREATE TRIGGER set_rate_cards_updated_at
  BEFORE UPDATE ON public.rate_cards
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: rate_card_items
-- Individual line items within a rate card
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.rate_card_items (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  rate_card_id    UUID NOT NULL REFERENCES public.rate_cards(id) ON DELETE CASCADE,
  service_type    public.service_type NOT NULL,
  description     TEXT,
  rate            NUMERIC(15, 2) NOT NULL,
  unit            TEXT,            -- e.g. 'kg', 'trip', 'km', 'month'
  min_charge      NUMERIC(15, 2),
  max_charge      NUMERIC(15, 2),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_rate_card_items_rate CHECK (rate >= 0),
  CONSTRAINT chk_rate_card_items_min CHECK (min_charge IS NULL OR min_charge >= 0),
  CONSTRAINT chk_rate_card_items_max CHECK (max_charge IS NULL OR max_charge >= 0),
  CONSTRAINT chk_rate_card_items_min_max CHECK (
    min_charge IS NULL OR max_charge IS NULL OR max_charge >= min_charge
  )
);

COMMENT ON TABLE public.rate_card_items IS 'Individual rate line items within a rate card';

CREATE INDEX IF NOT EXISTS idx_rate_card_items_rate_card_id ON public.rate_card_items(rate_card_id);

CREATE TRIGGER set_rate_card_items_updated_at
  BEFORE UPDATE ON public.rate_card_items
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();


-- ============================================================================
-- FILE: 00003_goods_warehouse.sql
-- ============================================================================

-- ============================================================================
-- Migration 00003: Goods Receipts & Warehouse Management
-- Shree Satguru Transport Management System
-- ============================================================================

-- ============================================================================
-- ENUMs
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.goods_priority AS ENUM ('normal', 'high', 'urgent');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.goods_status AS ENUM (
    'expected',
    'received',
    'verification_pending',
    'available',
    'reserved',
    'partially_dispatched',
    'dispatched',
    'delivered',
    'damaged',
    'on_hold',
    'returned'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.inventory_movement_type AS ENUM (
    'receipt',
    'adjustment',
    'reservation',
    'loading',
    'dispatch',
    'return',
    'correction',
    'transfer'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: warehouses
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.warehouses (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name          TEXT NOT NULL,
  code          TEXT UNIQUE NOT NULL,
  address       TEXT,
  city          TEXT,
  capacity_sqft NUMERIC(12, 2),
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.warehouses IS 'Physical warehouse / godown locations';

CREATE INDEX IF NOT EXISTS idx_warehouses_code ON public.warehouses(code);
CREATE INDEX IF NOT EXISTS idx_warehouses_city ON public.warehouses(city);
CREATE INDEX IF NOT EXISTS idx_warehouses_is_active ON public.warehouses(is_active);

CREATE TRIGGER set_warehouses_updated_at
  BEFORE UPDATE ON public.warehouses
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: warehouse_locations
-- Sections, racks, shelves within a warehouse
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.warehouse_locations (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  warehouse_id  UUID NOT NULL REFERENCES public.warehouses(id) ON DELETE CASCADE,
  name          TEXT NOT NULL,
  section       TEXT,
  rack          TEXT,
  shelf         TEXT,
  capacity      TEXT,           -- free-form capacity description
  notes         TEXT,
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.warehouse_locations IS 'Storage locations within a warehouse (section/rack/shelf)';

CREATE INDEX IF NOT EXISTS idx_warehouse_locations_warehouse_id ON public.warehouse_locations(warehouse_id);

CREATE TRIGGER set_warehouse_locations_updated_at
  BEFORE UPDATE ON public.warehouse_locations
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: goods_receipts
-- Master record for received goods / consignments
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.goods_receipts (
  id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_number          TEXT NOT NULL,
  challan_number          TEXT,
  invoice_date            DATE,
  consignor_company_id    UUID NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,
  consignee_customer_id   UUID REFERENCES public.customers(id) ON DELETE SET NULL,
  contact_number          TEXT,
  pickup_address          TEXT,
  delivery_address        TEXT,
  delivery_city           TEXT,
  delivery_area           TEXT,
  delivery_pin_code       TEXT,
  product_category        TEXT,
  product_name            TEXT,
  product_description     TEXT,
  quantity                NUMERIC(10, 3) NOT NULL DEFAULT 0,
  unit                    TEXT,             -- e.g. 'pcs', 'kg', 'box', 'carton'
  weight_kg               NUMERIC(10, 3) DEFAULT 0,
  volume_cbm              NUMERIC(10, 3) DEFAULT 0,
  declared_value          NUMERIC(15, 2) DEFAULT 0,
  expected_arrival_date   DATE,
  delivery_deadline       DATE,
  priority                public.goods_priority NOT NULL DEFAULT 'normal',
  handling_instructions   TEXT,
  status                  public.goods_status NOT NULL DEFAULT 'expected',
  invoice_attachment_url  TEXT,
  challan_attachment_url  TEXT,
  created_by              UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  warehouse_id            UUID REFERENCES public.warehouses(id) ON DELETE SET NULL,
  warehouse_location_id   UUID REFERENCES public.warehouse_locations(id) ON DELETE SET NULL,
  received_at             TIMESTAMPTZ,
  verified_at             TIMESTAMPTZ,
  verified_by             UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  notes                   TEXT,
  created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  -- Prevent duplicate invoice per consignor
  CONSTRAINT uq_goods_receipts_invoice_consignor UNIQUE (invoice_number, consignor_company_id),

  -- Quantity validations
  CONSTRAINT chk_goods_receipts_quantity CHECK (quantity >= 0),
  CONSTRAINT chk_goods_receipts_weight CHECK (weight_kg >= 0),
  CONSTRAINT chk_goods_receipts_volume CHECK (volume_cbm >= 0),
  CONSTRAINT chk_goods_receipts_value CHECK (declared_value >= 0)
);

COMMENT ON TABLE public.goods_receipts IS 'Master record for every goods consignment received';
COMMENT ON COLUMN public.goods_receipts.invoice_number IS 'Consignor invoice / bilti number';
COMMENT ON COLUMN public.goods_receipts.challan_number IS 'Delivery challan number';

CREATE INDEX IF NOT EXISTS idx_goods_receipts_invoice_number ON public.goods_receipts(invoice_number);
CREATE INDEX IF NOT EXISTS idx_goods_receipts_challan_number ON public.goods_receipts(challan_number);
CREATE INDEX IF NOT EXISTS idx_goods_receipts_status ON public.goods_receipts(status);
CREATE INDEX IF NOT EXISTS idx_goods_receipts_consignor ON public.goods_receipts(consignor_company_id);
CREATE INDEX IF NOT EXISTS idx_goods_receipts_consignee ON public.goods_receipts(consignee_customer_id);
CREATE INDEX IF NOT EXISTS idx_goods_receipts_warehouse ON public.goods_receipts(warehouse_id);
CREATE INDEX IF NOT EXISTS idx_goods_receipts_priority ON public.goods_receipts(priority) WHERE priority != 'normal';
CREATE INDEX IF NOT EXISTS idx_goods_receipts_created_at ON public.goods_receipts(created_at DESC);

CREATE TRIGGER set_goods_receipts_updated_at
  BEFORE UPDATE ON public.goods_receipts
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: goods_items
-- Individual items / line items within a goods receipt
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.goods_items (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  goods_receipt_id    UUID NOT NULL REFERENCES public.goods_receipts(id) ON DELETE CASCADE,
  product_name        TEXT NOT NULL,
  description         TEXT,
  quantity            NUMERIC(10, 3) NOT NULL DEFAULT 0,
  unit                TEXT,
  weight_kg           NUMERIC(10, 3) DEFAULT 0,
  accepted_quantity   NUMERIC(10, 3) DEFAULT 0,
  damaged_quantity    NUMERIC(10, 3) DEFAULT 0,
  missing_quantity    NUMERIC(10, 3) DEFAULT 0,
  rejected_quantity   NUMERIC(10, 3) DEFAULT 0,
  excess_quantity     NUMERIC(10, 3) DEFAULT 0,
  dispatched_quantity NUMERIC(10, 3) DEFAULT 0,
  delivered_quantity  NUMERIC(10, 3) DEFAULT 0,
  remaining_quantity  NUMERIC(10, 3) DEFAULT 0,
  status              public.goods_status NOT NULL DEFAULT 'expected',
  notes               TEXT,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_goods_items_quantity CHECK (quantity >= 0),
  CONSTRAINT chk_goods_items_weight CHECK (weight_kg >= 0),
  CONSTRAINT chk_goods_items_accepted CHECK (accepted_quantity >= 0),
  CONSTRAINT chk_goods_items_damaged CHECK (damaged_quantity >= 0),
  CONSTRAINT chk_goods_items_missing CHECK (missing_quantity >= 0),
  CONSTRAINT chk_goods_items_rejected CHECK (rejected_quantity >= 0),
  CONSTRAINT chk_goods_items_excess CHECK (excess_quantity >= 0),
  CONSTRAINT chk_goods_items_dispatched CHECK (dispatched_quantity >= 0),
  CONSTRAINT chk_goods_items_delivered CHECK (delivered_quantity >= 0),
  CONSTRAINT chk_goods_items_remaining CHECK (remaining_quantity >= 0)
);

COMMENT ON TABLE public.goods_items IS 'Individual line items within a goods receipt';

CREATE INDEX IF NOT EXISTS idx_goods_items_receipt_id ON public.goods_items(goods_receipt_id);
CREATE INDEX IF NOT EXISTS idx_goods_items_status ON public.goods_items(status);

CREATE TRIGGER set_goods_items_updated_at
  BEFORE UPDATE ON public.goods_items
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: inventory_movements
-- Tracks every stock movement (receipt, dispatch, transfer, etc.)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.inventory_movements (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  goods_receipt_id      UUID NOT NULL REFERENCES public.goods_receipts(id) ON DELETE CASCADE,
  goods_item_id         UUID REFERENCES public.goods_items(id) ON DELETE SET NULL,
  warehouse_id          UUID REFERENCES public.warehouses(id) ON DELETE SET NULL,
  warehouse_location_id UUID REFERENCES public.warehouse_locations(id) ON DELETE SET NULL,
  movement_type         public.inventory_movement_type NOT NULL,
  quantity              NUMERIC(10, 3) NOT NULL,
  reference_type        TEXT,       -- e.g. 'dispatch', 'loading_operation', 'adjustment'
  reference_id          UUID,       -- ID of the referencing entity
  remarks               TEXT,
  performed_by          UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.inventory_movements IS 'Immutable log of every inventory stock movement';

CREATE INDEX IF NOT EXISTS idx_inventory_movements_receipt ON public.inventory_movements(goods_receipt_id);
CREATE INDEX IF NOT EXISTS idx_inventory_movements_item ON public.inventory_movements(goods_item_id);
CREATE INDEX IF NOT EXISTS idx_inventory_movements_warehouse ON public.inventory_movements(warehouse_id);
CREATE INDEX IF NOT EXISTS idx_inventory_movements_type ON public.inventory_movements(movement_type);
CREATE INDEX IF NOT EXISTS idx_inventory_movements_created_at ON public.inventory_movements(created_at DESC);


-- ============================================================================
-- FILE: 00004_drivers_vehicles.sql
-- ============================================================================

-- ============================================================================
-- Migration 00004: Drivers & Vehicles
-- Shree Satguru Transport Management System
-- ============================================================================

-- ============================================================================
-- ENUMs
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.employment_status AS ENUM ('active', 'inactive', 'terminated', 'on_leave');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.salary_type AS ENUM ('monthly', 'daily', 'trip_based', 'custom');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.vehicle_type AS ENUM ('truck', 'tempo', 'mini_truck', 'pickup', 'other');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.fuel_type AS ENUM ('diesel', 'petrol', 'cng', 'electric');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.vehicle_status AS ENUM ('available', 'assigned', 'on_trip', 'under_maintenance', 'inactive');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.maintenance_type AS ENUM ('scheduled', 'repair', 'breakdown', 'inspection');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.maintenance_status AS ENUM ('scheduled', 'in_progress', 'completed', 'cancelled');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: drivers
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.drivers (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id          UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  full_name           TEXT NOT NULL,
  photograph_url      TEXT,
  phone               TEXT,
  address             TEXT,
  emergency_contact   TEXT,
  emergency_phone     TEXT,
  joining_date        DATE,
  employment_status   public.employment_status NOT NULL DEFAULT 'active',
  licence_number      TEXT,
  licence_class       TEXT,
  licence_expiry      DATE,
  salary_type         public.salary_type NOT NULL DEFAULT 'monthly',
  monthly_salary      NUMERIC(15, 2) DEFAULT 0,
  daily_wage          NUMERIC(15, 2) DEFAULT 0,
  trip_rate           NUMERIC(15, 2) DEFAULT 0,
  assigned_vehicle_id UUID,        -- FK added after vehicles table creation
  notes               TEXT,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_drivers_monthly_salary CHECK (monthly_salary >= 0),
  CONSTRAINT chk_drivers_daily_wage CHECK (daily_wage >= 0),
  CONSTRAINT chk_drivers_trip_rate CHECK (trip_rate >= 0)
);

COMMENT ON TABLE public.drivers IS 'Driver master records with licence, salary, and assignment details';

CREATE INDEX IF NOT EXISTS idx_drivers_profile_id ON public.drivers(profile_id);
CREATE INDEX IF NOT EXISTS idx_drivers_phone ON public.drivers(phone);
CREATE INDEX IF NOT EXISTS idx_drivers_status ON public.drivers(employment_status);
CREATE INDEX IF NOT EXISTS idx_drivers_licence_expiry ON public.drivers(licence_expiry);

CREATE TRIGGER set_drivers_updated_at
  BEFORE UPDATE ON public.drivers
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: driver_documents
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.driver_documents (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  driver_id       UUID NOT NULL REFERENCES public.drivers(id) ON DELETE CASCADE,
  document_type   TEXT NOT NULL,     -- e.g. 'licence', 'aadhar', 'pan'
  document_number TEXT,
  issue_date      DATE,
  expiry_date     DATE,
  file_url        TEXT,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.driver_documents IS 'Documents associated with a driver (licence, ID proof, etc.)';

CREATE INDEX IF NOT EXISTS idx_driver_documents_driver_id ON public.driver_documents(driver_id);
CREATE INDEX IF NOT EXISTS idx_driver_documents_expiry ON public.driver_documents(expiry_date);

CREATE TRIGGER set_driver_documents_updated_at
  BEFORE UPDATE ON public.driver_documents
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: vehicles
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.vehicles (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  registration_number   TEXT UNIQUE NOT NULL,
  vehicle_type          public.vehicle_type NOT NULL DEFAULT 'truck',
  make                  TEXT,
  model                 TEXT,
  cargo_capacity_kg     NUMERIC(10, 2) DEFAULT 0,
  cargo_capacity_cbm    NUMERIC(10, 2) DEFAULT 0,
  fuel_type             public.fuel_type NOT NULL DEFAULT 'diesel',
  current_odometer      NUMERIC(12, 1) DEFAULT 0,
  insurance_expiry      DATE,
  fitness_expiry        DATE,
  permit_expiry         DATE,
  puc_expiry            DATE,
  assigned_driver_id    UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  status                public.vehicle_status NOT NULL DEFAULT 'available',
  notes                 TEXT,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_vehicles_capacity_kg CHECK (cargo_capacity_kg >= 0),
  CONSTRAINT chk_vehicles_capacity_cbm CHECK (cargo_capacity_cbm >= 0),
  CONSTRAINT chk_vehicles_odometer CHECK (current_odometer >= 0)
);

COMMENT ON TABLE public.vehicles IS 'Fleet vehicle master records';

CREATE INDEX IF NOT EXISTS idx_vehicles_reg_number ON public.vehicles(registration_number);
CREATE INDEX IF NOT EXISTS idx_vehicles_type ON public.vehicles(vehicle_type);
CREATE INDEX IF NOT EXISTS idx_vehicles_status ON public.vehicles(status);
CREATE INDEX IF NOT EXISTS idx_vehicles_assigned_driver ON public.vehicles(assigned_driver_id);
CREATE INDEX IF NOT EXISTS idx_vehicles_insurance_expiry ON public.vehicles(insurance_expiry);
CREATE INDEX IF NOT EXISTS idx_vehicles_fitness_expiry ON public.vehicles(fitness_expiry);

CREATE TRIGGER set_vehicles_updated_at
  BEFORE UPDATE ON public.vehicles
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Add deferred FK from drivers -> vehicles (circular reference)
-- ============================================================================
ALTER TABLE public.drivers
  ADD CONSTRAINT fk_drivers_assigned_vehicle
  FOREIGN KEY (assigned_vehicle_id) REFERENCES public.vehicles(id)
  ON DELETE SET NULL;

-- ============================================================================
-- Table: vehicle_documents
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.vehicle_documents (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  vehicle_id      UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE CASCADE,
  document_type   TEXT NOT NULL,     -- e.g. 'insurance', 'rc', 'permit', 'fitness'
  document_number TEXT,
  issue_date      DATE,
  expiry_date     DATE,
  file_url        TEXT,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.vehicle_documents IS 'Documents associated with a vehicle (insurance, RC, permits)';

CREATE INDEX IF NOT EXISTS idx_vehicle_documents_vehicle_id ON public.vehicle_documents(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_vehicle_documents_expiry ON public.vehicle_documents(expiry_date);

CREATE TRIGGER set_vehicle_documents_updated_at
  BEFORE UPDATE ON public.vehicle_documents
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: vehicle_maintenance
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.vehicle_maintenance (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  vehicle_id            UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE CASCADE,
  maintenance_type      public.maintenance_type NOT NULL,
  description           TEXT,
  start_date            DATE NOT NULL,
  end_date              DATE,
  cost                  NUMERIC(15, 2) DEFAULT 0,
  vendor                TEXT,
  odometer_reading      NUMERIC(12, 1),
  next_maintenance_date DATE,
  next_maintenance_km   NUMERIC(12, 1),
  invoice_number        TEXT,
  receipt_url           TEXT,
  status                public.maintenance_status NOT NULL DEFAULT 'scheduled',
  remarks               TEXT,
  created_by            UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_vehicle_maintenance_cost CHECK (cost >= 0),
  CONSTRAINT chk_vehicle_maintenance_dates CHECK (end_date IS NULL OR end_date >= start_date)
);

COMMENT ON TABLE public.vehicle_maintenance IS 'Vehicle maintenance, repair, and inspection records';

CREATE INDEX IF NOT EXISTS idx_vehicle_maintenance_vehicle_id ON public.vehicle_maintenance(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_vehicle_maintenance_status ON public.vehicle_maintenance(status);
CREATE INDEX IF NOT EXISTS idx_vehicle_maintenance_type ON public.vehicle_maintenance(maintenance_type);
CREATE INDEX IF NOT EXISTS idx_vehicle_maintenance_next_date ON public.vehicle_maintenance(next_maintenance_date);

CREATE TRIGGER set_vehicle_maintenance_updated_at
  BEFORE UPDATE ON public.vehicle_maintenance
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();


-- ============================================================================
-- FILE: 00005_staff_attendance.sql
-- ============================================================================

-- ============================================================================
-- Migration 00005: Staff Members & Attendance
-- Shree Satguru Transport Management System
-- ============================================================================

-- ============================================================================
-- ENUMs
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.staff_type AS ENUM ('driver', 'labourer', 'helper', 'warehouse_staff', 'other');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.payment_method_preference AS ENUM ('cash', 'upi', 'bank_transfer', 'other');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.attendance_status AS ENUM (
    'present', 'absent', 'half_day', 'leave', 'weekly_off', 'holiday'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: staff_members
-- Non-driver staff: labourers, helpers, warehouse staff
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_members (
  id                          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id                  UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  full_name                   TEXT NOT NULL,
  phone                       TEXT,
  address                     TEXT,
  joining_date                DATE,
  employment_status           public.employment_status NOT NULL DEFAULT 'active',
  staff_type                  public.staff_type NOT NULL DEFAULT 'labourer',
  daily_wage                  NUMERIC(15, 2) DEFAULT 0,
  payment_method_preference   public.payment_method_preference DEFAULT 'cash',
  assigned_supervisor_id      UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  notes                       TEXT,
  created_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_staff_members_daily_wage CHECK (daily_wage >= 0)
);

COMMENT ON TABLE public.staff_members IS 'Non-driver staff: labourers, helpers, warehouse workers';

CREATE INDEX IF NOT EXISTS idx_staff_members_profile_id ON public.staff_members(profile_id);
CREATE INDEX IF NOT EXISTS idx_staff_members_type ON public.staff_members(staff_type);
CREATE INDEX IF NOT EXISTS idx_staff_members_status ON public.staff_members(employment_status);
CREATE INDEX IF NOT EXISTS idx_staff_members_supervisor ON public.staff_members(assigned_supervisor_id);

CREATE TRIGGER set_staff_members_updated_at
  BEFORE UPDATE ON public.staff_members
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: driver_attendance
-- Daily attendance records for drivers
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.driver_attendance (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  driver_id         UUID NOT NULL REFERENCES public.drivers(id) ON DELETE CASCADE,
  attendance_date   DATE NOT NULL,
  status            public.attendance_status NOT NULL DEFAULT 'present',
  check_in_time     TIME,
  check_out_time    TIME,
  assigned_vehicle_id UUID REFERENCES public.vehicles(id) ON DELETE SET NULL,
  assigned_trip_id  UUID,          -- FK added later when trips table exists
  remarks           TEXT,
  entered_by        UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT uq_driver_attendance UNIQUE (driver_id, attendance_date)
);

COMMENT ON TABLE public.driver_attendance IS 'Daily attendance records for drivers';

CREATE INDEX IF NOT EXISTS idx_driver_attendance_driver_id ON public.driver_attendance(driver_id);
CREATE INDEX IF NOT EXISTS idx_driver_attendance_date ON public.driver_attendance(attendance_date);
CREATE INDEX IF NOT EXISTS idx_driver_attendance_status ON public.driver_attendance(status);

CREATE TRIGGER set_driver_attendance_updated_at
  BEFORE UPDATE ON public.driver_attendance
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: staff_attendance
-- Daily attendance records for non-driver staff
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_attendance (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  staff_member_id     UUID NOT NULL REFERENCES public.staff_members(id) ON DELETE CASCADE,
  attendance_date     DATE NOT NULL,
  status              public.attendance_status NOT NULL DEFAULT 'present',
  check_in_time       TIME,
  check_out_time      TIME,
  assigned_operation  TEXT,          -- description of assigned task/operation
  remarks             TEXT,
  entered_by          UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT uq_staff_attendance UNIQUE (staff_member_id, attendance_date)
);

COMMENT ON TABLE public.staff_attendance IS 'Daily attendance records for non-driver staff';

CREATE INDEX IF NOT EXISTS idx_staff_attendance_staff_id ON public.staff_attendance(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_staff_attendance_date ON public.staff_attendance(attendance_date);
CREATE INDEX IF NOT EXISTS idx_staff_attendance_status ON public.staff_attendance(status);

CREATE TRIGGER set_staff_attendance_updated_at
  BEFORE UPDATE ON public.staff_attendance
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();


-- ============================================================================
-- FILE: 00006_staff_payroll.sql
-- ============================================================================

-- ============================================================================
-- Migration 00006: Staff Payroll System
-- Shree Satguru Transport Management System
-- ============================================================================

-- ============================================================================
-- ENUMs
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.rate_type AS ENUM ('monthly', 'daily', 'half_day', 'trip_based', 'custom');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.payment_method AS ENUM ('cash', 'upi', 'bank_transfer', 'cheque', 'other');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.approval_status AS ENUM ('pending', 'approved', 'rejected');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.advance_status AS ENUM ('unapplied', 'partially_applied', 'fully_applied');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.payroll_status AS ENUM ('draft', 'review', 'approved', 'finalized', 'cancelled');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.payment_status AS ENUM ('unpaid', 'partially_paid', 'paid');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.earning_type AS ENUM (
    'salary', 'daily_wage', 'half_day_wage', 'trip_allowance',
    'overtime', 'bonus', 'other'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.deduction_type AS ENUM (
    'advance', 'authorized_deduction', 'adjustment', 'other'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.transaction_type AS ENUM (
    'salary_earned', 'wage_earned', 'trip_allowance', 'advance_issued',
    'advance_applied', 'salary_payment', 'deduction', 'adjustment', 'other'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.trip_staff_role AS ENUM ('driver', 'helper', 'loader', 'unloader');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.allowance_payment_status AS ENUM ('unpaid', 'included_in_payroll', 'paid');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.payment_txn_status AS ENUM ('pending', 'completed', 'cancelled');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.approval_entity_type AS ENUM ('payroll', 'advance', 'allowance', 'payment');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: staff_salary_rates
-- Historical salary/wage rates for staff and drivers
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_salary_rates (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  staff_member_id UUID REFERENCES public.staff_members(id) ON DELETE CASCADE,
  driver_id       UUID REFERENCES public.drivers(id) ON DELETE CASCADE,
  rate_type       public.rate_type NOT NULL,
  amount          NUMERIC(15, 2) NOT NULL,
  effective_from  DATE NOT NULL,
  effective_to    DATE,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  -- At least one of staff_member_id or driver_id must be set
  CONSTRAINT chk_salary_rates_person CHECK (
    staff_member_id IS NOT NULL OR driver_id IS NOT NULL
  ),
  CONSTRAINT chk_salary_rates_amount CHECK (amount >= 0),
  CONSTRAINT chk_salary_rates_dates CHECK (
    effective_to IS NULL OR effective_to >= effective_from
  )
);

COMMENT ON TABLE public.staff_salary_rates IS 'Historical salary / wage rate records for staff and drivers';

CREATE INDEX IF NOT EXISTS idx_salary_rates_staff ON public.staff_salary_rates(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_salary_rates_driver ON public.staff_salary_rates(driver_id);
CREATE INDEX IF NOT EXISTS idx_salary_rates_effective ON public.staff_salary_rates(effective_from, effective_to);

CREATE TRIGGER set_staff_salary_rates_updated_at
  BEFORE UPDATE ON public.staff_salary_rates
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: staff_advances
-- Cash/UPI advances given to staff or drivers
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_advances (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  staff_member_id   UUID REFERENCES public.staff_members(id) ON DELETE SET NULL,
  driver_id         UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  staff_type        public.staff_type NOT NULL DEFAULT 'labourer',
  advance_date      DATE NOT NULL,
  amount            NUMERIC(15, 2) NOT NULL,
  payment_method    public.payment_method NOT NULL DEFAULT 'cash',
  payment_reference TEXT,
  related_trip_id   UUID,          -- optional link to a trip
  reason            TEXT,
  receipt_url       TEXT,
  recorded_by       UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  approval_status   public.approval_status NOT NULL DEFAULT 'approved',
  approved_by       UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  status            public.advance_status NOT NULL DEFAULT 'unapplied',
  applied_amount    NUMERIC(15, 2) NOT NULL DEFAULT 0,
  remaining_amount  NUMERIC(15, 2),
  notes             TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_advances_person CHECK (
    staff_member_id IS NOT NULL OR driver_id IS NOT NULL
  ),
  CONSTRAINT chk_advances_amount CHECK (amount > 0),
  CONSTRAINT chk_advances_applied CHECK (applied_amount >= 0),
  CONSTRAINT chk_advances_remaining CHECK (remaining_amount IS NULL OR remaining_amount >= 0)
);

COMMENT ON TABLE public.staff_advances IS 'Advance payments issued to staff and drivers';

CREATE INDEX IF NOT EXISTS idx_advances_staff ON public.staff_advances(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_advances_driver ON public.staff_advances(driver_id);
CREATE INDEX IF NOT EXISTS idx_advances_date ON public.staff_advances(advance_date);
CREATE INDEX IF NOT EXISTS idx_advances_status ON public.staff_advances(status);
CREATE INDEX IF NOT EXISTS idx_advances_approval ON public.staff_advances(approval_status);

CREATE TRIGGER set_staff_advances_updated_at
  BEFORE UPDATE ON public.staff_advances
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: payroll_periods
-- Monthly or custom payroll cycles
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.payroll_periods (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  period_name   TEXT NOT NULL,
  start_date    DATE NOT NULL,
  end_date      DATE NOT NULL,
  status        public.payroll_status NOT NULL DEFAULT 'draft',
  created_by    UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  approved_by   UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  finalized_at  TIMESTAMPTZ,
  notes         TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_payroll_periods_dates CHECK (end_date >= start_date)
);

COMMENT ON TABLE public.payroll_periods IS 'Payroll processing periods (typically monthly)';

CREATE INDEX IF NOT EXISTS idx_payroll_periods_status ON public.payroll_periods(status);
CREATE INDEX IF NOT EXISTS idx_payroll_periods_dates ON public.payroll_periods(start_date, end_date);

CREATE TRIGGER set_payroll_periods_updated_at
  BEFORE UPDATE ON public.payroll_periods
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: payroll_entries
-- Per-person payroll calculation within a period
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.payroll_entries (
  id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  payroll_period_id       UUID NOT NULL REFERENCES public.payroll_periods(id) ON DELETE CASCADE,
  staff_member_id         UUID REFERENCES public.staff_members(id) ON DELETE SET NULL,
  driver_id               UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  staff_type              public.staff_type NOT NULL DEFAULT 'labourer',
  gross_earnings          NUMERIC(15, 2) NOT NULL DEFAULT 0,
  total_advances_applied  NUMERIC(15, 2) NOT NULL DEFAULT 0,
  total_deductions        NUMERIC(15, 2) NOT NULL DEFAULT 0,
  net_payable             NUMERIC(15, 2) NOT NULL DEFAULT 0,
  amount_paid             NUMERIC(15, 2) NOT NULL DEFAULT 0,
  outstanding_amount      NUMERIC(15, 2) NOT NULL DEFAULT 0,
  payment_status          public.payment_status NOT NULL DEFAULT 'unpaid',
  remarks                 TEXT,
  created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_payroll_entries_earnings CHECK (gross_earnings >= 0),
  CONSTRAINT chk_payroll_entries_advances CHECK (total_advances_applied >= 0),
  CONSTRAINT chk_payroll_entries_deductions CHECK (total_deductions >= 0),
  CONSTRAINT chk_payroll_entries_paid CHECK (amount_paid >= 0)
);

COMMENT ON TABLE public.payroll_entries IS 'Individual payroll calculations per staff member per payroll period';

CREATE INDEX IF NOT EXISTS idx_payroll_entries_period ON public.payroll_entries(payroll_period_id);
CREATE INDEX IF NOT EXISTS idx_payroll_entries_staff ON public.payroll_entries(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_payroll_entries_driver ON public.payroll_entries(driver_id);
CREATE INDEX IF NOT EXISTS idx_payroll_entries_payment_status ON public.payroll_entries(payment_status);

CREATE TRIGGER set_payroll_entries_updated_at
  BEFORE UPDATE ON public.payroll_entries
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: staff_earnings
-- Itemized earnings within a payroll entry
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_earnings (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  payroll_entry_id UUID NOT NULL REFERENCES public.payroll_entries(id) ON DELETE CASCADE,
  earning_type    public.earning_type NOT NULL,
  description     TEXT,
  amount          NUMERIC(15, 2) NOT NULL DEFAULT 0,
  reference_id    UUID,            -- e.g. trip_record_id, attendance_id
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_staff_earnings_amount CHECK (amount >= 0)
);

COMMENT ON TABLE public.staff_earnings IS 'Itemized earning line items for a payroll entry';

CREATE INDEX IF NOT EXISTS idx_staff_earnings_entry ON public.staff_earnings(payroll_entry_id);

-- ============================================================================
-- Table: staff_deductions
-- Itemized deductions within a payroll entry
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_deductions (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  payroll_entry_id UUID NOT NULL REFERENCES public.payroll_entries(id) ON DELETE CASCADE,
  deduction_type  public.deduction_type NOT NULL,
  description     TEXT,
  amount          NUMERIC(15, 2) NOT NULL DEFAULT 0,
  advance_id      UUID REFERENCES public.staff_advances(id) ON DELETE SET NULL,
  reference_id    UUID,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_staff_deductions_amount CHECK (amount >= 0)
);

COMMENT ON TABLE public.staff_deductions IS 'Itemized deduction line items for a payroll entry';

CREATE INDEX IF NOT EXISTS idx_staff_deductions_entry ON public.staff_deductions(payroll_entry_id);
CREATE INDEX IF NOT EXISTS idx_staff_deductions_advance ON public.staff_deductions(advance_id);

-- ============================================================================
-- Table: staff_payments
-- Actual payment transactions to staff
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_payments (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  payroll_entry_id UUID REFERENCES public.payroll_entries(id) ON DELETE SET NULL,
  staff_member_id UUID REFERENCES public.staff_members(id) ON DELETE SET NULL,
  driver_id       UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  staff_type      public.staff_type NOT NULL DEFAULT 'labourer',
  payment_date    DATE NOT NULL,
  amount          NUMERIC(15, 2) NOT NULL,
  payment_method  public.payment_method NOT NULL DEFAULT 'cash',
  payment_reference TEXT,
  receipt_url     TEXT,
  remarks         TEXT,
  payment_status  public.payment_txn_status NOT NULL DEFAULT 'pending',
  recorded_by     UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_staff_payments_amount CHECK (amount > 0)
);

COMMENT ON TABLE public.staff_payments IS 'Actual payment transactions made to staff/drivers';

CREATE INDEX IF NOT EXISTS idx_staff_payments_staff ON public.staff_payments(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_staff_payments_driver ON public.staff_payments(driver_id);
CREATE INDEX IF NOT EXISTS idx_staff_payments_date ON public.staff_payments(payment_date);
CREATE INDEX IF NOT EXISTS idx_staff_payments_payroll ON public.staff_payments(payroll_entry_id);
CREATE INDEX IF NOT EXISTS idx_staff_payments_status ON public.staff_payments(payment_status);

CREATE TRIGGER set_staff_payments_updated_at
  BEFORE UPDATE ON public.staff_payments
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: staff_payment_allocations
-- Tracks how a payment is allocated across payroll entries
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_payment_allocations (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  staff_payment_id UUID NOT NULL REFERENCES public.staff_payments(id) ON DELETE CASCADE,
  payroll_entry_id UUID NOT NULL REFERENCES public.payroll_entries(id) ON DELETE CASCADE,
  amount          NUMERIC(15, 2) NOT NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_staff_payment_alloc_amount CHECK (amount > 0)
);

COMMENT ON TABLE public.staff_payment_allocations IS 'Maps payment amounts to payroll entries (many-to-many)';

CREATE INDEX IF NOT EXISTS idx_staff_payment_alloc_payment ON public.staff_payment_allocations(staff_payment_id);
CREATE INDEX IF NOT EXISTS idx_staff_payment_alloc_entry ON public.staff_payment_allocations(payroll_entry_id);

-- ============================================================================
-- Table: staff_ledger_entries
-- Double-entry style running ledger for staff accounts
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_ledger_entries (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  staff_member_id   UUID REFERENCES public.staff_members(id) ON DELETE SET NULL,
  driver_id         UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  staff_type        public.staff_type NOT NULL DEFAULT 'labourer',
  transaction_date  DATE NOT NULL,
  transaction_type  public.transaction_type NOT NULL,
  debit_amount      NUMERIC(15, 2) NOT NULL DEFAULT 0,
  credit_amount     NUMERIC(15, 2) NOT NULL DEFAULT 0,
  balance           NUMERIC(15, 2) NOT NULL DEFAULT 0,
  payment_method    public.payment_method,
  payment_reference TEXT,
  related_trip_id   UUID,
  payroll_period_id UUID REFERENCES public.payroll_periods(id) ON DELETE SET NULL,
  advance_id        UUID REFERENCES public.staff_advances(id) ON DELETE SET NULL,
  payment_id        UUID REFERENCES public.staff_payments(id) ON DELETE SET NULL,
  remarks           TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.staff_ledger_entries IS 'Running ledger of all financial transactions for each staff/driver';

CREATE INDEX IF NOT EXISTS idx_staff_ledger_staff ON public.staff_ledger_entries(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_staff_ledger_driver ON public.staff_ledger_entries(driver_id);
CREATE INDEX IF NOT EXISTS idx_staff_ledger_date ON public.staff_ledger_entries(transaction_date);
CREATE INDEX IF NOT EXISTS idx_staff_ledger_type ON public.staff_ledger_entries(transaction_type);
CREATE INDEX IF NOT EXISTS idx_staff_ledger_payroll ON public.staff_ledger_entries(payroll_period_id);

-- ============================================================================
-- Table: trip_staff_assignments
-- Who is assigned to which trip/dispatch
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.trip_staff_assignments (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dispatch_id     UUID,            -- FK added in migration 00007
  trip_id         UUID,            -- FK added in migration 00007
  staff_member_id UUID REFERENCES public.staff_members(id) ON DELETE SET NULL,
  driver_id       UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  staff_type      public.staff_type NOT NULL DEFAULT 'labourer',
  role            public.trip_staff_role NOT NULL DEFAULT 'helper',
  assignment_date DATE NOT NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.trip_staff_assignments IS 'Staff and driver assignments to dispatches/trips';

CREATE INDEX IF NOT EXISTS idx_trip_staff_assign_dispatch ON public.trip_staff_assignments(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_trip_staff_assign_trip ON public.trip_staff_assignments(trip_id);
CREATE INDEX IF NOT EXISTS idx_trip_staff_assign_staff ON public.trip_staff_assignments(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_trip_staff_assign_driver ON public.trip_staff_assignments(driver_id);
CREATE INDEX IF NOT EXISTS idx_trip_staff_assign_date ON public.trip_staff_assignments(assignment_date);

CREATE TRIGGER set_trip_staff_assignments_updated_at
  BEFORE UPDATE ON public.trip_staff_assignments
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: trip_staff_allowances
-- Per-trip allowances for assigned staff
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.trip_staff_allowances (
  id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  trip_staff_assignment_id UUID NOT NULL REFERENCES public.trip_staff_assignments(id) ON DELETE CASCADE,
  dispatch_id             UUID,          -- FK added in migration 00007
  staff_member_id         UUID REFERENCES public.staff_members(id) ON DELETE SET NULL,
  driver_id               UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  staff_type              public.staff_type NOT NULL DEFAULT 'labourer',
  trip_date               DATE NOT NULL,
  agreed_allowance        NUMERIC(15, 2) NOT NULL DEFAULT 0,
  additional_allowance    NUMERIC(15, 2) NOT NULL DEFAULT 0,
  total_allowance         NUMERIC(15, 2) NOT NULL DEFAULT 0,
  approval_status         public.approval_status NOT NULL DEFAULT 'pending',
  approved_by             UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  payment_status          public.allowance_payment_status NOT NULL DEFAULT 'unpaid',
  payroll_entry_id        UUID REFERENCES public.payroll_entries(id) ON DELETE SET NULL,
  remarks                 TEXT,
  created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_allowances_agreed CHECK (agreed_allowance >= 0),
  CONSTRAINT chk_allowances_additional CHECK (additional_allowance >= 0),
  CONSTRAINT chk_allowances_total CHECK (total_allowance >= 0)
);

COMMENT ON TABLE public.trip_staff_allowances IS 'Per-trip allowances for staff assigned to dispatches';

CREATE INDEX IF NOT EXISTS idx_trip_allowances_assignment ON public.trip_staff_allowances(trip_staff_assignment_id);
CREATE INDEX IF NOT EXISTS idx_trip_allowances_dispatch ON public.trip_staff_allowances(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_trip_allowances_staff ON public.trip_staff_allowances(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_trip_allowances_driver ON public.trip_staff_allowances(driver_id);
CREATE INDEX IF NOT EXISTS idx_trip_allowances_approval ON public.trip_staff_allowances(approval_status);
CREATE INDEX IF NOT EXISTS idx_trip_allowances_payment ON public.trip_staff_allowances(payment_status);

CREATE TRIGGER set_trip_staff_allowances_updated_at
  BEFORE UPDATE ON public.trip_staff_allowances
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: staff_payment_approvals
-- Approval workflow for payroll, advances, allowances, payments
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.staff_payment_approvals (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  entity_type     public.approval_entity_type NOT NULL,
  entity_id       UUID NOT NULL,
  approval_status public.approval_status NOT NULL DEFAULT 'pending',
  approved_by     UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  approval_date   TIMESTAMPTZ,
  remarks         TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.staff_payment_approvals IS 'Approval records for payroll, advances, allowances, and payments';

CREATE INDEX IF NOT EXISTS idx_payment_approvals_entity ON public.staff_payment_approvals(entity_type, entity_id);
CREATE INDEX IF NOT EXISTS idx_payment_approvals_status ON public.staff_payment_approvals(approval_status);
CREATE INDEX IF NOT EXISTS idx_payment_approvals_approved_by ON public.staff_payment_approvals(approved_by);


-- ============================================================================
-- FILE: 00007_dispatch_delivery.sql
-- ============================================================================

-- ============================================================================
-- Migration 00007: Dispatch, Delivery & Trip Records
-- Shree Satguru Transport Management System
-- ============================================================================

-- ============================================================================
-- ENUMs
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.dispatch_status AS ENUM (
    'draft', 'planned', 'loading', 'in_transit', 'completed', 'cancelled'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.stop_status AS ENUM ('pending', 'arrived', 'completed', 'skipped');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.dispatch_item_status AS ENUM (
    'assigned', 'loaded', 'in_transit', 'delivered', 'returned', 'failed'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.delivery_status AS ENUM (
    'pending', 'assigned', 'loaded', 'in_transit', 'delivered',
    'failed', 'rescheduled', 'returned', 'on_hold'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: dispatches
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.dispatches (
  id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dispatch_number         TEXT UNIQUE NOT NULL,
  dispatch_date           DATE NOT NULL,
  vehicle_id              UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE RESTRICT,
  driver_id               UUID NOT NULL REFERENCES public.drivers(id) ON DELETE RESTRICT,
  planned_departure       TIMESTAMPTZ,
  actual_departure        TIMESTAMPTZ,
  planned_arrival         TIMESTAMPTZ,
  actual_arrival          TIMESTAMPTZ,
  planned_distance_km     NUMERIC(10, 2) DEFAULT 0,
  actual_distance_km      NUMERIC(10, 2) DEFAULT 0,
  cargo_weight_kg         NUMERIC(10, 3) DEFAULT 0,
  capacity_utilization_pct NUMERIC(5, 2) DEFAULT 0,
  status                  public.dispatch_status NOT NULL DEFAULT 'draft',
  planned_cost            NUMERIC(15, 2) DEFAULT 0,
  actual_cost             NUMERIC(15, 2) DEFAULT 0,
  notes                   TEXT,
  created_by              UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  approved_by             UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_dispatches_distance_planned CHECK (planned_distance_km >= 0),
  CONSTRAINT chk_dispatches_distance_actual CHECK (actual_distance_km >= 0),
  CONSTRAINT chk_dispatches_cargo CHECK (cargo_weight_kg >= 0),
  CONSTRAINT chk_dispatches_utilization CHECK (
    capacity_utilization_pct >= 0 AND capacity_utilization_pct <= 100
  ),
  CONSTRAINT chk_dispatches_planned_cost CHECK (planned_cost >= 0),
  CONSTRAINT chk_dispatches_actual_cost CHECK (actual_cost >= 0)
);

COMMENT ON TABLE public.dispatches IS 'Dispatch records: a vehicle+driver trip carrying goods to one or more stops';

CREATE INDEX IF NOT EXISTS idx_dispatches_number ON public.dispatches(dispatch_number);
CREATE INDEX IF NOT EXISTS idx_dispatches_date ON public.dispatches(dispatch_date);
CREATE INDEX IF NOT EXISTS idx_dispatches_vehicle ON public.dispatches(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_dispatches_driver ON public.dispatches(driver_id);
CREATE INDEX IF NOT EXISTS idx_dispatches_status ON public.dispatches(status);
CREATE INDEX IF NOT EXISTS idx_dispatches_created_at ON public.dispatches(created_at DESC);

CREATE TRIGGER set_dispatches_updated_at
  BEFORE UPDATE ON public.dispatches
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: dispatch_stops
-- Ordered stops within a dispatch route
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.dispatch_stops (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dispatch_id       UUID NOT NULL REFERENCES public.dispatches(id) ON DELETE CASCADE,
  stop_sequence     INTEGER NOT NULL,
  customer_id       UUID REFERENCES public.customers(id) ON DELETE SET NULL,
  company_id        UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  delivery_address  TEXT,
  city              TEXT,
  area              TEXT,
  pin_code          TEXT,
  planned_arrival   TIMESTAMPTZ,
  actual_arrival    TIMESTAMPTZ,
  status            public.stop_status NOT NULL DEFAULT 'pending',
  notes             TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_dispatch_stops_sequence CHECK (stop_sequence > 0)
);

COMMENT ON TABLE public.dispatch_stops IS 'Ordered delivery stops within a dispatch route';

CREATE INDEX IF NOT EXISTS idx_dispatch_stops_dispatch ON public.dispatch_stops(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_dispatch_stops_customer ON public.dispatch_stops(customer_id);
CREATE INDEX IF NOT EXISTS idx_dispatch_stops_status ON public.dispatch_stops(status);
CREATE UNIQUE INDEX IF NOT EXISTS uq_dispatch_stops_sequence ON public.dispatch_stops(dispatch_id, stop_sequence);

CREATE TRIGGER set_dispatch_stops_updated_at
  BEFORE UPDATE ON public.dispatch_stops
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: dispatch_items
-- Goods assigned to a dispatch (linked to stops)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.dispatch_items (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dispatch_id       UUID NOT NULL REFERENCES public.dispatches(id) ON DELETE CASCADE,
  dispatch_stop_id  UUID NOT NULL REFERENCES public.dispatch_stops(id) ON DELETE CASCADE,
  goods_receipt_id  UUID NOT NULL REFERENCES public.goods_receipts(id) ON DELETE RESTRICT,
  goods_item_id     UUID REFERENCES public.goods_items(id) ON DELETE SET NULL,
  quantity          NUMERIC(10, 3) NOT NULL DEFAULT 0,
  weight_kg         NUMERIC(10, 3) DEFAULT 0,
  status            public.dispatch_item_status NOT NULL DEFAULT 'assigned',
  notes             TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_dispatch_items_quantity CHECK (quantity >= 0),
  CONSTRAINT chk_dispatch_items_weight CHECK (weight_kg >= 0)
);

COMMENT ON TABLE public.dispatch_items IS 'Goods items assigned to a dispatch, linked to their destination stop';

CREATE INDEX IF NOT EXISTS idx_dispatch_items_dispatch ON public.dispatch_items(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_dispatch_items_stop ON public.dispatch_items(dispatch_stop_id);
CREATE INDEX IF NOT EXISTS idx_dispatch_items_goods_receipt ON public.dispatch_items(goods_receipt_id);
CREATE INDEX IF NOT EXISTS idx_dispatch_items_status ON public.dispatch_items(status);

CREATE TRIGGER set_dispatch_items_updated_at
  BEFORE UPDATE ON public.dispatch_items
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: deliveries
-- Delivery records (one per stop / goods receipt)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.deliveries (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dispatch_id           UUID NOT NULL REFERENCES public.dispatches(id) ON DELETE CASCADE,
  dispatch_stop_id      UUID REFERENCES public.dispatch_stops(id) ON DELETE SET NULL,
  driver_id             UUID NOT NULL REFERENCES public.drivers(id) ON DELETE RESTRICT,
  vehicle_id            UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE RESTRICT,
  customer_id           UUID REFERENCES public.customers(id) ON DELETE SET NULL,
  company_id            UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  destination_address   TEXT,
  destination_city      TEXT,
  goods_receipt_id      UUID REFERENCES public.goods_receipts(id) ON DELETE SET NULL,
  planned_arrival       TIMESTAMPTZ,
  actual_arrival        TIMESTAMPTZ,
  delivered_quantity     NUMERIC(10, 3) DEFAULT 0,
  remaining_quantity     NUMERIC(10, 3) DEFAULT 0,
  receiver_name         TEXT,
  delivery_remarks      TEXT,
  status                public.delivery_status NOT NULL DEFAULT 'pending',
  failure_reason        TEXT,
  rescheduled_date      DATE,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_deliveries_delivered_qty CHECK (delivered_quantity >= 0),
  CONSTRAINT chk_deliveries_remaining_qty CHECK (remaining_quantity >= 0)
);

COMMENT ON TABLE public.deliveries IS 'Individual delivery records per stop/consignment';

CREATE INDEX IF NOT EXISTS idx_deliveries_dispatch ON public.deliveries(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_deliveries_driver ON public.deliveries(driver_id);
CREATE INDEX IF NOT EXISTS idx_deliveries_vehicle ON public.deliveries(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_deliveries_customer ON public.deliveries(customer_id);
CREATE INDEX IF NOT EXISTS idx_deliveries_goods_receipt ON public.deliveries(goods_receipt_id);
CREATE INDEX IF NOT EXISTS idx_deliveries_status ON public.deliveries(status);
CREATE INDEX IF NOT EXISTS idx_deliveries_created_at ON public.deliveries(created_at DESC);

CREATE TRIGGER set_deliveries_updated_at
  BEFORE UPDATE ON public.deliveries
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: delivery_status_history
-- Immutable log of delivery status changes
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.delivery_status_history (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  delivery_id UUID NOT NULL REFERENCES public.deliveries(id) ON DELETE CASCADE,
  status      public.delivery_status NOT NULL,
  changed_by  UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  remarks     TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.delivery_status_history IS 'Immutable audit log of delivery status transitions';

CREATE INDEX IF NOT EXISTS idx_delivery_status_history_delivery ON public.delivery_status_history(delivery_id);
CREATE INDEX IF NOT EXISTS idx_delivery_status_history_created ON public.delivery_status_history(created_at DESC);

-- ============================================================================
-- Table: proof_of_delivery
-- Evidence of successful delivery
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.proof_of_delivery (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  delivery_id           UUID NOT NULL REFERENCES public.deliveries(id) ON DELETE CASCADE,
  photograph_url        TEXT,
  signed_receipt_url    TEXT,
  receiver_name         TEXT,
  receiver_phone        TEXT,
  receiver_signature_url TEXT,
  remarks               TEXT,
  captured_at           TIMESTAMPTZ,
  captured_by           UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.proof_of_delivery IS 'Proof of delivery: photos, signatures, receiver details';

CREATE INDEX IF NOT EXISTS idx_pod_delivery ON public.proof_of_delivery(delivery_id);

-- ============================================================================
-- Table: trip_records
-- Completed trip summary (distance, fuel, expenses)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.trip_records (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  dispatch_id     UUID REFERENCES public.dispatches(id) ON DELETE SET NULL,
  vehicle_id      UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE RESTRICT,
  driver_id       UUID NOT NULL REFERENCES public.drivers(id) ON DELETE RESTRICT,
  trip_date       DATE NOT NULL,
  start_time      TIMESTAMPTZ,
  end_time        TIMESTAMPTZ,
  start_odometer  NUMERIC(12, 1) DEFAULT 0,
  end_odometer    NUMERIC(12, 1) DEFAULT 0,
  total_km        NUMERIC(10, 2) DEFAULT 0,
  fuel_cost       NUMERIC(15, 2) DEFAULT 0,
  toll_cost       NUMERIC(15, 2) DEFAULT 0,
  other_expenses  NUMERIC(15, 2) DEFAULT 0,
  remarks         TEXT,
  created_by      UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_trip_records_odometer CHECK (end_odometer >= start_odometer),
  CONSTRAINT chk_trip_records_km CHECK (total_km >= 0),
  CONSTRAINT chk_trip_records_fuel CHECK (fuel_cost >= 0),
  CONSTRAINT chk_trip_records_toll CHECK (toll_cost >= 0),
  CONSTRAINT chk_trip_records_expenses CHECK (other_expenses >= 0)
);

COMMENT ON TABLE public.trip_records IS 'Trip summary: distance, fuel, tolls, and expenses per dispatch';

CREATE INDEX IF NOT EXISTS idx_trip_records_dispatch ON public.trip_records(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_trip_records_vehicle ON public.trip_records(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_trip_records_driver ON public.trip_records(driver_id);
CREATE INDEX IF NOT EXISTS idx_trip_records_date ON public.trip_records(trip_date);

CREATE TRIGGER set_trip_records_updated_at
  BEFORE UPDATE ON public.trip_records
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: fuel_logs
-- Individual fuel fill-up records
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.fuel_logs (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  vehicle_id      UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE CASCADE,
  driver_id       UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  trip_record_id  UUID REFERENCES public.trip_records(id) ON DELETE SET NULL,
  log_date        DATE NOT NULL,
  fuel_type       TEXT,            -- diesel, petrol, cng, etc.
  quantity_liters NUMERIC(8, 2) NOT NULL DEFAULT 0,
  amount          NUMERIC(15, 2) NOT NULL DEFAULT 0,
  odometer_reading NUMERIC(12, 1),
  station_name    TEXT,
  receipt_url     TEXT,
  created_by      UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_fuel_logs_quantity CHECK (quantity_liters >= 0),
  CONSTRAINT chk_fuel_logs_amount CHECK (amount >= 0)
);

COMMENT ON TABLE public.fuel_logs IS 'Individual fuel fill-up records for vehicles';

CREATE INDEX IF NOT EXISTS idx_fuel_logs_vehicle ON public.fuel_logs(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_fuel_logs_driver ON public.fuel_logs(driver_id);
CREATE INDEX IF NOT EXISTS idx_fuel_logs_trip ON public.fuel_logs(trip_record_id);
CREATE INDEX IF NOT EXISTS idx_fuel_logs_date ON public.fuel_logs(log_date);

CREATE TRIGGER set_fuel_logs_updated_at
  BEFORE UPDATE ON public.fuel_logs
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Add deferred FKs from migration 00006 tables
-- ============================================================================
ALTER TABLE public.trip_staff_assignments
  ADD CONSTRAINT fk_trip_staff_assignments_dispatch
  FOREIGN KEY (dispatch_id) REFERENCES public.dispatches(id)
  ON DELETE SET NULL;

ALTER TABLE public.trip_staff_assignments
  ADD CONSTRAINT fk_trip_staff_assignments_trip
  FOREIGN KEY (trip_id) REFERENCES public.trip_records(id)
  ON DELETE SET NULL;

ALTER TABLE public.trip_staff_allowances
  ADD CONSTRAINT fk_trip_staff_allowances_dispatch
  FOREIGN KEY (dispatch_id) REFERENCES public.dispatches(id)
  ON DELETE SET NULL;


-- ============================================================================
-- FILE: 00008_loading_unloading.sql
-- ============================================================================

-- ============================================================================
-- Migration 00008: Loading & Unloading Operations
-- Shree Satguru Transport Management System
-- ============================================================================

-- ============================================================================
-- ENUMs
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.operation_type AS ENUM ('loading', 'unloading');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.operation_status AS ENUM (
    'scheduled', 'in_progress', 'completed', 'verified', 'cancelled'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: loading_unloading_operations
-- Master record for loading/unloading events
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.loading_unloading_operations (
  id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_type          public.operation_type NOT NULL,
  operation_date          DATE NOT NULL,
  start_time              TIME,
  completion_time         TIME,
  warehouse_id            UUID REFERENCES public.warehouses(id) ON DELETE SET NULL,
  vehicle_id              UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE RESTRICT,
  driver_id               UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  dispatch_id             UUID REFERENCES public.dispatches(id) ON DELETE SET NULL,
  status                  public.operation_status NOT NULL DEFAULT 'scheduled',
  remarks                 TEXT,
  photographs             TEXT[],        -- array of photo URLs
  supporting_documents    TEXT[],        -- array of document URLs
  responsible_employee    UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  verified_by             UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  verified_at             TIMESTAMPTZ,
  created_by              UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.loading_unloading_operations IS 'Master record for loading/unloading operations at warehouse or vehicle';

CREATE INDEX IF NOT EXISTS idx_load_unload_ops_type ON public.loading_unloading_operations(operation_type);
CREATE INDEX IF NOT EXISTS idx_load_unload_ops_date ON public.loading_unloading_operations(operation_date);
CREATE INDEX IF NOT EXISTS idx_load_unload_ops_warehouse ON public.loading_unloading_operations(warehouse_id);
CREATE INDEX IF NOT EXISTS idx_load_unload_ops_vehicle ON public.loading_unloading_operations(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_load_unload_ops_dispatch ON public.loading_unloading_operations(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_load_unload_ops_status ON public.loading_unloading_operations(status);

CREATE TRIGGER set_loading_unloading_operations_updated_at
  BEFORE UPDATE ON public.loading_unloading_operations
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: loading_unloading_items
-- Individual items handled in an operation
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.loading_unloading_items (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_id      UUID NOT NULL REFERENCES public.loading_unloading_operations(id) ON DELETE CASCADE,
  goods_receipt_id  UUID NOT NULL REFERENCES public.goods_receipts(id) ON DELETE RESTRICT,
  goods_item_id     UUID REFERENCES public.goods_items(id) ON DELETE SET NULL,
  invoice_number    TEXT,
  challan_number    TEXT,
  expected_quantity NUMERIC(10, 3) NOT NULL DEFAULT 0,
  actual_quantity   NUMERIC(10, 3) NOT NULL DEFAULT 0,
  num_packages      INTEGER DEFAULT 0,
  weight_kg         NUMERIC(10, 3) DEFAULT 0,
  damaged_quantity  NUMERIC(10, 3) NOT NULL DEFAULT 0,
  missing_quantity  NUMERIC(10, 3) NOT NULL DEFAULT 0,
  excess_quantity   NUMERIC(10, 3) NOT NULL DEFAULT 0,
  remarks           TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_load_items_expected CHECK (expected_quantity >= 0),
  CONSTRAINT chk_load_items_actual CHECK (actual_quantity >= 0),
  CONSTRAINT chk_load_items_packages CHECK (num_packages >= 0),
  CONSTRAINT chk_load_items_weight CHECK (weight_kg >= 0),
  CONSTRAINT chk_load_items_damaged CHECK (damaged_quantity >= 0),
  CONSTRAINT chk_load_items_missing CHECK (missing_quantity >= 0),
  CONSTRAINT chk_load_items_excess CHECK (excess_quantity >= 0)
);

COMMENT ON TABLE public.loading_unloading_items IS 'Items handled during a loading/unloading operation';

CREATE INDEX IF NOT EXISTS idx_load_unload_items_op ON public.loading_unloading_items(operation_id);
CREATE INDEX IF NOT EXISTS idx_load_unload_items_receipt ON public.loading_unloading_items(goods_receipt_id);

CREATE TRIGGER set_loading_unloading_items_updated_at
  BEFORE UPDATE ON public.loading_unloading_items
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: loading_unloading_staff
-- Staff assigned to a loading/unloading operation
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.loading_unloading_staff (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_id    UUID NOT NULL REFERENCES public.loading_unloading_operations(id) ON DELETE CASCADE,
  staff_member_id UUID REFERENCES public.staff_members(id) ON DELETE SET NULL,
  driver_id       UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  role            TEXT,            -- e.g. 'loader', 'unloader', 'supervisor'
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE public.loading_unloading_staff IS 'Staff assigned to loading/unloading operations';

CREATE INDEX IF NOT EXISTS idx_load_unload_staff_op ON public.loading_unloading_staff(operation_id);
CREATE INDEX IF NOT EXISTS idx_load_unload_staff_member ON public.loading_unloading_staff(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_load_unload_staff_driver ON public.loading_unloading_staff(driver_id);


-- ============================================================================
-- FILE: 00009_finance.sql
-- ============================================================================

-- ============================================================================
-- Migration 00009: Finance - Invoices, Payments, Expenses
-- Shree Satguru Transport Management System
-- ============================================================================

-- ============================================================================
-- ENUMs
-- ============================================================================
DO $$ BEGIN
  CREATE TYPE public.invoice_status AS ENUM (
    'draft', 'review', 'approved', 'issued',
    'partially_paid', 'paid', 'overdue', 'cancelled', 'credited'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.customer_payment_method AS ENUM (
    'cash', 'cheque', 'upi', 'bank_transfer', 'neft', 'rtgs', 'other'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.customer_payment_status AS ENUM (
    'pending', 'completed', 'bounced', 'cancelled'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.expense_category AS ENUM (
    'diesel_fuel', 'toll', 'driver_salary', 'labour_wages',
    'driver_allowance', 'vehicle_repair', 'maintenance',
    'loading_unloading', 'parking', 'insurance', 'permits',
    'warehouse_rent', 'office', 'other'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DO $$ BEGIN
  CREATE TYPE public.expense_payment_method AS ENUM (
    'cash', 'upi', 'bank_transfer', 'cheque', 'other'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- ============================================================================
-- Table: invoices
-- Customer billing invoices
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.invoices (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_number      TEXT UNIQUE NOT NULL,
  customer_id         UUID NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  company_id          UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  billing_month       DATE,
  invoice_date        DATE NOT NULL,
  due_date            DATE NOT NULL,
  subtotal            NUMERIC(15, 2) NOT NULL DEFAULT 0,
  tax_amount          NUMERIC(15, 2) NOT NULL DEFAULT 0,
  tax_rate            NUMERIC(5, 2) NOT NULL DEFAULT 0,
  tds_amount          NUMERIC(15, 2) NOT NULL DEFAULT 0,
  total_amount        NUMERIC(15, 2) NOT NULL DEFAULT 0,
  paid_amount         NUMERIC(15, 2) NOT NULL DEFAULT 0,
  outstanding_amount  NUMERIC(15, 2) NOT NULL DEFAULT 0,
  status              public.invoice_status NOT NULL DEFAULT 'draft',
  gst_number          TEXT,
  notes               TEXT,
  approved_by         UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  issued_at           TIMESTAMPTZ,
  created_by          UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_invoices_subtotal CHECK (subtotal >= 0),
  CONSTRAINT chk_invoices_tax_amount CHECK (tax_amount >= 0),
  CONSTRAINT chk_invoices_tax_rate CHECK (tax_rate >= 0 AND tax_rate <= 100),
  CONSTRAINT chk_invoices_tds CHECK (tds_amount >= 0),
  CONSTRAINT chk_invoices_total CHECK (total_amount >= 0),
  CONSTRAINT chk_invoices_paid CHECK (paid_amount >= 0),
  CONSTRAINT chk_invoices_outstanding CHECK (outstanding_amount >= 0),
  CONSTRAINT chk_invoices_due_date CHECK (due_date >= invoice_date)
);

COMMENT ON TABLE public.invoices IS 'Customer billing invoices';

CREATE INDEX IF NOT EXISTS idx_invoices_number ON public.invoices(invoice_number);
CREATE INDEX IF NOT EXISTS idx_invoices_customer ON public.invoices(customer_id);
CREATE INDEX IF NOT EXISTS idx_invoices_company ON public.invoices(company_id);
CREATE INDEX IF NOT EXISTS idx_invoices_status ON public.invoices(status);
CREATE INDEX IF NOT EXISTS idx_invoices_date ON public.invoices(invoice_date);
CREATE INDEX IF NOT EXISTS idx_invoices_due_date ON public.invoices(due_date);
CREATE INDEX IF NOT EXISTS idx_invoices_billing_month ON public.invoices(billing_month);
CREATE INDEX IF NOT EXISTS idx_invoices_overdue ON public.invoices(due_date, status)
  WHERE status IN ('issued', 'partially_paid');

CREATE TRIGGER set_invoices_updated_at
  BEFORE UPDATE ON public.invoices
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: invoice_items
-- Line items within an invoice
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.invoice_items (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_id      UUID NOT NULL REFERENCES public.invoices(id) ON DELETE CASCADE,
  description     TEXT NOT NULL,
  service_type    TEXT,
  quantity        NUMERIC(10, 3) NOT NULL DEFAULT 1,
  unit            TEXT,
  rate            NUMERIC(15, 2) NOT NULL DEFAULT 0,
  amount          NUMERIC(15, 2) NOT NULL DEFAULT 0,
  trip_record_id  UUID REFERENCES public.trip_records(id) ON DELETE SET NULL,
  dispatch_id     UUID REFERENCES public.dispatches(id) ON DELETE SET NULL,
  goods_receipt_id UUID REFERENCES public.goods_receipts(id) ON DELETE SET NULL,
  delivery_id     UUID REFERENCES public.deliveries(id) ON DELETE SET NULL,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_invoice_items_quantity CHECK (quantity >= 0),
  CONSTRAINT chk_invoice_items_rate CHECK (rate >= 0),
  CONSTRAINT chk_invoice_items_amount CHECK (amount >= 0)
);

COMMENT ON TABLE public.invoice_items IS 'Individual line items within a customer invoice';

CREATE INDEX IF NOT EXISTS idx_invoice_items_invoice ON public.invoice_items(invoice_id);
CREATE INDEX IF NOT EXISTS idx_invoice_items_dispatch ON public.invoice_items(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_invoice_items_goods_receipt ON public.invoice_items(goods_receipt_id);

CREATE TRIGGER set_invoice_items_updated_at
  BEFORE UPDATE ON public.invoice_items
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: payments
-- Customer payment receipts
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.payments (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  invoice_id        UUID REFERENCES public.invoices(id) ON DELETE SET NULL,
  customer_id       UUID REFERENCES public.customers(id) ON DELETE SET NULL,
  company_id        UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  payment_date      DATE NOT NULL,
  amount            NUMERIC(15, 2) NOT NULL,
  payment_method    public.customer_payment_method NOT NULL DEFAULT 'bank_transfer',
  payment_reference TEXT,
  bank_name         TEXT,
  cheque_number     TEXT,
  receipt_url       TEXT,
  status            public.customer_payment_status NOT NULL DEFAULT 'pending',
  remarks           TEXT,
  recorded_by       UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_payments_amount CHECK (amount > 0)
);

COMMENT ON TABLE public.payments IS 'Customer payment receipts';

CREATE INDEX IF NOT EXISTS idx_payments_invoice ON public.payments(invoice_id);
CREATE INDEX IF NOT EXISTS idx_payments_customer ON public.payments(customer_id);
CREATE INDEX IF NOT EXISTS idx_payments_company ON public.payments(company_id);
CREATE INDEX IF NOT EXISTS idx_payments_date ON public.payments(payment_date);
CREATE INDEX IF NOT EXISTS idx_payments_status ON public.payments(status);

CREATE TRIGGER set_payments_updated_at
  BEFORE UPDATE ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

-- ============================================================================
-- Table: payment_allocations
-- Maps payments to invoices (many-to-many)
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.payment_allocations (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  payment_id  UUID NOT NULL REFERENCES public.payments(id) ON DELETE CASCADE,
  invoice_id  UUID NOT NULL REFERENCES public.invoices(id) ON DELETE CASCADE,
  amount      NUMERIC(15, 2) NOT NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_payment_allocations_amount CHECK (amount > 0)
);

COMMENT ON TABLE public.payment_allocations IS 'Maps customer payments to invoices (supports partial and split payments)';

CREATE INDEX IF NOT EXISTS idx_payment_alloc_payment ON public.payment_allocations(payment_id);
CREATE INDEX IF NOT EXISTS idx_payment_alloc_invoice ON public.payment_allocations(invoice_id);

-- ============================================================================
-- Table: expenses
-- Business expense tracking
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.expenses (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expense_date    DATE NOT NULL,
  category        public.expense_category NOT NULL,
  amount          NUMERIC(15, 2) NOT NULL,
  payment_method  public.expense_payment_method NOT NULL DEFAULT 'cash',
  vendor          TEXT,
  vehicle_id      UUID REFERENCES public.vehicles(id) ON DELETE SET NULL,
  dispatch_id     UUID REFERENCES public.dispatches(id) ON DELETE SET NULL,
  trip_record_id  UUID REFERENCES public.trip_records(id) ON DELETE SET NULL,
  staff_member_id UUID REFERENCES public.staff_members(id) ON DELETE SET NULL,
  driver_id       UUID REFERENCES public.drivers(id) ON DELETE SET NULL,
  receipt_url     TEXT,
  description     TEXT,
  entered_by      UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  remarks         TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  CONSTRAINT chk_expenses_amount CHECK (amount > 0)
);

COMMENT ON TABLE public.expenses IS 'All business expenses: fuel, tolls, salaries, maintenance, etc.';

CREATE INDEX IF NOT EXISTS idx_expenses_date ON public.expenses(expense_date);
CREATE INDEX IF NOT EXISTS idx_expenses_category ON public.expenses(category);
CREATE INDEX IF NOT EXISTS idx_expenses_vehicle ON public.expenses(vehicle_id);
CREATE INDEX IF NOT EXISTS idx_expenses_dispatch ON public.expenses(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_expenses_driver ON public.expenses(driver_id);
CREATE INDEX IF NOT EXISTS idx_expenses_staff ON public.expenses(staff_member_id);
CREATE INDEX IF NOT EXISTS idx_expenses_entered_by ON public.expenses(entered_by);

CREATE TRIGGER set_expenses_updated_at
  BEFORE UPDATE ON public.expenses
  FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();


-- ============================================================================
-- FILE: 00010_rls_policies.sql
-- ============================================================================

-- ============================================================================
-- Migration 00010: Row Level Security (RLS) Policies
-- Shree Satguru Transport Management System
-- ============================================================================

-- Helper functions for role-based security
DROP FUNCTION IF EXISTS public.get_user_role(UUID) CASCADE;
CREATE OR REPLACE FUNCTION public.get_user_role(p_user_id UUID)
RETURNS TEXT AS $$
  SELECT role::text FROM public.profiles WHERE id = p_user_id;
$$ LANGUAGE sql SECURITY DEFINER STABLE;

CREATE OR REPLACE FUNCTION public.is_super_admin(uid UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = uid AND role = 'super_admin' AND is_active = true
  );
$$ LANGUAGE sql SECURITY DEFINER STABLE;

CREATE OR REPLACE FUNCTION public.is_admin_or_super(uid UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = uid AND role IN ('super_admin', 'admin') AND is_active = true
  );
$$ LANGUAGE sql SECURITY DEFINER STABLE;

CREATE OR REPLACE FUNCTION public.is_operational(uid UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles 
    WHERE id = uid 
    AND role IN ('super_admin', 'admin', 'operations_manager') 
    AND is_active = true
  );
$$ LANGUAGE sql SECURITY DEFINER STABLE;

CREATE OR REPLACE FUNCTION public.is_accountant(uid UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles 
    WHERE id = uid 
    AND role IN ('super_admin', 'admin', 'accountant') 
    AND is_active = true
  );
$$ LANGUAGE sql SECURITY DEFINER STABLE;

-- ----------------------------------------------------------------------------
-- Enable RLS on all tables
-- ----------------------------------------------------------------------------
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.application_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.companies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_addresses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rate_cards ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rate_card_items ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.warehouses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.warehouse_locations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.goods_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.goods_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_movements ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.drivers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.driver_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicle_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vehicle_maintenance ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.staff_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.driver_attendance ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_attendance ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.staff_salary_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_advances ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payroll_periods ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payroll_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_earnings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_deductions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_payment_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_ledger_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.trip_staff_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.trip_staff_allowances ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_payment_approvals ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.dispatches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dispatch_stops ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dispatch_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.delivery_status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.proof_of_delivery ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.trip_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fuel_logs ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.loading_unloading_operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.loading_unloading_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.loading_unloading_staff ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoice_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- PROFILES POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Users can read own profile"
  ON public.profiles FOR SELECT
  USING (auth.uid() = id);

CREATE POLICY "Admins can view all profiles"
  ON public.profiles FOR SELECT
  USING (public.is_admin_or_super(auth.uid()));

CREATE POLICY "Super Admins can insert/update/delete profiles"
  ON public.profiles FOR ALL
  USING (public.is_super_admin(auth.uid()));

-- ----------------------------------------------------------------------------
-- NOTIFICATIONS POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Users can manage own notifications"
  ON public.notifications FOR ALL
  USING (auth.uid() = user_id);

-- ----------------------------------------------------------------------------
-- AUDIT LOGS POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Super Admins and Admins view audit logs"
  ON public.audit_logs FOR SELECT
  USING (public.is_admin_or_super(auth.uid()));

CREATE POLICY "System can insert audit logs"
  ON public.audit_logs FOR INSERT
  WITH CHECK (true);

-- ----------------------------------------------------------------------------
-- COMPANIES & CUSTOMERS POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Staff can view companies"
  ON public.companies FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Admins manage companies"
  ON public.companies FOR ALL
  USING (public.is_admin_or_super(auth.uid()));

CREATE POLICY "Staff can view customers"
  ON public.customers FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Admins manage customers"
  ON public.customers FOR ALL
  USING (public.is_admin_or_super(auth.uid()));

CREATE POLICY "Staff can view customer addresses"
  ON public.customer_addresses FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Admins manage customer addresses"
  ON public.customer_addresses FOR ALL
  USING (public.is_admin_or_super(auth.uid()));

CREATE POLICY "Accountants and Admins manage rate cards"
  ON public.rate_cards FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Staff view active rate cards"
  ON public.rate_cards FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Accountants and Admins manage rate card items"
  ON public.rate_card_items FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Staff view rate card items"
  ON public.rate_card_items FOR SELECT
  USING (auth.uid() IS NOT NULL);

-- ----------------------------------------------------------------------------
-- WAREHOUSE & GOODS POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Warehouse & Operations manage goods receipts"
  ON public.goods_receipts FOR ALL
  USING (
    public.is_operational(auth.uid()) OR 
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'warehouse_staff')
  );

CREATE POLICY "All authenticated staff view goods receipts"
  ON public.goods_receipts FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Warehouse & Operations manage goods items"
  ON public.goods_items FOR ALL
  USING (
    public.is_operational(auth.uid()) OR 
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'warehouse_staff')
  );

CREATE POLICY "All authenticated staff view goods items"
  ON public.goods_items FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Operations manage inventory movements"
  ON public.inventory_movements FOR ALL
  USING (
    public.is_operational(auth.uid()) OR 
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'warehouse_staff')
  );

CREATE POLICY "Staff view inventory movements"
  ON public.inventory_movements FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Staff view warehouses"
  ON public.warehouses FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Admins manage warehouses"
  ON public.warehouses FOR ALL
  USING (public.is_admin_or_super(auth.uid()));

CREATE POLICY "Staff view warehouse locations"
  ON public.warehouse_locations FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Admins manage warehouse locations"
  ON public.warehouse_locations FOR ALL
  USING (public.is_admin_or_super(auth.uid()));

-- ----------------------------------------------------------------------------
-- DRIVERS & VEHICLES POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Operations manage drivers"
  ON public.drivers FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Drivers view own record"
  ON public.drivers FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Operations manage driver documents"
  ON public.driver_documents FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Drivers view own documents"
  ON public.driver_documents FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM public.drivers WHERE id = driver_id AND profile_id = auth.uid()
    )
  );

CREATE POLICY "Staff view vehicles"
  ON public.vehicles FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Operations manage vehicles"
  ON public.vehicles FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Operations manage vehicle maintenance"
  ON public.vehicle_maintenance FOR ALL
  USING (public.is_operational(auth.uid()));

-- ----------------------------------------------------------------------------
-- ATTENDANCE & STAFF POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Supervisors and Operations manage staff attendance"
  ON public.staff_attendance FOR ALL
  USING (
    public.is_operational(auth.uid()) OR 
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'labour_supervisor')
  );

CREATE POLICY "Staff view own attendance"
  ON public.staff_attendance FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Operations manage driver attendance"
  ON public.driver_attendance FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Drivers view own attendance"
  ON public.driver_attendance FOR SELECT
  USING (
    EXISTS (SELECT 1 FROM public.drivers WHERE id = driver_id AND profile_id = auth.uid())
    OR public.is_operational(auth.uid())
  );

CREATE POLICY "Operations manage staff members"
  ON public.staff_members FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Staff view staff members"
  ON public.staff_members FOR SELECT
  USING (auth.uid() IS NOT NULL);

-- ----------------------------------------------------------------------------
-- PAYROLL & FINANCE POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Accountants manage payroll"
  ON public.payroll_periods FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Accountants manage payroll entries"
  ON public.payroll_entries FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Accountants manage staff advances"
  ON public.staff_advances FOR ALL
  USING (public.is_accountant(auth.uid()) OR public.is_operational(auth.uid()));

CREATE POLICY "Accountants manage staff payments"
  ON public.staff_payments FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Accountants manage ledger"
  ON public.staff_ledger_entries FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Accountants manage invoices"
  ON public.invoices FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Accountants manage invoice items"
  ON public.invoice_items FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Accountants manage customer payments"
  ON public.payments FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Accountants manage expenses"
  ON public.expenses FOR ALL
  USING (public.is_accountant(auth.uid()));

CREATE POLICY "Operations create trip expenses"
  ON public.expenses FOR INSERT
  WITH CHECK (public.is_operational(auth.uid()));

-- ----------------------------------------------------------------------------
-- DISPATCH & DELIVERY POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Operations manage dispatches"
  ON public.dispatches FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Drivers view assigned dispatches"
  ON public.dispatches FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM public.drivers 
      WHERE id = driver_id AND profile_id = auth.uid()
    ) OR public.is_operational(auth.uid())
  );

CREATE POLICY "Operations manage dispatch stops"
  ON public.dispatch_stops FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Staff view dispatch stops"
  ON public.dispatch_stops FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Operations manage dispatch items"
  ON public.dispatch_items FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Staff view dispatch items"
  ON public.dispatch_items FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Operations manage deliveries"
  ON public.deliveries FOR ALL
  USING (public.is_operational(auth.uid()));

CREATE POLICY "Drivers update assigned deliveries"
  ON public.deliveries FOR UPDATE
  USING (
    EXISTS (
      SELECT 1 FROM public.drivers 
      WHERE id = driver_id AND profile_id = auth.uid()
    )
  );

CREATE POLICY "Drivers view assigned deliveries"
  ON public.deliveries FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM public.drivers 
      WHERE id = driver_id AND profile_id = auth.uid()
    ) OR public.is_operational(auth.uid())
  );

CREATE POLICY "All authenticated staff view proof of delivery"
  ON public.proof_of_delivery FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Drivers and Operations submit proof of delivery"
  ON public.proof_of_delivery FOR INSERT
  WITH CHECK (auth.uid() IS NOT NULL);

-- ----------------------------------------------------------------------------
-- LOADING / UNLOADING POLICIES
-- ----------------------------------------------------------------------------
CREATE POLICY "Warehouse staff & Operations manage loading operations"
  ON public.loading_unloading_operations FOR ALL
  USING (
    public.is_operational(auth.uid()) OR 
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role IN ('warehouse_staff', 'labour_supervisor'))
  );

CREATE POLICY "Staff view loading operations"
  ON public.loading_unloading_operations FOR SELECT
  USING (auth.uid() IS NOT NULL);

CREATE POLICY "Staff manage loading items"
  ON public.loading_unloading_items FOR ALL
  USING (
    public.is_operational(auth.uid()) OR 
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'warehouse_staff')
  );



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
