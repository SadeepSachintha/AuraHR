-- ============================================================================
-- AuraHR Supabase Row-Level Security (RLS) & Storage Hardening Script
-- ============================================================================
-- Run this idempotent script in the Supabase SQL Editor after base tables and
-- migration.sql / mobile_migration.sql have been applied.
--
-- Security Guarantees:
--   1. Enables RLS on every public table without exception.
--   2. Revokes all direct table/sequence privileges from `anon`.
--   3. Enforces tenant isolation (`company_id`) + role-based least-privilege
--      policies derived from `public.tenant_memberships` or JWT `app_metadata`
--      (never user-editable `user_metadata`).
--   4. Hardens Storage buckets (`receipts`, `avatars`) with size limits, MIME
--      allowlists, private visibility, and per-tenant/per-owner object RLS.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Schema Prerequisites & Tenant Membership Mapping
-- ----------------------------------------------------------------------------
ALTER TABLE public.employees
  ADD COLUMN IF NOT EXISTS user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_emp_user_id
  ON public.employees(user_id)
  WHERE user_id IS NOT NULL;

ALTER TABLE public.mobile_devices
  ADD COLUMN IF NOT EXISTS company_id TEXT NOT NULL DEFAULT 'company_aura';

CREATE INDEX IF NOT EXISTS idx_device_company
  ON public.mobile_devices(company_id);

CREATE TABLE IF NOT EXISTS public.tenant_memberships (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  company_id TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('super_admin', 'hr_specialist', 'department_manager', 'employee')),
  emp_id TEXT REFERENCES public.employees(id) ON DELETE SET NULL,
  dept TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

CREATE INDEX IF NOT EXISTS idx_tenant_memberships_company_role
  ON public.tenant_memberships(company_id, role);

-- ----------------------------------------------------------------------------
-- 2. SECURITY DEFINER Authorization Helpers (search_path locked)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.current_user_company_id()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(
    (SELECT tm.company_id FROM public.tenant_memberships tm WHERE tm.user_id = auth.uid()),
    NULLIF(auth.jwt() -> 'app_metadata' ->> 'company_id', '')
  );
$$;

CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(
    (SELECT tm.role FROM public.tenant_memberships tm WHERE tm.user_id = auth.uid()),
    NULLIF(auth.jwt() -> 'app_metadata' ->> 'role', '')
  );
$$;

CREATE OR REPLACE FUNCTION public.current_user_emp_id()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(
    (SELECT tm.emp_id FROM public.tenant_memberships tm WHERE tm.user_id = auth.uid()),
    (SELECT e.id FROM public.employees e WHERE e.user_id = auth.uid() LIMIT 1)
  );
$$;

CREATE OR REPLACE FUNCTION public.current_user_dept()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(
    (SELECT tm.dept FROM public.tenant_memberships tm WHERE tm.user_id = auth.uid()),
    (SELECT e.dept FROM public.employees e WHERE e.user_id = auth.uid() LIMIT 1)
  );
$$;

CREATE OR REPLACE FUNCTION public.is_tenant_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.current_user_role() IN ('super_admin', 'hr_specialist');
$$;

CREATE OR REPLACE FUNCTION public.is_tenant_manager_or_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.current_user_role() IN ('super_admin', 'hr_specialist', 'department_manager');
$$;

REVOKE ALL ON FUNCTION public.current_user_company_id() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.current_user_role() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.current_user_emp_id() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.current_user_dept() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_tenant_admin() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_tenant_manager_or_admin() FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.current_user_company_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.current_user_role() TO authenticated;
GRANT EXECUTE ON FUNCTION public.current_user_emp_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.current_user_dept() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_tenant_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_tenant_manager_or_admin() TO authenticated;

-- ----------------------------------------------------------------------------
-- 3. Enforce RLS & Revoke Anonymous Privileges on Every Public Table
-- ----------------------------------------------------------------------------
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon;

ALTER TABLE public.tenant_memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.employees ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.leaves ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.claims ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payslips ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.kpis ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.projects ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rosters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mobile_devices ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- 4. Least-Privilege Policies (Zero USING (true) / WITH CHECK (true))
-- ----------------------------------------------------------------------------

