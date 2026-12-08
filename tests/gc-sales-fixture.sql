-- LOCAL TEST FIXTURE ONLY. Do not paste this into Supabase.
-- Builds the contractor tables and gc_* function signatures the sales migration
-- renames, with small bodies that still return pay and billing. The migration
-- file is applied on top of this.

CREATE SCHEMA IF NOT EXISTS auth;

CREATE TABLE IF NOT EXISTS auth.users (
  id uuid PRIMARY KEY,
  email text
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $fn$
  SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid;
$fn$;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN CREATE ROLE service_role NOLOGIN NOINHERIT BYPASSRLS; END IF;
END
$roles$;

CREATE TABLE public.gc_companies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  phone text,
  email text,
  address text,
  logo_path text,
  setup_done boolean NOT NULL DEFAULT false,
  admin_blocked boolean NOT NULL DEFAULT false,
  stripe_customer_id text,
  stripe_subscription_id text,
  subscription_status text NOT NULL DEFAULT 'trialing',
  trial_ends_at timestamptz NOT NULL DEFAULT now() + interval '14 days',
  current_period_end timestamptz,
  billing_plan text,
  billing_exempt boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.gc_profiles (
  id uuid PRIMARY KEY,
  gc_company_id uuid NOT NULL REFERENCES public.gc_companies(id) ON DELETE CASCADE,
  role text NOT NULL DEFAULT 'owner',
  display_name text,
  email text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT gc_profiles_role_check CHECK (role = ANY (ARRAY['owner'::text, 'manager'::text]))
);

CREATE TABLE public.gc_customers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gc_company_id uuid NOT NULL REFERENCES public.gc_companies(id) ON DELETE CASCADE,
  name text NOT NULL,
  phone text,
  email text,
  address text,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.gc_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gc_company_id uuid NOT NULL REFERENCES public.gc_companies(id) ON DELETE CASCADE,
  customer_id uuid REFERENCES public.gc_customers(id) ON DELETE SET NULL,
  title text NOT NULL,
  address text,
  description text,
  notes text,
  contract_amount numeric,
  start_date date,
  end_date date,
  status text NOT NULL DEFAULT 'open',
  photos jsonb NOT NULL DEFAULT '[]'::jsonb,
  checklist jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT gc_jobs_status_check CHECK (status = ANY (ARRAY['open'::text, 'in_progress'::text, 'complete'::text, 'cancelled'::text]))
);

CREATE TABLE public.work_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gc_company_id uuid,
  gc_job_id uuid,
  company_id uuid,
  contractor_id uuid,
  title text,
  pay_amount numeric,
  status text,
  source text
);

CREATE TABLE public.gc_test_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  work_order_id uuid,
  contractor_id uuid,
  body text,
  kind text NOT NULL DEFAULT 'text',
  extra jsonb
);

