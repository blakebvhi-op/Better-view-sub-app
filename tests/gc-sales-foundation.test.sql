-- LOCAL TEST ONLY. Do not paste this into Supabase.
-- Proves a salesman cannot read pay, billing, or another rep's customers by
-- calling the gc_* functions directly. Run after tests/gc-sales-fixture.sql
-- and sql/gc-sales-foundation.sql.

CREATE OR REPLACE FUNCTION public._assert(p_ok boolean, p_msg text)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF NOT p_ok THEN RAISE EXCEPTION 'ASSERT FAILED: %', p_msg; END IF;
END $fn$;

DO $test$
DECLARE
  v_co uuid := '11111111-1111-1111-1111-111111111111';
  v_owner uuid := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1';
  v_mgr uuid := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2';
  v_a uuid := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3';
  v_b uuid := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4';
  v_cu_a uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbb1';
  v_cu_b uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbb2';
  v_cu_o uuid := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbb3';
  v_job_a uuid := 'cccccccc-cccc-cccc-cccc-ccccccccccc1';
  v_job_b uuid := 'cccccccc-cccc-cccc-cccc-ccccccccccc2';
  v_wo_a uuid := 'dddddddd-dddd-dddd-dddd-ddddddddddd1';
  v_wo_b uuid := 'dddddddd-dddd-dddd-dddd-ddddddddddd2';
  v jsonb;
  v_text text;
  v_id uuid;
  v_before int;
  v_name text;
