-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake pastes this file into the Supabase SQL editor and runs it by hand.
-- Nothing in this file has been executed against the production project
-- uirtgwirsaddtolzahjx, and it does not call Stripe or Resend.
-- =============================================================================
--
-- Follow-up for a database that already has sql/gc-estimates.sql.
-- Paste this after that file (and after sql/gc-sales-foundation.sql). It is
-- idempotent. A fresh database that runs the updated gc-estimates.sql does
-- not need this file.
--
-- Mark sent moves an earlier sales stage to estimate_sent. If
-- gc_job_set_stage(uuid, text, text, date, boolean) exists, it is called and
-- the pipeline trigger sets stage_changed_at. Otherwise the status is updated
-- directly, and stage_changed_at is set only when that column exists.
-- Accept moves a job to approved only from a sales stage. p_keep_job lets an
-- owner or manager record the estimate as accepted without changing the job.

BEGIN;

SET LOCAL lock_timeout = '8s';
SET LOCAL statement_timeout = '120s';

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


COMMENT ON FUNCTION public.gc_estimate_accept(uuid, boolean, boolean) IS
  'Accepts an estimate. From a sales stage, sets gc_jobs.contract_amount to the total and status to approved. Returns contract_already_set when a different price is already set and p_replace is not true. Returns job_past_sales for production, lost, or cancelled jobs. p_keep_job lets an owner or manager accept without changing the job.';

REVOKE ALL ON FUNCTION public.gc_estimate_set_status(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.gc_estimate_accept(uuid, boolean, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.gc_estimate_set_status(uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gc_estimate_accept(uuid, boolean, boolean) TO authenticated, service_role;

COMMIT;
