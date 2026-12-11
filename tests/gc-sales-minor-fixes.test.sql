-- LOCAL TEST ONLY. Do not paste this into Supabase.
-- Run after sql/gc-sales-minor-fixes.sql.

CREATE OR REPLACE FUNCTION public._assert(p_ok boolean, p_msg text)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF NOT p_ok THEN RAISE EXCEPTION 'ASSERT FAILED: %', p_msg; END IF;
END $fn$;

DO $test$
DECLARE
  v_co uuid := '33333333-3333-3333-3333-333333333331';
  v_owner uuid := '33333333-3333-3333-3333-333333333332';
  v_sales uuid := '33333333-3333-3333-3333-333333333333';
  v_cu uuid := '33333333-3333-3333-3333-333333333334';
  v_open uuid := '33333333-3333-3333-3333-333333333335';
  v_past uuid := '33333333-3333-3333-3333-333333333336';
  v_wo uuid := '33333333-3333-3333-3333-333333333337';
  v_est uuid;
  v jsonb;
  v_blank int;
  v_shown int;
  v_rows int;
BEGIN
  INSERT INTO auth.users(id, email) VALUES
    (v_owner, 'minor-owner@example.com'), (v_sales, 'minor-sales@example.com');
  INSERT INTO public.gc_companies(id, name, setup_done, subscription_status, salesman_messages)
  VALUES (v_co, 'Minor Fixes GC', true, 'active', true);
  INSERT INTO public.gc_profiles(id, gc_company_id, role, display_name, email) VALUES
    (v_owner, v_co, 'owner', 'Owner', 'minor-owner@example.com'),
    (v_sales, v_co, 'salesman', 'Sam', 'minor-sales@example.com');
  INSERT INTO public.gc_customers(id, gc_company_id, name, created_by, assigned_to)
  VALUES (v_cu, v_co, 'Minor Customer', v_sales, v_sales);
  INSERT INTO public.gc_jobs(id, gc_company_id, customer_id, title, contract_amount, status, created_by, assigned_to) VALUES
    (v_open, v_co, v_cu, 'Open lead', 40, 'open', v_sales, v_sales),
    (v_past, v_co, v_cu, 'In production', 80, 'in_progress', v_sales, v_sales);
  INSERT INTO public.work_orders(id, gc_company_id, gc_job_id, company_id, title, pay_amount, source)
  VALUES (v_wo, v_co, v_open, '33333333-3333-3333-3333-333333333338', 'Open lead work', 10, 'link');
  INSERT INTO public.gc_test_messages(work_order_id, contractor_id, body, kind) VALUES
    (v_wo, '33333333-3333-3333-3333-333333333338', 'Crew is on site', 'text'),
    (v_wo, '33333333-3333-3333-3333-333333333338', 'Sent an invoice for $350.00', 'event'),
    (v_wo, '33333333-3333-3333-3333-333333333338', 'Marked the invoice paid', 'event');

  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_msg_overview();
  PERFORM public._assert(position('$350' in v::text) = 0, 'preview leaked an invoice amount: ' || v::text);
  PERFORM public._assert(position('Marked the invoice paid' in v::text) = 0, 'preview leaked a pay event: ' || v::text);
  SELECT count(*) INTO v_rows FROM jsonb_array_elements(coalesce(v->'threads', '[]'::jsonb)) e
   WHERE e->>'work_order_id' = v_wo::text;
  SELECT count(*) INTO v_blank FROM jsonb_array_elements(coalesce(v->'threads', '[]'::jsonb)) e
   WHERE e->>'work_order_id' = v_wo::text AND coalesce(e->>'last_text', '') = '';
  SELECT count(*) INTO v_shown FROM jsonb_array_elements(coalesce(v->'threads', '[]'::jsonb)) e
   WHERE e->>'work_order_id' = v_wo::text AND e->>'last_text' = 'Crew is on site';
  PERFORM public._assert(v_rows > 0, 'salesman thread missing: ' || v::text);
  PERFORM public._assert(v_blank = 0, 'hidden pay event left a blank preview: ' || v::text);
  PERFORM public._assert(v_shown = v_rows, 'preview is not the latest visible line: ' || v::text);

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_msg_overview();
  PERFORM public._assert(position('Sent an invoice for $350.00' in v::text) > 0, 'owner lost the invoice preview');

  -- keep_job on a sales-stage job does not move the stage or the price.
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_open, NULL, NULL, NULL, '[{"description":"Keep","qty":1,"unit":"ea","unit_price":25}]'::jsonb);
  v_est := (v->>'id')::uuid;
  v := public.gc_estimate_accept(v_est, false, true);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman keep on an open job: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_open) = 'open', 'salesman keep moved an open job');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_open) = 40, 'salesman keep changed the open price');
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_est) = 'draft', 'salesman keep accepted the estimate');

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_estimate_accept(v_est, false, true);
  PERFORM public._assert(v->>'kept_job' = 'true', 'owner keep on an open job: ' || v::text);
  PERFORM public._assert(v->>'status' = 'open', 'owner keep reported a new stage: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_open) = 'open', 'owner keep moved the open job');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_open) = 40, 'owner keep changed the open price');
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_est) = 'accepted', 'owner keep did not accept');

  v := public.gc_estimate_save(NULL, v_cu, v_past, NULL, NULL, NULL, '[{"description":"Past","qty":1,"unit":"ea","unit_price":9}]'::jsonb);
  v_est := (v->>'id')::uuid;
  v := public.gc_estimate_accept(v_est, true, true);
  PERFORM public._assert(v->>'kept_job' = 'true' AND v->>'status' = 'in_progress', 'owner keep on production: ' || v::text);
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_past) = 80, 'owner keep changed the production price');
END
$test$;
