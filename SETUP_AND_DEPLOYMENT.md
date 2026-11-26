# SETUP AND DEPLOYMENT GUIDE
## Shree Satguru Transport Management System (TMS)

This guide provides instructions to connect the TMS to a live Supabase backend and deploy it to Vercel or your hosting environment.

---

## 1. Prerequisites
- **Node.js:** v18.18.0 or v20+
- **Supabase Account:** Free or Pro account at [supabase.com](https://supabase.com)
- **Git** (for version control and deployment)

---

## 2. Supabase Backend Setup

### Step 2.1: Create a Supabase Project
1. Log in to your [Supabase Dashboard](https://supabase.com/dashboard).
2. Click **New Project**.
3. Name your project: `shree-satguru-tms`.
4. Choose region: **South Asia (Mumbai)** for optimal low latency across Maharashtra and India.
5. Set a strong database password and create the project.

### Step 2.2: Run Database Migrations
1. In the Supabase project dashboard, navigate to the **SQL Editor** tab (left sidebar).
2. Open each file in `supabase/migrations/` in sequential order (00001 through 00014) and execute the SQL query:
   - `00001_initial_schema.sql`
   - `00002_companies_customers.sql`
   - `00003_goods_warehouse.sql`
   - `00004_drivers_vehicles.sql`
   - `00005_staff_attendance.sql`
   - `00006_staff_payroll.sql`
   - `00007_dispatch_delivery.sql`
   - `00008_loading_unloading.sql`
   - `00009_finance.sql`
   - `00010_rls_policies.sql`
   - `00011_security_hardening.sql`
   - `00012_goods_entry_types_fuel_km.sql`
   - `00013_production_hardening.sql`
   - `00014_operations_payroll.sql`
3. Click **Run** for each file. Ensure all tables, enums, triggers, and RLS policies are created without errors.

### Step 2.3: Demo data — development / testing ONLY
- **Production: do NOT run `supabase/seed.sql`.** It loads fictitious companies, trucks, drivers, goods and invoices.
- For a local or staging project you may run it to explore the app.
- If demo data was ever loaded into the database you are going live with, run `supabase/remove_demo_data.sql` once
  (after a backup). It removes only the demo rows, keeps anything your real records depend on, and reports what it kept.
- Do not use `supabase/clean_start.sql` on a live database: it wipes **all** business data, real or demo.
- To start completely empty before go-live (removes demo data AND anything entered while testing, keeps only user logins), run `supabase/delete_all_data.sql` once after a backup, then empty the `odometer-photos` bucket in Storage.

### Step 2.4: Storage
No manual buckets are needed. Migration 00012 creates the private `odometer-photos` bucket used by the Fuel & KM log.

---

## 3. Local Environment Configuration

1. In the project root, open `.env.local`.
2. Update with your real Supabase project credentials:
   ```env
   NEXT_PUBLIC_SUPABASE_URL=https://<your-project-id>.supabase.co
   NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=sb_publishable_<your-publishable-key>
   SUPABASE_SECRET_KEY=sb_secret_<your-secret-key>   # server only — never prefix with NEXT_PUBLIC_
   # SUPABASE_URL=https://<project-ref>.supabase.co   # optional, admin client only
   NEXT_PUBLIC_APP_URL=http://localhost:3000
   NEXT_PUBLIC_TIMEZONE=Asia/Kolkata
   ```

---

## 4. Running the Application Locally

```bash
# 1. Install dependencies (if not already installed)
npm install

# 2. Run TypeScript checks to verify clean state
npm run tsc --noEmit

# 3. Start development server
npm run dev
```

Open [http://localhost:3000](http://localhost:3000) in your browser.
The default route `/` will redirect you to the main `/dashboard`.

---

## 5. Production Deployment (Vercel)

1. Push your code to your GitHub/GitLab repository.
2. In [Vercel](https://vercel.com), click **Add New Project** and select your repository.
3. Configure the Environment Variables in Vercel:
   - `NEXT_PUBLIC_SUPABASE_URL`
   - `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` (sb_publishable_… key)
   - `SUPABASE_SECRET_KEY` (sb_secret_… key — server only, never `NEXT_PUBLIC_`)
   - `NEXT_PUBLIC_APP_URL` (set to your Vercel production domain)
   - `NEXT_PUBLIC_TIMEZONE` (`Asia/Kolkata`)
4. Click **Deploy**. Vercel will build and host the Next.js 14 App Router application with automatic SSL and edge CDN.

