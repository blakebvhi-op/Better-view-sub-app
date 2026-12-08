-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake pastes this file into the Supabase SQL editor and runs it by hand.
-- Nothing in this file has been executed against the production project
-- uirtgwirsaddtolzahjx, and it does not call Stripe or Resend.
-- =============================================================================
--
-- Sales pipeline and sales schedule
-- ---------------------------------
-- Adds the contractor pipeline (stage, follow-up, lost reason, stale quotes)
-- and a sales appointment calendar that is separate from the install schedule.
-- Appointment types are stored per company. The owner edits them. Managers
-- and salesmen only use them.
--
-- Run order
-- ---------
-- 1. The contractor tables and the original gc_* functions (already installed).
-- 2. sql/gc-sales-foundation.sql (the team / salesman PR). It must be applied
--    first. This file does not create gc_my_role(), gc_is_manager_or_owner(),
--    gc_job_send_to_production(uuid), or the created_by / assigned_to columns.
--    If those are missing, this script stops and changes nothing.
-- 3. This file.
-- sql/bug02-job-link-no-overwrite.sql and sql/trial-from-launch.sql touch
-- different objects. Either may run before or after this one.
--
-- The SQL editor runs the script in a transaction when you keep the BEGIN and
-- COMMIT below. If it reports that a transaction is already open, delete the
-- single BEGIN line and the single COMMIT line at the bottom and run the file
-- again. The script is idempotent: a failed attempt can be pasted again.
--
-- How a stored gc_jobs.status is shown
-- ------------------------------------
-- Existing values are not rewritten. The pipeline reads them through
-- gc_pipeline_stage(status, start_date). Saving a stage writes a canonical
-- status. Won and Ready to Schedule keep the foundation's values.
--
--   stored status              start_date   pipeline stage          lane
--   -------------------------  -----------  ----------------------  ----------
--   NULL or ''                 any          New Lead                sales
--   open                       empty        New Lead                sales
--   open                       set          Scheduled (display)     production
--   new_lead                   any          New Lead                sales
--   contacted                  any          Contacted               sales
--   appointment_set            any          Appointment Set         sales
--   estimate_sent              any          Estimate Sent           sales
--   approved                   any          Won                     sales
--   lost                       any          Lost                    sales
--   sent_to_production         any          Ready to Schedule       production
--   scheduled                  any          Scheduled               production
--   in_progress                any          In Progress             production
--   complete                   any          Complete                production
--   paid                       any          Paid                    production
--   cancelled                  any          omitted from pipeline   —
--
-- An open job that already has a start date stays status 'open'. The install
-- calendar still uses that date. The pipeline shows it under Scheduled until
-- someone saves a stage. New jobs still default to 'open' (New Lead when they
-- have no start date). Won is status 'approved'. Send to production is still
-- public.gc_job_send_to_production(p_id uuid), which moves 'approved' to
-- 'sent_to_production'. This file does not replace that function. A salesman
-- may call it only for a job they created or are assigned to, which is the
-- foundation rule.
--
-- Lost requires a reason: price, other_contractor, no_response, not_ready,
-- other. The screen labels those as price, went with another contractor,
-- no response, not ready, and other.
--
-- Estimate Sent jobs are stale when stage_changed_at is older than
-- gc_pipeline_stale_days() (14). Change that one function to retune it.
-- won_at is set when a job becomes approved and is kept when it is sent to
-- production, so Won $ for the month still includes jobs that have already
-- moved into production. Legacy in_progress and complete rows are not
-- backfilled as wins. Month boundaries are America/Chicago, the same zone
-- the contractor app uses for launch.
--
-- Open pipeline $ is New Lead through Estimate Sent (the four open sales
-- stages, including legacy open jobs with no start date). It does not include
-- Won, Lost, or production.
--
-- Salesmen
-- --------
-- Every new function below scopes a salesman to rows they created or are
-- assigned to (jobs) or that they are the rep on (appointments). An owner or
-- manager sees the company. A salesman who passes another rep is rejected
-- (rep_not_allowed). A null rep on their own save is forced to themselves.
-- The public function is the wrapper. The *_impl body is revoked from the
-- API, same as the foundation. The impl repeats the salesman check so a
-- direct call cannot skip it.
--
-- A manager may book salesman A on salesman B's job. That job stays out of
-- A's pipeline, and A still cannot read its price, description, or B's other
-- appointments. The appointment returns the customer name, address, and
-- phone, and the job title, so A can attend it. A can reschedule that
-- appointment, change its status, and edit its notes. A cannot point it at a
-- different customer or job they do not own, and cannot create a new
-- appointment on B's job. Estimate Sent is stored as status 'estimate_sent'.
-- The clock for that stage is gc_jobs.stage_changed_at, set when status changes.

BEGIN;

SET LOCAL lock_timeout = '8s';
SET LOCAL statement_timeout = '120s';

DO $pre$
BEGIN
  IF to_regclass('public.gc_companies') IS NULL
     OR to_regclass('public.gc_profiles') IS NULL
     OR to_regclass('public.gc_customers') IS NULL
     OR to_regclass('public.gc_jobs') IS NULL THEN
    RAISE EXCEPTION 'contractor tables are missing. Run the contractor schema before this file.';
  END IF;
  IF to_regprocedure('public.gc_my_role()') IS NULL
     OR to_regprocedure('public.gc_is_manager_or_owner()') IS NULL
     OR to_regprocedure('public.gc_job_send_to_production(uuid)') IS NULL
     OR to_regprocedure('public.gc_salesman_sees_job(uuid)') IS NULL
     OR to_regprocedure('public.gc_company_id()') IS NULL
     OR to_regprocedure('public.gc_gate()') IS NULL THEN
    RAISE EXCEPTION 'sql/gc-sales-foundation.sql has not been applied. This file does not create role fallbacks.';
  END IF;