ALTER TABLE public.gc_companies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gc_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gc_customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gc_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.work_orders ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public._gc_clean_checklist(p jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $fn$ SELECT coalesce(p, '[]'::jsonb) $fn$;

CREATE OR REPLACE FUNCTION public._clean_photo_urls(p jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $fn$ SELECT coalesce(p, '[]'::jsonb) $fn$;

CREATE OR REPLACE FUNCTION public.gc_company_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $fn$
  SELECT p.gc_company_id FROM public.gc_profiles p WHERE p.id = auth.uid();
$fn$;

CREATE OR REPLACE FUNCTION public.gc_billing_ok()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $fn$
  SELECT NOT coalesce((SELECT c.admin_blocked FROM public.gc_companies c WHERE c.id = public.gc_company_id()), false);
$fn$;

CREATE OR REPLACE FUNCTION public.gc_signup(p_company_name text, p_display_name text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_uid uuid := auth.uid(); v_co uuid;
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF EXISTS (SELECT 1 FROM public.gc_profiles WHERE id = v_uid) THEN RETURN jsonb_build_object('error', 'already_has_company'); END IF;
  INSERT INTO public.gc_companies(name) VALUES (left(btrim(p_company_name), 120)) RETURNING id INTO v_co;
  INSERT INTO public.gc_profiles(id, gc_company_id, role, display_name, email)
  VALUES (v_uid, v_co, 'owner', left(btrim(p_display_name), 120), (SELECT u.email FROM auth.users u WHERE u.id = v_uid));
  RETURN jsonb_build_object('ok', true, 'company_id', v_co);
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_me()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_p public.gc_profiles; v_co public.gc_companies;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  SELECT * INTO v_p FROM public.gc_profiles WHERE id = auth.uid();
  IF v_p.id IS NULL THEN RETURN jsonb_build_object('ok', true, 'profile', NULL); END IF;
  SELECT * INTO v_co FROM public.gc_companies WHERE id = v_p.gc_company_id;
  RETURN jsonb_build_object('ok', true,
    'profile', jsonb_build_object('id', v_p.id, 'role', v_p.role, 'display_name', v_p.display_name, 'email', v_p.email),
    'company', jsonb_build_object('id', v_co.id, 'name', v_co.name, 'phone', v_co.phone, 'email', v_co.email, 'address', v_co.address, 'logo_path', v_co.logo_path, 'setup_done', v_co.setup_done),
    'billing', jsonb_build_object('enforced', false, 'access', public.gc_billing_ok(), 'exempt', v_co.billing_exempt, 'blocked', v_co.admin_blocked,
      'status', v_co.subscription_status, 'trial_ends_at', v_co.trial_ends_at, 'current_period_end', v_co.current_period_end,
      'plan', v_co.billing_plan, 'has_customer', v_co.stripe_customer_id IS NOT NULL, 'stripe_customer_id', v_co.stripe_customer_id));
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_data()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_gc uuid := public.gc_company_id(); v_cust jsonb; v_jobs jsonb; v_rows jsonb; v_subs jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF v_gc IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  IF NOT public.gc_billing_ok() THEN RETURN jsonb_build_object('error', 'subscription_required'); END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'phone', c.phone, 'email', c.email, 'address', c.address, 'notes', c.notes) ORDER BY lower(c.name)), '[]'::jsonb)
    INTO v_cust FROM public.gc_customers c WHERE c.gc_company_id = v_gc;
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', j.id, 'customer_id', j.customer_id, 'title', j.title, 'contract_amount', j.contract_amount, 'status', j.status, 'start_date', j.start_date, 'notes', j.notes) ORDER BY j.created_at), '[]'::jsonb)
    INTO v_jobs FROM public.gc_jobs j WHERE j.gc_company_id = v_gc;
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'job_id', w.gc_job_id, 'title', w.title, 'sub_company_id', w.company_id, 'pay_amount', w.pay_amount,
      'pay_request', jsonb_build_object('amount', 955, 'invoice_number', 'INV-1042', 'invoice_date', '2026-12-01', 'due_terms', 'Net 15', 'status', 'submitted'))), '[]'::jsonb)
    INTO v_rows FROM public.work_orders w WHERE w.gc_company_id = v_gc;
  SELECT coalesce(jsonb_agg(jsonb_build_object('sub_company_id', w.company_id, 'name', 'Crew')), '[]'::jsonb)
    INTO v_subs FROM public.work_orders w WHERE w.gc_company_id = v_gc;
  RETURN jsonb_build_object('ok', true, 'subs', v_subs, 'work_orders', v_rows, 'customers', v_cust, 'jobs', v_jobs);
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_customer_save(p_id uuid, p_name text, p_phone text, p_email text, p_address text, p_notes text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_gc uuid := public.gc_company_id(); v_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF v_gc IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  IF coalesce(btrim(p_name), '') = '' THEN RETURN jsonb_build_object('error', 'name_required'); END IF;
  IF p_id IS NULL THEN
    INSERT INTO public.gc_customers(gc_company_id, name, phone, email, address, notes)
    VALUES (v_gc, btrim(p_name), p_phone, p_email, p_address, p_notes) RETURNING id INTO v_id;
  ELSE
    UPDATE public.gc_customers SET name = btrim(p_name), phone = p_phone, email = p_email, address = p_address, notes = p_notes, updated_at = now()
    WHERE id = p_id AND gc_company_id = v_gc RETURNING id INTO v_id;
    IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'customer_not_found'); END IF;
  END IF;
  RETURN jsonb_build_object('ok', true, 'id', v_id);
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_customer_delete(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_gc uuid := public.gc_company_id(); v_id uuid;
BEGIN
  IF v_gc IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  DELETE FROM public.gc_customers WHERE id = p_id AND gc_company_id = v_gc RETURNING id INTO v_id;
  IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'customer_not_found'); END IF;
  RETURN jsonb_build_object('ok', true);
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_job_save(p_id uuid, p_customer_id uuid, p_title text, p_address text, p_description text, p_notes text, p_contract_amount numeric, p_start_date date, p_end_date date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_gc uuid := public.gc_company_id(); v_id uuid;
BEGIN
  IF v_gc IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  IF coalesce(btrim(p_title), '') = '' THEN RETURN jsonb_build_object('error', 'title_required'); END IF;
  IF p_customer_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.gc_customers WHERE id = p_customer_id AND gc_company_id = v_gc) THEN
    RETURN jsonb_build_object('error', 'customer_not_found');
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO public.gc_jobs(gc_company_id, customer_id, title, address, description, notes, contract_amount, start_date, end_date)
    VALUES (v_gc, p_customer_id, btrim(p_title), p_address, p_description, p_notes, p_contract_amount, p_start_date, p_end_date)
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.gc_jobs SET customer_id = p_customer_id, title = btrim(p_title), contract_amount = p_contract_amount, updated_at = now()
    WHERE id = p_id AND gc_company_id = v_gc RETURNING id INTO v_id;
    IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  END IF;
  RETURN jsonb_build_object('ok', true, 'id', v_id);
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_job_delete(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_id uuid;
BEGIN
  DELETE FROM public.gc_jobs WHERE id = p_id AND gc_company_id = public.gc_company_id() RETURNING id INTO v_id;
  IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  RETURN jsonb_build_object('ok', true);
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_job_set(p_id uuid, p_status text, p_checklist jsonb, p_photos jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN
  RETURN jsonb_build_object('error', 'fixture_should_be_replaced');
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_connect(p_code text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN RETURN jsonb_build_object('ok', true, 'connected', p_code); END $fn$;

CREATE OR REPLACE FUNCTION public.gc_connect_code_get(p_new boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN RETURN jsonb_build_object('ok', true, 'code', 'ABCD1234'); END $fn$;

CREATE OR REPLACE FUNCTION public.gc_link_claim(p_code text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN RETURN jsonb_build_object('ok', true, 'claimed', p_code); END $fn$;

CREATE OR REPLACE FUNCTION public.gc_unlink(p_contractor_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN RETURN jsonb_build_object('ok', true); END $fn$;

CREATE OR REPLACE FUNCTION public.gc_profile_save(p_company_name text, p_display_name text, p_phone text, p_email text, p_address text, p_logo_path text, p_setup_done boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN
  UPDATE public.gc_companies SET name = coalesce(p_company_name, name), phone = coalesce(p_phone, phone) WHERE id = public.gc_company_id();
  RETURN jsonb_build_object('ok', true, 'saved_name', p_company_name);
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_wo_save(p_id uuid, p_contractor_id uuid, p_title text, p_address text, p_scope text, p_line_items jsonb, p_photos jsonb, p_pay_amount numeric, p_scheduled_date date, p_job_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_id uuid := coalesce(p_id, gen_random_uuid());
BEGIN
  INSERT INTO public.work_orders(id, gc_company_id, gc_job_id, title, pay_amount, source)
  VALUES (v_id, public.gc_company_id(), p_job_id, p_title, p_pay_amount, 'link');
  RETURN jsonb_build_object('ok', true, 'id', v_id, 'pay_amount', p_pay_amount);
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_wo_cancel(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN RETURN jsonb_build_object('ok', true, 'cancelled', p_id); END $fn$;

CREATE OR REPLACE FUNCTION public.gc_pay_set(p_work_order_id uuid, p_status text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN RETURN jsonb_build_object('ok', true, 'status', p_status, 'pay_amount', 955); END $fn$;

CREATE OR REPLACE FUNCTION public.gc_msg_list(p_contractor_id uuid, p_work_order_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_rows jsonb;
BEGIN
  SELECT coalesce(jsonb_agg((jsonb_build_object('body', m.body, 'kind', m.kind) || coalesce(m.extra, '{}'::jsonb)) ORDER BY m.id), '[]'::jsonb) INTO v_rows
  FROM public.gc_test_messages m WHERE m.work_order_id IS NOT DISTINCT FROM p_work_order_id;
  RETURN jsonb_build_object('ok', true, 'can_send', true, 'messages', coalesce(v_rows, '[]'::jsonb));
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_msg_overview()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $fn$
DECLARE v_rows jsonb;
BEGIN
  SELECT coalesce(jsonb_agg(jsonb_build_object('work_order_id', m.work_order_id, 'contractor_id', m.contractor_id, 'last_text', m.body)), '[]'::jsonb)
    INTO v_rows FROM public.gc_test_messages m;
  RETURN jsonb_build_object('ok', true, 'threads', coalesce(v_rows, '[]'::jsonb));
END $fn$;

CREATE OR REPLACE FUNCTION public.gc_msg_send(p_contractor_id uuid, p_work_order_id uuid, p_body text, p_photos jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $fn$
BEGIN
  INSERT INTO public.gc_test_messages(work_order_id, contractor_id, body) VALUES (p_work_order_id, p_contractor_id, p_body);
  RETURN jsonb_build_object('ok', true);
END $fn$;

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO anon, authenticated, service_role;
