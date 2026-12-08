# AuraHR - Standalone Production Web Admin Dashboard

This subdirectory houses the standalone production admin dashboard, optimized for full-screen desktop viewing, decoupled from mobile simulators, and secured by Supabase Authentication, verified RBAC, and edge security headers.

---

## ⚡ Key Technical Features

1. **Supabase Authentication Gateway & Verified RBAC:**
   - Real-time sign-in via `LoginPage.tsx` against your production Supabase project.
   - Roles (`super_admin`, `hr_specialist`, `department_manager`) and tenant scope (`company_id`) are resolved from verified Supabase JWT `app_metadata` and `public.tenant_memberships`.
   - Local sandbox login is disabled in production builds and only available during local Vite development when `VITE_ENABLE_SANDBOX_LOGIN=true` is set.

2. **Interactive Live Map:**
   - Leaflet.js dark-themed map plotting present employees' geolocations with XSS-safe DOM marker popups.
   - Distinct green (geofenced office area) and red (remote site check-in) markers.

3. **Authenticated Multi-Tenant API Requests:**
   - Sends `Authorization: Bearer <access_token>` alongside `X-Company-ID`; the backend validates the JWT and enforces tenant isolation server-side.

4. **Edge Security Headers & Content Security Policy:**
   - Configured in `public/_headers`, `netlify.toml`, and `index.html` (`X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, and strict CSP allowing `https://*.supabase.co` and `wss://*.supabase.co`).

---

## 🚀 Setup & Build Pipelines

### 1. Database RLS Hardening
Before connecting production users, run `../migration.sql`, `../mobile_migration.sql`, and `../supabase_rls_hardening.sql` in your Supabase SQL Editor, and assign users in `public.tenant_memberships`.

### 2. Configure Public Frontend Environment Keys
Create a `.env.local` file (never committed to Git) or define Netlify build environment variables using **only** public Vite-prefixed keys:
```env
VITE_SUPABASE_URL=https://your-project.supabase.co
VITE_SUPABASE_ANON_KEY=your-public-supabase-anon-key
```
> **Security Warning:** Never place `SUPABASE_SERVICE_KEY` in `production-portal/.env*` and never prefix it with `VITE_`. `SUPABASE_SERVICE_KEY` and `ALLOWED_ORIGINS` belong exclusively on backend servers / Netlify Functions.

### 3. Local Run
```bash
npm ci
npm run dev
```

### 4. Compile Production Bundle
```bash
npm run build
```
Static assets (including `_headers`) will compile into the `dist/` directory.

### 5. Setup Routing Proxy Redirects
If deploying the frontend separately from your PHP backend, create a `_redirects` file inside `public/` to route API traffic:
```text
/api/*  https://your-production-php-backend.com/api/:splat  200
```
