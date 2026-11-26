-- ============================================================================
-- DELETE ALL DATA — complete wipe (keeps only user logins)
-- Shree Satguru Transport
--
-- !!! DESTRUCTIVE AND IRREVERSIBLE. Every record in the app is deleted:
-- !!! goods, customers, companies, drivers, vehicles, staff, attendance,
-- !!! advances, payroll, dispatches, deliveries, loading operations, fuel/KM
-- !!! logs, invoices, payments, expenses, warehouses, notifications, audit
-- !!! logs and company settings — demo data and anything entered by hand.
-- !!! Take a backup first (Database -> Backups). Never run on live data.
--
-- KEPT: user logins (auth.users) and their profiles/roles, so you can still
-- sign in. Table structure, security rules and functions are untouched.
--
-- HOW TO RUN: SQL Editor -> New query -> paste this whole file -> Run.
-- The last result must show total_rows_left = 0.
--
-- Odometer photos are files, not table rows: delete them in
-- Storage -> odometer-photos (select all -> Delete).
-- ============================================================================

BEGIN;

-- Every table in the app's schema except the login profiles. Built from the
-- live database, so tables added by any migration are included.
DO $$
DECLARE
  tables TEXT;
BEGIN
  SELECT string_agg(format('%I.%I', schemaname, tablename), ', ' ORDER BY tablename)
    INTO tables
    FROM pg_tables
   WHERE schemaname = 'public'
     AND tablename <> 'profiles';

  IF tables IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE ' || tables || ' RESTART IDENTITY CASCADE';
  END IF;
END;
$$;

COMMIT;

-- Result: total_rows_left must be 0; user_logins_kept = your accounts
DO $$
DECLARE
  t RECORD;
  n BIGINT;
  total BIGINT := 0;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename <> 'profiles' LOOP
    EXECUTE format('SELECT count(*) FROM public.%I', t.tablename) INTO n;
    total := total + n;
  END LOOP;
  PERFORM set_config('app.rows_left', total::TEXT, false);
END;
$$;

SELECT current_setting('app.rows_left')::BIGINT AS total_rows_left,
       (SELECT count(*) FROM public.profiles)    AS user_logins_kept;
