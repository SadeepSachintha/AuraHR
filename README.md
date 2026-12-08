# AuraHR - Premium SaaS HR Portal & Mobile Simulator (Serverless & PHP Proxy Edition)
A Product of [SS Labz](https://ss-labz.pages.dev/)

AuraHR is a high-fidelity, interactive, multi-tenant SaaS HR management dashboard and simulated mobile self-service app built side-by-side. It features a secure dual-mode backend (Netlify Serverless Functions for production, and local PHP Proxy for XAMPP environments) connected to a Supabase Cloud PostgreSQL database.

The suite also includes **Progressive Web App (PWA)** capabilities for offline capability and installation, as well as a companion **Flutter Mobile Simulator** designed for employees to manage attendance (with geolocated GPS validation), leaves, claims, and payslips on the go.

---

## ⚡ Architecture & Security Features

* **Dual-Mode Backend Routing**: 
  * **Production (Netlify)**: Routes `/api/*` requests to serverless Node.js handlers (`netlify/functions/api.js`) with strict `ALLOWED_ORIGINS` CORS enforcement.
  * **Local Development (XAMPP)**: Automatically routes requests to a local PHP proxy (`api/index.php`) via `.htaccess` URL rewrites with TLS peer verification (`CURLOPT_SSL_VERIFYPEER = true`) and PostgREST filter validation.
* **Strict Client/Server Key Separation**:
  * **Frontend (`production-portal/`)** exposes only public Vite-prefixed variables (`VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`), with a runtime guard rejecting `service_role` or `sb_secret_` keys.
  * **Backend Proxies (`netlify/functions/api.js`, `api/index.php`)** hold `SUPABASE_URL` and `SUPABASE_SERVICE_KEY` exclusively on the server (via `.env` ignored by Git or Netlify Environment Variables). Never prefix `SUPABASE_SERVICE_KEY` with `VITE_`.
* **JWT Authentication & Verified Multi-Tenant Isolation**:
  * All API proxy routes require a valid Supabase `Authorization: Bearer <token>` JWT.
  * Tenant (`company_id`) and role (`super_admin`, `hr_specialist`, `department_manager`, `employee`) are resolved server-side from `public.tenant_memberships` and JWT `app_metadata` rather than trusting a spoofed `X-Company-ID` header.
* **Supabase Row-Level Security (RLS) & Private Storage**:
  * RLS is enabled across every `public.*` table (`migration.sql`, `mobile_migration.sql`, and `supabase_rls_hardening.sql`), all `anon` privileges are revoked, and private MIME/size-restricted Storage buckets (`receipts`, `avatars`) enforce `<company_id>/<auth.uid()>/...` ownership policies.
* **Edge Security Headers & Content Security Policy (CSP)**:
  * Both `public/_headers`, `production-portal/public/_headers`, `production-portal/netlify.toml`, and HTML `<meta>` tags enforce `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, and a CSP scoped to `'self'` and `https://*.supabase.co` / `wss://*.supabase.co`.
* **Standalone Production Portal (`production-portal/`)**: 
  * Vite + React + TS desktop admin portal secured by **Supabase Auth** (`LoginPage.tsx`), with local sandbox mode disabled in production and strictly gated behind `VITE_ENABLE_SANDBOX_LOGIN=true` during local Vite development.
  * Integrates a **Leaflet.js Live Attendance map** dynamically plotting Geofenced vs Remote employee check-in pins using XSS-safe DOM popups.
  * **Role-Based Access Control (RBAC) Console**: Filters scoped by `Super Admin`, `Department Manager` (Engineering only, salary masking), and `HR Specialist` roles.
  * **Audit Trail & Compliance Log**: Immutable append-only administrative log events tracking logins, profile adjustments, leave decisions, and database events with server-captured operator and IP metadata.
  * **Compliance Export Center**: Formula-injection-safe CSV and XSS-escaped printable PDF reporting modules for attendance timesheets, employee register directories, and leave logs.
  * **Corporate Shift Planner & Roster Scheduler**: Weekly calendar layouts assigning rosters and calculating check-in punctuality compliance.
  * **Dynamic Org Chart Visualizer**: Multi-level organizational hierarchy tree diagram mapping reporting relations.
* **Progressive Web App (PWA)**:
  * Includes a [Web App Manifest](public/manifest.json) supporting standard and maskable icons (`192x192` and `512x512` pixels), standalone viewport, and dark themes.
  * Uses a dedicated [Service Worker](sw.js) implementing an **Offline Cache-First Strategy** for static assets.
* **Mobile Client Offline Sync**:
  * Employs `FlutterSecureStorage` to cache geofenced clock-in logs when the employee has no internet access.
  * Automatically synchronizes local items to the cloud database when connection returns and the screen refreshes.

---

## 🛠️ Technology Stack

* **Web Portal (Frontend)**: React 18 (TypeScript), Vite, Tailwind CSS (Premium Dark Glassmorphism theme, dynamic hover states), and Lucide React icons.
* **Service Worker / PWA**: Web App Manifest (`manifest.json`) and native JavaScript caching APIs (`sw.js`).
* **Mobile Client**: Flutter (Dart) utilizing Material 3 design and custom typography.
* **Visual & Geolocation Libraries**: Leaflet.js (Web GPS map tracker), Geolocator (Flutter native GPS locator), static mapping APIs.
* **Cloud Backend**: Netlify Serverless Functions (Node.js API).
* **Local Backend**: PHP Proxy (XAMPP compatible).
* **Database**: Supabase PostgreSQL Cloud.

---

## 📱 Mobile App Screens & Features

Located in the [mobile](mobile) subdirectory, the Flutter mobile simulator contains the following features:

1. **Biometric Bypass Splash Screen**: Simulated fingerprint biometric gateway to unlock employee workspace instantly without manual login friction.
2. **Interactive Employee Dashboard**: Displays active shift status (clocked in/out), recent activities, and quick actions to access services.
3. **GPS Geofenced Clock-in/out Screen**:
   - Acquires lock on native GPS coordinates using the `geolocator` plugin.
   - Automatically handles mock location simulation for environments where hardware GPS is unavailable (e.g. Windows builds).
   - Saves offline check-ins locally when network is unavailable, and auto-syncs when online.
   - Dynamically renders location markers on an interactive static map using GPS latitude/longitude.
4. **Self-Service Modules**:
   - **Leave Portal**: Real-time indicators of Annual, Casual, and Medical leave balances. Includes forms to select leave dates and submit application requests to the cloud DB.
   - **Expense Claims**: Multi-category claim submissions (Travel, Meals, Internet, Medical). Simulates uploading image receipts via Unsplash presets.
   - **Payslips**: Comprehensive overview of earnings (basic + allowance), deductions (taxes, EPF, ETF), and employer contributions, with detailed calculations.
5. **Active Shift & Roster Card**: Displays daily work timetables synchronizing real-time roster updates. Warns users with punctuality delay offsets if checking in past scheduled times.
6. **Coworker Directory & Status Board**: Registry list showing active coworker profiles, live connection indicators (online/offline status rings), and one-tap clipboard copy helpers for emails and phone numbers.
7. **Administrative Notification Inbox**: A badged header notification hub compiling processed claim and leave actions. Displays approvals/rejections with manager operator tags.
8. **Manual Offline Sync Banner**: Displays high-visibility amber warning alerts if clock-in logs are cached offline, prompting manual one-click sync execution commands.

---

## 🚀 Setup & Deployment

### 1. Database Schema, Migration & RLS Hardening (Supabase)
1. Create a free project at [supabase.com](https://supabase.com).
2. Open your project's **SQL Editor** tab.
3. If setting up tables for the first time, execute the base SQL script below, then run [migration.sql](migration.sql) and [mobile_migration.sql](mobile_migration.sql).
4. **Required Security Step:** Execute [supabase_rls_hardening.sql](supabase_rls_hardening.sql) to enable Row-Level Security on every `public.*` table, revoke `anon` privileges, create `public.tenant_memberships` and least-privilege policies, and lock down the `receipts` and `avatars` Storage buckets.
5. Map authorized Supabase Auth users in `public.tenant_memberships` (or JWT `app_metadata`) with `company_id`, `role`, and `emp_id`.

```sql
-- 1. Create Tables
CREATE TABLE public.employees (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    email TEXT UNIQUE NOT NULL,
    role TEXT NOT NULL,
    dept TEXT NOT NULL,
    salary NUMERIC NOT NULL,
    allowance NUMERIC NOT NULL,
    phone TEXT,
    epf_no TEXT,
    avatar TEXT,
    status TEXT DEFAULT 'offline',
    leave_balances JSONB DEFAULT '{"Annual":12,"Casual":7,"Medical":10}'::jsonb,
    company_id TEXT DEFAULT 'company_aura',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

CREATE TABLE public.attendance (
    id SERIAL PRIMARY KEY,
    emp_id TEXT REFERENCES public.employees(id) ON DELETE CASCADE,
    date DATE NOT NULL,
    clock_in TEXT NOT NULL,
    clock_out TEXT DEFAULT '',
    hours NUMERIC DEFAULT 0,
    location TEXT NOT NULL,
    device TEXT NOT NULL,
    company_id TEXT DEFAULT 'company_aura',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

CREATE TABLE public.leaves (
    id TEXT PRIMARY KEY,
    emp_id TEXT REFERENCES public.employees(id) ON DELETE CASCADE,
    type TEXT NOT NULL,
    "start" DATE NOT NULL,
    "end" DATE NOT NULL,
    reason TEXT NOT NULL,
    status TEXT DEFAULT 'Pending',
    applied_on DATE NOT NULL,
    decider TEXT DEFAULT '',
    company_id TEXT DEFAULT 'company_aura',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

CREATE TABLE public.claims (
    id TEXT PRIMARY KEY,
    emp_id TEXT REFERENCES public.employees(id) ON DELETE CASCADE,
    category TEXT NOT NULL,
    amount NUMERIC NOT NULL,
    description TEXT NOT NULL,
    receipt TEXT,
    status TEXT DEFAULT 'Pending',
    decider TEXT DEFAULT '',
    company_id TEXT DEFAULT 'company_aura',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

CREATE TABLE public.payslips (
    id TEXT PRIMARY KEY,
    emp_id TEXT REFERENCES public.employees(id) ON DELETE CASCADE,
    month TEXT NOT NULL,
    basic NUMERIC NOT NULL,
    allowances NUMERIC NOT NULL,
    deductions NUMERIC NOT NULL,
    epf_employee NUMERIC NOT NULL,
    tax NUMERIC NOT NULL,
    net NUMERIC NOT NULL,
    epf_employer NUMERIC NOT NULL,
    etf_employer NUMERIC NOT NULL,
    company_id TEXT DEFAULT 'company_aura',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

CREATE TABLE public.kpis (
    emp_id TEXT PRIMARY KEY REFERENCES public.employees(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    completion INTEGER DEFAULT 0,
    score NUMERIC DEFAULT 3.0,
    feedback TEXT,
    company_id TEXT DEFAULT 'company_aura',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

CREATE TABLE public.audit_logs (
    id SERIAL PRIMARY KEY,
    timestamp TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    operator TEXT NOT NULL,
    action_type TEXT NOT NULL,
    details TEXT NOT NULL,
    ip_address TEXT DEFAULT '127.0.0.1',
    company_id TEXT DEFAULT 'company_aura'
);

CREATE TABLE public.rosters (
    id TEXT PRIMARY KEY,
    emp_id TEXT REFERENCES public.employees(id) ON DELETE CASCADE,
    date DATE NOT NULL,
    shift_start TEXT NOT NULL DEFAULT '08:30',
    shift_end TEXT NOT NULL DEFAULT '17:30',
    company_id TEXT DEFAULT 'company_aura'
);

-- 2. Create indices for fast multi-tenant lookup
CREATE INDEX IF NOT EXISTS idx_emp_company ON public.employees(company_id);
CREATE INDEX IF NOT EXISTS idx_att_company ON public.attendance(company_id);
CREATE INDEX IF NOT EXISTS idx_leaves_company ON public.leaves(company_id);
CREATE INDEX IF NOT EXISTS idx_claims_company ON public.claims(company_id);
CREATE INDEX IF NOT EXISTS idx_payslips_company ON public.payslips(company_id);
CREATE INDEX IF NOT EXISTS idx_kpis_company ON public.kpis(company_id);
CREATE INDEX IF NOT EXISTS idx_audit_company ON public.audit_logs(company_id);
CREATE INDEX IF NOT EXISTS idx_audit_timestamp ON public.audit_logs(timestamp DESC);
CREATE INDEX IF NOT EXISTS idx_rosters_company ON public.rosters(company_id);
CREATE INDEX IF NOT EXISTS idx_rosters_date ON public.rosters(date);
```

---

### 2. Local Setup (XAMPP Apache + PHP + Production Portal)
1. Move the `AuraHR` project folder to your `xampp/htdocs/` directory (or run from your local workspace).
2. In the **project root**, create a server-only `.env` file (never committed to Git) for `/api/index.php`:
   ```env
   SUPABASE_URL=https://your-project-ref.supabase.co
   SUPABASE_SERVICE_KEY=your-private-service-role-key
   ALLOWED_ORIGINS=http://localhost:5173,http://127.0.0.1:5173
   ALLOW_DEMO_RESET=false
   ```
3. In **`production-portal/.env.local`**, configure **only** public browser variables (never place `SUPABASE_SERVICE_KEY` here or prefix it with `VITE_`):
   ```env
   VITE_SUPABASE_URL=https://your-project-ref.supabase.co
   VITE_SUPABASE_ANON_KEY=your-public-supabase-anon-key
   # Optional: enable dev-only sandbox button during local Vite dev
   # VITE_ENABLE_SANDBOX_LOGIN=true
   ```
4. Open the XAMPP Control Panel and start **Apache** (serving local API endpoints at `/api/index.php`).
5. Install packages and run the production portal in dev mode:
   ```bash
   cd production-portal
   npm ci
   npm run dev
   ```
   Open your browser at `http://localhost:5173/`. Vite's dev proxy forwards `/api/*` requests to your local Apache proxy server.
6. To build the production-ready bundle locally:
   ```bash
   npm run build
   ```
   (Root demo/simulator app can also be built from the repository root with `npm ci && npm run build`.)

---

### 3. Production Deployment (Netlify)
`production-portal/` is the production deployment target (`base = "production-portal"`, `publish = "dist"`).

1. Push your local Git repository to GitHub.
2. Log in to [Netlify](https://app.netlify.com/) and create a new site linked to your GitHub repository.
3. In your Netlify Site dashboard, go to **Site configuration > Environment variables** and configure:
   * **Frontend (Public Build Vars):**
     * **`VITE_SUPABASE_URL`**: Your Supabase API URL.
     * **`VITE_SUPABASE_ANON_KEY`**: Your Supabase public `anon` key.
   * **Backend (Serverless Functions Only — never `VITE_`-prefixed):**
     * **`SUPABASE_URL`**: Your Supabase API URL.
     * **`SUPABASE_SERVICE_KEY`**: Your Supabase private `service_role` key.
     * **`ALLOWED_ORIGINS`**: Comma-separated production origin(s), e.g., `https://your-portal.netlify.app`.
     * **`ALLOW_DEMO_RESET`**: Leave unset or `false` in production.
4. Netlify builds using [production-portal/netlify.toml](production-portal/netlify.toml) (`npm run build` -> `dist`) and applies the security headers & CSP defined in [production-portal/public/_headers](production-portal/public/_headers) and `netlify.toml`.

---

### 4. Running the Mobile Simulator (Flutter)
1. Ensure the Flutter SDK is installed and configured on your machine.
2. Open a terminal and navigate to the mobile folder:
   ```bash
   cd mobile
   ```
3. Fetch dependencies:
   ```bash
   flutter pub get
   ```
4. Configure target API IP in [mobile/lib/config.dart](mobile/lib/config.dart) if custom proxy addresses are used.
5. Launch your target device (Android Emulator, iOS Simulator, or Chrome) and run:
   ```bash
   flutter run
   ```
   *Note: For Android Emulators, the config automatically routes requests to the local machine using the loopback IP `10.0.2.2` to communicate with the XAMPP server.*
6. To compile a production-ready `.aab` file for Google Play upload, run:
   ```bash
   flutter build appbundle --release
   ```
   For details on setting up keystore signing and resolving cross-drive Windows path errors during release compilation, check the [mobile README](mobile/README.md).