END
$pre$;

-- ----- job columns and the wider status list --------------------------------

ALTER TABLE public.gc_jobs ADD COLUMN IF NOT EXISTS stage_changed_at timestamptz;
ALTER TABLE public.gc_jobs ADD COLUMN IF NOT EXISTS next_follow_up date;
ALTER TABLE public.gc_jobs ADD COLUMN IF NOT EXISTS lost_reason text;
ALTER TABLE public.gc_jobs ADD COLUMN IF NOT EXISTS won_at timestamptz;
ALTER TABLE public.gc_jobs ADD COLUMN IF NOT EXISTS lost_at timestamptz;

ALTER TABLE public.gc_jobs DROP CONSTRAINT IF EXISTS gc_jobs_status_check;
ALTER TABLE public.gc_jobs
  ADD CONSTRAINT gc_jobs_status_check
  CHECK (status = ANY (ARRAY[
    'open'::text, 'new_lead'::text, 'contacted'::text, 'appointment_set'::text, 'estimate_sent'::text,
    'approved'::text, 'lost'::text,
    'sent_to_production'::text, 'scheduled'::text, 'in_progress'::text, 'complete'::text, 'paid'::text,
    'cancelled'::text
  ]));

ALTER TABLE public.gc_jobs DROP CONSTRAINT IF EXISTS gc_jobs_lost_reason_check;
ALTER TABLE public.gc_jobs
  ADD CONSTRAINT gc_jobs_lost_reason_check
  CHECK (
    (status = 'lost' AND lost_reason = ANY (ARRAY['price'::text, 'other_contractor'::text, 'no_response'::text, 'not_ready'::text, 'other'::text]))
    OR (status IS DISTINCT FROM 'lost' AND lost_reason IS NULL)
  );

-- Stage clock and win/loss timestamps. Send-to-production updates status, so
-- this trigger covers that path without replacing gc_job_send_to_production.
CREATE OR REPLACE FUNCTION public.gc_jobs_stage_touch()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $fn$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.stage_changed_at IS NULL THEN NEW.stage_changed_at := now(); END IF;
    IF NEW.status = 'approved' AND NEW.won_at IS NULL THEN NEW.won_at := now(); END IF;
    IF NEW.status = 'lost' AND NEW.lost_at IS NULL THEN NEW.lost_at := now(); END IF;
    IF NEW.status IS DISTINCT FROM 'lost' THEN NEW.lost_reason := NULL; END IF;
    RETURN NEW;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    NEW.stage_changed_at := now();
    IF NEW.status = 'approved' THEN
      NEW.won_at := now();
      NEW.lost_at := NULL;
      NEW.lost_reason := NULL;
    ELSIF NEW.status = 'lost' THEN
      NEW.lost_at := now();
      NEW.won_at := NULL;
    ELSIF NEW.status IN ('sent_to_production', 'scheduled', 'in_progress', 'complete', 'paid') THEN
      NEW.lost_at := NULL;
      NEW.lost_reason := NULL;
    ELSE
      NEW.won_at := NULL;
      NEW.lost_at := NULL;
      NEW.lost_reason := NULL;
    END IF;
  END IF;
  RETURN NEW;
END
$fn$;

DROP TRIGGER IF EXISTS gc_jobs_stage_touch ON public.gc_jobs;
CREATE TRIGGER gc_jobs_stage_touch
  BEFORE INSERT OR UPDATE OF status ON public.gc_jobs
  FOR EACH ROW EXECUTE FUNCTION public.gc_jobs_stage_touch();

UPDATE public.gc_jobs
SET stage_changed_at = coalesce(updated_at, created_at, now())
WHERE stage_changed_at IS NULL;

UPDATE public.gc_jobs
SET won_at = coalesce(updated_at, created_at, now())
WHERE status IN ('approved', 'sent_to_production')
  AND won_at IS NULL;

ALTER TABLE public.gc_jobs ALTER COLUMN stage_changed_at SET DEFAULT now();

CREATE INDEX IF NOT EXISTS gc_jobs_company_status_idx
  ON public.gc_jobs (gc_company_id, status);
CREATE INDEX IF NOT EXISTS gc_jobs_follow_up_idx
  ON public.gc_jobs (gc_company_id, next_follow_up)
  WHERE next_follow_up IS NOT NULL;

-- ----- stage helpers (not granted to the API) -------------------------------

CREATE OR REPLACE FUNCTION public.gc_pipeline_stale_days()
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public'
AS $fn$
  SELECT 14; -- Change this number to retune the Estimate Sent stale marker.
$fn$;

COMMENT ON FUNCTION public.gc_pipeline_stale_days() IS
  'Days an Estimate Sent job can sit before the pipeline marks it stale. Change the returned number.';

CREATE OR REPLACE FUNCTION public.gc_pipeline_month_start()
RETURNS timestamptz
LANGUAGE sql
STABLE
SET search_path TO 'public'
AS $fn$
  SELECT date_trunc('month', timezone('America/Chicago', now())) AT TIME ZONE 'America/Chicago';
$fn$;

CREATE OR REPLACE FUNCTION public.gc_pipeline_stage(p_status text, p_start date)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public'
AS $fn$
  SELECT CASE
    WHEN p_status IS NULL OR btrim(p_status) = '' THEN 'new_lead'
    WHEN p_status = 'open' AND p_start IS NULL THEN 'new_lead'
    WHEN p_status = 'open' THEN 'scheduled'
    WHEN p_status IN (
      'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved', 'lost',
      'sent_to_production', 'scheduled', 'in_progress', 'complete', 'paid', 'cancelled'
    ) THEN p_status
    ELSE 'new_lead'
  END;
