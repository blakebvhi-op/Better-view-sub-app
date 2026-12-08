-- LOCAL TEST ONLY. Do not paste this into Supabase.
-- Proves estimate totals, role limits, and that no function returns subcontractor pay.

CREATE OR REPLACE FUNCTION public._assert(p_ok boolean, p_msg text)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF NOT p_ok THEN RAISE EXCEPTION 'ASSERT FAILED: %', p_msg; END IF;
END $fn$;

DO $test$
DECLARE
  v_co uuid := '22222222-2222-2222-2222-222222222222';
  v_owner uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbb001';
  v_a uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbb002';
  v_b uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbb003';
  v_cu_a uuid := 'cccccccc-cccc-cccc-cccc-ccccccccc001';
  v_cu_b uuid := 'cccccccc-cccc-cccc-cccc-ccccccccc002';
  v_job_a uuid := 'dddddddd-dddd-dddd-dddd-ddddddddd001';
  v_job_b uuid := 'dddddddd-dddd-dddd-dddd-ddddddddd002';
  v jsonb;
  v_text text;
  v_id uuid;
  v_b_id uuid;
  v_total numeric;
BEGIN
  INSERT INTO auth.users(id, email) VALUES
    (v_owner, 'est-owner@example.com'), (v_a, 'est-a@example.com'), (v_b, 'est-b@example.com');
  INSERT INTO public.gc_companies(id, name, logo_path, setup_done, subscription_status)
  VALUES (v_co, 'Estimate GC', 'gc/logo.png', true, 'active');
  INSERT INTO public.gc_profiles(id, gc_company_id, role, display_name, email) VALUES
    (v_owner, v_co, 'owner', 'Owner', 'est-owner@example.com'),
    (v_a, v_co, 'salesman', 'Avery', 'est-a@example.com'),
    (v_b, v_co, 'salesman', 'Blair', 'est-b@example.com');
  INSERT INTO public.gc_customers(id, gc_company_id, name, created_by, assigned_to) VALUES
    (v_cu_a, v_co, 'Avery Customer', v_a, v_a),
    (v_cu_b, v_co, 'Blair Customer', v_b, v_b);
  INSERT INTO public.gc_jobs(id, gc_company_id, customer_id, title, contract_amount, status, created_by, assigned_to) VALUES
    (v_job_a, v_co, v_cu_a, 'Avery roof', 100, 'open', v_a, v_a),
    (v_job_b, v_co, v_cu_b, 'Blair siding', NULL, 'open', v_b, v_b);

  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_estimate_save(NULL, v_cu_a, v_job_a, 'Net 15', 8.875, 1,
    '[{"description":"Shingles","qty":2,"unit":"sq","unit_price":10.50,"pay_amount":9999}]'::jsonb);
  v_text := v::text;
  PERFORM public._assert(v->>'number' = 'EST-0001', 'first number: ' || v_text);
  PERFORM public._assert((v->>'subtotal')::numeric = 21.00, 'subtotal ' || v_text);
  PERFORM public._assert((v->>'discount_amount')::numeric = 1.00, 'discount ' || v_text);
  PERFORM public._assert((v->>'tax_amount')::numeric = 1.78, 'tax ' || v_text);
  PERFORM public._assert((v->>'total')::numeric = 21.78, 'total ' || v_text);
  PERFORM public._assert(position('pay_amount' in v_text) = 0, 'save echoed pay_amount: ' || v_text);
  PERFORM public._assert(position('9999' in v_text) = 0, 'save echoed sneaked pay');
  v_id := (v->>'id')::uuid;

  v := public.gc_estimate_get(v_id);
  v_text := v::text;
  PERFORM public._assert(position('pay_amount' in v_text) = 0, 'get contained pay_amount: ' || v_text);
  PERFORM public._assert(position('9999' in v_text) = 0, 'get contained sneaked pay');
  PERFORM public._assert(v->'estimate'->>'logo_path' = 'gc/logo.png', 'logo for the printable header');
  PERFORM public._assert(v->'estimate'->>'company_name' = 'Estimate GC', 'company name');
  PERFORM public._assert((v->'estimate'->'lines'->0->>'line_total')::numeric = 21.00, 'line total');
  PERFORM public._assert(position('Shingles' in v_text) > 0, 'line description');

  v := public.gc_estimate_save(NULL, v_cu_b, v_job_b, NULL, NULL, NULL, '[{"description":"Sneak","qty":1,"unit":"ea","unit_price":5}]'::jsonb);
  PERFORM public._assert(v->>'error' = 'customer_not_found' OR v->>'error' = 'job_not_found', 'salesman saved on Blair: ' || v::text);

  PERFORM set_config('request.jwt.claim.sub', v_b::text, true);
  v := public.gc_estimate_save(NULL, v_cu_b, v_job_b, NULL, NULL, NULL, '[{"description":"Panels","qty":1.5,"unit":"sq","unit_price":10}]'::jsonb);
  PERFORM public._assert(v->>'number' = 'EST-0002', 'second number ' || v::text);
  PERFORM public._assert((v->>'total')::numeric = 15.00, '1.5 x 10 = 15, got ' || v::text);
  v_b_id := (v->>'id')::uuid;
  v := public.gc_estimate_get(v_id);
  PERFORM public._assert(v->>'error' = 'not_found', 'Blair read Avery estimate: ' || v::text);
  v := public.gc_estimate_delete(v_b_id);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman deleted: ' || v::text);
  PERFORM public._assert((SELECT count(*) FROM public.gc_estimates) = 2, 'a row was deleted');

  v := public.gc_estimate_list();
  v_text := v::text;
  PERFORM public._assert(position('EST-0002' in v_text) > 0, 'Blair missing own estimate');
  PERFORM public._assert(position('EST-0001' in v_text) = 0, 'Blair saw Avery estimate');
  PERFORM public._assert(position('pay_amount' in v_text) = 0, 'list contained pay_amount');
  PERFORM public._assert(position('Avery Customer' in v_text) = 0, 'list contained the other customer');

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_estimate_list();
  PERFORM public._assert(position('EST-0001' in v::text) > 0 AND position('EST-0002' in v::text) > 0, 'owner list: ' || v::text);

  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_estimate_set_status(v_id, 'sent');
  PERFORM public._assert(v->>'status' = 'sent', 'mark sent: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'open', 'mark sent changed the job before estimate_sent is allowed');
  v := public.gc_estimate_accept(v_id, false);
  PERFORM public._assert(v->>'error' = 'contract_already_set', 'should ask before replacing 100: ' || v::text);
  PERFORM public._assert((v->>'contract_amount')::numeric = 100, 'existing price missing');
  PERFORM public._assert((v->>'total')::numeric = 21.78, 'new total missing');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_job_a) = 100, 'price changed without confirm');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'open', 'job approved without confirm');
  v := public.gc_estimate_accept(v_id, true);
  PERFORM public._assert(v->>'status' = 'approved', 'accept replace: ' || v::text);
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_job_a) = 21.78, 'contract not replaced');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'approved', 'job not approved');
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_id) = 'accepted', 'estimate not accepted');
  v := public.gc_estimate_accept(v_id, true);
  PERFORM public._assert(v->>'error' = 'estimate_locked', 'second accept: ' || v::text);
  v := public.gc_estimate_delete(v_id);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman deleted accepted');

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_estimate_delete(v_id);
  PERFORM public._assert(v->>'error' = 'estimate_locked', 'owner deleted an accepted estimate: ' || v::text);
  v := public.gc_estimate_delete(v_b_id);
  PERFORM public._assert(v->>'ok' = 'true', 'owner delete draft: ' || v::text);
  PERFORM public._assert((SELECT count(*) FROM public.gc_estimates WHERE id = v_b_id) = 0, 'draft remains');

  PERFORM set_config('request.jwt.claim.sub', v_b::text, true);
  v := public.gc_estimate_save(NULL, v_cu_b, v_job_b, NULL, 10, NULL, '[{"description":"Taxed","qty":1,"unit":"ea","unit_price":100}]'::jsonb);
  PERFORM public._assert((v->>'tax_amount')::numeric = 10 AND (v->>'total')::numeric = 110, '10 percent of 100: ' || v::text);
  v := public.gc_estimate_save(NULL, v_cu_b, v_job_b, NULL, NULL, 50, '[{"description":"Too much off","qty":1,"unit":"ea","unit_price":10}]'::jsonb);
  PERFORM public._assert(v->>'error' = 'discount_invalid', 'discount over subtotal: ' || v::text);

  BEGIN
    EXECUTE 'SET LOCAL ROLE authenticated';
    BEGIN
      PERFORM public.gc_estimate_calc('[]'::jsonb, NULL, NULL);
      RAISE EXCEPTION 'ASSERT FAILED: authenticated called gc_estimate_calc';
    EXCEPTION WHEN insufficient_privilege THEN
      NULL;
    END;
    BEGIN
      PERFORM 1 FROM public.gc_estimates;
      RAISE EXCEPTION 'ASSERT FAILED: direct estimate read';
    EXCEPTION WHEN insufficient_privilege THEN
      NULL;
    END;
    v := public.gc_estimate_list();
    PERFORM public._assert(position('pay_amount' in coalesce(v::text, '')) = 0, 'role list leaked pay');
    EXECUTE 'RESET ROLE';
  END;

  -- A job past the sales stages is not pulled back to Won.
  UPDATE public.gc_jobs SET status = 'in_progress', contract_amount = 100 WHERE id = v_job_a;
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_estimate_save(NULL, v_cu_a, v_job_a, NULL, NULL, NULL, '[{"description":"Revision","qty":1,"unit":"ea","unit_price":40}]'::jsonb);
  v_id := (v->>'id')::uuid;
  PERFORM public._assert(v->>'number' IS NOT NULL, 'revision save: ' || v::text);
  v := public.gc_estimate_accept(v_id, true, false);
  PERFORM public._assert(v->>'error' = 'job_past_sales', 'in progress accept: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'in_progress', 'in progress job moved');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_job_a) = 100, 'in progress price changed');
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_id) = 'draft', 'estimate accepted on refusal');
  v := public.gc_estimate_accept(v_id, true, true);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman keep-job: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'in_progress', 'salesman keep moved the job');
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_estimate_accept(v_id, false, true);
  PERFORM public._assert(v->>'kept_job' = 'true', 'owner keep: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'in_progress', 'owner keep moved the job');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_job_a) = 100, 'owner keep changed the price');
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_id) = 'accepted', 'owner keep did not accept the estimate');

  UPDATE public.gc_jobs SET status = 'sent_to_production' WHERE id = v_job_b;
  PERFORM set_config('request.jwt.claim.sub', v_b::text, true);
  v := public.gc_estimate_save(NULL, v_cu_b, v_job_b, NULL, NULL, NULL, '[{"description":"Past","qty":1,"unit":"ea","unit_price":9}]'::jsonb);
  v_b_id := (v->>'id')::uuid;
  v := public.gc_estimate_accept(v_b_id, true, false);
  PERFORM public._assert(v->>'error' = 'job_past_sales', 'sent to production: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_b) = 'sent_to_production', 'production job moved');
  UPDATE public.gc_jobs SET status = 'complete' WHERE id = v_job_b;
  v := public.gc_estimate_accept(v_b_id, true, false);
  PERFORM public._assert(v->>'error' = 'job_past_sales', 'complete: ' || v::text);
  UPDATE public.gc_jobs SET status = 'cancelled' WHERE id = v_job_b;
  v := public.gc_estimate_accept(v_b_id, true, false);
  PERFORM public._assert(v->>'error' = 'job_past_sales', 'cancelled: ' || v::text);
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_job_b) IS NULL, 'cancelled price was written');

  -- Pipeline statuses and the stage clock. Drop the narrow check, then prove
  -- both the direct write and a call to gc_job_set_stage.
  ALTER TABLE public.gc_jobs DROP CONSTRAINT gc_jobs_status_check;
  ALTER TABLE public.gc_jobs ADD CONSTRAINT gc_jobs_status_check CHECK (status = ANY (ARRAY[
    'open','new_lead','contacted','appointment_set','estimate_sent','approved','lost',
    'sent_to_production','scheduled','in_progress','complete','paid','cancelled'
  ]));
  ALTER TABLE public.gc_jobs ADD COLUMN IF NOT EXISTS stage_changed_at timestamptz;
  UPDATE public.gc_jobs SET status = 'scheduled', contract_amount = 80 WHERE id = v_job_b;
  v := public.gc_estimate_accept(v_b_id, true, false);
  PERFORM public._assert(v->>'error' = 'job_past_sales', 'scheduled: ' || v::text);
  UPDATE public.gc_jobs SET status = 'paid' WHERE id = v_job_b;
  v := public.gc_estimate_accept(v_b_id, true, false);
  PERFORM public._assert(v->>'error' = 'job_past_sales', 'paid: ' || v::text);
  UPDATE public.gc_jobs SET status = 'lost', contract_amount = NULL WHERE id = v_job_b;
  v := public.gc_estimate_accept(v_b_id, true, false);
  PERFORM public._assert(v->>'error' = 'job_past_sales', 'lost: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_b) = 'lost', 'lost job moved');

  UPDATE public.gc_jobs SET status = 'new_lead', contract_amount = NULL, stage_changed_at = NULL WHERE id = v_job_b;
  PERFORM set_config('request.jwt.claim.sub', v_b::text, true);
  v := public.gc_estimate_save(NULL, v_cu_b, v_job_b, NULL, NULL, NULL, '[{"description":"Lead","qty":1,"unit":"ea","unit_price":12}]'::jsonb);
  v_b_id := (v->>'id')::uuid;
  v := public.gc_estimate_set_status(v_b_id, 'sent');
  PERFORM public._assert(v->>'status' = 'sent', 'mark sent from new lead: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_b) = 'estimate_sent', 'direct write did not set estimate_sent');
  PERFORM public._assert((SELECT stage_changed_at FROM public.gc_jobs WHERE id = v_job_b) IS NOT NULL, 'stage clock was not set');
  PERFORM public._assert((SELECT stage_changed_at FROM public.gc_jobs WHERE id = v_job_b) > now() - interval '2 minutes', 'stage clock is stale');
  v := public.gc_estimate_accept(v_b_id, false, false);
  PERFORM public._assert(v->>'status' = 'approved', 'accept from estimate sent: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_b) = 'approved', 'estimate sent did not become approved');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_job_b) = 12, 'estimate sent price');

  UPDATE public.gc_jobs SET status = 'contacted', contract_amount = NULL, notes = NULL, stage_changed_at = now() - interval '3 days' WHERE id = v_job_a;
  CREATE OR REPLACE FUNCTION public.gc_job_set_stage(p_id uuid, p_stage text, p_lost_reason text, p_next_follow_up date, p_set_follow_up boolean)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $stage$
  BEGIN
    UPDATE public.gc_jobs
      SET status = p_stage, stage_changed_at = now(), notes = 'via-set-stage', updated_at = now()
      WHERE id = p_id;
    RETURN jsonb_build_object('ok', true, 'id', p_id);
  END
  $stage$;
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_estimate_save(NULL, v_cu_a, v_job_a, NULL, NULL, NULL, '[{"description":"Call stage","qty":1,"unit":"ea","unit_price":15}]'::jsonb);
  v_id := (v->>'id')::uuid;
  v := public.gc_estimate_set_status(v_id, 'sent');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'estimate_sent', 'set_stage was not used');
  PERFORM public._assert((SELECT notes FROM public.gc_jobs WHERE id = v_job_a) = 'via-set-stage', 'direct update ran instead of gc_job_set_stage');
  PERFORM public._assert((SELECT stage_changed_at FROM public.gc_jobs WHERE id = v_job_a) > now() - interval '2 minutes', 'set_stage did not refresh the clock');
  DROP FUNCTION public.gc_job_set_stage(uuid, text, text, date, boolean);

  UPDATE public.gc_jobs SET status = 'appointment_set', notes = NULL, stage_changed_at = now() - interval '3 days' WHERE id = v_job_a;
  ALTER TABLE public.gc_jobs DROP COLUMN stage_changed_at;
  v := public.gc_estimate_save(NULL, v_cu_a, v_job_a, NULL, NULL, NULL, '[{"description":"No clock","qty":1,"unit":"ea","unit_price":16}]'::jsonb);
  v_id := (v->>'id')::uuid;
  v := public.gc_estimate_set_status(v_id, 'sent');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'estimate_sent', 'status write without the clock column failed');

  UPDATE public.gc_jobs SET status = 'open' WHERE id = v_job_a;
  ALTER TABLE public.gc_jobs DROP CONSTRAINT gc_jobs_status_check;
  ALTER TABLE public.gc_jobs ADD CONSTRAINT gc_jobs_status_check CHECK (status = ANY (ARRAY[
    'open'::text, 'in_progress'::text, 'approved'::text, 'sent_to_production'::text, 'complete'::text, 'cancelled'::text
  ]));
  v := public.gc_estimate_save(NULL, v_cu_a, v_job_a, NULL, NULL, NULL, '[{"description":"Narrow","qty":1,"unit":"ea","unit_price":17}]'::jsonb);
  v_id := (v->>'id')::uuid;
  v := public.gc_estimate_set_status(v_id, 'sent');
  PERFORM public._assert(v->>'status' = 'sent', 'narrow check blocked the estimate: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'open', 'narrow check still moved the job');

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  SELECT count(*) INTO v_total FROM public.gc_estimates;
  PERFORM public._assert(v_total >= 1, 'no estimates left to count');
END
$test$;