-- tenant_memberships
DROP POLICY IF EXISTS "tenant_memberships_select_own_or_admin" ON public.tenant_memberships;
DROP POLICY IF EXISTS "tenant_memberships_insert_super_admin" ON public.tenant_memberships;
DROP POLICY IF EXISTS "tenant_memberships_update_super_admin" ON public.tenant_memberships;
DROP POLICY IF EXISTS "tenant_memberships_delete_super_admin" ON public.tenant_memberships;

CREATE POLICY "tenant_memberships_select_own_or_admin"
  ON public.tenant_memberships FOR SELECT
  TO authenticated
  USING (
    user_id = auth.uid()
    OR (
      company_id = public.current_user_company_id()
      AND public.current_user_role() = 'super_admin'
    )
  );

CREATE POLICY "tenant_memberships_insert_super_admin"
  ON public.tenant_memberships FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.current_user_role() = 'super_admin'
  );

CREATE POLICY "tenant_memberships_update_super_admin"
  ON public.tenant_memberships FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.current_user_role() = 'super_admin'
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.current_user_role() = 'super_admin'
  );

CREATE POLICY "tenant_memberships_delete_super_admin"
  ON public.tenant_memberships FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.current_user_role() = 'super_admin'
  );

-- employees
DROP POLICY IF EXISTS "employees_select_scoped" ON public.employees;
DROP POLICY IF EXISTS "employees_insert_admin" ON public.employees;
DROP POLICY IF EXISTS "employees_update_admin" ON public.employees;
DROP POLICY IF EXISTS "employees_delete_admin" ON public.employees;

CREATE POLICY "employees_select_scoped"
  ON public.employees FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_admin()
      OR (public.current_user_role() = 'department_manager' AND dept = public.current_user_dept())
      OR user_id = auth.uid()
      OR id = public.current_user_emp_id()
    )
  );

CREATE POLICY "employees_insert_admin"
  ON public.employees FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

CREATE POLICY "employees_update_admin"
  ON public.employees FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

CREATE POLICY "employees_delete_admin"
  ON public.employees FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

-- attendance
DROP POLICY IF EXISTS "attendance_select_scoped" ON public.attendance;
DROP POLICY IF EXISTS "attendance_insert_scoped" ON public.attendance;
DROP POLICY IF EXISTS "attendance_update_scoped" ON public.attendance;
DROP POLICY IF EXISTS "attendance_delete_super_admin" ON public.attendance;

CREATE POLICY "attendance_select_scoped"
  ON public.attendance FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_manager_or_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "attendance_insert_scoped"
  ON public.attendance FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "attendance_update_scoped"
  ON public.attendance FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_admin()
      OR emp_id = public.current_user_emp_id()
    )
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "attendance_delete_super_admin"
  ON public.attendance FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.current_user_role() = 'super_admin'
  );

-- leaves
DROP POLICY IF EXISTS "leaves_select_scoped" ON public.leaves;
DROP POLICY IF EXISTS "leaves_insert_scoped" ON public.leaves;
DROP POLICY IF EXISTS "leaves_update_manager_or_admin" ON public.leaves;
DROP POLICY IF EXISTS "leaves_delete_super_admin" ON public.leaves;

CREATE POLICY "leaves_select_scoped"
  ON public.leaves FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_manager_or_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "leaves_insert_scoped"
  ON public.leaves FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_admin()
      OR (emp_id = public.current_user_emp_id() AND status = 'Pending')
    )
  );

CREATE POLICY "leaves_update_manager_or_admin"
  ON public.leaves FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

CREATE POLICY "leaves_delete_super_admin"
  ON public.leaves FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.current_user_role() = 'super_admin'
  );

-- claims
DROP POLICY IF EXISTS "claims_select_scoped" ON public.claims;
DROP POLICY IF EXISTS "claims_insert_scoped" ON public.claims;
DROP POLICY IF EXISTS "claims_update_manager_or_admin" ON public.claims;
DROP POLICY IF EXISTS "claims_delete_super_admin" ON public.claims;

CREATE POLICY "claims_select_scoped"
  ON public.claims FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_manager_or_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "claims_insert_scoped"
  ON public.claims FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_admin()
      OR (emp_id = public.current_user_emp_id() AND status = 'Pending')
    )
  );

CREATE POLICY "claims_update_manager_or_admin"
  ON public.claims FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

CREATE POLICY "claims_delete_super_admin"
  ON public.claims FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.current_user_role() = 'super_admin'
  );

