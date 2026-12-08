-- LOCAL TEST ONLY. Do not paste this into Supabase.
-- Run after sql/gc-estimate-esign.sql.

CREATE OR REPLACE FUNCTION public._assert(p_ok boolean, p_msg text)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF NOT p_ok THEN RAISE EXCEPTION 'ASSERT FAILED: %', p_msg; END IF;
END $fn$;

DO $test$
DECLARE
  v_co uuid := '44444444-4444-4444-4444-444444444441';
  v_owner uuid := '44444444-4444-4444-4444-444444444442';
  v_sales uuid := '44444444-4444-4444-4444-444444444443';
  v_other uuid := '44444444-4444-4444-4444-444444444449';
  v_cu uuid := '44444444-4444-4444-4444-444444444444';
  v_open uuid := '44444444-4444-4444-4444-444444444445';
  v_past uuid := '44444444-4444-4444-4444-444444444446';
  v_other_job uuid := '44444444-4444-4444-4444-44444444444a';
  v_est uuid;
  v_past_est uuid;
  v_other_est uuid;
  v_token text;
  v_hash text;
  v jsonb;
  v_signed timestamptz;
  i int;
BEGIN
  INSERT INTO auth.users(id, email) VALUES
    (v_owner, 'esign-owner@example.com'),
    (v_sales, 'esign-sales@example.com'),
    (v_other, 'esign-other@example.com');
  INSERT INTO public.gc_companies(id, name, logo_path, setup_done, subscription_status)
  VALUES (v_co, 'Esign GC', 'logos/esign.png', true, 'active');
  INSERT INTO public.gc_profiles(id, gc_company_id, role, display_name, email) VALUES
    (v_owner, v_co, 'owner', 'Owner', 'esign-owner@example.com'),
    (v_sales, v_co, 'salesman', 'Sam', 'esign-sales@example.com'),
    (v_other, v_co, 'salesman', 'Other', 'esign-other@example.com');
  INSERT INTO public.gc_customers(id, gc_company_id, name, created_by, assigned_to)
  VALUES (v_cu, v_co, 'Ada Customer', v_sales, v_sales);
  INSERT INTO public.gc_jobs(id, gc_company_id, customer_id, title, contract_amount, status, created_by, assigned_to) VALUES
    (v_open, v_co, v_cu, 'Open roof', 100, 'open', v_sales, v_sales),
    (v_past, v_co, v_cu, 'In production', 80, 'in_progress', v_sales, v_sales),
    (v_other_job, v_co, v_cu, 'Other rep', 10, 'open', v_other, v_other);

  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_open, 'Price holds for 30 days.', NULL, NULL,
    '[{"description":"Shingles","qty":2,"unit":"sq","unit_price":10}]'::jsonb);
  v_est := (v->>'id')::uuid;
  PERFORM public._assert((v->>'total')::numeric = 20, 'estimate total: ' || v::text);

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_other_job, NULL, NULL, NULL, '[{"description":"Theirs","qty":1,"unit":"ea","unit_price":4}]'::jsonb);
  v_other_est := (v->>'id')::uuid;
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_share_create(v_other_est, 30);
  PERFORM public._assert(v->>'error' = 'not_found', 'salesman shared another rep estimate: ' || v::text);

  v := public.gc_estimate_share_create(v_est, 30);
  v_token := v->>'token';
  PERFORM public._assert(length(v_token) = 64, 'token length: ' || coalesce(v_token, ''));
  SELECT token_hash INTO v_hash FROM public.gc_estimate_links WHERE estimate_id = v_est AND revoked_at IS NULL;
  PERFORM public._assert(v_hash = public.gc_token_hash(v_token), 'hash mismatch');
  PERFORM public._assert(position(v_token in (SELECT string_agg(token_hash, ',') FROM public.gc_estimate_links)) = 0, 'raw token was stored');

  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_open(v_token);
  PERFORM public._assert(v->>'company_name' = 'Esign GC', 'company: ' || v::text);
  PERFORM public._assert(v->>'customer_name' = 'Ada Customer', 'customer missing');
  PERFORM public._assert(v->>'notes' = 'Price holds for 30 days.', 'notes missing');
  PERFORM public._assert((v->>'total')::numeric = 20, 'public total');
  PERFORM public._assert(position('pay_amount' in v::text) = 0, 'public payload had pay');
  PERFORM public._assert(position('contract_amount' in v::text) = 0, 'public payload had the job contract');
  PERFORM public._assert(v->>'can_sign' = 'true', 'could not sign a fresh link');
  PERFORM public._assert((SELECT viewed_at IS NOT NULL FROM public.gc_estimate_links WHERE token_hash = v_hash), 'view was not recorded');

  v := public.gc_estimate_public_accept(v_token, 'Ada', NULL, true);
  PERFORM public._assert(v->>'error' = 'name_required', 'short name accepted: ' || v::text);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, false);
  PERFORM public._assert(v->>'error' = 'agree_required', 'agree was optional');
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', 'data:image/png;base64,aaaa', true);
  PERFORM public._assert(v->>'status' = 'accepted', 'accept: ' || v::text);
  PERFORM public._assert(v->>'signer_name' = 'Ada Customer', 'signer missing');
  PERFORM public._assert((v->>'accepted_total')::numeric = 20, 'snapshot total');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_open) = 'approved', 'open job was not won');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_open) = 20, 'price was not set');
  SELECT signed_at INTO v_signed FROM public.gc_estimates WHERE id = v_est;
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, true);
  PERFORM public._assert(v->>'already' = 'true', 'second accept was not a no-op: ' || v::text);
  PERFORM public._assert((SELECT signed_at FROM public.gc_estimates WHERE id = v_est) = v_signed, 'second accept rewrote the signature time');

  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_past, NULL, NULL, NULL, '[{"description":"Already going","qty":1,"unit":"ea","unit_price":9}]'::jsonb);
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v_past_est := (v->>'id')::uuid;
  v := public.gc_estimate_share_create(v_past_est, 30);
  v_token := v->>'token';
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, true);
  PERFORM public._assert(v->>'status' = 'accepted', 'past accept: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_past) = 'in_progress', 'past job was moved');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_past) = 80, 'past price was overwritten');

  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_open, 'Decline me', NULL, NULL, '[{"description":"Option","qty":1,"unit":"ea","unit_price":5}]'::jsonb);
  v_est := (v->>'id')::uuid;
  v := public.gc_estimate_share_create(v_est, 30);
  v_token := v->>'token';
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_decline(v_token, 'Too expensive');
  PERFORM public._assert(v->>'status' = 'declined' AND v->>'decline_reason' = 'Too expensive', 'decline: ' || v::text);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, true);
  PERFORM public._assert(v->>'error' = 'estimate_locked', 'accept after decline: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_open) = 'approved', 'decline moved the won job');

  UPDATE public.gc_estimate_links SET revoked_at = now() WHERE token_hash = public.gc_token_hash(v_token);
  v := public.gc_estimate_public_open(v_token);
  PERFORM public._assert(v->>'error' = 'revoked', 'revoked link still opened: ' || v::text);
  UPDATE public.gc_estimate_links SET revoked_at = NULL, expires_at = now() - interval '1 minute' WHERE token_hash = public.gc_token_hash(v_token);
  v := public.gc_estimate_public_open(v_token);
  PERFORM public._assert(v->>'error' = 'expired', 'expired link still opened: ' || v::text);

  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_open, 'Will edit', NULL, NULL, '[{"description":"First","qty":1,"unit":"ea","unit_price":3}]'::jsonb);
  v_est := (v->>'id')::uuid;
  v := public.gc_estimate_share_create(v_est, 30);
  v_token := v->>'token';
  INSERT INTO public.gc_estimate_lines (estimate_id, position, description, qty, unit, unit_price, line_total)
  VALUES (v_est, 2, 'Added later', 1, 'ea', 1, 1);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_open(v_token);
  PERFORM public._assert(v->>'newer' = 'true' AND v->>'can_sign' = 'false', 'old link did not notice the edit: ' || v::text);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, true);
  PERFORM public._assert(v->>'error' = 'newer_version', 'old link was signed: ' || v::text);

  FOR i IN 1..30 LOOP
    v := public.gc_estimate_public_open(repeat('ab', 32));
    PERFORM public._assert(v->>'error' = 'invalid_link', 'guess ' || i || ': ' || v::text);
  END LOOP;
  v := public.gc_estimate_public_open(repeat('cd', 32));
  PERFORM public._assert(v->>'error' = 'slow_down', 'guessing was not limited: ' || v::text);

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_estimate_share_status(v_est);
  PERFORM public._assert(v->>'newer' = 'true', 'staff status hid the newer version: ' || v::text);

  SET LOCAL ROLE anon;
  BEGIN
    PERFORM 1 FROM public.gc_estimates;
    RAISE EXCEPTION 'ASSERT FAILED: anon read gc_estimates';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM 1 FROM public.gc_estimate_links;
    RAISE EXCEPTION 'ASSERT FAILED: anon read links';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM public.gc_estimate_share_create(v_est, 30);
    RAISE EXCEPTION 'ASSERT FAILED: anon created a link';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  v := public.gc_estimate_public_open(repeat('ef', 32));
  PERFORM public._assert(v->>'error' IN ('invalid_link', 'slow_down'), 'anon public open: ' || v::text);
  RESET ROLE;
END
$test$;
