-- AuraHR SaaS Schema Migration Script
-- Run this in your Supabase SQL Editor to add multi-tenancy columns and indices to your existing tables.

-- 1. Add company_id column with default value 'company_aura' to all tables
ALTER TABLE public.employees ADD COLUMN IF NOT EXISTS company_id TEXT DEFAULT 'company_aura';
ALTER TABLE public.attendance ADD COLUMN IF NOT EXISTS company_id TEXT DEFAULT 'company_aura';
ALTER TABLE public.leaves ADD COLUMN IF NOT EXISTS company_id TEXT DEFAULT 'company_aura';
ALTER TABLE public.claims ADD COLUMN IF NOT EXISTS company_id TEXT DEFAULT 'company_aura';
ALTER TABLE public.payslips ADD COLUMN IF NOT EXISTS company_id TEXT DEFAULT 'company_aura';
ALTER TABLE public.kpis ADD COLUMN IF NOT EXISTS company_id TEXT DEFAULT 'company_aura';

-- 2. Create indices on company_id for fast tenant queries and data isolation
CREATE INDEX IF NOT EXISTS idx_emp_company ON public.employees(company_id);
CREATE INDEX IF NOT EXISTS idx_att_company ON public.attendance(company_id);
CREATE INDEX IF NOT EXISTS idx_leaves_company ON public.leaves(company_id);
CREATE INDEX IF NOT EXISTS idx_claims_company ON public.claims(company_id);
CREATE INDEX IF NOT EXISTS idx_payslips_company ON public.payslips(company_id);
CREATE INDEX IF NOT EXISTS idx_kpis_company ON public.kpis(company_id);

-- 3. Create Projects and Tasks tables for work tracking
CREATE TABLE IF NOT EXISTS public.projects (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'Active',
    deadline DATE NOT NULL,
    progress NUMERIC DEFAULT 0,
    company_id TEXT DEFAULT 'company_aura',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

CREATE TABLE IF NOT EXISTS public.tasks (
    id TEXT PRIMARY KEY,
    project_id TEXT REFERENCES public.projects(id) ON DELETE CASCADE,
    emp_id TEXT REFERENCES public.employees(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'todo',
    due_date DATE NOT NULL,
    company_id TEXT DEFAULT 'company_aura',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_projects_company ON public.projects(company_id);
CREATE INDEX IF NOT EXISTS idx_tasks_company ON public.tasks(company_id);
CREATE INDEX IF NOT EXISTS idx_tasks_emp ON public.tasks(emp_id);

-- 4. Create Audit Logs table for security compliance tracking
CREATE TABLE IF NOT EXISTS public.audit_logs (
    id SERIAL PRIMARY KEY,
    timestamp TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    operator TEXT NOT NULL,
    action_type TEXT NOT NULL,
    details TEXT NOT NULL,
    ip_address TEXT DEFAULT '127.0.0.1',
    company_id TEXT DEFAULT 'company_aura'
);

CREATE INDEX IF NOT EXISTS idx_audit_company ON public.audit_logs(company_id);
CREATE INDEX IF NOT EXISTS idx_audit_timestamp ON public.audit_logs(timestamp DESC);

-- 5. Create Shift Rosters table for scheduling compliance
CREATE TABLE IF NOT EXISTS public.rosters (
    id TEXT PRIMARY KEY,
    emp_id TEXT REFERENCES public.employees(id) ON DELETE CASCADE,
    date DATE NOT NULL,
    shift_start TEXT NOT NULL DEFAULT '08:30',
    shift_end TEXT NOT NULL DEFAULT '17:30',
    company_id TEXT DEFAULT 'company_aura'
);

CREATE INDEX IF NOT EXISTS idx_rosters_company ON public.rosters(company_id);
CREATE INDEX IF NOT EXISTS idx_rosters_date ON public.rosters(date);

-- 6. Enforce Row-Level Security (RLS) on all public tables by default
-- Apply supabase_rls_hardening.sql after this script to install the full least-privilege policy suite.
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