-- payslips (strict PII/payroll isolation)
DROP POLICY IF EXISTS "payslips_select_scoped" ON public.payslips;
DROP POLICY IF EXISTS "payslips_insert_admin" ON public.payslips;
DROP POLICY IF EXISTS "payslips_update_admin" ON public.payslips;
DROP POLICY IF EXISTS "payslips_delete_admin" ON public.payslips;

CREATE POLICY "payslips_select_scoped"
  ON public.payslips FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "payslips_insert_admin"
  ON public.payslips FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

CREATE POLICY "payslips_update_admin"
  ON public.payslips FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

CREATE POLICY "payslips_delete_admin"
  ON public.payslips FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

-- kpis
DROP POLICY IF EXISTS "kpis_select_scoped" ON public.kpis;
DROP POLICY IF EXISTS "kpis_insert_admin" ON public.kpis;
DROP POLICY IF EXISTS "kpis_update_admin" ON public.kpis;
DROP POLICY IF EXISTS "kpis_delete_admin" ON public.kpis;

CREATE POLICY "kpis_select_scoped"
  ON public.kpis FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "kpis_insert_admin"
  ON public.kpis FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

CREATE POLICY "kpis_update_admin"
  ON public.kpis FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

CREATE POLICY "kpis_delete_admin"
  ON public.kpis FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_admin()
  );

-- projects
DROP POLICY IF EXISTS "projects_select_tenant" ON public.projects;
DROP POLICY IF EXISTS "projects_insert_manager_or_admin" ON public.projects;
DROP POLICY IF EXISTS "projects_update_manager_or_admin" ON public.projects;
DROP POLICY IF EXISTS "projects_delete_manager_or_admin" ON public.projects;

CREATE POLICY "projects_select_tenant"
  ON public.projects FOR SELECT
  TO authenticated
  USING (company_id = public.current_user_company_id());

CREATE POLICY "projects_insert_manager_or_admin"
  ON public.projects FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

CREATE POLICY "projects_update_manager_or_admin"
  ON public.projects FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

CREATE POLICY "projects_delete_manager_or_admin"
  ON public.projects FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

-- tasks
DROP POLICY IF EXISTS "tasks_select_scoped" ON public.tasks;
DROP POLICY IF EXISTS "tasks_insert_manager_or_admin" ON public.tasks;
DROP POLICY IF EXISTS "tasks_update_scoped" ON public.tasks;
DROP POLICY IF EXISTS "tasks_delete_manager_or_admin" ON public.tasks;

CREATE POLICY "tasks_select_scoped"
  ON public.tasks FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_manager_or_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "tasks_insert_manager_or_admin"
  ON public.tasks FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

CREATE POLICY "tasks_update_scoped"
  ON public.tasks FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_manager_or_admin()
      OR emp_id = public.current_user_emp_id()
    )
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND (
      public.is_tenant_manager_or_admin()
      OR emp_id = public.current_user_emp_id()
    )
  );

CREATE POLICY "tasks_delete_manager_or_admin"
  ON public.tasks FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

-- rosters
DROP POLICY IF EXISTS "rosters_select_tenant" ON public.rosters;
DROP POLICY IF EXISTS "rosters_insert_manager_or_admin" ON public.rosters;
DROP POLICY IF EXISTS "rosters_update_manager_or_admin" ON public.rosters;
DROP POLICY IF EXISTS "rosters_delete_manager_or_admin" ON public.rosters;

CREATE POLICY "rosters_select_tenant"
  ON public.rosters FOR SELECT
  TO authenticated
  USING (company_id = public.current_user_company_id());

CREATE POLICY "rosters_insert_manager_or_admin"
  ON public.rosters FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

CREATE POLICY "rosters_update_manager_or_admin"
  ON public.rosters FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

CREATE POLICY "rosters_delete_manager_or_admin"
  ON public.rosters FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.is_tenant_manager_or_admin()
  );

-- audit_logs (immutable append-only compliance log; no UPDATE or DELETE policies)
DROP POLICY IF EXISTS "audit_logs_select_super_admin" ON public.audit_logs;
DROP POLICY IF EXISTS "audit_logs_insert_authenticated" ON public.audit_logs;

CREATE POLICY "audit_logs_select_super_admin"
  ON public.audit_logs FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND public.current_user_role() = 'super_admin'
  );

