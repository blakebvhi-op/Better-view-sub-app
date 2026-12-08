-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake pastes this file into the Supabase SQL editor and runs it by hand.
-- Nothing in this file has been executed against production (uirtgwirsaddtolzahjx)
-- or staging, and it does not call Stripe or Resend.
-- =============================================================================
--
-- Small follow-ups after the sales release. Paste after, in order:
--   1. sql/gc-sales-foundation.sql
--   2. sql/gc-estimates.sql
--   3. sql/sales-pipeline-schedule.sql
-- The -qa.sql files are not required. This file is idempotent. Keep BEGIN and
-- COMMIT. If a transaction is already open, delete those two lines and run it
-- again.
--
-- A salesman's message preview uses the latest line they are allowed to see,
-- not a blank when the newest event is an invoice or pay line.
-- p_keep_job, for an owner or manager, accepts the estimate and does not
-- change the job's stage or price, in every stage. A salesman who passes it
-- gets not_allowed.

BEGIN;

SET LOCAL lock_timeout = '8s';
SET LOCAL statement_timeout = '120s';

DO $pre$
BEGIN
  IF to_regprocedure('public.gc_msg_overview()') IS NULL
     OR to_regprocedure('public.gc_message_leaks_pay(jsonb)') IS NULL
     OR to_regprocedure('public.gc_estimate_accept(uuid, boolean, boolean)') IS NULL
     OR to_regprocedure('public.gc_is_manager_or_owner()') IS NULL THEN
    RAISE EXCEPTION 'Run sql/gc-sales-foundation.sql and sql/gc-estimates.sql before sql/gc-sales-minor-fixes.sql.';
  END IF;
END
$pre$;

-- Latest message body a salesman may see on one work-order thread.
-- Hidden invoice and pay rows are skipped. An empty result means every line
-- on the thread was hidden.
CREATE OR REPLACE FUNCTION public.gc_salesman_visible_preview(p_work_order_id uuid)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_body text;
BEGIN
  IF to_regclass('public.messages') IS NOT NULL AND to_regclass('public.msg_threads') IS NOT NULL THEN
    SELECT m.body INTO v_body
    FROM public.messages m
    JOIN public.msg_threads t ON t.id = m.thread_id
    WHERE t.gc_company_id = public.gc_company_id()
      AND t.work_order_id IS NOT DISTINCT FROM p_work_order_id
      AND NOT public.gc_message_leaks_pay(jsonb_build_object(
        'body', m.body, 'kind', m.kind, 'photos', m.photos
      ))
    ORDER BY m.created_at DESC
    LIMIT 1;
    IF v_body IS NOT NULL THEN RETURN v_body; END IF;
    IF FOUND THEN RETURN ''; END IF;
  END IF;
  IF to_regclass('public.gc_test_messages') IS NOT NULL THEN
    SELECT m.body INTO v_body
    FROM public.gc_test_messages m
    WHERE m.work_order_id IS NOT DISTINCT FROM p_work_order_id
      AND NOT public.gc_message_leaks_pay(
        jsonb_build_object('body', m.body, 'kind', coalesce(m.kind, 'text')) || coalesce(m.extra, '{}'::jsonb)
      )
    ORDER BY m.id DESC
    LIMIT 1;
    IF v_body IS NOT NULL THEN RETURN v_body; END IF;
  END IF;
  RETURN '';
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_msg_overview()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb;
  v_threads jsonb;
BEGIN
  v := public.gc_msg_overview_impl();
  IF v ? 'error' THEN RETURN v; END IF;
  IF public.gc_is_manager_or_owner() THEN RETURN v; END IF;
  IF public.gc_my_role() IS DISTINCT FROM 'salesman' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  SELECT coalesce(jsonb_agg(
           elem || jsonb_build_object(
             'last_text', public.gc_salesman_visible_preview((elem->>'work_order_id')::uuid)
           )
           ORDER BY ord
         ), '[]'::jsonb)
    INTO v_threads
  FROM jsonb_array_elements(coalesce(v->'threads', '[]'::jsonb)) WITH ORDINALITY AS t(elem, ord)
  WHERE elem->>'work_order_id' IS NOT NULL
    AND public.gc_salesman_may_message((elem->>'work_order_id')::uuid);
  RETURN jsonb_build_object('ok', true, 'threads', coalesce(v_threads, '[]'::jsonb));
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_accept(p_id uuid, p_replace boolean DEFAULT false, p_keep_job boolean DEFAULT false)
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
  -- Any stage. The flag does not move the job or change its price.
  IF coalesce(p_keep_job, false) THEN
    IF NOT public.gc_is_manager_or_owner() THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
    UPDATE public.gc_estimates
      SET status = 'accepted', accepted_at = now(), updated_at = now()
      WHERE id = e.id;
    RETURN jsonb_build_object('ok', true, 'id', e.id, 'job_id', e.job_id, 'status', v_job_status, 'kept_job', true, 'contract_amount', v_contract);
  END IF;
  v_sales := v_job_status IS NULL OR btrim(v_job_status) = ''
    OR v_job_status IN ('open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved');
  IF NOT v_sales THEN RETURN jsonb_build_object('error', 'job_past_sales'); END IF;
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
  'Accepts an estimate. From a sales stage, sets the job contract price and status to approved unless p_keep_job is true. p_keep_job, for an owner or manager, accepts the estimate and leaves the job stage and price untouched in every stage. A salesman who passes p_keep_job gets not_allowed. Returns job_past_sales when a past-sales job would otherwise be moved.';

REVOKE ALL ON FUNCTION public.gc_salesman_visible_preview(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_msg_overview() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.gc_estimate_accept(uuid, boolean, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.gc_msg_overview() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gc_estimate_accept(uuid, boolean, boolean) TO authenticated, service_role;

COMMIT;
