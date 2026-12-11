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
  v_fresh uuid := '44444444-4444-4444-4444-44444444444b';
  v_won uuid := '44444444-4444-4444-4444-44444444444c';
  v_est uuid;
  v_past_est uuid;
  v_other_est uuid;
  v_token text;
  v_hash text;
  v jsonb;
  v_signed timestamptz;
  v_ver integer;
  v_est2 uuid;
  v_png text := 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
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
    (v_other_job, v_co, v_cu, 'Other rep', 10, 'open', v_other, v_other),
    (v_fresh, v_co, v_cu, 'Unpriced lead', NULL, 'open', v_sales, v_sales),
    (v_won, v_co, v_cu, 'Already won', 2142, 'approved', v_sales, v_sales);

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
  PERFORM public._assert((v->>'subtotal')::numeric = 20, 'public subtotal');
  PERFORM public._assert(v ? 'discount_amount' AND v ? 'tax_amount' AND v ? 'tax_percent', 'public breakdown missing');
  PERFORM public._assert(position('pay_amount' in v::text) = 0, 'public payload had pay');
  PERFORM public._assert(position('contract_amount' in v::text) = 0, 'public payload had the job contract');
  PERFORM public._assert(NOT (v ? 'job_status') AND NOT (v ? 'contract_unchanged'), 'public open leaked job fields: ' || v::text);
  PERFORM public._assert(v->>'can_sign' = 'true', 'could not sign a fresh link');
  PERFORM public._assert((SELECT viewed_at IS NOT NULL FROM public.gc_estimate_links WHERE token_hash = v_hash), 'view was not recorded');

  v := public.gc_estimate_public_accept(v_token, 'Ada', NULL, true);
  PERFORM public._assert(v->>'error' = 'name_required', 'short name accepted: ' || v::text);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, false);
  PERFORM public._assert(v->>'error' = 'agree_required', 'agree was optional');
  PERFORM public._assert(public.gc_signature_png('data:image/png;base64,aaaa') IS NULL, 'a non-png was accepted');
  PERFORM public._assert(public.gc_signature_png('data:image/jpeg;base64,aaaa') IS NULL, 'a jpeg was accepted');
  PERFORM public._assert(public.gc_signature_png('data:image/png;base64,' || repeat('A', 300000)) IS NULL, 'an oversized drawing was accepted');
  PERFORM public._assert(public.gc_signature_png(v_png) = v_png, 'a real png was dropped');
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', 'data:image/png;base64,aaaa', true);
  PERFORM public._assert(v->>'error' = 'bad_signature', 'bad signature was accepted: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_est) = 'draft', 'bad signature accepted the estimate');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_open) = 100, 'bad signature changed the price');
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, true);
  PERFORM public._assert(v->>'ok' = 'true' AND v->>'signer_name' = 'Ada Customer' AND v ? 'accepted_at', 'accept: ' || v::text);
  PERFORM public._assert(NOT (v ? 'job_status') AND NOT (v ? 'contract_unchanged') AND NOT (v ? 'status') AND NOT (v ? 'signature_data'), 'public accept leaked: ' || v::text);
  PERFORM public._assert((SELECT signature_data IS NULL FROM public.gc_estimates WHERE id = v_est), 'blank signature was stored');
  PERFORM public._assert((SELECT accepted_total FROM public.gc_estimates WHERE id = v_est) = 20, 'snapshot total');
  PERFORM public._assert((SELECT contract_unchanged FROM public.gc_estimates WHERE id = v_est), 'priced accept did not flag the estimate');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_open) = 'open', 'priced job was moved');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_open) = 100, 'priced job was overwritten');
  SELECT signed_at INTO v_signed FROM public.gc_estimates WHERE id = v_est;
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', 'data:image/png;base64,aaaa', true);
  PERFORM public._assert(v->>'already' = 'true' AND v->>'ok' = 'true' AND NOT (v ? 'job_status'), 'second accept was not a no-op: ' || v::text);
  PERFORM public._assert((SELECT signed_at FROM public.gc_estimates WHERE id = v_est) = v_signed, 'second accept rewrote the signature time');
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(v_est, v_cu, v_open, 'Changed', NULL, NULL, '[{"description":"Bigger","qty":1,"unit":"ea","unit_price":934.50}]'::jsonb);
  PERFORM public._assert(v->>'error' = 'estimate_locked', 'save after accept: ' || v::text);
  PERFORM public._assert((SELECT total FROM public.gc_estimates WHERE id = v_est) = 20, 'save after accept changed the total');
  PERFORM set_config('request.jwt.claim.sub', '', true);

  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_past, NULL, NULL, NULL, '[{"description":"Already going","qty":1,"unit":"ea","unit_price":9}]'::jsonb);
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v_past_est := (v->>'id')::uuid;
  v := public.gc_estimate_share_create(v_past_est, 30);
  v_token := v->>'token';
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, true);
  PERFORM public._assert(v->>'ok' = 'true' AND NOT (v ? 'job_status'), 'past accept leaked: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_past_est) = 'accepted', 'past accept: ' || v::text);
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
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_open) = 'open', 'decline moved the job');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_open) = 100, 'decline changed the price');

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
  SELECT version INTO v_ver FROM public.gc_estimates WHERE id = v_est;
  v := public.gc_estimate_save(v_est, v_cu, v_open, 'Will edit', NULL, NULL, '[{"description":"First","qty":1,"unit":"ea","unit_price":3}]'::jsonb);
  PERFORM public._assert(v->>'ok' = 'true', 'identical save failed: ' || v::text);
  PERFORM public._assert((SELECT version FROM public.gc_estimates WHERE id = v_est) = v_ver, 'saving with no changes bumped the version');
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_open(v_token);
  PERFORM public._assert(v->>'can_sign' = 'true', 'an unchanged save revoked the link: ' || v::text);
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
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

  -- A job with no price and no accepted estimate, still in sales, becomes Won.
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_fresh, 'Fresh', NULL, NULL, '[{"description":"First price","qty":1,"unit":"ea","unit_price":20}]'::jsonb);
  v_est2 := (v->>'id')::uuid;
  v := public.gc_estimate_share_create(v_est2, 30);
  v_token := v->>'token';
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', v_png, true);
  PERFORM public._assert(v->>'ok' = 'true' AND NOT (v ? 'contract_unchanged') AND NOT (v ? 'job_status'), 'blank accept leaked: ' || v::text);
  PERFORM public._assert((SELECT contract_unchanged FROM public.gc_estimates WHERE id = v_est2) = false, 'blank job was not won');
  PERFORM public._assert((SELECT signature_data FROM public.gc_estimates WHERE id = v_est2) = v_png, 'png signature was not stored');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_fresh) = 'approved', 'blank job was not approved');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_fresh) = 20, 'blank job price was not set');

  -- A second accepted estimate must not replace that price.
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_fresh, 'Second', NULL, NULL, '[{"description":"Other","qty":1,"unit":"ea","unit_price":10}]'::jsonb);
  v_est2 := (v->>'id')::uuid;
  v := public.gc_estimate_share_create(v_est2, 30);
  v_token := v->>'token';
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', NULL, true);
  PERFORM public._assert(v->>'ok' = 'true' AND NOT (v ? 'contract_unchanged'), 'second accept leaked: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_est2) = 'accepted' AND (SELECT contract_unchanged FROM public.gc_estimates WHERE id = v_est2), 'second accept: ' || v::text);
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_fresh) = 20, 'second accept replaced the price');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_fresh) = 'approved', 'second accept moved the won job');

  -- Staff can still replace the price with the in-app choice.
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_estimate_accept(v_est2, false, false);
  PERFORM public._assert(v->>'error' = 'estimate_locked', 'accepted estimate was accepted again: ' || v::text);
  v := public.gc_estimate_accept(v_est2, true, false);
  PERFORM public._assert((v->>'contract_amount')::numeric = 10, 'staff replace did not apply: ' || v::text);
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_fresh) = 10, 'staff replace left the old price');
  PERFORM public._assert(NOT (SELECT contract_unchanged FROM public.gc_estimates WHERE id = v_est2), 'flag stayed after replace');

  -- Already Won, with a contract of 2142, does not become 10.
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_estimate_save(NULL, v_cu, v_won, NULL, NULL, NULL, '[{"description":"Small","qty":1,"unit":"ea","unit_price":10}]'::jsonb);
  v_est2 := (v->>'id')::uuid;
  v := public.gc_estimate_share_create(v_est2, 30);
  v_token := v->>'token';
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_estimate_public_accept(v_token, 'Ada Customer', v_png, true);
  PERFORM public._assert(v->>'ok' = 'true' AND NOT (v ? 'contract_unchanged') AND NOT (v ? 'job_status'), 'won accept leaked: ' || v::text);
  PERFORM public._assert((SELECT contract_unchanged FROM public.gc_estimates WHERE id = v_est2), 'won job was repriced');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_won) = 'approved', 'won job left Won');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_won) = 2142, 'won price changed from 2142');
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_estimate_get(v_est2);
  PERFORM public._assert(v->'estimate'->>'contract_unchanged' = 'true', 'get hid the flag');
  PERFORM public._assert(v->'estimate'->>'signature_data' = v_png, 'get hid the signature');
  PERFORM public._assert(v->'estimate'->>'time_zone' = 'America/Chicago', 'time zone: ' || v::text);

  -- Salesman preview sender and time come from the visible line, not the hidden pay event.
  INSERT INTO public.gc_test_messages(work_order_id, contractor_id, body, kind, extra) VALUES
    ('44444444-4444-4444-4444-44444444444d', '44444444-4444-4444-4444-44444444444e', 'Crew is on site', 'text', '{"side":"sub","created_at":"2026-12-01T18:00:00Z"}'::jsonb),
    ('44444444-4444-4444-4444-44444444444d', '44444444-4444-4444-4444-44444444444e', 'Marked the invoice paid', 'event', '{"side":"gc","created_at":"2026-12-08T18:00:00Z"}'::jsonb);
  INSERT INTO public.work_orders(id, gc_company_id, gc_job_id, company_id, title, pay_amount, source)
  VALUES ('44444444-4444-4444-4444-44444444444d', v_co, v_fresh, '44444444-4444-4444-4444-44444444444e', 'Fresh work', 10, 'link');
  UPDATE public.gc_companies SET salesman_messages = true WHERE id = v_co;
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  v := public.gc_msg_overview();
  PERFORM public._assert(position('Marked the invoice paid' in v::text) = 0, 'preview used the hidden pay event: ' || v::text);
  PERFORM public._assert(position('Crew is on site' in v::text) > 0, 'preview missed the visible line: ' || v::text);
  SELECT count(*) INTO i FROM jsonb_array_elements(coalesce(v->'threads', '[]'::jsonb)) e
   WHERE e->>'work_order_id' = '44444444-4444-4444-4444-44444444444d'
     AND e->>'last_text' = 'Crew is on site'
     AND e->>'last_side' = 'sub'
     AND e->>'last_at' = '2026-12-01T18:00:00Z';
  PERFORM public._assert(i > 0, 'preview sender or time did not follow the visible line: ' || v::text);
  SELECT count(*) INTO i FROM jsonb_array_elements(coalesce(v->'threads', '[]'::jsonb)) e
   WHERE e->>'last_side' = 'gc' OR e->>'last_at' = '2026-12-08T18:00:00Z';
  PERFORM public._assert(i = 0, 'preview kept the hidden event sender or time: ' || v::text);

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

