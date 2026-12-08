-- LOCAL TEST ONLY. Do not paste this into Supabase.
-- Run after tests/gc-sales-fixture.sql, sql/gc-sales-foundation.sql,
-- and sql/sales-pipeline-schedule.sql. Uses its own company so it can follow
-- tests/gc-sales-foundation.test.sql in the same database.

CREATE OR REPLACE FUNCTION public._assert(p_ok boolean, p_msg text)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF NOT p_ok THEN RAISE EXCEPTION 'ASSERT FAILED: %', p_msg; END IF;
END $fn$;

DO $test$
DECLARE
  v_co uuid := '22222222-2222-2222-2222-222222222222';
  v_owner uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbb001';
  v_mgr uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbb002';
  v_a uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbb003';
  v_b uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbb004';
  v_cu_a uuid := 'cccccccc-cccc-cccc-cccc-ccccccccc001';
  v_cu_o uuid := 'cccccccc-cccc-cccc-cccc-ccccccccc002';
  v_lead uuid := 'dddddddd-dddd-dddd-dddd-ddddddddd001';
  v_dated uuid := 'dddddddd-dddd-dddd-dddd-ddddddddd002';
  v_est uuid := 'dddddddd-dddd-dddd-dddd-ddddddddd003';
  v_won uuid := 'dddddddd-dddd-dddd-dddd-ddddddddd004';
  v_lost uuid := 'dddddddd-dddd-dddd-dddd-ddddddddd005';
  v_bjob uuid := 'dddddddd-dddd-dddd-dddd-ddddddddd006';
  v jsonb;
  v_type uuid;
  v_appt uuid;
  v_n int;
