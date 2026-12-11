-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake pastes this file into the Supabase SQL editor and runs it by hand.
-- Nothing here was executed against production (uirtgwirsaddtolzahjx) or
-- staging, and it does not call Stripe or Resend. Subbit sends no email.
-- =============================================================================
--
-- Follow-up for a database that already ran sql/gc-estimate-esign.sql.
-- A fresh database runs that file only and skips this one. The same changes
-- are already in sql/gc-estimate-esign.sql.
--
-- A public signature no longer replaces an existing contract price, and it
-- does not touch a job that is already Won or already has an accepted
-- estimate. Saving an estimate with the same lines, notes, and money does
-- not bump the version. A save locks the estimate row and refuses an
-- accepted or declined one, so it cannot race an accept. A public accept
-- returns only ok, already, accepted_at, signer_name, or an error. A drawn
-- signature that is not a readable PNG is refused. A salesman's message
-- preview takes its text, sender, and time from the same latest visible row.
-- Idempotent. Keep BEGIN and COMMIT. Paste it again if an earlier copy of
-- this file is already on the database.

BEGIN;

SET LOCAL lock_timeout = '8s';
SET LOCAL statement_timeout = '120s';

DO $pre$
BEGIN
  IF to_regprocedure('public.gc_estimate_public_accept(text, text, text, boolean)') IS NULL
     OR to_regprocedure('public.gc_estimate_save(uuid, uuid, uuid, text, numeric, numeric, jsonb)') IS NULL
     OR to_regprocedure('public.gc_msg_overview()') IS NULL THEN
    RAISE EXCEPTION 'Run sql/gc-estimate-esign.sql before sql/gc-estimate-esign-fixes.sql.';
  END IF;