$fn$;

COMMENT ON FUNCTION public.gc_pipeline_stage(text, date) IS
  'Display stage for a stored gc_jobs.status. Does not write. See the mapping table in sql/sales-pipeline-schedule.sql.';

-- ----- gc_job_set: same salesman rule, wider status list --------------------
-- A salesman still cannot change status here. Lost is refused so the reason
-- check cannot be skipped. sent_to_production still requires approved.

CREATE OR REPLACE FUNCTION public.gc_job_set(p_id uuid, p_status text, p_checklist jsonb, p_photos jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_gc uuid := public.gc_company_id();
  v_id uuid;
  v_status text;
  v_list jsonb;
  v_photos jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF v_gc IS NULL OR public.gc_my_role() IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  IF NOT public.gc_billing_ok() THEN RETURN jsonb_build_object('error', 'subscription_required'); END IF;
  IF public.gc_my_role() = 'salesman' THEN
    IF NOT public.gc_salesman_sees_job(p_id) THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
    IF p_status IS NOT NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  ELSIF NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  IF p_status = 'lost' THEN RETURN jsonb_build_object('error', 'lost_reason_required'); END IF;
  IF p_status IS NOT NULL AND p_status NOT IN (
    'open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved',
    'sent_to_production', 'scheduled', 'in_progress', 'complete', 'paid', 'cancelled'
  ) THEN
    RETURN jsonb_build_object('error', 'status_invalid');
  END IF;
  IF p_status = 'sent_to_production' THEN
    SELECT j.status INTO v_status FROM public.gc_jobs j WHERE j.id = p_id AND j.gc_company_id = v_gc;
    IF v_status IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
    IF v_status <> 'approved' THEN RETURN jsonb_build_object('error', 'job_not_approved'); END IF;
  END IF;
  IF p_checklist IS NOT NULL THEN v_list := _gc_clean_checklist(p_checklist); END IF;
  IF p_photos IS NOT NULL THEN v_photos := _clean_photo_urls(p_photos); END IF;
  IF jsonb_array_length(coalesce(v_list, '[]'::jsonb)) > 100 OR jsonb_array_length(coalesce(v_photos, '[]'::jsonb)) > 60 THEN
    RETURN jsonb_build_object('error', 'too_long');
  END IF;
  UPDATE public.gc_jobs SET
    status = coalesce(p_status, status),
    checklist = CASE WHEN p_checklist IS NULL THEN checklist ELSE v_list END,
    photos = CASE WHEN p_photos IS NULL THEN photos ELSE v_photos END,
    updated_at = now()
  WHERE id = p_id AND gc_company_id = v_gc
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  RETURN jsonb_build_object('ok', true);
END
$fn$;

-- ----- pipeline read --------------------------------------------------------

CREATE OR REPLACE FUNCTION public.gc_pipeline_impl()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT coalesce(jsonb_agg(row_to_json(x)::jsonb), '[]'::jsonb)
  FROM (
    SELECT
      j.id,
      j.title,
      j.customer_id,
      cu.name AS customer_name,
      j.status,
      public.gc_pipeline_stage(j.status, j.start_date) AS stage,
      j.contract_amount,
      j.stage_changed_at,
      CASE WHEN j.stage_changed_at IS NULL THEN 0
           ELSE floor(extract(epoch FROM (now() - j.stage_changed_at)) / 86400)::integer
      END AS days_in_stage,
      (public.gc_pipeline_stage(j.status, j.start_date) = 'estimate_sent'
        AND j.stage_changed_at < now() - make_interval(days => public.gc_pipeline_stale_days())) AS stale,
      j.next_follow_up,
      (j.next_follow_up IS NOT NULL
        AND j.next_follow_up < (timezone('America/Chicago', now()))::date) AS follow_up_overdue,
      j.lost_reason,
      j.assigned_to,
      j.created_by,
      pr.display_name AS rep_name,
      j.won_at,
      j.lost_at
    FROM public.gc_jobs j
    LEFT JOIN public.gc_customers cu ON cu.id = j.customer_id AND cu.gc_company_id = j.gc_company_id
    LEFT JOIN public.gc_profiles pr ON pr.id = j.assigned_to AND pr.gc_company_id = j.gc_company_id
    WHERE j.gc_company_id = public.gc_company_id()
      AND j.status IS DISTINCT FROM 'cancelled'
  ) x;
$fn$;

CREATE OR REPLACE FUNCTION public.gc_pipeline_pack(p_jobs jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SET search_path TO 'public'
AS $fn$
DECLARE
  v_jobs jsonb := coalesce(p_jobs, '[]'::jsonb);
  v_start timestamptz := public.gc_pipeline_month_start();
  v_open_count integer;
  v_open_amount numeric;
  v_won_count integer;
  v_won_amount numeric;
  v_lost_count integer;
  v_stages jsonb;
  v_ordered jsonb;
BEGIN
  SELECT count(*)::integer,
         coalesce(sum(CASE WHEN nullif(elem->>'contract_amount', '') IS NULL THEN 0
                           ELSE (elem->>'contract_amount')::numeric END), 0)
    INTO v_open_count, v_open_amount
  FROM jsonb_array_elements(v_jobs) elem
  WHERE elem->>'stage' IN ('new_lead', 'contacted', 'appointment_set', 'estimate_sent');

  SELECT count(*)::integer,
         coalesce(sum(CASE WHEN nullif(elem->>'contract_amount', '') IS NULL THEN 0
                           ELSE (elem->>'contract_amount')::numeric END), 0)
    INTO v_won_count, v_won_amount
  FROM jsonb_array_elements(v_jobs) elem
  WHERE nullif(elem->>'won_at', '') IS NOT NULL
    AND (elem->>'won_at')::timestamptz >= v_start
    AND (elem->>'won_at')::timestamptz < v_start + interval '1 month';

  SELECT count(*)::integer
    INTO v_lost_count
  FROM jsonb_array_elements(v_jobs) elem
  WHERE nullif(elem->>'lost_at', '') IS NOT NULL
    AND (elem->>'lost_at')::timestamptz >= v_start
    AND (elem->>'lost_at')::timestamptz < v_start + interval '1 month';

  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'key', s.key, 'label', s.label, 'lane', s.lane,
           'count', coalesce(c.n, 0), 'amount', coalesce(c.amt, 0)
         ) ORDER BY s.ord), '[]'::jsonb)
    INTO v_stages
  FROM (VALUES
    (1, 'new_lead', 'New Lead', 'sales'),
    (2, 'contacted', 'Contacted', 'sales'),
    (3, 'appointment_set', 'Appointment Set', 'sales'),
    (4, 'estimate_sent', 'Estimate Sent', 'sales'),
    (5, 'approved', 'Won', 'sales'),
    (6, 'lost', 'Lost', 'sales'),
    (7, 'sent_to_production', 'Ready to Schedule', 'production'),
    (8, 'scheduled', 'Scheduled', 'production'),
    (9, 'in_progress', 'In Progress', 'production'),
    (10, 'complete', 'Complete', 'production'),
    (11, 'paid', 'Paid', 'production')
  ) AS s(ord, key, label, lane)
  LEFT JOIN (
    SELECT elem->>'stage' AS stage,
           count(*)::integer AS n,
           coalesce(sum(CASE WHEN nullif(elem->>'contract_amount', '') IS NULL THEN 0
                             ELSE (elem->>'contract_amount')::numeric END), 0) AS amt
    FROM jsonb_array_elements(v_jobs) elem
    GROUP BY 1
  ) c ON c.stage = s.key;

  SELECT coalesce(jsonb_agg(elem ORDER BY s.ord, lower(elem->>'title')), '[]'::jsonb)
    INTO v_ordered
  FROM jsonb_array_elements(v_jobs) elem
  LEFT JOIN (VALUES
    (1, 'new_lead'), (2, 'contacted'), (3, 'appointment_set'), (4, 'estimate_sent'),
    (5, 'approved'), (6, 'lost'), (7, 'sent_to_production'), (8, 'scheduled'),
    (9, 'in_progress'), (10, 'complete'), (11, 'paid')
  ) AS s(ord, key) ON s.key = elem->>'stage';

  RETURN jsonb_build_object(
    'ok', true,
    'stale_days', public.gc_pipeline_stale_days(),
    'month_label', to_char(timezone('America/Chicago', now()), 'FMMonth YYYY'),
    'header', jsonb_build_object(
      'open_count', v_open_count,
      'open_amount', v_open_amount,
      'won_count', v_won_count,
      'won_amount', v_won_amount,
      'lost_count', v_lost_count,
      'win_rate', CASE WHEN (v_won_count + v_lost_count) = 0 THEN NULL
                       ELSE round(v_won_count::numeric / (v_won_count + v_lost_count), 4) END
    ),
    'stages', v_stages,
    'jobs', v_ordered
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_pipeline()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
  v_jobs jsonb;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  v_jobs := public.gc_pipeline_impl();
  IF public.gc_my_role() = 'salesman' THEN
    SELECT coalesce(jsonb_agg(elem), '[]'::jsonb)
      INTO v_jobs
    FROM jsonb_array_elements(v_jobs) elem
    WHERE (nullif(elem->>'created_by', '') IS NOT NULL AND (elem->>'created_by')::uuid = auth.uid())
       OR (nullif(elem->>'assigned_to', '') IS NOT NULL AND (elem->>'assigned_to')::uuid = auth.uid());
  ELSIF NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  RETURN public.gc_pipeline_pack(v_jobs) || jsonb_build_object('role', public.gc_my_role());
END
$fn$;

COMMENT ON FUNCTION public.gc_pipeline() IS
  'Pipeline stages, header totals, and jobs for the caller. A salesman receives only jobs they created or are assigned to. Totals are computed from that set.';

-- ----- stage writes ---------------------------------------------------------

CREATE OR REPLACE FUNCTION public.gc_job_set_stage_impl(
  p_id uuid, p_stage text, p_lost_reason text, p_next_follow_up date, p_set_follow_up boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_gc uuid := public.gc_company_id();
  v_status text;
  v_reason text := nullif(lower(btrim(coalesce(p_lost_reason, ''))), '');
  v_id uuid;
  v_sales boolean := public.gc_my_role() = 'salesman';
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF v_gc IS NULL OR public.gc_my_role() IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  IF v_sales AND NOT public.gc_salesman_sees_job(p_id) THEN
    RETURN jsonb_build_object('error', 'job_not_found');
  END IF;
  IF NOT v_sales AND NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  SELECT j.status INTO v_status
  FROM public.gc_jobs j
  WHERE j.id = p_id AND j.gc_company_id = v_gc
  FOR UPDATE;
  IF v_status IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  IF p_stage IS NOT NULL AND btrim(p_stage) <> '' THEN
    IF p_stage NOT IN (
      'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved', 'lost',
      'scheduled', 'in_progress', 'complete', 'paid'
    ) THEN
      RETURN jsonb_build_object('error', 'stage_invalid');
    END IF;
    IF p_stage IN ('scheduled', 'in_progress', 'complete', 'paid') AND v_sales THEN
      RETURN jsonb_build_object('error', 'production_manager_only');
    END IF;
    IF v_sales AND v_status IN ('sent_to_production', 'scheduled', 'in_progress', 'complete', 'paid') THEN
      RETURN jsonb_build_object('error', 'production_manager_only');
    END IF;
    IF p_stage = 'lost' AND (v_reason IS NULL OR v_reason NOT IN ('price', 'other_contractor', 'no_response', 'not_ready', 'other')) THEN
      RETURN jsonb_build_object('error', 'lost_reason_required');
    END IF;
  ELSIF NOT coalesce(p_set_follow_up, false) THEN
    RETURN jsonb_build_object('error', 'stage_invalid');
  END IF;

  UPDATE public.gc_jobs SET
    status = CASE WHEN p_stage IS NULL OR btrim(p_stage) = '' THEN status ELSE p_stage END,
    lost_reason = CASE
      WHEN p_stage = 'lost' THEN v_reason
      WHEN p_stage IS NULL OR btrim(p_stage) = '' THEN lost_reason
      ELSE NULL
    END,
    next_follow_up = CASE WHEN coalesce(p_set_follow_up, false) THEN p_next_follow_up ELSE next_follow_up END,
    updated_at = now()
  WHERE id = p_id AND gc_company_id = v_gc
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  RETURN jsonb_build_object('ok', true, 'id', v_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_job_set_stage(
  p_id uuid, p_stage text, p_lost_reason text, p_next_follow_up date, p_set_follow_up boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF public.gc_my_role() = 'salesman' THEN
    IF NOT public.gc_salesman_sees_job(p_id) THEN
      RETURN jsonb_build_object('error', 'job_not_found');
    END IF;
  ELSIF NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  RETURN public.gc_job_set_stage_impl(p_id, nullif(btrim(coalesce(p_stage, '')), ''), p_lost_reason, p_next_follow_up, p_set_follow_up);
END
$fn$;

COMMENT ON FUNCTION public.gc_job_set_stage(uuid, text, text, date, boolean) IS
  'Sets a pipeline stage and optional next follow-up. Won writes status approved. Does not send to production; call gc_job_send_to_production for that. Salesmen may change sales stages on their own jobs only. Production stages are owner or manager.';

-- ----- appointment types and appointments -----------------------------------

CREATE TABLE IF NOT EXISTS public.gc_sales_appt_types (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gc_company_id uuid NOT NULL REFERENCES public.gc_companies(id) ON DELETE CASCADE,
  name text NOT NULL,
  color text NOT NULL,
  sort_order integer NOT NULL,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT gc_sales_appt_types_color_check CHECK (color ~ '^#[0-9A-Fa-f]{6}$')
);

CREATE UNIQUE INDEX IF NOT EXISTS gc_sales_appt_types_company_name_idx
  ON public.gc_sales_appt_types (gc_company_id, lower(name));
CREATE INDEX IF NOT EXISTS gc_sales_appt_types_company_sort_idx
  ON public.gc_sales_appt_types (gc_company_id, sort_order, id);

CREATE TABLE IF NOT EXISTS public.gc_sales_appointments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gc_company_id uuid NOT NULL REFERENCES public.gc_companies(id) ON DELETE CASCADE,
  customer_id uuid REFERENCES public.gc_customers(id) ON DELETE SET NULL,
  job_id uuid REFERENCES public.gc_jobs(id) ON DELETE SET NULL,
  rep_id uuid NOT NULL REFERENCES public.gc_profiles(id) ON DELETE RESTRICT,
  type_id uuid NOT NULL REFERENCES public.gc_sales_appt_types(id) ON DELETE RESTRICT,
  title text NOT NULL,
  starts_at timestamptz,
  notes text,
  status text NOT NULL DEFAULT 'open',
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT gc_sales_appointments_status_check CHECK (status = ANY (ARRAY['open'::text, 'done'::text, 'cancelled'::text]))
);

CREATE INDEX IF NOT EXISTS gc_sales_appointments_company_start_idx
  ON public.gc_sales_appointments (gc_company_id, starts_at);
CREATE INDEX IF NOT EXISTS gc_sales_appointments_backlog_idx
  ON public.gc_sales_appointments (gc_company_id, rep_id)
  WHERE starts_at IS NULL;
CREATE INDEX IF NOT EXISTS gc_sales_appointments_rep_idx
  ON public.gc_sales_appointments (rep_id);
CREATE INDEX IF NOT EXISTS gc_sales_appointments_job_idx
  ON public.gc_sales_appointments (job_id);
CREATE INDEX IF NOT EXISTS gc_sales_appointments_customer_idx
  ON public.gc_sales_appointments (customer_id);
CREATE INDEX IF NOT EXISTS gc_sales_appointments_type_idx
  ON public.gc_sales_appointments (type_id);

ALTER TABLE public.gc_sales_appt_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gc_sales_appointments ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.gc_sales_seed_types(p_company uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
BEGIN
  IF p_company IS NULL THEN RETURN; END IF;
  INSERT INTO public.gc_sales_appt_types (gc_company_id, name, color, sort_order, active)
  SELECT p_company, v.name, v.color, v.sort_order, true
  FROM (VALUES
    ('Sales Appt'::text, '#16233b'::text, 10),
    ('Inspection', '#24508f', 20),
    ('Follow-Up', '#f2a93b', 30),
    ('Design Appt', '#5d6975', 40)
  ) AS v(name, color, sort_order)
  WHERE NOT EXISTS (
    SELECT 1 FROM public.gc_sales_appt_types t
    WHERE t.gc_company_id = p_company AND lower(t.name) = lower(v.name)
  );
END
$fn$;

DO $seed$
DECLARE
  r record;
BEGIN
  FOR r IN SELECT id FROM public.gc_companies LOOP
    PERFORM public.gc_sales_seed_types(r.id);
  END LOOP;
END
$seed$;

CREATE OR REPLACE FUNCTION public.gc_sales_board_impl(p_from timestamptz, p_to timestamptz)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_gc uuid := public.gc_company_id();
  v_types jsonb;
  v_reps jsonb;
  v_rows jsonb;
BEGIN
  PERFORM public.gc_sales_seed_types(v_gc);
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', t.id, 'name', t.name, 'color', t.color,
           'sort_order', t.sort_order, 'active', t.active
         ) ORDER BY t.sort_order, lower(t.name)), '[]'::jsonb)
    INTO v_types
  FROM public.gc_sales_appt_types t
  WHERE t.gc_company_id = v_gc;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'name', coalesce(nullif(btrim(p.display_name), ''), 'Rep')
         ) ORDER BY lower(p.display_name), p.id), '[]'::jsonb)
    INTO v_reps
  FROM public.gc_profiles p
  WHERE p.gc_company_id = v_gc;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', a.id,
           'title', a.title,
           'type_id', a.type_id,
           'type_name', t.name,
           'type_color', t.color,
           'type_active', t.active,
           'starts_at', a.starts_at,
           'notes', a.notes,
           'status', a.status,
           'rep_id', a.rep_id,
           'rep_name', coalesce(nullif(btrim(pr.display_name), ''), 'Rep'),
           'customer_id', a.customer_id,
           'customer_name', cu.name,
           'customer_phone', cu.phone,
           'customer_address', cu.address,
           'job_id', a.job_id,
           'job_title', j.title
         ) ORDER BY a.starts_at NULLS FIRST, lower(a.title)), '[]'::jsonb)
    INTO v_rows
  FROM public.gc_sales_appointments a
  JOIN public.gc_sales_appt_types t ON t.id = a.type_id
  LEFT JOIN public.gc_profiles pr ON pr.id = a.rep_id
  LEFT JOIN public.gc_customers cu ON cu.id = a.customer_id
  LEFT JOIN public.gc_jobs j ON j.id = a.job_id
  WHERE a.gc_company_id = v_gc
    AND a.status IS DISTINCT FROM 'cancelled'
    AND (
      a.starts_at IS NULL
      OR (p_from IS NULL OR p_to IS NULL)
      OR (a.starts_at >= p_from AND a.starts_at < p_to)
    );

  RETURN jsonb_build_object('ok', true, 'types', v_types, 'reps', v_reps, 'appointments', v_rows);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_sales_board(p_from timestamptz, p_to timestamptz)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
  v_board jsonb;
  v_rows jsonb;
  v_reps jsonb;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF public.gc_my_role() IS DISTINCT FROM 'salesman' AND NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  v_board := public.gc_sales_board_impl(p_from, p_to);
  IF public.gc_my_role() = 'salesman' THEN
    SELECT coalesce(jsonb_agg(elem), '[]'::jsonb)
      INTO v_rows
    FROM jsonb_array_elements(coalesce(v_board->'appointments', '[]'::jsonb)) elem
    WHERE (elem->>'rep_id')::uuid = auth.uid();
    SELECT coalesce(jsonb_agg(elem), '[]'::jsonb)
      INTO v_reps
    FROM jsonb_array_elements(coalesce(v_board->'reps', '[]'::jsonb)) elem
    WHERE (elem->>'id')::uuid = auth.uid();
    v_board := v_board || jsonb_build_object('appointments', coalesce(v_rows, '[]'::jsonb), 'reps', coalesce(v_reps, '[]'::jsonb));
  END IF;
  RETURN v_board || jsonb_build_object('role', public.gc_my_role(), 'me', auth.uid());