-- Runs after the block above has committed, so another session can see the rows.
-- A save waiting on the estimate lock must not overwrite an accept that commits first.
DO $race$
DECLARE
  v jsonb;
  v_race uuid := '44444444-4444-4444-4444-44444444444f';
  v_co uuid := '44444444-4444-4444-4444-444444444441';
  v_sales uuid := '44444444-4444-4444-4444-444444444443';
  v_cu uuid := '44444444-4444-4444-4444-444444444444';
  v_open uuid := '44444444-4444-4444-4444-444444444445';
BEGIN
  EXECUTE 'CREATE EXTENSION IF NOT EXISTS dblink';
  PERFORM dblink_connect('race_setup', 'dbname=' || current_database());
  PERFORM dblink_exec('race_setup', format(
    'INSERT INTO public.gc_estimates (id, gc_company_id, customer_id, job_id, number, status, subtotal, tax_amount, total, created_by) VALUES (%L, %L, %L, %L, %L, %L, 252, 0, 252, %L)',
    v_race, v_co, v_cu, v_open, 'EST-RACE', 'sent', v_sales));
  PERFORM dblink_exec('race_setup', format(
    'INSERT INTO public.gc_estimate_lines (estimate_id, position, description, qty, unit, unit_price, line_total) VALUES (%L, 1, %L, 1, %L, 252, 252)',
    v_race, 'Original', 'ea'));
  PERFORM dblink_disconnect('race_setup');
  PERFORM dblink_connect('race_hold', 'dbname=' || current_database());
  PERFORM dblink_exec('race_hold', 'BEGIN');
  PERFORM id FROM dblink('race_hold', format('SELECT id FROM public.gc_estimates WHERE id = %L FOR UPDATE', v_race)) AS t(id uuid);
  PERFORM dblink_connect('race_save', 'dbname=' || current_database());
  PERFORM s FROM dblink('race_save', format('SELECT set_config(%L, %L, false)', 'request.jwt.claim.sub', v_sales::text)) AS t(s text);
  PERFORM dblink_send_query('race_save', format(
    'SELECT public.gc_estimate_save(%L::uuid, %L::uuid, %L::uuid, %L, NULL::numeric, NULL::numeric, %L::jsonb)',
    v_race, v_cu, v_open, 'Raced', '[{"description":"Bigger","qty":1,"unit":"ea","unit_price":934.50}]'));
  PERFORM pg_sleep(0.4);
  PERFORM public._assert(dblink_is_busy('race_save') = 1, 'save did not wait on the estimate lock');
  PERFORM dblink_exec('race_hold', format(
    'UPDATE public.gc_estimates SET status = %L, accepted_at = now(), accepted_total = 252, updated_at = now() WHERE id = %L',
    'accepted', v_race));
  PERFORM dblink_exec('race_hold', 'COMMIT');
  SELECT j INTO v FROM dblink_get_result('race_save') AS r(j jsonb);
  PERFORM public._assert(v->>'error' = 'estimate_locked', 'raced save overwrote the accept: ' || coalesce(v::text, 'null'));
  PERFORM public._assert((SELECT total FROM public.gc_estimates WHERE id = v_race) = 252, 'raced save changed the accepted total');
  PERFORM public._assert((SELECT status FROM public.gc_estimates WHERE id = v_race) = 'accepted', 'raced save cleared the acceptance');
  PERFORM dblink_disconnect('race_hold');
  PERFORM dblink_disconnect('race_save');
END
$race$;