END
$pre$;

ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS contract_unchanged boolean NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION public.gc_signature_png(p_sig text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO public
AS $fn$
DECLARE
  v text := btrim(coalesce(p_sig, ''));
  v_b64 text;
  v_bytes bytea;
BEGIN
  IF v = '' THEN RETURN NULL; END IF;
  IF length(v) > 280000 THEN RETURN NULL; END IF;
  IF v !~ '^data:image/png;base64,[A-Za-z0-9+/]+={0,2}$' THEN RETURN NULL; END IF;
  v_b64 := substring(v FROM '^data:image/png;base64,(.*)$');
  BEGIN
    v_bytes := decode(v_b64, 'base64');
  EXCEPTION WHEN OTHERS THEN
    RETURN NULL;
  END;
  IF octet_length(v_bytes) < 8 OR octet_length(v_bytes) > 204800 THEN RETURN NULL; END IF;
  IF substring(v_bytes FROM 1 FOR 8) <> decode('89504e470d0a1a0a', 'hex') THEN RETURN NULL; END IF;
  RETURN v;
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_company_zone(p_company uuid)
RETURNS text
LANGUAGE plpgsql
STABLE
SET search_path TO public
AS $fn$
DECLARE
  v text;
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'gc_companies' AND column_name = 'time_zone'
  ) THEN
    EXECUTE 'SELECT NULLIF(btrim(time_zone), '''') FROM public.gc_companies WHERE id = $1'
      INTO v USING p_company;
  END IF;
  RETURN coalesce(v, 'America/Chicago');
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_public_payload(p_link public.gc_estimate_links)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  e public.gc_estimates;
  v_customer text;
  v_company text;
  v_logo text;
  v_lines jsonb;
  v_newer boolean;
BEGIN
  SELECT * INTO e FROM public.gc_estimates WHERE id = p_link.estimate_id;
  IF e.id IS NULL THEN RETURN jsonb_build_object('error', 'invalid_link'); END IF;
  SELECT c.name INTO v_customer FROM public.gc_customers c WHERE c.id = e.customer_id;
  SELECT co.name, co.logo_path INTO v_company, v_logo FROM public.gc_companies co WHERE co.id = e.gc_company_id;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'description', l.description, 'qty', l.qty, 'unit', l.unit,
           'unit_price', l.unit_price, 'line_total', l.line_total
         ) ORDER BY l.position), '[]'::jsonb)
    INTO v_lines
  FROM public.gc_estimate_lines l WHERE l.estimate_id = e.id;
  v_newer := e.version IS DISTINCT FROM p_link.version;
  RETURN jsonb_build_object(
    'ok', true,
    'newer', v_newer,
    'can_sign', (NOT v_newer) AND e.status IN ('draft', 'sent'),
    'company_name', v_company,
    'logo_path', v_logo,
    'customer_name', v_customer,
    'number', e.number,
    'notes', e.notes,
    'subtotal', e.subtotal,
    'tax_percent', e.tax_percent,
    'tax_amount', e.tax_amount,
    'discount_amount', e.discount_amount,
    'total', e.total,
    'lines', coalesce(v_lines, '[]'::jsonb),
    'status', e.status,
    'signer_name', e.signer_name,
    'signed_at', e.signed_at,
    'signature_data', e.signature_data,
    'accepted_total', e.accepted_total,
    'decline_reason', e.decline_reason,
    'declined_at', e.declined_at,
    'viewed_at', p_link.viewed_at,
    'time_zone', public.gc_company_zone(e.gc_company_id)
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_public_open(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public, extensions
AS $fn$
DECLARE
  v_link public.gc_estimate_links;
  v_body jsonb;
BEGIN
  v_link := public.gc_link_find(p_token);
  IF v_link IS NULL THEN RETURN public.gc_link_miss(); END IF;
  IF v_link.revoked_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'revoked'); END IF;
  IF v_link.expires_at <= now() THEN RETURN jsonb_build_object('error', 'expired'); END IF;
  IF v_link.viewed_at IS NULL THEN
    v_link.viewed_at := now();
    UPDATE public.gc_estimate_links SET viewed_at = v_link.viewed_at WHERE id = v_link.id;
  END IF;
  v_body := public.gc_estimate_public_payload(v_link);
  RETURN v_body;
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_public_accept(
  p_token text, p_name text, p_signature text, p_agree boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public, extensions
AS $fn$
DECLARE
  v_link public.gc_estimate_links;
  e public.gc_estimates;
  v_status text;
  v_contract numeric;
  v_apply boolean := false;
  v_meta record;
  v_at timestamptz;
  v_name text := btrim(coalesce(p_name, ''));
  v_sig text := public.gc_signature_png(p_signature);
BEGIN
  v_link := public.gc_link_find(p_token);
  IF v_link IS NULL THEN RETURN public.gc_link_miss(); END IF;
  IF v_link.revoked_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'revoked'); END IF;
  IF v_link.expires_at <= now() THEN RETURN jsonb_build_object('error', 'expired'); END IF;
  -- Lock the estimate before reading its total, so a save cannot change the
  -- lines underneath this signature.
  SELECT * INTO e FROM public.gc_estimates WHERE id = v_link.estimate_id FOR UPDATE;
  IF e.id IS NULL THEN RETURN jsonb_build_object('error', 'invalid_link'); END IF;
  IF e.version IS DISTINCT FROM v_link.version THEN
    RETURN jsonb_build_object('error', 'newer_version');
  END IF;
  IF e.status = 'accepted' THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'accepted_at', e.accepted_at, 'signer_name', e.signer_name);
  END IF;
  IF e.status = 'declined' THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
  IF coalesce(p_agree, false) IS NOT TRUE THEN RETURN jsonb_build_object('error', 'agree_required'); END IF;
  IF v_name !~ '\S\s+\S' OR length(v_name) > 120 THEN RETURN jsonb_build_object('error', 'name_required'); END IF;
  IF nullif(btrim(coalesce(p_signature, '')), '') IS NOT NULL AND v_sig IS NULL THEN
    RETURN jsonb_build_object('error', 'bad_signature');
  END IF;
  IF e.job_id IS NOT NULL THEN
    SELECT j.status, j.contract_amount INTO v_status, v_contract
    FROM public.gc_jobs j WHERE j.id = e.job_id FOR UPDATE;
  END IF;
  -- Won, a price already set, or another accepted estimate: record the
  -- signature and leave the job alone. Only a blank sales-stage job moves.
  v_apply := e.job_id IS NOT NULL
    AND (v_status IS NULL OR btrim(v_status) = ''
         OR v_status IN ('open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent'))
    AND v_contract IS NULL
    AND NOT EXISTS (
      SELECT 1 FROM public.gc_estimates o
      WHERE o.job_id = e.job_id AND o.id <> e.id AND o.status = 'accepted'
    );
  SELECT * INTO v_meta FROM public.gc_link_client();
  v_at := now();
  UPDATE public.gc_estimates SET
    status = 'accepted',
    accepted_at = v_at,
    signed_at = v_at,
    signer_name = v_name,
    signature_data = v_sig,
    signer_ip = v_meta.ip,
    signer_ua = v_meta.ua,
    accepted_total = e.total,
    contract_unchanged = NOT v_apply,
    updated_at = v_at
  WHERE id = e.id AND status IN ('draft', 'sent');
  IF NOT FOUND THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
  IF v_apply THEN
    UPDATE public.gc_jobs
      SET contract_amount = e.total, status = 'approved', updated_at = v_at
      WHERE id = e.job_id;
  END IF;
  RETURN jsonb_build_object('ok', true, 'accepted_at', v_at, 'signer_name', v_name);
END
$fn$;
CREATE OR REPLACE FUNCTION public.gc_estimate_share_status(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  e public.gc_estimates;
  v_link public.gc_estimate_links;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  SELECT * INTO e FROM public.gc_estimates WHERE id = p_id;
  SELECT * INTO v_link FROM public.gc_estimate_links
   WHERE estimate_id = p_id AND revoked_at IS NULL
   ORDER BY created_at DESC LIMIT 1;
  RETURN jsonb_build_object(
    'ok', true,
    'active', v_link.id IS NOT NULL AND v_link.expires_at > now(),
    'expires_at', v_link.expires_at,
    'viewed_at', v_link.viewed_at,
    'link_version', v_link.version,
    'version', e.version,
    'newer', v_link.id IS NOT NULL AND e.version IS DISTINCT FROM v_link.version,
    'signer_name', e.signer_name,
    'signed_at', e.signed_at,
    'accepted_total', e.accepted_total,
    'signature_data', e.signature_data,
    'decline_reason', e.decline_reason,
    'declined_at', e.declined_at,
    'status', e.status,
    'contract_unchanged', coalesce(e.contract_unchanged, false),
    'time_zone', public.gc_company_zone(e.gc_company_id)
  );
END
$fn$;

-- Same lines, notes, and money do not rewrite the lines, so the version stays
CREATE OR REPLACE FUNCTION public.gc_estimate_save(
  p_id uuid,
  p_customer_id uuid,
  p_job_id uuid,
  p_notes text,
  p_tax_percent numeric,
  p_discount numeric,
  p_lines jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  v_gc uuid := public.gc_company_id();
  v_calc jsonb;
  v_id uuid;
  v_status text;
  v_number text;
  v_seq integer;
  v_same boolean := false;
  line jsonb;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF coalesce(length(p_notes), 0) > 6000 THEN RETURN jsonb_build_object('error', 'too_long'); END IF;
  IF p_job_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.gc_jobs j WHERE j.id = p_job_id AND j.gc_company_id = v_gc
  ) THEN
    RETURN jsonb_build_object('error', 'job_not_found');
  END IF;
  IF p_customer_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.gc_customers c WHERE c.id = p_customer_id AND c.gc_company_id = v_gc
  ) THEN
    RETURN jsonb_build_object('error', 'customer_not_found');
  END IF;
  IF NOT public.gc_is_manager_or_owner() THEN
    IF NOT public.gc_salesman_sees_job(p_job_id) THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
    IF NOT public.gc_salesman_sees_customer(p_customer_id) THEN RETURN jsonb_build_object('error', 'customer_not_found'); END IF;
  END IF;
  v_calc := public.gc_estimate_calc(p_lines, p_tax_percent, p_discount);
  IF v_calc ? 'error' THEN RETURN v_calc; END IF;
  IF p_id IS NULL THEN
    UPDATE public.gc_companies
      SET estimate_seq = estimate_seq + 1
      WHERE id = v_gc
      RETURNING estimate_seq INTO v_seq;
    v_number := 'EST-' || lpad(v_seq::text, 4, '0');
    INSERT INTO public.gc_estimates (
      gc_company_id, customer_id, job_id, number, status, notes,
      tax_percent, discount_amount, subtotal, tax_amount, total, created_by
    ) VALUES (
      v_gc, p_customer_id, p_job_id, v_number, 'draft', nullif(btrim(coalesce(p_notes, '')), ''),
      nullif(v_calc->>'tax_percent', '0')::numeric,
      nullif(v_calc->>'discount_amount', '0')::numeric,
      (v_calc->>'subtotal')::numeric,
      (v_calc->>'tax_amount')::numeric,
      (v_calc->>'total')::numeric,
      auth.uid()
    ) RETURNING id INTO v_id;
  ELSE
    IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
    SELECT status, number INTO v_status, v_number
    FROM public.gc_estimates
    WHERE id = p_id AND gc_company_id = v_gc
    FOR UPDATE;
    IF NOT FOUND THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
    IF v_status NOT IN ('draft', 'sent') THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
    SELECT NOT EXISTS (
      SELECT 1
      FROM (
        SELECT l.position, l.description, l.qty, coalesce(l.unit, '') AS unit, l.unit_price, l.line_total
        FROM public.gc_estimate_lines l WHERE l.estimate_id = p_id
      ) o
      FULL JOIN (
        SELECT (elem->>'position')::integer AS position,
               elem->>'description' AS description,
               (elem->>'qty')::numeric AS qty,
               coalesce(elem->>'unit', '') AS unit,
               (elem->>'unit_price')::numeric AS unit_price,
               (elem->>'line_total')::numeric AS line_total
        FROM jsonb_array_elements(v_calc->'lines') elem
      ) n ON n.position = o.position
      WHERE o.position IS NULL OR n.position IS NULL
         OR o.description IS DISTINCT FROM n.description
         OR o.qty IS DISTINCT FROM n.qty
         OR o.unit IS DISTINCT FROM n.unit
         OR o.unit_price IS DISTINCT FROM n.unit_price
         OR o.line_total IS DISTINCT FROM n.line_total
    ) INTO v_same;
    UPDATE public.gc_estimates SET
      customer_id = p_customer_id,
      job_id = p_job_id,
      notes = nullif(btrim(coalesce(p_notes, '')), ''),
      tax_percent = nullif(v_calc->>'tax_percent', '0')::numeric,
      discount_amount = nullif(v_calc->>'discount_amount', '0')::numeric,
      subtotal = (v_calc->>'subtotal')::numeric,
      tax_amount = (v_calc->>'tax_amount')::numeric,
      total = (v_calc->>'total')::numeric,
      updated_at = now()
    WHERE id = p_id AND gc_company_id = v_gc
      AND status NOT IN ('accepted', 'declined')
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
    IF v_same THEN
      RETURN jsonb_build_object(
        'ok', true, 'id', v_id, 'number', v_number,
        'subtotal', v_calc->'subtotal', 'discount_amount', v_calc->'discount_amount',
        'tax_percent', v_calc->'tax_percent', 'tax_amount', v_calc->'tax_amount',
        'total', v_calc->'total'
      );
    END IF;
    DELETE FROM public.gc_estimate_lines WHERE estimate_id = v_id;
  END IF;
  FOR line IN SELECT value FROM jsonb_array_elements(v_calc->'lines') LOOP
    INSERT INTO public.gc_estimate_lines (estimate_id, position, description, qty, unit, unit_price, line_total)
    VALUES (
      v_id, (line->>'position')::integer, line->>'description',
      (line->>'qty')::numeric, line->>'unit',
      (line->>'unit_price')::numeric, (line->>'line_total')::numeric
    );
  END LOOP;
  RETURN jsonb_build_object(
    'ok', true, 'id', v_id, 'number', v_number,
    'subtotal', v_calc->'subtotal', 'discount_amount', v_calc->'discount_amount',
    'tax_percent', v_calc->'tax_percent', 'tax_amount', v_calc->'tax_amount',
    'total', v_calc->'total'
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_get(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  e public.gc_estimates;
  v_lines jsonb;
  v_customer text;
  v_job text;
  v_contract numeric;
  v_company text;
  v_logo text;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  SELECT * INTO e FROM public.gc_estimates WHERE id = p_id;
  SELECT c.name INTO v_customer FROM public.gc_customers c WHERE c.id = e.customer_id;
  SELECT j.title, j.contract_amount INTO v_job, v_contract FROM public.gc_jobs j WHERE j.id = e.job_id;
  SELECT co.name, co.logo_path INTO v_company, v_logo FROM public.gc_companies co WHERE co.id = e.gc_company_id;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'position', l.position, 'description', l.description, 'qty', l.qty,
           'unit', l.unit, 'unit_price', l.unit_price, 'line_total', l.line_total
         ) ORDER BY l.position), '[]'::jsonb)
    INTO v_lines
  FROM public.gc_estimate_lines l WHERE l.estimate_id = e.id;
  RETURN jsonb_build_object(
    'ok', true,
    'estimate', jsonb_build_object(
      'id', e.id, 'number', e.number, 'status', e.status,
      'customer_id', e.customer_id, 'customer_name', v_customer,
      'job_id', e.job_id, 'job_title', v_job, 'job_contract_amount', v_contract,
      'company_name', v_company, 'logo_path', v_logo, 'notes', e.notes,
      'tax_percent', e.tax_percent, 'discount_amount', e.discount_amount,
      'subtotal', e.subtotal, 'tax_amount', e.tax_amount, 'total', e.total,
      'lines', coalesce(v_lines, '[]'::jsonb),
      'sent_at', e.sent_at, 'accepted_at', e.accepted_at, 'declined_at', e.declined_at,
      'updated_at', e.updated_at,
      'signer_name', e.signer_name, 'signed_at', e.signed_at,
      'signature_data', e.signature_data,
      'contract_unchanged', coalesce(e.contract_unchanged, false),
      'time_zone', public.gc_company_zone(e.gc_company_id)
    )
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_accept(p_id uuid, p_replace boolean DEFAULT false, p_keep_job boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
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
  -- Lock before reading the total, the same row gc_estimate_save locks.
  SELECT * INTO e FROM public.gc_estimates WHERE id = p_id FOR UPDATE;
  IF e.status = 'accepted' AND coalesce(e.contract_unchanged, false) AND coalesce(p_replace, false) THEN
    IF e.job_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
    SELECT j.contract_amount, j.status INTO v_contract, v_job_status
    FROM public.gc_jobs j
    WHERE j.id = e.job_id AND j.gc_company_id = e.gc_company_id
    FOR UPDATE;
    IF NOT FOUND THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
    v_sales := v_job_status IS NULL OR btrim(v_job_status) = ''
      OR v_job_status IN ('open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved');
    IF NOT v_sales THEN RETURN jsonb_build_object('error', 'job_past_sales'); END IF;
    UPDATE public.gc_jobs
      SET contract_amount = e.total, status = 'approved', updated_at = now()
      WHERE id = e.job_id
      RETURNING id INTO v_job;
    UPDATE public.gc_estimates SET contract_unchanged = false, updated_at = now() WHERE id = e.id;
    RETURN jsonb_build_object('ok', true, 'id', e.id, 'job_id', v_job, 'status', 'approved', 'contract_amount', e.total);
  END IF;
  IF e.status NOT IN ('draft', 'sent') THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
  IF e.job_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  SELECT j.contract_amount, j.status INTO v_contract, v_job_status
  FROM public.gc_jobs j
  WHERE j.id = e.job_id AND j.gc_company_id = e.gc_company_id
  FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  IF coalesce(p_keep_job, false) THEN
    IF NOT public.gc_is_manager_or_owner() THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
    UPDATE public.gc_estimates
      SET status = 'accepted', accepted_at = now(), updated_at = now()
      WHERE id = e.id AND status IN ('draft', 'sent');
    IF NOT FOUND THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
    RETURN jsonb_build_object('ok', true, 'id', e.id, 'job_id', e.job_id, 'status', v_job_status, 'kept_job', true, 'contract_amount', v_contract);
  END IF;
  v_sales := v_job_status IS NULL OR btrim(v_job_status) = ''
    OR v_job_status IN ('open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved');
  IF NOT v_sales THEN RETURN jsonb_build_object('error', 'job_past_sales'); END IF;
  IF v_contract IS NOT NULL AND NOT coalesce(p_replace, false) THEN
    RETURN jsonb_build_object('error', 'contract_already_set', 'contract_amount', v_contract, 'total', e.total);
  END IF;
  UPDATE public.gc_estimates
    SET status = 'accepted', accepted_at = now(), updated_at = now()
    WHERE id = e.id AND status IN ('draft', 'sent');
  IF NOT FOUND THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
  UPDATE public.gc_jobs
    SET contract_amount = e.total, status = 'approved', updated_at = now()
    WHERE id = e.job_id
    RETURNING id INTO v_job;
  RETURN jsonb_build_object('ok', true, 'id', e.id, 'job_id', v_job, 'status', 'approved', 'contract_amount', e.total);
END
$fn$;

DROP FUNCTION IF EXISTS public.gc_salesman_visible_preview(uuid);

CREATE OR REPLACE FUNCTION public.gc_salesman_visible_preview(p_work_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_row jsonb;
BEGIN
  IF to_regclass('public.messages') IS NOT NULL AND to_regclass('public.msg_threads') IS NOT NULL THEN
    SELECT jsonb_build_object('body', coalesce(m.body, ''), 'side', coalesce(m.side, ''), 'at', m.created_at)
      INTO v_row
    FROM public.messages m
    JOIN public.msg_threads t ON t.id = m.thread_id
    WHERE t.gc_company_id = public.gc_company_id()
      AND t.work_order_id IS NOT DISTINCT FROM p_work_order_id
      AND NOT public.gc_message_leaks_pay(jsonb_build_object('body', m.body, 'kind', m.kind, 'photos', m.photos))
    ORDER BY m.created_at DESC
    LIMIT 1;
    IF v_row IS NOT NULL THEN RETURN v_row; END IF;
  END IF;
  IF to_regclass('public.gc_test_messages') IS NOT NULL THEN
    SELECT jsonb_build_object(
             'body', coalesce(m.body, ''),
             'side', coalesce(m.extra->>'side', ''),
             'at', NULLIF(m.extra->>'created_at', '')
           )
      INTO v_row
    FROM public.gc_test_messages m
    WHERE m.work_order_id IS NOT DISTINCT FROM p_work_order_id
      AND NOT public.gc_message_leaks_pay(
        jsonb_build_object('body', m.body, 'kind', coalesce(m.kind, 'text')) || coalesce(m.extra, '{}'::jsonb)
      )
    ORDER BY coalesce(NULLIF(m.extra->>'created_at', '')::timestamptz, '-infinity'::timestamptz) DESC, m.ctid DESC
    LIMIT 1;
    IF v_row IS NOT NULL THEN RETURN v_row; END IF;
  END IF;
  RETURN NULL;
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_msg_overview()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO public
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
  SELECT coalesce(jsonb_agg(patched ORDER BY ord), '[]'::jsonb)
    INTO v_threads
  FROM (
    SELECT ord,
           elem || jsonb_build_object(
             'last_text', coalesce(prev->>'body', ''),
             'last_side', coalesce(prev->>'side', ''),
             'last_at', prev->>'at'
           ) AS patched
    FROM (
      SELECT t.elem, t.ord, public.gc_salesman_visible_preview((t.elem->>'work_order_id')::uuid) AS prev
      FROM jsonb_array_elements(coalesce(v->'threads', '[]'::jsonb)) WITH ORDINALITY AS t(elem, ord)
      WHERE t.elem->>'work_order_id' IS NOT NULL
        AND public.gc_salesman_may_message((t.elem->>'work_order_id')::uuid)
    ) s
  ) q;
  RETURN jsonb_build_object('ok', true, 'threads', coalesce(v_threads, '[]'::jsonb));
END
$fn$;

REVOKE ALL ON FUNCTION public.gc_token_hash(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_signature_png(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_company_zone(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_salesman_visible_preview(uuid) FROM PUBLIC, anon, authenticated, service_role;

COMMIT;
