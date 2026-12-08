-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake pastes this file into the Supabase SQL editor and runs it by hand.
-- Nothing in this file has been executed against the production project
-- uirtgwirsaddtolzahjx, and it does not call Stripe or Resend.
-- =============================================================================
--
-- Basic estimates for the contractor app
-- --------------------------------------
-- A customer estimate: line items, subtotal, optional tax percent, optional
-- discount amount, total, notes, and a number EST-0001 that counts per company.
-- It is linked to a customer and a job. Status is draft, sent, accepted, or
-- declined. Marking it sent does not send email. When the job is still in an
-- earlier sales stage, marking it sent stores status estimate_sent. If
-- gc_job_set_stage(uuid, text, text, date, boolean) exists (the pipeline file),
-- that function is called and its trigger sets gc_jobs.stage_changed_at.
-- Otherwise this file sets the status itself, and sets stage_changed_at only
-- when that column exists. A database whose status check does not allow
-- estimate_sent yet still marks the estimate sent and leaves the job alone.
-- Accepting from a sales stage sets the job's contract_amount to the estimate
-- total and sets the job status to approved. A job already in production,
-- lost, or cancelled is not moved. An owner or manager can still record the
-- estimate as accepted, without changing the stage or the price, by passing
-- p_keep_job. A salesman cannot.
--
-- Estimates never read or return subcontractor pay. These functions do not
-- touch work_orders, pay_requests, pay_amount, or billing columns.
--
-- Run order
-- ---------
-- 1. sql/gc-sales-foundation.sql  (roles, gc_my_role, gc_is_manager_or_owner,
--    gc_salesman_sees_job, gc_salesman_sees_customer, and the approved job status)
-- 2. This file.
--
-- bug02 and trial-from-launch do not touch these objects. Either can be
-- pasted before or after this file. Keep BEGIN and COMMIT. If the editor says
-- a transaction is already open, delete those two lines and run the file
-- again. It is idempotent.
-- A database that already has an earlier copy of this file can paste
-- sql/gc-estimates-qa.sql instead. A fresh database runs this file and skips
-- the follow-up.
--
-- Who can do what
-- ---------------
-- Owner and manager: every estimate in the company, including delete.
-- Salesman: create, edit, mark sent, decline, accept, and read estimates only
-- on jobs they created or are assigned to. They cannot delete. An estimate
-- they cannot see returns not_found, same as a missing row.
-- Accept from draft or sent. The job moves to approved only from a sales
-- stage: blank, open, new_lead, contacted, appointment_set, estimate_sent, or
-- approved (already Won). If the job already has a contract_amount, the call
-- returns contract_already_set unless p_replace is true. The screen asks
-- before it sends p_replace. Any other job status returns job_past_sales and
-- changes nothing. p_keep_job true lets an owner or manager accept the
-- estimate without touching the job. A salesman who passes that flag gets
-- not_allowed.
--
-- Money
-- -----
-- Each line total is qty times unit price, rounded half-up to the cent
-- (the same integer rule as work-order lines). Discount is a dollar amount
-- taken off the subtotal. Tax is a percent of what remains. Total is
-- subtotal minus discount plus tax. The client cannot send its own total.

BEGIN;

SET LOCAL lock_timeout = '8s';
SET LOCAL statement_timeout = '120s';

DO $pre$
BEGIN
  IF to_regclass('public.gc_companies') IS NULL
     OR to_regclass('public.gc_customers') IS NULL
     OR to_regclass('public.gc_jobs') IS NULL THEN
    RAISE EXCEPTION 'contractor tables are missing.';
  END IF;
  IF to_regprocedure('public.gc_my_role()') IS NULL
     OR to_regprocedure('public.gc_is_manager_or_owner()') IS NULL
     OR to_regprocedure('public.gc_salesman_sees_job(uuid)') IS NULL
     OR to_regprocedure('public.gc_salesman_sees_customer(uuid)') IS NULL
     OR to_regprocedure('public.gc_company_id()') IS NULL
     OR to_regprocedure('public.gc_billing_ok()') IS NULL THEN
    RAISE EXCEPTION 'Run sql/gc-sales-foundation.sql before sql/gc-estimates.sql.';
  END IF;
END
$pre$;