END
$fn$;

COMMENT ON FUNCTION public.gc_sales_board(timestamptz, timestamptz) IS
  'Sales appointments in the window plus every unscheduled backlog row, with the company type list. A salesman receives only appointments whose rep is themselves, including the customer name, phone, and address and the job title for those rows. Job price and description are not included.';

CREATE OR REPLACE FUNCTION public.gc_sales_appointment_save_impl(
  p_id uuid, p_title text, p_type_id uuid, p_rep_id uuid, p_customer_id uuid, p_job_id uuid,
  p_starts_at timestamptz, p_notes text, p_status text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_gc uuid := public.gc_company_id();
  v_sales boolean := public.gc_my_role() = 'salesman';
  v_title text := nullif(left(btrim(coalesce(p_title, '')), 200), '');
  v_notes text := nullif(left(btrim(coalesce(p_notes, '')), 4000), '');
  v_status text := coalesce(nullif(btrim(coalesce(p_status, '')), ''), 'open');
  v_rep uuid;
  v_old_rep uuid;
  v_old_type uuid;
  v_old_customer uuid;
  v_old_job uuid;
  v_type_active boolean;
  v_job_status text;
  v_job_start date;
  v_id uuid;
  v_suggest boolean := false;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF v_gc IS NULL OR public.gc_my_role() IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  IF NOT v_sales AND NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  IF v_sales AND p_rep_id IS NOT NULL AND p_rep_id <> auth.uid() THEN
    RETURN jsonb_build_object('error', 'rep_not_allowed');
  END IF;
  v_rep := CASE WHEN v_sales THEN auth.uid() ELSE coalesce(p_rep_id, auth.uid()) END;
  IF v_rep IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.gc_profiles p WHERE p.id = v_rep AND p.gc_company_id = v_gc
  ) THEN
    RETURN jsonb_build_object('error', 'rep_not_allowed');
  END IF;
  IF v_title IS NULL THEN RETURN jsonb_build_object('error', 'title_required'); END IF;
  IF v_status NOT IN ('open', 'done', 'cancelled') THEN
    RETURN jsonb_build_object('error', 'status_invalid');
  END IF;
  IF p_id IS NOT NULL THEN
    SELECT a.rep_id, a.type_id, a.customer_id, a.job_id
      INTO v_old_rep, v_old_type, v_old_customer, v_old_job
    FROM public.gc_sales_appointments a
    WHERE a.id = p_id AND a.gc_company_id = v_gc
    FOR UPDATE;
    IF v_old_rep IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
    IF v_sales AND v_old_rep <> auth.uid() THEN
      RETURN jsonb_build_object('error', 'not_found');
    END IF;
  END IF;
  IF p_customer_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.gc_customers c WHERE c.id = p_customer_id AND c.gc_company_id = v_gc
  ) THEN
    RETURN jsonb_build_object('error', 'customer_not_found');
  END IF;
  IF p_job_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.gc_jobs j WHERE j.id = p_job_id AND j.gc_company_id = v_gc
  ) THEN
    RETURN jsonb_build_object('error', 'job_not_found');
  END IF;
  -- A salesman may keep the customer and job already on their own appointment,
  -- even when another rep owns them. Pointing the appointment somewhere new
  -- still requires that they created or are assigned to that row.
  IF v_sales AND p_customer_id IS DISTINCT FROM v_old_customer THEN
    IF p_customer_id IS NOT NULL AND NOT public.gc_salesman_sees_customer(p_customer_id) THEN
      RETURN jsonb_build_object('error', 'customer_not_found');
    END IF;
    IF p_customer_id IS NULL AND v_old_customer IS NOT NULL
       AND NOT public.gc_salesman_sees_customer(v_old_customer) THEN
      p_customer_id := v_old_customer;
    END IF;
  END IF;
  IF v_sales AND p_job_id IS DISTINCT FROM v_old_job THEN
    IF p_job_id IS NOT NULL AND NOT public.gc_salesman_sees_job(p_job_id) THEN
      RETURN jsonb_build_object('error', 'job_not_found');
    END IF;
    IF p_job_id IS NULL AND v_old_job IS NOT NULL
       AND NOT public.gc_salesman_sees_job(v_old_job) THEN
      p_job_id := v_old_job;
    END IF;
  END IF;
  SELECT t.active INTO v_type_active
  FROM public.gc_sales_appt_types t
  WHERE t.id = p_type_id AND t.gc_company_id = v_gc;
  IF v_type_active IS NULL THEN RETURN jsonb_build_object('error', 'type_inactive'); END IF;

  IF p_id IS NULL THEN
    IF NOT v_type_active THEN RETURN jsonb_build_object('error', 'type_inactive'); END IF;
    INSERT INTO public.gc_sales_appointments (
      gc_company_id, customer_id, job_id, rep_id, type_id, title, starts_at, notes, status, created_by
    ) VALUES (
      v_gc, p_customer_id, p_job_id, v_rep, p_type_id, v_title, p_starts_at, v_notes, v_status, auth.uid()
    ) RETURNING id INTO v_id;
  ELSE
    IF NOT v_type_active AND v_old_type IS DISTINCT FROM p_type_id THEN
      RETURN jsonb_build_object('error', 'type_inactive');
    END IF;
    IF NOT v_type_active AND v_old_type = p_type_id THEN
      NULL; -- keeping a deactivated type on an existing appointment is allowed
    ELSIF NOT v_type_active THEN
      RETURN jsonb_build_object('error', 'type_inactive');
    END IF;
    UPDATE public.gc_sales_appointments SET
      customer_id = p_customer_id,
      job_id = p_job_id,
      rep_id = v_rep,
      type_id = p_type_id,
      title = v_title,
      starts_at = p_starts_at,
      notes = v_notes,
      status = v_status,
      updated_at = now()
    WHERE id = p_id AND gc_company_id = v_gc
    RETURNING id INTO v_id;
  END IF;

  IF p_starts_at IS NOT NULL AND p_job_id IS NOT NULL AND v_status IS DISTINCT FROM 'cancelled' THEN
    SELECT j.status, j.start_date INTO v_job_status, v_job_start
    FROM public.gc_jobs j
    WHERE j.id = p_job_id AND j.gc_company_id = v_gc;
    IF public.gc_pipeline_stage(v_job_status, v_job_start) IN ('new_lead', 'contacted')
       AND (NOT v_sales OR public.gc_salesman_sees_job(p_job_id)) THEN
      v_suggest := true;
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_id,
    'rep_id', v_rep,
    'suggest_stage', CASE WHEN v_suggest THEN 'appointment_set' ELSE NULL END,
    'suggest_job_id', CASE WHEN v_suggest THEN p_job_id ELSE NULL END
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_sales_appointment_save(
  p_id uuid, p_title text, p_type_id uuid, p_rep_id uuid, p_customer_id uuid, p_job_id uuid,
  p_starts_at timestamptz, p_notes text, p_status text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
  v_rep uuid := p_rep_id;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF public.gc_my_role() = 'salesman' THEN
    IF p_rep_id IS NOT NULL AND p_rep_id <> auth.uid() THEN
      RETURN jsonb_build_object('error', 'rep_not_allowed');
    END IF;
    v_rep := auth.uid();
  ELSIF NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  RETURN public.gc_sales_appointment_save_impl(
    p_id, p_title, p_type_id, v_rep, p_customer_id, p_job_id, p_starts_at, p_notes, p_status);
END
$fn$;

COMMENT ON FUNCTION public.gc_sales_appointment_save(uuid, text, uuid, uuid, uuid, uuid, timestamptz, text, text) IS
  'Creates or updates a sales appointment. A salesman is forced onto their own calendar and another rep is rejected. On an appointment they already attend, they may reschedule, change status, and edit notes even when another rep owns the linked job. They cannot attach a customer or job they do not own. Owners and managers may assign any rep in the company.';

CREATE OR REPLACE FUNCTION public.gc_sales_type_save_impl(
  p_id uuid, p_name text, p_color text, p_active boolean, p_direction text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
  v_gc uuid := public.gc_company_id();
  v_name text := nullif(left(btrim(coalesce(p_name, '')), 40), '');
  v_color text := nullif(btrim(coalesce(p_color, '')), '');
  v_id uuid;
  v_sort integer;
  v_neighbor uuid;
  v_neighbor_sort integer;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF public.gc_my_role() IS DISTINCT FROM 'owner' THEN
    RETURN jsonb_build_object('error', 'owner_only');
  END IF;
  PERFORM public.gc_sales_seed_types(v_gc);
  IF p_direction IN ('up', 'down') THEN
    IF p_id IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
    SELECT t.sort_order INTO v_sort
    FROM public.gc_sales_appt_types t
    WHERE t.id = p_id AND t.gc_company_id = v_gc
    FOR UPDATE;
    IF v_sort IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
    SELECT t.id, t.sort_order INTO v_neighbor, v_neighbor_sort
    FROM public.gc_sales_appt_types t
    WHERE t.gc_company_id = v_gc
      AND (CASE WHEN p_direction = 'up' THEN (t.sort_order, t.id) < (v_sort, p_id)
                ELSE (t.sort_order, t.id) > (v_sort, p_id) END)
    ORDER BY CASE WHEN p_direction = 'up' THEN t.sort_order END DESC,
             CASE WHEN p_direction = 'up' THEN t.id END DESC,
             CASE WHEN p_direction = 'down' THEN t.sort_order END ASC,
             CASE WHEN p_direction = 'down' THEN t.id END ASC
    LIMIT 1;
    IF v_neighbor IS NULL THEN RETURN jsonb_build_object('ok', true, 'id', p_id); END IF;
    UPDATE public.gc_sales_appt_types SET sort_order = v_neighbor_sort WHERE id = p_id;
    UPDATE public.gc_sales_appt_types SET sort_order = v_sort WHERE id = v_neighbor;
    RETURN jsonb_build_object('ok', true, 'id', p_id);
  END IF;
  IF v_name IS NULL THEN RETURN jsonb_build_object('error', 'type_name_required'); END IF;
  IF v_color IS NULL OR v_color !~ '^#[0-9A-Fa-f]{6}$' THEN
    RETURN jsonb_build_object('error', 'type_color_invalid');
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.gc_sales_appt_types t
    WHERE t.gc_company_id = v_gc AND lower(t.name) = lower(v_name) AND t.id IS DISTINCT FROM p_id
  ) THEN
    RETURN jsonb_build_object('error', 'type_name_taken');
  END IF;
  IF p_id IS NULL THEN
    SELECT coalesce(max(sort_order), 0) + 10 INTO v_sort
    FROM public.gc_sales_appt_types WHERE gc_company_id = v_gc;
    INSERT INTO public.gc_sales_appt_types (gc_company_id, name, color, sort_order, active)
    VALUES (v_gc, v_name, v_color, v_sort, coalesce(p_active, true))
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.gc_sales_appt_types SET
      name = v_name,
      color = v_color,
      active = coalesce(p_active, active)
    WHERE id = p_id AND gc_company_id = v_gc
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  END IF;
  RETURN jsonb_build_object('ok', true, 'id', v_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_sales_type_save(
  p_id uuid, p_name text, p_color text, p_active boolean, p_direction text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF public.gc_my_role() IS DISTINCT FROM 'owner' THEN
    RETURN jsonb_build_object('error', 'owner_only');
  END IF;
  RETURN public.gc_sales_type_save_impl(p_id, p_name, p_color, p_active, p_direction);
END
$fn$;

COMMENT ON FUNCTION public.gc_sales_type_save(uuid, text, text, boolean, text) IS
  'Owner only. Add, rename, recolor, reorder, or deactivate a sales appointment type. Deactivate does not delete the row, so existing appointments keep the name.';

-- ----- grants ----------------------------------------------------------------
-- Impls and helpers are revoked from the API. Wrappers are the entry points.

DO $grant$
DECLARE
  sig text;
  hidden text[] := ARRAY[
    'gc_jobs_stage_touch()',
    'gc_pipeline_stale_days()',
    'gc_pipeline_month_start()',
    'gc_pipeline_stage(text, date)',
    'gc_pipeline_impl()',
    'gc_pipeline_pack(jsonb)',
    'gc_job_set_stage_impl(uuid, text, text, date, boolean)',
    'gc_sales_seed_types(uuid)',
    'gc_sales_board_impl(timestamptz, timestamptz)',
    'gc_sales_appointment_save_impl(uuid, text, uuid, uuid, uuid, uuid, timestamptz, text, text)',
    'gc_sales_type_save_impl(uuid, text, text, boolean, text)'
  ];
  api text[] := ARRAY[
    'gc_pipeline()',
    'gc_job_set_stage(uuid, text, text, date, boolean)',
    'gc_sales_board(timestamptz, timestamptz)',
    'gc_sales_appointment_save(uuid, text, uuid, uuid, uuid, uuid, timestamptz, text, text)',
    'gc_sales_type_save(uuid, text, text, boolean, text)',
    'gc_job_set(uuid, text, jsonb, jsonb)'
  ];
BEGIN
  FOREACH sig IN ARRAY hidden LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || sig || ' FROM PUBLIC, anon, authenticated, service_role';
  END LOOP;
  FOREACH sig IN ARRAY api LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || sig || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || sig || ' TO authenticated, service_role';
  END LOOP;
  EXECUTE 'REVOKE ALL ON TABLE public.gc_sales_appt_types FROM PUBLIC, anon, authenticated';
  EXECUTE 'REVOKE ALL ON TABLE public.gc_sales_appointments FROM PUBLIC, anon, authenticated';
END
$grant$;

COMMIT;
