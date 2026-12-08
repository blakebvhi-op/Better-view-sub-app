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

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  SELECT count(*) INTO v_total FROM public.gc_estimates;
  PERFORM public._assert(v_total >= 1, 'no estimates left to count');
END
$test$;
