-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake pastes this file into the Supabase SQL editor and runs it by hand.
-- Nothing in this file has been executed against the production project
-- uirtgwirsaddtolzahjx, and it does not call Stripe or Resend.
-- =============================================================================
--
-- Follow-up for a database that already has sql/gc-sales-foundation.sql.
-- Paste this after that file. It is idempotent. A fresh database that runs
-- the updated gc-sales-foundation.sql does not need this file.
--
-- Salesmen who are allowed to read their job messages still do not receive
-- system or event lines about invoices, pay requests, payments, or pay
-- amounts, or any message row that carries pay or invoice fields. A normal
-- text message stays. Owners and managers are unchanged.

BEGIN;

SET LOCAL lock_timeout = '8s';
SET LOCAL statement_timeout = '120s';

CREATE OR REPLACE FUNCTION public.gc_text_leaks_pay(p text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public'
AS $fn$
  SELECT coalesce(p, '') ~* '(invoice|pay[[:space:]]*requests?|payments?|pay[[:space:]]*amounts?)'
      OR coalesce(p, '') ~ '\$[[:space:]]*[0-9]';
$fn$;

CREATE OR REPLACE FUNCTION public.gc_message_leaks_pay(p jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO 'public'
AS $fn$
BEGIN
  IF p IS NULL OR jsonb_typeof(p) <> 'object' THEN RETURN false; END IF;
  IF public.gc_strip_keys(p, public.gc_pay_keys()) IS DISTINCT FROM p THEN RETURN true; END IF;
  IF lower(coalesce(p->>'kind', '')) IN ('event', 'system')
     AND public.gc_text_leaks_pay(p->>'body') THEN
    RETURN true;
  END IF;
  RETURN false;
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_msg_list(p_contractor_id uuid, p_work_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
  v_rows jsonb;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF public.gc_my_role() = 'salesman' AND NOT public.gc_salesman_may_message(p_work_order_id) THEN
    RETURN jsonb_build_object('ok', true, 'can_send', false, 'messages', '[]'::jsonb);
  END IF;
  IF NOT public.gc_is_manager_or_owner() AND public.gc_my_role() IS DISTINCT FROM 'salesman' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  v := public.gc_msg_list_impl(p_contractor_id, p_work_order_id);
  IF v ? 'error' OR public.gc_is_manager_or_owner() OR public.gc_my_role() IS DISTINCT FROM 'salesman' THEN
    RETURN v;
  END IF;
  SELECT coalesce(jsonb_agg(elem ORDER BY ord), '[]'::jsonb)
    INTO v_rows
  FROM jsonb_array_elements(coalesce(v->'messages', '[]'::jsonb)) WITH ORDINALITY AS t(elem, ord)
  WHERE NOT public.gc_message_leaks_pay(t.elem);
  RETURN v || jsonb_build_object('messages', coalesce(v_rows, '[]'::jsonb));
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
           CASE WHEN public.gc_text_leaks_pay(elem->>'last_text')
                THEN elem || jsonb_build_object('last_text', '')
                ELSE elem END
           ORDER BY ord
         ), '[]'::jsonb)
    INTO v_threads
  FROM jsonb_array_elements(coalesce(v->'threads', '[]'::jsonb)) WITH ORDINALITY AS t(elem, ord)
  WHERE elem->>'work_order_id' IS NOT NULL
    AND public.gc_salesman_may_message((elem->>'work_order_id')::uuid);
  RETURN jsonb_build_object('ok', true, 'threads', coalesce(v_threads, '[]'::jsonb));
END
$fn$;

REVOKE ALL ON FUNCTION public.gc_text_leaks_pay(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_message_leaks_pay(jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_msg_list(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.gc_msg_overview() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.gc_msg_list(uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gc_msg_overview() TO authenticated, service_role;

COMMIT;