BEGIN
  INSERT INTO auth.users(id, email) VALUES
    (v_owner, 'pipe-owner@example.com'), (v_mgr, 'pipe-mgr@example.com'),
    (v_a, 'pipe-a@example.com'), (v_b, 'pipe-b@example.com');
  INSERT INTO public.gc_companies(id, name, setup_done, subscription_status, billing_exempt)
  VALUES (v_co, 'Pipeline GC', true, 'active', true);
  INSERT INTO public.gc_profiles(id, gc_company_id, role, display_name, email) VALUES
    (v_owner, v_co, 'owner', 'Pat Owner', 'pipe-owner@example.com'),
    (v_mgr, v_co, 'manager', 'Pat Manager', 'pipe-mgr@example.com'),
    (v_a, v_co, 'salesman', 'Pat Sales', 'pipe-a@example.com'),
    (v_b, v_co, 'salesman', 'Pat Other', 'pipe-b@example.com');
  INSERT INTO public.gc_customers(id, gc_company_id, name, created_by, assigned_to) VALUES
    (v_cu_a, v_co, 'A Customer', v_a, v_a),
    (v_cu_o, v_co, 'Owner Customer', v_owner, v_owner);
  INSERT INTO public.gc_jobs(id, gc_company_id, customer_id, title, contract_amount, status, start_date, created_by, assigned_to, stage_changed_at, next_follow_up) VALUES
    (v_lead, v_co, v_cu_a, 'Open lead', 100, 'open', NULL, v_a, v_a, now() - interval '2 days', (timezone('America/Chicago', now()))::date - 1),
    (v_dated, v_co, v_cu_o, 'Dated open job', 50, 'open', CURRENT_DATE, v_owner, v_owner, now() - interval '1 day', NULL),
    (v_est, v_co, v_cu_o, 'Old estimate', 80, 'estimate_sent', NULL, v_owner, v_owner, now() - interval '20 days', NULL),
    (v_won, v_co, v_cu_o, 'Won job', 40, 'approved', NULL, v_owner, v_owner, now(), NULL),
    (v_bjob, v_co, v_cu_o, 'Other rep estimate', 999, 'estimate_sent', NULL, v_b, v_b, now(), NULL);
  INSERT INTO public.gc_jobs(id, gc_company_id, customer_id, title, contract_amount, status, created_by, assigned_to, lost_reason, stage_changed_at)
  VALUES (v_lost, v_co, v_cu_o, 'Lost job', 10, 'lost', v_owner, v_owner, 'price', now());

  PERFORM public._assert(public.gc_pipeline_stage('open', NULL) = 'new_lead', 'open without a date');
  PERFORM public._assert(public.gc_pipeline_stage('open', CURRENT_DATE) = 'scheduled', 'open with a date');
  PERFORM public._assert(public.gc_pipeline_stage('approved', NULL) = 'approved', 'won stored value');
  PERFORM public._assert(public.gc_pipeline_stage('sent_to_production', NULL) = 'sent_to_production', 'ready stored value');
  PERFORM public._assert(public.gc_pipeline_stale_days() = 14, 'stale days default');

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_pipeline();
  PERFORM public._assert(v->>'role' = 'owner', 'owner role');
  PERFORM public._assert((v->'header'->>'open_count')::int = 3, 'open count ' || (v->'header')::text);
  PERFORM public._assert((v->'header'->>'open_amount')::numeric = 1179, 'open amount includes the other rep, not the dated job: ' || (v->'header')::text);
  PERFORM public._assert((v->'header'->>'won_count')::int = 1, 'won count');
  PERFORM public._assert((v->'header'->>'won_amount')::numeric = 40, 'won amount');
  PERFORM public._assert((v->'header'->>'lost_count')::int = 1, 'lost count');
  PERFORM public._assert((v->'header'->>'win_rate')::numeric = 0.5, 'win rate');
  PERFORM public._assert((SELECT (elem->>'stale')::boolean FROM jsonb_array_elements(v->'jobs') elem WHERE elem->>'id' = v_est::text), 'estimate is stale');
  PERFORM public._assert((SELECT (elem->>'follow_up_overdue')::boolean FROM jsonb_array_elements(v->'jobs') elem WHERE elem->>'id' = v_lead::text), 'follow-up overdue');
  PERFORM public._assert((SELECT elem->>'stage' FROM jsonb_array_elements(v->'jobs') elem WHERE elem->>'id' = v_dated::text) = 'scheduled', 'dated open job displays as scheduled');
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_dated) = 'open', 'dated job was not rewritten');

  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_pipeline();
  PERFORM public._assert(v->>'role' = 'salesman', 'salesman role');
  PERFORM public._assert((v->'header'->>'open_count')::int = 1, 'salesman open count ' || (v->'header')::text);
  PERFORM public._assert((v->'header'->>'open_amount')::numeric = 100, 'salesman open amount');
  PERFORM public._assert(position('Other rep estimate' in v::text) = 0, 'salesman saw another rep');
  PERFORM public._assert(position('Old estimate' in v::text) = 0, 'salesman saw the owner estimate');
  PERFORM public._assert(position('Open lead' in v::text) > 0, 'salesman missed their lead');

  v := public.gc_job_set_stage(v_bjob, 'contacted', NULL, NULL, false);
  PERFORM public._assert(v->>'error' = 'job_not_found', 'salesman staged another job: ' || v::text);
  v := public.gc_job_set_stage(v_lead, 'in_progress', NULL, NULL, false);
  PERFORM public._assert(v->>'error' = 'production_manager_only', 'salesman moved production: ' || v::text);
  v := public.gc_job_set_stage(v_lead, 'lost', NULL, NULL, false);
  PERFORM public._assert(v->>'error' = 'lost_reason_required', 'lost without a reason');
  v := public.gc_job_set_stage(v_lead, 'lost', 'no_response', NULL, false);
  PERFORM public._assert(v->>'ok' = 'true', 'salesman could not mark lost: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_lead) = 'lost', 'lost not stored');
  PERFORM public._assert((SELECT lost_reason FROM public.gc_jobs WHERE id = v_lead) = 'no_response', 'reason not stored');

  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_job_set_stage(v_est, 'approved', NULL, NULL, false);
  PERFORM public._assert(v->>'ok' = 'true', 'owner could not mark won: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_est) = 'approved', 'won is approved');
  PERFORM public._assert((SELECT won_at FROM public.gc_jobs WHERE id = v_est) IS NOT NULL, 'won_at set');
  v := public.gc_job_send_to_production(v_est);
  PERFORM public._assert(v->>'status' = 'sent_to_production', 'send to production: ' || v::text);
  PERFORM public._assert((SELECT won_at FROM public.gc_jobs WHERE id = v_est) IS NOT NULL, 'won_at kept after production');
  v := public.gc_pipeline();
  PERFORM public._assert((SELECT elem->>'stage' FROM jsonb_array_elements(v->'jobs') elem WHERE elem->>'id' = v_est::text) = 'sent_to_production', 'ready to schedule');

  -- Appointments. A salesman cannot book another calendar.
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_sales_board(now() - interval '7 days', now() + interval '7 days');
  PERFORM public._assert(jsonb_array_length(v->'types') = 4, 'seeded types ' || (v->'types')::text);
  PERFORM public._assert(jsonb_array_length(v->'reps') = 1, 'salesman reps ' || (v->'reps')::text);
  SELECT t.id INTO v_type FROM public.gc_sales_appt_types t WHERE t.gc_company_id = v_co AND t.name = 'Sales Appt';
  v := public.gc_sales_appointment_save(NULL, 'Not mine', v_type, v_b, v_cu_a, v_lead, now(), '', 'open');
  PERFORM public._assert(v->>'error' = 'rep_not_allowed', 'salesman booked another rep: ' || v::text);
  v := public.gc_sales_appointment_save(NULL, 'My visit', v_type, NULL, v_cu_a, v_lead, now(), 'notes', 'open');
  PERFORM public._assert(v->>'ok' = 'true' AND (v->>'rep_id')::uuid = v_a, 'null rep was not forced: ' || v::text);
  v_appt := (v->>'id')::uuid;
  PERFORM set_config('request.jwt.claim.sub', v_mgr::text, true);
  v := public.gc_sales_appointment_save(NULL, 'Manager books Blair', v_type, v_b, NULL, NULL, NULL, '', 'open');
  PERFORM public._assert(v->>'ok' = 'true' AND (v->>'rep_id')::uuid = v_b, 'manager could not assign: ' || v::text);
  PERFORM public._assert(v->>'suggest_stage' IS NULL, 'backlog should not suggest a stage');
  v := public.gc_sales_board(now() - interval '1 day', now() + interval '1 day');
  PERFORM public._assert(position('My visit' in v::text) > 0 AND position('Manager books Blair' in v::text) > 0, 'manager board');
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_sales_board(now() - interval '1 day', now() + interval '1 day');
  PERFORM public._assert(position('My visit' in v::text) > 0, 'salesman missed own appointment');
  PERFORM public._assert(position('Manager books Blair' in v::text) = 0, 'salesman saw another appointment');
  v := public.gc_sales_appointment_save(v_appt, 'Stolen', v_type, v_a, NULL, NULL, now(), '', 'open');
  PERFORM set_config('request.jwt.claim.sub', v_b::text, true);
  v := public.gc_sales_appointment_save(v_appt, 'Stolen', v_type, v_b, NULL, NULL, now(), '', 'open');
  PERFORM public._assert(v->>'error' = 'not_found', 'other salesman edited the appointment: ' || v::text);

  -- Deactivate keeps the name on the existing row and blocks a new one.
  PERFORM set_config('request.jwt.claim.sub', v_mgr::text, true);
  v := public.gc_sales_type_save(v_type, 'Sales Appt', '#16233b', false, NULL);
  PERFORM public._assert(v->>'error' = 'owner_only', 'manager edited types: ' || v::text);
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_sales_type_save(v_type, 'Site Visit', '#24508f', false, NULL);
  PERFORM public._assert(v->>'ok' = 'true', 'owner could not rename: ' || v::text);
  v := public.gc_sales_board(NULL, NULL);
  PERFORM public._assert(position('Site Visit' in v::text) > 0, 'existing appointment lost the type name');
  v := public.gc_sales_appointment_save(NULL, 'New one', v_type, v_owner, NULL, NULL, now(), '', 'open');
  PERFORM public._assert(v->>'error' = 'type_inactive', 'inactive type was offered: ' || v::text);
  v := public.gc_sales_appointment_save(v_appt, 'My visit renamed', v_type, v_owner, v_cu_a, NULL, now(), '', 'open');
  PERFORM public._assert(v->>'ok' = 'true', 'existing appointment could not keep the inactive type: ' || v::text);

  SELECT count(*) INTO v_n FROM public.gc_sales_appt_types WHERE gc_company_id = v_co;
  PERFORM public.gc_sales_seed_types(v_co);
  PERFORM public._assert((SELECT count(*) FROM public.gc_sales_appt_types WHERE gc_company_id = v_co) = v_n, 'seed duplicated types');

  -- SS-04. Manager books salesman A onto salesman B's job. A can attend and
  -- reschedule that appointment, and cannot see the job's price or the pipeline row.
  UPDATE public.gc_customers SET phone = '555-4242', address = '9 Hidden Lane' WHERE id = v_cu_o;
  UPDATE public.gc_jobs SET description = 'secret-job-notes', contract_amount = 424242 WHERE id = v_bjob;
  SELECT t.id INTO v_type FROM public.gc_sales_appt_types t
  WHERE t.gc_company_id = v_co AND t.active ORDER BY t.sort_order LIMIT 1;
  PERFORM set_config('request.jwt.claim.sub', v_mgr::text, true);
  v := public.gc_sales_appointment_save(NULL, 'A attends B', v_type, v_a, v_cu_o, v_bjob, now() + interval '3 hours', 'owner booked this', 'open');
  PERFORM public._assert(v->>'ok' = 'true' AND (v->>'rep_id')::uuid = v_a, 'manager could not book A on B job: ' || v::text);
  v_appt := (v->>'id')::uuid;
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_sales_board(now() - interval '1 day', now() + interval '2 days');
  PERFORM public._assert(position('A attends B' in v::text) > 0, 'A missed the booked appointment');
  PERFORM public._assert(position('555-4242' in v::text) > 0, 'A did not get the customer phone');
  PERFORM public._assert(position('9 Hidden Lane' in v::text) > 0, 'A did not get the customer address');
  PERFORM public._assert(position('Other rep estimate' in v::text) > 0, 'A did not get the job title');
  PERFORM public._assert(position('secret-job-notes' in v::text) = 0, 'board leaked the job description');
  PERFORM public._assert(position('424242' in v::text) = 0, 'board leaked the contract price');
  PERFORM public._assert(position('Manager books Blair' in v::text) = 0, 'A saw an appointment they do not attend');
  v := public.gc_pipeline();
  PERFORM public._assert(position('Other rep estimate' in v::text) = 0, 'B job appeared in A pipeline');
  PERFORM public._assert(position('424242' in v::text) = 0, 'A pipeline leaked the price');
  v := public.gc_sales_appointment_save(v_appt, 'A attends B', v_type, NULL, v_cu_o, v_bjob, now() + interval '5 hours', 'bring the ladder', 'done');
  PERFORM public._assert(v->>'ok' = 'true', 'A could not reschedule: ' || v::text);
  PERFORM public._assert(v->>'suggest_stage' IS NULL, 'A was told to move B job');
  PERFORM public._assert((SELECT notes FROM public.gc_sales_appointments WHERE id = v_appt) = 'bring the ladder', 'notes not saved');
  PERFORM public._assert((SELECT status FROM public.gc_sales_appointments WHERE id = v_appt) = 'done', 'status not saved');
  PERFORM public._assert((SELECT starts_at FROM public.gc_sales_appointments WHERE id = v_appt) > now() + interval '4 hours', 'time not saved');
  PERFORM public._assert((SELECT job_id FROM public.gc_sales_appointments WHERE id = v_appt) = v_bjob, 'job link dropped');
  v := public.gc_sales_appointment_save(v_appt, 'A attends B', v_type, NULL, NULL, NULL, now() + interval '5 hours', 'bring the ladder', 'done');
  PERFORM public._assert(v->>'ok' = 'true', 'blank link should keep the booked job: ' || v::text);
  PERFORM public._assert((SELECT job_id FROM public.gc_sales_appointments WHERE id = v_appt) = v_bjob, 'unowned job was unlinked');
  PERFORM public._assert((SELECT customer_id FROM public.gc_sales_appointments WHERE id = v_appt) = v_cu_o, 'unowned customer was unlinked');
  v := public.gc_sales_appointment_save(NULL, 'Sneak onto B', v_type, NULL, v_cu_o, v_bjob, now(), '', 'open');
  PERFORM public._assert(v->>'error' IN ('customer_not_found', 'job_not_found'), 'A created an appointment on B job: ' || v::text);
  v := public.gc_job_set_stage(v_bjob, 'contacted', NULL, NULL, false);
  PERFORM public._assert(v->>'error' = 'job_not_found', 'A changed B job stage: ' || v::text);
  v := public.gc_pipeline();
  PERFORM public._assert(position('Other rep estimate' in v::text) = 0, 'B job appeared after the reschedule');

  PERFORM public._assert(NOT has_function_privilege('authenticated', 'public.gc_pipeline_impl()', 'EXECUTE'), 'impl was granted');
  PERFORM public._assert(NOT has_function_privilege('anon', 'public.gc_pipeline()', 'EXECUTE'), 'anon can call pipeline');
  PERFORM public._assert(has_function_privilege('authenticated', 'public.gc_pipeline()', 'EXECUTE'), 'authenticated cannot call pipeline');
  PERFORM public._assert(NOT has_function_privilege('authenticated', 'public.gc_sales_appointment_save_impl(uuid, text, uuid, uuid, uuid, uuid, timestamptz, text, text)', 'EXECUTE'), 'appointment impl granted');
  PERFORM public._assert((SELECT relrowsecurity FROM pg_class WHERE oid = 'public.gc_sales_appointments'::regclass), 'appointments RLS off');
  PERFORM public._assert((SELECT count(*) FROM pg_policies WHERE tablename = 'gc_sales_appointments') = 0, 'appointments have policies');
END
$test$;