CREATE POLICY "audit_logs_insert_authenticated"
  ON public.audit_logs FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND operator = COALESCE(auth.jwt() ->> 'email', '')
  );

-- mobile_devices
DROP POLICY IF EXISTS "mobile_devices_select_own_or_admin" ON public.mobile_devices;
DROP POLICY IF EXISTS "mobile_devices_insert_own_or_admin" ON public.mobile_devices;
DROP POLICY IF EXISTS "mobile_devices_update_own_or_admin" ON public.mobile_devices;
DROP POLICY IF EXISTS "mobile_devices_delete_own_or_admin" ON public.mobile_devices;

CREATE POLICY "mobile_devices_select_own_or_admin"
  ON public.mobile_devices FOR SELECT
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      emp_id = public.current_user_emp_id()
      OR public.current_user_role() = 'super_admin'
    )
  );

CREATE POLICY "mobile_devices_insert_own_or_admin"
  ON public.mobile_devices FOR INSERT
  TO authenticated
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND (
      emp_id = public.current_user_emp_id()
      OR public.current_user_role() = 'super_admin'
    )
  );

CREATE POLICY "mobile_devices_update_own_or_admin"
  ON public.mobile_devices FOR UPDATE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      emp_id = public.current_user_emp_id()
      OR public.current_user_role() = 'super_admin'
    )
  )
  WITH CHECK (
    company_id = public.current_user_company_id()
    AND (
      emp_id = public.current_user_emp_id()
      OR public.current_user_role() = 'super_admin'
    )
  );

CREATE POLICY "mobile_devices_delete_own_or_admin"
  ON public.mobile_devices FOR DELETE
  TO authenticated
  USING (
    company_id = public.current_user_company_id()
    AND (
      emp_id = public.current_user_emp_id()
      OR public.current_user_role() = 'super_admin'
    )
  );

-- ----------------------------------------------------------------------------
-- 5. Storage Buckets & Object RLS (Private, Size- & MIME-Restricted)
-- ----------------------------------------------------------------------------
-- Expected object key structure: <company_id>/<auth.uid()>/<filename>

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'receipts',
  'receipts',
  false,
  5242880, -- 5 MiB max
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
)
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'avatars',
  'avatars',
  false,
  2097152, -- 2 MiB max
  ARRAY['image/jpeg', 'image/png', 'image/webp']
)
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "storage_receipts_avatars_select" ON storage.objects;
DROP POLICY IF EXISTS "storage_receipts_avatars_insert" ON storage.objects;
DROP POLICY IF EXISTS "storage_receipts_avatars_update" ON storage.objects;
DROP POLICY IF EXISTS "storage_receipts_avatars_delete" ON storage.objects;

CREATE POLICY "storage_receipts_avatars_select"
  ON storage.objects FOR SELECT
  TO authenticated
  USING (
    bucket_id IN ('receipts', 'avatars')
    AND (storage.foldername(name))[1] = public.current_user_company_id()
    AND (
      (storage.foldername(name))[2] = auth.uid()::text
      OR (bucket_id = 'receipts' AND public.is_tenant_manager_or_admin())
      OR (bucket_id = 'avatars' AND public.current_user_company_id() IS NOT NULL)
    )
  );

CREATE POLICY "storage_receipts_avatars_insert"
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id IN ('receipts', 'avatars')
    AND (storage.foldername(name))[1] = public.current_user_company_id()
    AND (storage.foldername(name))[2] = auth.uid()::text
  );

CREATE POLICY "storage_receipts_avatars_update"
  ON storage.objects FOR UPDATE
  TO authenticated
  USING (
    bucket_id IN ('receipts', 'avatars')
    AND (storage.foldername(name))[1] = public.current_user_company_id()
    AND (storage.foldername(name))[2] = auth.uid()::text
  )
  WITH CHECK (
    bucket_id IN ('receipts', 'avatars')
    AND (storage.foldername(name))[1] = public.current_user_company_id()
    AND (storage.foldername(name))[2] = auth.uid()::text
  );

CREATE POLICY "storage_receipts_avatars_delete"
  ON storage.objects FOR DELETE
  TO authenticated
  USING (
    bucket_id IN ('receipts', 'avatars')
    AND (storage.foldername(name))[1] = public.current_user_company_id()
    AND (
      (storage.foldername(name))[2] = auth.uid()::text
      OR public.current_user_role() = 'super_admin'
    )
  );