ALTER TABLE public.gc_companies
  ADD COLUMN IF NOT EXISTS estimate_seq integer NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS public.gc_estimates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gc_company_id uuid NOT NULL REFERENCES public.gc_companies(id) ON DELETE CASCADE,
  customer_id uuid,
  job_id uuid,
  number text NOT NULL,
  status text NOT NULL DEFAULT 'draft',
  notes text,
  tax_percent numeric(6,3),
  discount_amount numeric(12,2),
  subtotal numeric(12,2) NOT NULL,
  tax_amount numeric(12,2) NOT NULL,
  total numeric(12,2) NOT NULL,
  created_by uuid,
  sent_at timestamptz,
  accepted_at timestamptz,
  declined_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.gc_estimate_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  estimate_id uuid NOT NULL REFERENCES public.gc_estimates(id) ON DELETE CASCADE,
  position integer NOT NULL,
  description text NOT NULL,
  qty numeric(12,3) NOT NULL,
  unit text,
  unit_price numeric(12,2) NOT NULL,
  line_total numeric(12,2) NOT NULL
);

ALTER TABLE public.gc_estimates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gc_estimate_lines ENABLE ROW LEVEL SECURITY;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_estimates_customer_id_fkey') THEN
    ALTER TABLE public.gc_estimates
      ADD CONSTRAINT gc_estimates_customer_id_fkey
      FOREIGN KEY (customer_id) REFERENCES public.gc_customers(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_estimates_job_id_fkey') THEN
    ALTER TABLE public.gc_estimates
      ADD CONSTRAINT gc_estimates_job_id_fkey
      FOREIGN KEY (job_id) REFERENCES public.gc_jobs(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_estimates_created_by_fkey') THEN
    ALTER TABLE public.gc_estimates
      ADD CONSTRAINT gc_estimates_created_by_fkey
      FOREIGN KEY (created_by) REFERENCES public.gc_profiles(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_estimates_status_check') THEN
    ALTER TABLE public.gc_estimates
      ADD CONSTRAINT gc_estimates_status_check
      CHECK (status = ANY (ARRAY['draft'::text, 'sent'::text, 'accepted'::text, 'declined'::text]));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_estimates_number_key') THEN
    ALTER TABLE public.gc_estimates
      ADD CONSTRAINT gc_estimates_number_key UNIQUE (gc_company_id, number);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_estimates_total_check') THEN
    ALTER TABLE public.gc_estimates
      ADD CONSTRAINT gc_estimates_total_check CHECK (subtotal >= 0 AND tax_amount >= 0 AND total >= 0);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_estimate_lines_money_check') THEN
    ALTER TABLE public.gc_estimate_lines
      ADD CONSTRAINT gc_estimate_lines_money_check
      CHECK (qty > 0 AND unit_price >= 0 AND line_total >= 0);
  END IF;
END
$fk$;

CREATE INDEX IF NOT EXISTS gc_estimates_company_idx ON public.gc_estimates (gc_company_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS gc_estimates_job_idx ON public.gc_estimates (job_id);
CREATE INDEX IF NOT EXISTS gc_estimates_customer_idx ON public.gc_estimates (customer_id);
CREATE INDEX IF NOT EXISTS gc_estimate_lines_estimate_idx ON public.gc_estimate_lines (estimate_id, position);

-- Line totals use the same half-up-to-the-cent rule as work-order lines.
-- Discount is dollars off the subtotal. Tax is a percent of what remains.
-- The result lists only description, qty, unit, unit_price, and line_total.
CREATE OR REPLACE FUNCTION public.gc_estimate_calc(p_lines jsonb, p_tax numeric, p_discount numeric)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO 'public'
AS $fn$
DECLARE
  elem jsonb;
  v_desc text;
  v_unit text;
  v_qty numeric;
  v_price numeric;
  v_cents bigint;
  v_thou bigint;
  v_line bigint;
  v_sub bigint := 0;
  v_n integer := 0;
  v_clean jsonb := '[]'::jsonb;
  v_tax numeric := coalesce(p_tax, 0);
  v_disc numeric := coalesce(p_discount, 0);
  v_disc_cents bigint;
  v_tax_thou bigint;
  v_base bigint;
  v_tax_cents bigint;
BEGIN
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN
    RETURN jsonb_build_object('error', 'lines_required');
  END IF;
  IF jsonb_array_length(p_lines) > 80 THEN
    RETURN jsonb_build_object('error', 'too_long');
  END IF;
  FOR elem IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
    v_desc := left(btrim(coalesce(elem->>'description', '')), 300);
    IF v_desc = '' THEN CONTINUE; END IF;
    BEGIN
      v_qty := nullif(elem->>'qty', '')::numeric;
      v_price := nullif(elem->>'unit_price', '')::numeric;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('error', 'amount_invalid');
    END;
    IF v_qty IS NULL OR v_qty <= 0 OR v_qty > 999999 OR v_price IS NULL OR v_price < 0 OR v_price > 9999999 THEN
      RETURN jsonb_build_object('error', 'amount_invalid');
    END IF;
    v_unit := left(btrim(coalesce(elem->>'unit', '')), 20);
    v_cents := round(v_price * 100)::bigint;
    v_thou := round(v_qty * 1000)::bigint;
    v_line := (v_cents * v_thou + 500) / 1000;
    v_sub := v_sub + v_line;
    v_n := v_n + 1;
    v_clean := v_clean || jsonb_build_array(jsonb_build_object(
      'position', v_n,
      'description', v_desc,
      'qty', v_qty,
      'unit', nullif(v_unit, ''),
      'unit_price', v_cents::numeric / 100,
      'line_total', v_line::numeric / 100
    ));
  END LOOP;
  IF v_n = 0 THEN RETURN jsonb_build_object('error', 'lines_required'); END IF;
  IF v_tax < 0 OR v_tax > 100 THEN RETURN jsonb_build_object('error', 'tax_invalid'); END IF;
  IF v_disc < 0 THEN RETURN jsonb_build_object('error', 'discount_invalid'); END IF;
  v_disc_cents := round(v_disc * 100)::bigint;
  IF v_disc_cents > v_sub THEN RETURN jsonb_build_object('error', 'discount_invalid'); END IF;
  v_base := v_sub - v_disc_cents;
  v_tax_thou := round(v_tax * 1000)::bigint;
  v_tax_cents := (v_base * v_tax_thou + 50000) / 100000;
  RETURN jsonb_build_object(
    'ok', true,
    'lines', v_clean,
    'subtotal', v_sub::numeric / 100,
    'discount_amount', v_disc_cents::numeric / 100,
    'tax_percent', round(v_tax, 3),
    'tax_amount', v_tax_cents::numeric / 100,
    'total', (v_base + v_tax_cents)::numeric / 100
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_gate()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF public.gc_my_role() IS NULL OR public.gc_company_id() IS NULL THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  IF public.gc_my_role() NOT IN ('owner', 'manager', 'salesman') THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  IF NOT public.gc_billing_ok() THEN RETURN jsonb_build_object('error', 'subscription_required'); END IF;
  RETURN NULL;
END
$fn$;

-- True when this login may see the estimate. A salesman only sees one whose
-- job they created or are assigned to. A missing job is not visible to them.
CREATE OR REPLACE FUNCTION public.gc_estimate_visible(p_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT EXISTS (
    SELECT 1
    FROM public.gc_estimates e
    WHERE e.id = p_id
      AND e.gc_company_id = public.gc_company_id()
      AND (
        public.gc_is_manager_or_owner()
        OR EXISTS (
          SELECT 1 FROM public.gc_jobs j
          WHERE j.id = e.job_id
            AND j.gc_company_id = e.gc_company_id
            AND (j.created_by = auth.uid() OR j.assigned_to = auth.uid())
        )
      )
  );
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_list()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  v_rows jsonb;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', e.id,
           'number', e.number,
           'status', e.status,
           'customer_id', e.customer_id,
           'customer_name', c.name,
           'job_id', e.job_id,
           'job_title', j.title,
           'total', e.total,
           'updated_at', e.updated_at
         ) ORDER BY e.updated_at DESC), '[]'::jsonb)
    INTO v_rows
  FROM public.gc_estimates e
  LEFT JOIN public.gc_customers c ON c.id = e.customer_id
  LEFT JOIN public.gc_jobs j ON j.id = e.job_id
  WHERE e.gc_company_id = public.gc_company_id()
    AND (
      public.gc_is_manager_or_owner()
      OR (j.created_by = auth.uid() OR j.assigned_to = auth.uid())
    );
  RETURN jsonb_build_object('ok', true, 'estimates', coalesce(v_rows, '[]'::jsonb));
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_get(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  e public.gc_estimates;
  v_lines jsonb;
  v_customer text;
  v_job text;
  v_contract numeric;
  v_company text;
  v_logo text;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  SELECT * INTO e FROM public.gc_estimates WHERE id = p_id;
  SELECT c.name INTO v_customer FROM public.gc_customers c WHERE c.id = e.customer_id;
  SELECT j.title, j.contract_amount INTO v_job, v_contract FROM public.gc_jobs j WHERE j.id = e.job_id;
  SELECT co.name, co.logo_path INTO v_company, v_logo FROM public.gc_companies co WHERE co.id = e.gc_company_id;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'position', l.position,
           'description', l.description,
           'qty', l.qty,
           'unit', l.unit,
           'unit_price', l.unit_price,
           'line_total', l.line_total
         ) ORDER BY l.position), '[]'::jsonb)
    INTO v_lines
  FROM public.gc_estimate_lines l
  WHERE l.estimate_id = e.id;
  RETURN jsonb_build_object(
    'ok', true,
    'estimate', jsonb_build_object(
      'id', e.id,
      'number', e.number,
      'status', e.status,
      'customer_id', e.customer_id,
      'customer_name', v_customer,
      'job_id', e.job_id,
      'job_title', v_job,
      'job_contract_amount', v_contract,
      'company_name', v_company,
      'logo_path', v_logo,
      'notes', e.notes,
      'tax_percent', e.tax_percent,
      'discount_amount', e.discount_amount,
      'subtotal', e.subtotal,
      'tax_amount', e.tax_amount,
      'total', e.total,
      'lines', coalesce(v_lines, '[]'::jsonb),
      'sent_at', e.sent_at,
      'accepted_at', e.accepted_at,
      'declined_at', e.declined_at,
      'updated_at', e.updated_at
    )
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_save(
  p_id uuid,
  p_customer_id uuid,
  p_job_id uuid,
  p_notes text,
  p_tax_percent numeric,
  p_discount numeric,
  p_lines jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  v_gc uuid := public.gc_company_id();
  v_calc jsonb;
  v_id uuid;
  v_status text;
  v_number text;
  v_seq integer;
  line jsonb;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF coalesce(length(p_notes), 0) > 6000 THEN RETURN jsonb_build_object('error', 'too_long'); END IF;
  IF p_job_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.gc_jobs j WHERE j.id = p_job_id AND j.gc_company_id = v_gc
  ) THEN
    RETURN jsonb_build_object('error', 'job_not_found');
  END IF;
  IF p_customer_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.gc_customers c WHERE c.id = p_customer_id AND c.gc_company_id = v_gc
  ) THEN
    RETURN jsonb_build_object('error', 'customer_not_found');
  END IF;
  IF NOT public.gc_is_manager_or_owner() THEN
    IF NOT public.gc_salesman_sees_job(p_job_id) THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
    IF NOT public.gc_salesman_sees_customer(p_customer_id) THEN RETURN jsonb_build_object('error', 'customer_not_found'); END IF;
  END IF;
  v_calc := public.gc_estimate_calc(p_lines, p_tax_percent, p_discount);
  IF v_calc ? 'error' THEN RETURN v_calc; END IF;
  IF p_id IS NULL THEN
    UPDATE public.gc_companies
      SET estimate_seq = estimate_seq + 1
      WHERE id = v_gc
      RETURNING estimate_seq INTO v_seq;
    v_number := 'EST-' || lpad(v_seq::text, 4, '0');
    INSERT INTO public.gc_estimates (
      gc_company_id, customer_id, job_id, number, status, notes,
      tax_percent, discount_amount, subtotal, tax_amount, total, created_by
    ) VALUES (
      v_gc, p_customer_id, p_job_id, v_number, 'draft', nullif(btrim(coalesce(p_notes, '')), ''),
      nullif(v_calc->>'tax_percent', '0')::numeric,
      nullif(v_calc->>'discount_amount', '0')::numeric,
      (v_calc->>'subtotal')::numeric,
      (v_calc->>'tax_amount')::numeric,
      (v_calc->>'total')::numeric,
      auth.uid()
    ) RETURNING id INTO v_id;
  ELSE
    IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
    SELECT status, number INTO v_status, v_number FROM public.gc_estimates WHERE id = p_id;
    IF v_status NOT IN ('draft', 'sent') THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
    UPDATE public.gc_estimates SET
      customer_id = p_customer_id,
      job_id = p_job_id,
      notes = nullif(btrim(coalesce(p_notes, '')), ''),
      tax_percent = nullif(v_calc->>'tax_percent', '0')::numeric,
      discount_amount = nullif(v_calc->>'discount_amount', '0')::numeric,
      subtotal = (v_calc->>'subtotal')::numeric,
      tax_amount = (v_calc->>'tax_amount')::numeric,
      total = (v_calc->>'total')::numeric,
      updated_at = now()
    WHERE id = p_id AND gc_company_id = v_gc
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
    DELETE FROM public.gc_estimate_lines WHERE estimate_id = v_id;
  END IF;
  FOR line IN SELECT value FROM jsonb_array_elements(v_calc->'lines') LOOP
    INSERT INTO public.gc_estimate_lines (estimate_id, position, description, qty, unit, unit_price, line_total)
    VALUES (
      v_id,
      (line->>'position')::integer,
      line->>'description',
      (line->>'qty')::numeric,
      line->>'unit',
      (line->>'unit_price')::numeric,
      (line->>'line_total')::numeric
    );
  END LOOP;
  RETURN jsonb_build_object(
    'ok', true,
    'id', v_id,
    'number', v_number,
    'subtotal', v_calc->'subtotal',
    'discount_amount', v_calc->'discount_amount',
    'tax_percent', v_calc->'tax_percent',
    'tax_amount', v_calc->'tax_amount',
    'total', v_calc->'total'
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_set_status(p_id uuid, p_status text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  v_status text;
  v_job uuid;
  v_job_status text;
  v_stage jsonb;
  v_has_clock boolean;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF p_status IS NULL OR p_status NOT IN ('sent', 'declined') THEN
    RETURN jsonb_build_object('error', 'status_invalid');
  END IF;
  IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  SELECT status, job_id INTO v_status, v_job FROM public.gc_estimates WHERE id = p_id FOR UPDATE;
  IF p_status = 'sent' AND v_status <> 'draft' THEN RETURN jsonb_build_object('error', 'status_invalid'); END IF;
  IF p_status = 'declined' AND v_status NOT IN ('draft', 'sent') THEN RETURN jsonb_build_object('error', 'status_invalid'); END IF;

  -- Move the job to Estimate Sent only from an earlier sales stage. The
  -- pipeline function records the stage clock through its trigger. Without
  -- that function, set the status directly, and the clock only if the column
  -- is already there. A check that does not allow estimate_sent is ignored so
  -- this file still runs before the pipeline SQL.
  IF p_status = 'sent' AND v_job IS NOT NULL THEN
    SELECT j.status INTO v_job_status
    FROM public.gc_jobs j
    WHERE j.id = v_job AND j.gc_company_id = public.gc_company_id()
    FOR UPDATE;
    IF FOUND AND (
      v_job_status IS NULL OR btrim(v_job_status) = ''
      OR v_job_status IN ('open', 'new_lead', 'contacted', 'appointment_set')
    ) THEN
      IF to_regprocedure('public.gc_job_set_stage(uuid, text, text, date, boolean)') IS NOT NULL THEN
        EXECUTE 'SELECT public.gc_job_set_stage($1, $2, NULL::text, NULL::date, false)'
          INTO v_stage USING v_job, 'estimate_sent';
        IF v_stage ? 'error' THEN RETURN v_stage; END IF;
      ELSE
        BEGIN
          SELECT EXISTS (
            SELECT 1
            FROM pg_attribute a
            JOIN pg_class c ON c.oid = a.attrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = 'public' AND c.relname = 'gc_jobs'
              AND a.attname = 'stage_changed_at' AND a.attnum > 0 AND NOT a.attisdropped
          ) INTO v_has_clock;
          IF v_has_clock THEN
            EXECUTE 'UPDATE public.gc_jobs SET status = $1, stage_changed_at = now(), updated_at = now() WHERE id = $2'
              USING 'estimate_sent', v_job;
          ELSE
            UPDATE public.gc_jobs SET status = 'estimate_sent', updated_at = now() WHERE id = v_job;
          END IF;
        EXCEPTION WHEN check_violation THEN
          NULL;
        END;
      END IF;
    END IF;
  END IF;

  UPDATE public.gc_estimates SET
    status = p_status,
    sent_at = CASE WHEN p_status = 'sent' THEN now() ELSE sent_at END,
    declined_at = CASE WHEN p_status = 'declined' THEN now() ELSE declined_at END,
    updated_at = now()
  WHERE id = p_id;
  RETURN jsonb_build_object('ok', true, 'status', p_status);
END
$fn$;

-- The 2-argument form is replaced by the 3-argument form. CREATE OR REPLACE
-- cannot change the argument list, so drop both before creating the new one.
DROP FUNCTION IF EXISTS public.gc_estimate_accept(uuid, boolean);
DROP FUNCTION IF EXISTS public.gc_estimate_accept(uuid, boolean, boolean);

-- Sets the job contract price to the estimate total and the job status to
-- approved, only from a sales stage. p_keep_job records the estimate as
-- accepted and leaves the job alone. A salesman cannot pass that flag.
CREATE FUNCTION public.gc_estimate_accept(p_id uuid, p_replace boolean DEFAULT false, p_keep_job boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  e public.gc_estimates;
  v_contract numeric;
  v_job_status text;
  v_job uuid;
  v_sales boolean;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  SELECT * INTO e FROM public.gc_estimates WHERE id = p_id FOR UPDATE;
  IF e.status NOT IN ('draft', 'sent') THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
  IF e.job_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  SELECT j.contract_amount, j.status INTO v_contract, v_job_status
  FROM public.gc_jobs j
  WHERE j.id = e.job_id AND j.gc_company_id = e.gc_company_id
  FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  v_sales := v_job_status IS NULL OR btrim(v_job_status) = ''
    OR v_job_status IN ('open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved');
  IF NOT v_sales THEN
    IF coalesce(p_keep_job, false) THEN
      IF NOT public.gc_is_manager_or_owner() THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
      UPDATE public.gc_estimates
        SET status = 'accepted', accepted_at = now(), updated_at = now()
        WHERE id = e.id;
      RETURN jsonb_build_object('ok', true, 'id', e.id, 'job_id', e.job_id, 'status', v_job_status, 'kept_job', true, 'contract_amount', v_contract);
    END IF;
    RETURN jsonb_build_object('error', 'job_past_sales');
  END IF;
  IF v_contract IS NOT NULL AND NOT coalesce(p_replace, false) THEN
    RETURN jsonb_build_object('error', 'contract_already_set', 'contract_amount', v_contract, 'total', e.total);
  END IF;
  UPDATE public.gc_jobs
    SET contract_amount = e.total, status = 'approved', updated_at = now()
    WHERE id = e.job_id
    RETURNING id INTO v_job;
  UPDATE public.gc_estimates
    SET status = 'accepted', accepted_at = now(), updated_at = now()
    WHERE id = e.id;
  RETURN jsonb_build_object('ok', true, 'id', e.id, 'job_id', v_job, 'status', 'approved', 'contract_amount', e.total);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_delete(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  v_status text;
  v_id uuid;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_is_manager_or_owner() THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  SELECT status INTO v_status FROM public.gc_estimates WHERE id = p_id AND gc_company_id = public.gc_company_id();
  IF v_status IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  IF v_status = 'accepted' THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
  DELETE FROM public.gc_estimates WHERE id = p_id RETURNING id INTO v_id;
  RETURN jsonb_build_object('ok', true);
END
$fn$;

COMMENT ON FUNCTION public.gc_estimate_list() IS
  'Estimates this login may see. No subcontractor pay fields. Salesmen only see estimates on their own jobs.';
COMMENT ON FUNCTION public.gc_estimate_accept(uuid, boolean, boolean) IS
  'Accepts an estimate. From a sales stage, sets gc_jobs.contract_amount to the total and status to approved. Returns contract_already_set when a different price is already set and p_replace is not true. Returns job_past_sales for production, lost, or cancelled jobs. p_keep_job lets an owner or manager accept without changing the job.';

DO $grant$
DECLARE
  sig text;
  api text[] := ARRAY[
    'gc_estimate_list()',
    'gc_estimate_get(uuid)',
    'gc_estimate_save(uuid, uuid, uuid, text, numeric, numeric, jsonb)',
    'gc_estimate_set_status(uuid, text)',
    'gc_estimate_accept(uuid, boolean, boolean)',
    'gc_estimate_delete(uuid)'
  ];
  hidden text[] := ARRAY[
    'gc_estimate_calc(jsonb, numeric, numeric)',
    'gc_estimate_gate()',
    'gc_estimate_visible(uuid)'
  ];
BEGIN
  FOREACH sig IN ARRAY hidden LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || sig || ' FROM PUBLIC, anon, authenticated, service_role';
  END LOOP;
  FOREACH sig IN ARRAY api LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || sig || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || sig || ' TO authenticated, service_role';
  END LOOP;
  EXECUTE 'REVOKE ALL ON TABLE public.gc_estimates FROM PUBLIC, anon, authenticated';
  EXECUTE 'REVOKE ALL ON TABLE public.gc_estimate_lines FROM PUBLIC, anon, authenticated';
END
$grant$;

COMMIT;