BEGIN
  INSERT INTO auth.users(id, email) VALUES
    (v_owner, 'owner@example.com'), (v_mgr, 'manager@example.com'),
    (v_a, 'a@example.com'), (v_b, 'b@example.com');
  INSERT INTO public.gc_companies(id, name, phone, email, address, logo_path, setup_done, stripe_customer_id, subscription_status)
  VALUES (v_co, 'Northwind GC', '555-0199', 'office@northwind.test', '1 Main', 'gc/logo.png', true, 'cus_secret', 'active');
  INSERT INTO public.gc_profiles(id, gc_company_id, role, display_name, email) VALUES
    (v_owner, v_co, 'owner', 'Olivia Owner', 'owner@example.com'),
    (v_mgr, v_co, 'manager', 'Morgan Manager', 'manager@example.com'),
    (v_a, v_co, 'salesman', 'Avery Sales', 'a@example.com'),
    (v_b, v_co, 'salesman', 'Blair Sales', 'b@example.com');
  INSERT INTO public.gc_customers(id, gc_company_id, name, phone, created_by, assigned_to) VALUES
    (v_cu_a, v_co, 'Avery Customer', '555-1001', v_a, v_a),
    (v_cu_b, v_co, 'Blair Customer', '555-1002', v_b, v_b),
    (v_cu_o, v_co, 'Owner Customer', '555-1003', v_owner, v_owner);
  INSERT INTO public.gc_jobs(id, gc_company_id, customer_id, title, contract_amount, status, created_by, assigned_to) VALUES
    (v_job_a, v_co, v_cu_a, 'Avery roof', 18500, 'open', v_a, v_a),
    (v_job_b, v_co, v_cu_b, 'Blair gutters', 2900, 'approved', v_b, v_b);
  INSERT INTO public.work_orders(id, gc_company_id, gc_job_id, company_id, title, pay_amount, source) VALUES
    (v_wo_a, v_co, v_job_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'Avery siding', 3600, 'link'),
    (v_wo_b, v_co, v_job_b, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee2', 'Blair gutters', 1410, 'link');
  INSERT INTO public.gc_test_messages(work_order_id, contractor_id, body) VALUES
    (v_wo_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'sub pay is 3600 on Avery'),
    (v_wo_b, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee2', 'sub pay is 1410 on Blair'),
    (NULL, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'general thread mentions pay 9999');
  INSERT INTO public.gc_test_messages(work_order_id, contractor_id, body, kind, extra) VALUES
    (v_wo_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'Sent an invoice for $350.00', 'event', NULL),
    (v_wo_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'Marked the invoice paid', 'event', NULL),
    (v_wo_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'Approved the invoice', 'event', NULL),
    (v_wo_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'Sent the invoice back', 'event', NULL),
    (v_wo_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'Sent a work order: Avery siding', 'event', NULL),
    (v_wo_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'The dumpster is in the driveway', 'text', NULL),
    (v_wo_a, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1', 'See the attached invoice', 'text', '{"pay_amount":350,"invoice_number":"INV-9"}'::jsonb);

  -- Owner still receives pay and billing. The wrapper must not strip managers.
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_data();
  v_text := v::text;
  PERFORM public._assert(v_text LIKE '%pay_amount%', 'owner gc_data lost pay_amount');
  PERFORM public._assert(v_text LIKE '%INV-1042%', 'owner gc_data lost invoice number');
  PERFORM public._assert(v_text LIKE '%Avery Customer%' AND v_text LIKE '%Blair Customer%' AND v_text LIKE '%Owner Customer%', 'owner gc_data lost a customer');
  PERFORM public._assert((v->'jobs'->0 ? 'contract_amount') OR v_text LIKE '%18500%', 'owner gc_data lost contract price');
  v := public.gc_me();
  PERFORM public._assert(v ? 'billing', 'owner gc_me lost billing');
  PERFORM public._assert(v->'billing'->>'status' = 'active', 'owner billing status');
  PERFORM public._assert(v->'billing'->>'has_customer' = 'true', 'owner has_customer');
  PERFORM public._assert(v->'company'->>'phone' = '555-0199', 'owner company phone');
  PERFORM public._assert(v->'company'->>'salesman_messages' = 'false', 'messages default off');
  PERFORM public._assert(public.gc_my_role() = 'owner', 'gc_my_role owner');
  PERFORM public._assert(public.gc_is_manager_or_owner(), 'owner is manager or owner');

  -- Salesman direct calls.
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  PERFORM public._assert(public.gc_my_role() = 'salesman', 'gc_my_role salesman');
  PERFORM public._assert(NOT public.gc_is_manager_or_owner(), 'salesman is not manager');

  v := public.gc_data();
  v_text := v::text;
  PERFORM public._assert(position('pay_amount' in v_text) = 0, 'salesman gc_data contained pay_amount: ' || v_text);
  PERFORM public._assert(position('pay_request' in v_text) = 0, 'salesman gc_data contained pay_request');
  PERFORM public._assert(position('INV-1042' in v_text) = 0, 'salesman gc_data contained invoice number');
  PERFORM public._assert(position('955' in v_text) = 0, 'salesman gc_data contained invoice amount');
  PERFORM public._assert(position('3600' in v_text) = 0, 'salesman gc_data contained own job pay');
  PERFORM public._assert(position('1410' in v_text) = 0, 'salesman gc_data contained other job pay');
  PERFORM public._assert(position('stripe' in v_text) = 0, 'salesman gc_data contained stripe');
  PERFORM public._assert(position('Blair Customer' in v_text) = 0, 'salesman saw Blair customer');
  PERFORM public._assert(position('Owner Customer' in v_text) = 0, 'salesman saw owner customer');
  PERFORM public._assert(position('Blair gutters' in v_text) = 0, 'salesman saw Blair job');
  PERFORM public._assert(position('Avery Customer' in v_text) > 0, 'salesman missing own customer');
  PERFORM public._assert(position('Avery roof' in v_text) > 0, 'salesman missing own job');
  PERFORM public._assert(position('18500' in v_text) > 0, 'salesman missing contract price');
  PERFORM public._assert(position('Avery siding' in v_text) > 0, 'salesman missing own work order title');
  PERFORM public._assert(position('Blair' in v_text) = 0, 'salesman payload mentioned Blair');

  v := public.gc_me();
  v_text := v::text;
  PERFORM public._assert(NOT (v ? 'billing'), 'salesman gc_me included billing: ' || v_text);
  PERFORM public._assert(position('stripe' in v_text) = 0, 'salesman gc_me stripe');
  PERFORM public._assert(position('cus_secret' in v_text) = 0, 'salesman gc_me stripe id');
  PERFORM public._assert(position('trial_ends_at' in v_text) = 0, 'salesman gc_me trial');
  PERFORM public._assert(position('555-0199' in v_text) = 0, 'salesman gc_me company phone');
  PERFORM public._assert(position('office@northwind.test' in v_text) = 0, 'salesman gc_me company email');
  PERFORM public._assert(position('1 Main' in v_text) = 0, 'salesman gc_me company address');
  PERFORM public._assert(position('gc/logo.png' in v_text) = 0, 'salesman gc_me logo');
  PERFORM public._assert(v->'profile'->>'role' = 'salesman', 'salesman profile role');
  PERFORM public._assert(v->'company'->>'name' = 'Northwind GC', 'salesman company name');
  PERFORM public._assert(v->'company'->>'salesman_messages' = 'false', 'salesman sees the message flag only');

  v := public.gc_customer_save(v_cu_b, 'Stolen', '1', 'a@b.c', 'x', 'notes');
  PERFORM public._assert(v->>'error' = 'customer_not_found', 'salesman edited Blair customer: ' || v::text);
  PERFORM public._assert((SELECT name FROM public.gc_customers WHERE id = v_cu_b) = 'Blair Customer', 'Blair customer name changed');

  v := public.gc_customer_delete(v_cu_a);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman deleted own customer: ' || v::text);
  v := public.gc_customer_delete(v_cu_b);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman deleted Blair customer');
  PERFORM public._assert((SELECT count(*) FROM public.gc_customers) = 3, 'a customer was deleted');

  v := public.gc_job_delete(v_job_a);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman deleted a job');
  v := public.gc_job_save(v_job_b, v_cu_b, 'Hijack', NULL, NULL, NULL, 1, NULL, NULL);
  PERFORM public._assert(v->>'error' = 'job_not_found', 'salesman edited Blair job: ' || v::text);
  v := public.gc_job_save(NULL, v_cu_b, 'Using Blair customer', NULL, NULL, NULL, 10, NULL, NULL);
  PERFORM public._assert(v->>'error' = 'customer_not_found', 'salesman created a job on Blair customer');

  v := public.gc_job_save(NULL, v_cu_a, 'Avery extra', NULL, NULL, NULL, 4200, NULL, NULL);
  PERFORM public._assert(v->>'ok' = 'true', 'salesman could not create own job: ' || v::text);
  v_id := (v->>'id')::uuid;
  PERFORM public._assert((SELECT created_by FROM public.gc_jobs WHERE id = v_id) = v_a, 'created_by not stamped');
  PERFORM public._assert((SELECT assigned_to FROM public.gc_jobs WHERE id = v_id) = v_a, 'assigned_to not stamped');
  PERFORM public._assert((SELECT contract_amount FROM public.gc_jobs WHERE id = v_id) = 4200, 'contract not saved');

  v := public.gc_job_set(v_job_a, 'complete', NULL, NULL);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman changed status: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_a) = 'open', 'status changed');
  v := public.gc_job_set(v_job_a, NULL, '[{"text":"Measure","done":false}]'::jsonb, NULL);
  PERFORM public._assert(v->>'ok' = 'true', 'salesman could not edit checklist: ' || v::text);

  v := public.gc_job_send_to_production(v_job_a);
  PERFORM public._assert(v->>'error' = 'job_not_approved', 'send before approved: ' || v::text);
  v := public.gc_job_send_to_production(v_job_b);
  PERFORM public._assert(v->>'error' = 'job_not_found', 'salesman sent Blair job: ' || v::text);

  SELECT count(*) INTO v_before FROM public.work_orders;
  v := public.gc_wo_save(NULL, NULL, 'Sneak pay', 'addr', 'scope', '[]'::jsonb, '[]'::jsonb, 7777, NULL, v_job_a);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman gc_wo_save: ' || v::text);
  PERFORM public._assert(position('7777' in v::text) = 0, 'salesman gc_wo_save echoed pay');
  PERFORM public._assert((SELECT count(*) FROM public.work_orders) = v_before, 'work order inserted');
  v := public.gc_wo_cancel(v_wo_a);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman gc_wo_cancel');
  v := public.gc_pay_set(v_wo_a, 'approved');
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman gc_pay_set: ' || v::text);
  PERFORM public._assert(position('955' in v::text) = 0, 'gc_pay_set leaked amount');

  v := public.gc_profile_save('Renamed Co', 'Avery', '555-0000', 'new@co.test', 'secret addr', NULL, true);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman saved company settings');
  PERFORM public._assert((SELECT name FROM public.gc_companies WHERE id = v_co) = 'Northwind GC', 'company renamed');
  v := public.gc_connect('ABCD1234');
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman gc_connect');
  v := public.gc_connect_code_get(false);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman connect code: ' || v::text);
  PERFORM public._assert(position('ABCD1234' in v::text) = 0, 'connect code leaked');
  v := public.gc_link_claim('ABCD1234');
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman link claim');
  v := public.gc_unlink('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeee1');
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman unlink');
  v := public.gc_signup('Other Co', 'Avery');
  PERFORM public._assert(v->>'error' = 'already_has_company', 'salesman signup: ' || v::text);

  v := public.gc_team_list();
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman team list: ' || v::text);
  PERFORM public._assert(position('owner@example.com' in v::text) = 0, 'team list leaked email');
  v := public.gc_team_create_invite('salesman');
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman created invite');
  v := public.gc_assign_rep('customer', v_cu_o, v_a);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman assigned a rep');
  v := public.gc_set_salesman_messages(true);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman flipped message setting');
  PERFORM public._assert((SELECT salesman_messages FROM public.gc_companies WHERE id = v_co) = false, 'setting flipped');

  v := public.gc_msg_overview();
  PERFORM public._assert(v->'threads' = '[]'::jsonb, 'salesman saw threads while setting off: ' || v::text);
  PERFORM public._assert(position('3600' in v::text) = 0 AND position('9999' in v::text) = 0, 'overview leaked pay text');
  v := public.gc_msg_list(NULL, v_wo_a);
  PERFORM public._assert(v->'messages' = '[]'::jsonb, 'salesman read own job messages while off: ' || v::text);
  v := public.gc_msg_list(NULL, v_wo_b);
  PERFORM public._assert(v->'messages' = '[]'::jsonb, 'salesman read Blair messages');
  v := public.gc_msg_send(NULL, v_wo_a, 'hello', '[]'::jsonb);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman sent while messages off');
  PERFORM public._assert((SELECT count(*) FROM public.gc_test_messages WHERE body = 'hello') = 0, 'message inserted');

  -- Owner turns messages on. Avery sees Avery's thread only.
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_set_salesman_messages(true);
  PERFORM public._assert(v->>'salesman_messages' = 'true', 'owner could not enable messages');
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_msg_overview();
  v_text := v::text;
  PERFORM public._assert(position('The dumpster is in the driveway' in v_text) > 0, 'salesman missing the latest visible line on their job: ' || v_text);
  PERFORM public._assert(position('1410' in v_text) = 0, 'salesman saw Blair thread');
  PERFORM public._assert(position('9999' in v_text) = 0, 'salesman saw the general thread');
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_msg_list(NULL, v_wo_a);
  PERFORM public._assert(position('Sent an invoice for $350.00' in v::text) > 0, 'owner lost the invoice event');
  PERFORM public._assert(position('Marked the invoice paid' in v::text) > 0, 'owner lost the paid event');
  PERFORM public._assert(position('pay_amount' in v::text) > 0, 'owner lost pay metadata on a message');
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_msg_overview();
  v_text := v::text;
  PERFORM public._assert(position('$350' in v_text) = 0, 'salesman overview showed an invoice amount: ' || v_text);
  PERFORM public._assert(position('Marked the invoice paid' in v_text) = 0, 'salesman overview showed a pay event');
  PERFORM public._assert(position('Approved the invoice' in v_text) = 0, 'salesman overview showed an invoice approval');
  v := public.gc_msg_list(NULL, v_wo_a);
  PERFORM public._assert(position('sub pay is 3600' in v::text) > 0, 'own messages hidden after opt-in');
  PERFORM public._assert(position('The dumpster is in the driveway' in v::text) > 0, 'human text hidden: ' || v::text);
  PERFORM public._assert(position('Sent a work order: Avery siding' in v::text) > 0, 'work-order event hidden');
  PERFORM public._assert(position('Sent an invoice' in v::text) = 0, 'salesman received an invoice event: ' || v::text);
  PERFORM public._assert(position('Marked the invoice paid' in v::text) = 0, 'salesman received a paid event');
  PERFORM public._assert(position('Approved the invoice' in v::text) = 0, 'salesman received an invoice approval');
  PERFORM public._assert(position('Sent the invoice back' in v::text) = 0, 'salesman received an invoice return');
  PERFORM public._assert(position('$350' in v::text) = 0, 'salesman received an invoice amount');
  PERFORM public._assert(position('pay_amount' in v::text) = 0, 'salesman received pay metadata');
  PERFORM public._assert(position('INV-9' in v::text) = 0, 'salesman received an invoice number');
  PERFORM public._assert(position('See the attached invoice' in v::text) = 0, 'metadata row was not dropped');
  v := public.gc_msg_list(NULL, v_wo_b);
  PERFORM public._assert(v->'messages' = '[]'::jsonb, 'Blair messages returned after opt-in: ' || v::text);
  v := public.gc_msg_list(NULL, NULL);
  PERFORM public._assert(v->'messages' = '[]'::jsonb, 'general thread returned');
  v := public.gc_msg_send(NULL, v_wo_b, 'nope', '[]'::jsonb);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'salesman sent on Blair job');

  -- Manager cannot promote or remove a manager. Owner can. Seat lock is used by invite create.
  PERFORM set_config('request.jwt.claim.sub', v_mgr::text, true);
  PERFORM public._assert(public.gc_is_manager_or_owner(), 'manager helper');
  v := public.gc_team_create_invite('manager');
  PERFORM public._assert(v->>'error' = 'not_allowed', 'manager invited a manager');
  v := public.gc_team_set_role(v_mgr, 'salesman');
  PERFORM public._assert(v->>'error' = 'cannot_change_self', 'manager changed self');
  -- Morgan cannot change Olivia, and cannot change another manager. Use owner as the target for not_found.
  v := public.gc_team_set_role(v_owner, 'salesman');
  PERFORM public._assert(v->>'error' = 'not_found', 'manager changed the owner: ' || v::text);
  v := public.gc_team_remove_member(v_owner);
  PERFORM public._assert(v->>'error' = 'not_found', 'manager removed the owner');
  v := public.gc_team_create_invite('salesman');
  PERFORM public._assert(v->>'ok' = 'true' AND length(v->>'code') = 10, 'manager could not invite a salesman: ' || v::text);
  PERFORM public._assert((v->>'seats')::int = public.gc_seat_count(v_co), 'seat count mismatch');
  v := public.gc_assign_rep('customer', v_cu_o, v_b);
  PERFORM public._assert(v->>'ok' = 'true', 'manager could not assign rep');
  PERFORM set_config('request.jwt.claim.sub', v_b::text, true);
  v := public.gc_data();
  PERFORM public._assert(position('Owner Customer' in v::text) > 0, 'assignee cannot see the customer');
  PERFORM public._assert(position('Avery Customer' in v::text) = 0, 'assignee saw Avery customer');
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_data();
  PERFORM public._assert(position('Owner Customer' in v::text) = 0, 'Avery saw a customer assigned to Blair');

  -- Approved job can be sent by its salesman only.
  PERFORM set_config('request.jwt.claim.sub', v_b::text, true);
  v := public.gc_job_send_to_production(v_job_b);
  PERFORM public._assert(v->>'status' = 'sent_to_production', 'Blair could not send approved job: ' || v::text);
  PERFORM public._assert((SELECT status FROM public.gc_jobs WHERE id = v_job_b) = 'sent_to_production', 'status not stored');
  v := public.gc_job_send_to_production(v_job_b);
  PERFORM public._assert(v->>'error' = 'job_not_approved', 'second send should fail');

  -- Owner approves Avery's job through gc_job_set, then Avery sends it.
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_job_set(v_job_a, 'approved', NULL, NULL);
  PERFORM public._assert(v->>'ok' = 'true', 'owner could not approve: ' || v::text);
  v := public.gc_job_set(v_job_a, 'sent_to_production', NULL, NULL);
  PERFORM public._assert(v->>'ok' = 'true', 'owner gc_job_set refused the approved transition: ' || v::text);
  -- Put it back to approved so the dedicated function is what Avery uses.
  UPDATE public.gc_jobs SET status = 'approved' WHERE id = v_job_a;
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  v := public.gc_job_send_to_production(v_job_a);
  PERFORM public._assert(v->>'status' = 'sent_to_production', 'Avery send: ' || v::text);

  -- Hidden impl is not part of the API role.
  PERFORM set_config('request.jwt.claim.sub', v_a::text, true);
  BEGIN
    EXECUTE 'SET LOCAL ROLE authenticated';
    BEGIN
      PERFORM public.gc_data_impl();
      RAISE EXCEPTION 'ASSERT FAILED: authenticated executed gc_data_impl';
    EXCEPTION WHEN insufficient_privilege THEN
      NULL;
    END;
    v := public.gc_data();
    PERFORM public._assert(position('pay_amount' in v::text) = 0, 'authenticated gc_data still had pay');
    BEGIN
      PERFORM public._assert((SELECT count(*) FROM public.gc_customers) = 0, 'direct customer read returned rows');
    EXCEPTION WHEN insufficient_privilege THEN
      NULL; -- no table grant, which also blocks the read
    END;
    EXECUTE 'RESET ROLE';
  END;

  -- Join uses one code once. Peek works with no login.
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_team_create_invite('manager');
  PERFORM public._assert(v->>'ok' = 'true', 'owner invite manager');
  v_name := v->>'code';
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v := public.gc_team_invite_peek(v_name);
  PERFORM public._assert(v->>'company_name' = 'Northwind GC' AND v->>'role' = 'manager', 'peek: ' || v::text);
  PERFORM public._assert(position('cus_secret' in v::text) = 0, 'peek leaked billing');
  v_id := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa5';
  INSERT INTO auth.users(id, email) VALUES (v_id, 'new@example.com');
  PERFORM set_config('request.jwt.claim.sub', v_id::text, true);
  v := public.gc_team_join(v_name, 'New Manager');
  PERFORM public._assert(v->>'ok' = 'true' AND v->>'role' = 'manager', 'join: ' || v::text);
  v := public.gc_team_join(v_name, 'New Manager');
  PERFORM public._assert(v->>'error' = 'already_has_company', 'second join by the same login: ' || v::text);
  PERFORM set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6', true);
  INSERT INTO auth.users(id, email) VALUES ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6', 'other@example.com');
  v := public.gc_team_join(v_name, 'Other');
  PERFORM public._assert(v->>'error' = 'invalid_team_code', 'invite reused: ' || v::text);

  -- A manager still cannot remove the manager who just joined. The owner can.
  PERFORM set_config('request.jwt.claim.sub', v_mgr::text, true);
  v := public.gc_team_remove_member(v_id);
  PERFORM public._assert(v->>'error' = 'not_allowed', 'manager removed a manager: ' || v::text);
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  v := public.gc_team_remove_member(v_id);
  PERFORM public._assert(v->>'ok' = 'true', 'owner could not remove a manager: ' || v::text);
  PERFORM public._assert(NOT EXISTS (SELECT 1 FROM public.gc_profiles WHERE id = v_id), 'manager profile remains');
END
$test$;
