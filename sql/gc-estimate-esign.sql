-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake pastes this file into the Supabase SQL editor and runs it by hand.
-- Nothing here was executed against production (uirtgwirsaddtolzahjx) or
-- staging, and it does not call Stripe or Resend. Subbit sends no email.
-- =============================================================================
--
-- Customer link for an estimate. The link is a long random token. Only the
-- SHA-256 hash is stored. It expires in 30 days and can be revoked.
--
-- The token is bound to gc_estimates.version. Saving line items, or changing
-- the notes or the money, bumps that version. An old link then says a newer
-- version exists and cannot be signed. That is simpler than copying the
-- whole estimate onto the link.
--
-- Public reads and signatures go through SECURITY DEFINER functions that
-- take the token. Anon is not granted the tables or the staff functions.
-- A burst of unknown tokens is refused.
--
-- Run after sql/gc-sales-minor-fixes.sql. Idempotent. Keep BEGIN and COMMIT.
-- If a transaction is already open, delete those two lines and run it again.

BEGIN;

SET LOCAL lock_timeout = '8s';
SET LOCAL statement_timeout = '120s';

DO $pre$
BEGIN
  IF to_regclass('public.gc_estimates') IS NULL
     OR to_regprocedure('public.gc_estimate_visible(uuid)') IS NULL
     OR to_regprocedure('public.gc_estimate_gate()') IS NULL
     OR to_regprocedure('public.gc_is_manager_or_owner()') IS NULL THEN
    RAISE EXCEPTION 'Run sql/gc-estimates.sql and sql/gc-sales-minor-fixes.sql before sql/gc-estimate-esign.sql.';
  END IF;
END
$pre$;

DO $ext$
BEGIN
  CREATE EXTENSION IF NOT EXISTS pgcrypto;
EXCEPTION WHEN OTHERS THEN
  NULL;
END
$ext$;

ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS version integer NOT NULL DEFAULT 1;
ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS signer_name text;
ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS signature_data text;
ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS signed_at timestamptz;
ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS signer_ip text;
ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS signer_ua text;
ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS accepted_total numeric(12,2);
ALTER TABLE public.gc_estimates
  ADD COLUMN IF NOT EXISTS decline_reason text;

CREATE TABLE IF NOT EXISTS public.gc_estimate_links (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  estimate_id uuid NOT NULL REFERENCES public.gc_estimates(id) ON DELETE CASCADE,
  token_hash text NOT NULL,
  version integer NOT NULL,
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  viewed_at timestamptz,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS gc_estimate_links_hash_idx
  ON public.gc_estimate_links (token_hash);

CREATE TABLE IF NOT EXISTS public.gc_estimate_link_misses (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.gc_estimate_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gc_estimate_link_misses ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.gc_token_hash(p_token text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path TO public, extensions
AS $fn$
  SELECT encode(digest(convert_to(coalesce(p_token, ''), 'UTF8'), 'sha256'), 'hex');
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_bump_version()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO public
AS $fn$
BEGIN
  IF TG_OP = 'UPDATE' AND (
       NEW.notes IS DISTINCT FROM OLD.notes
    OR NEW.subtotal IS DISTINCT FROM OLD.subtotal
    OR NEW.tax_percent IS DISTINCT FROM OLD.tax_percent
    OR NEW.discount_amount IS DISTINCT FROM OLD.discount_amount
    OR NEW.tax_amount IS DISTINCT FROM OLD.tax_amount
    OR NEW.total IS DISTINCT FROM OLD.total
  ) THEN
    NEW.version := coalesce(OLD.version, 1) + 1;
  END IF;
  RETURN NEW;
END
$fn$;

DROP TRIGGER IF EXISTS gc_estimates_bump_version ON public.gc_estimates;
CREATE TRIGGER gc_estimates_bump_version
  BEFORE UPDATE OF notes, subtotal, tax_percent, discount_amount, tax_amount, total
  ON public.gc_estimates
  FOR EACH ROW EXECUTE FUNCTION public.gc_estimate_bump_version();

CREATE OR REPLACE FUNCTION public.gc_estimate_lines_bump()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_id uuid := COALESCE(NEW.estimate_id, OLD.estimate_id);
BEGIN
  UPDATE public.gc_estimates
    SET version = coalesce(version, 1) + 1
    WHERE id = v_id;
  RETURN NULL;
END
$fn$;

DROP TRIGGER IF EXISTS gc_estimate_lines_bump ON public.gc_estimate_lines;
CREATE TRIGGER gc_estimate_lines_bump
  AFTER INSERT OR UPDATE OR DELETE ON public.gc_estimate_lines
  FOR EACH ROW EXECUTE FUNCTION public.gc_estimate_lines_bump();

CREATE OR REPLACE FUNCTION public.gc_link_client()
RETURNS TABLE (ip text, ua text)
LANGUAGE plpgsql
STABLE
SET search_path TO public
AS $fn$
DECLARE
  h text;
  j jsonb;
BEGIN
  BEGIN
    h := current_setting('request.headers', true);
  EXCEPTION WHEN OTHERS THEN
    h := NULL;
  END;
  IF h IS NULL OR btrim(h) = '' THEN
    ip := NULL;
    ua := NULL;
    RETURN NEXT;
    RETURN;
  END IF;
  BEGIN
    j := h::jsonb;
  EXCEPTION WHEN OTHERS THEN
    ip := NULL;
    ua := NULL;
    RETURN NEXT;
    RETURN;
  END;
  ip := left(coalesce(j->>'x-forwarded-for', j->>'x-real-ip', ''), 80);
  ua := left(coalesce(j->>'user-agent', ''), 400);
  RETURN NEXT;
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_link_miss()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  n int;
BEGIN
  DELETE FROM public.gc_estimate_link_misses WHERE at < now() - interval '1 hour';
  SELECT count(*) INTO n FROM public.gc_estimate_link_misses WHERE at > now() - interval '1 minute';
  IF n >= 30 THEN RETURN jsonb_build_object('error', 'slow_down'); END IF;
  INSERT INTO public.gc_estimate_link_misses (at) VALUES (now());
  RETURN jsonb_build_object('error', 'invalid_link');
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_link_find(p_token text)
RETURNS public.gc_estimate_links
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO public, extensions
AS $fn$
DECLARE
  v_row public.gc_estimate_links;
  v_token text := btrim(coalesce(p_token, ''));
BEGIN
  IF v_token !~ '^[0-9a-fA-F]{64}$' THEN RETURN NULL; END IF;
  SELECT * INTO v_row FROM public.gc_estimate_links
   WHERE token_hash = public.gc_token_hash(lower(v_token));
  IF v_row.id IS NULL THEN RETURN NULL; END IF;
  RETURN v_row;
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
    'declined_at', e.declined_at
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
    UPDATE public.gc_estimate_links SET viewed_at = now() WHERE id = v_link.id;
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
  v_meta record;
  v_name text := btrim(coalesce(p_name, ''));
  v_sig text := nullif(btrim(coalesce(p_signature, '')), '');
BEGIN
  v_link := public.gc_link_find(p_token);
  IF v_link IS NULL THEN RETURN public.gc_link_miss(); END IF;
  IF v_link.revoked_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'revoked'); END IF;
  IF v_link.expires_at <= now() THEN RETURN jsonb_build_object('error', 'expired'); END IF;
  SELECT * INTO e FROM public.gc_estimates WHERE id = v_link.estimate_id FOR UPDATE;
  IF e.id IS NULL THEN RETURN jsonb_build_object('error', 'invalid_link'); END IF;
  IF e.version IS DISTINCT FROM v_link.version THEN
    RETURN jsonb_build_object('error', 'newer_version');
  END IF;
  IF e.status = 'accepted' THEN RETURN public.gc_estimate_public_payload(v_link) || jsonb_build_object('already', true); END IF;
  IF e.status = 'declined' THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
  IF coalesce(p_agree, false) IS NOT TRUE THEN RETURN jsonb_build_object('error', 'agree_required'); END IF;
  IF v_name !~ '\S\s+\S' OR length(v_name) > 120 THEN RETURN jsonb_build_object('error', 'name_required'); END IF;
  IF v_sig IS NOT NULL AND (v_sig !~ '^data:image/(png|jpeg);base64,' OR length(v_sig) > 200000) THEN
    RETURN jsonb_build_object('error', 'signature_invalid');
  END IF;
  SELECT j.status INTO v_status FROM public.gc_jobs j WHERE j.id = e.job_id FOR UPDATE;
  SELECT * INTO v_meta FROM public.gc_link_client();
  UPDATE public.gc_estimates SET
    status = 'accepted',
    accepted_at = now(),
    signed_at = now(),
    signer_name = v_name,
    signature_data = v_sig,
    signer_ip = v_meta.ip,
    signer_ua = v_meta.ua,
    accepted_total = e.total,
    updated_at = now()
  WHERE id = e.id;
  IF v_status IS NULL OR btrim(v_status) = ''
     OR v_status IN ('open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved') THEN
    UPDATE public.gc_jobs
      SET contract_amount = e.total, status = 'approved', updated_at = now()
      WHERE id = e.job_id;
  END IF;
  RETURN public.gc_estimate_public_payload(v_link) || jsonb_build_object('job_status', (
    SELECT status FROM public.gc_jobs WHERE id = e.job_id
  ));
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_public_decline(p_token text, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public, extensions
AS $fn$
DECLARE
  v_link public.gc_estimate_links;
  e public.gc_estimates;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
BEGIN
  v_link := public.gc_link_find(p_token);
  IF v_link IS NULL THEN RETURN public.gc_link_miss(); END IF;
  IF v_link.revoked_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'revoked'); END IF;
  IF v_link.expires_at <= now() THEN RETURN jsonb_build_object('error', 'expired'); END IF;
  SELECT * INTO e FROM public.gc_estimates WHERE id = v_link.estimate_id FOR UPDATE;
  IF e.id IS NULL THEN RETURN jsonb_build_object('error', 'invalid_link'); END IF;
  IF e.version IS DISTINCT FROM v_link.version THEN RETURN jsonb_build_object('error', 'newer_version'); END IF;
  IF e.status = 'accepted' THEN RETURN jsonb_build_object('error', 'estimate_locked'); END IF;
  IF e.status = 'declined' THEN RETURN public.gc_estimate_public_payload(v_link) || jsonb_build_object('already', true); END IF;
  IF v_reason IS NOT NULL AND length(v_reason) > 2000 THEN RETURN jsonb_build_object('error', 'too_long'); END IF;
  UPDATE public.gc_estimates SET
    status = 'declined',
    declined_at = now(),
    decline_reason = v_reason,
    updated_at = now()
  WHERE id = e.id;
  RETURN public.gc_estimate_public_payload(v_link);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_share_create(p_id uuid, p_days integer DEFAULT 30)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public, extensions
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  v_version integer;
  v_token text;
  v_days integer := coalesce(p_days, 30);
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  IF v_days < 1 OR v_days > 30 THEN RETURN jsonb_build_object('error', 'days_invalid'); END IF;
  SELECT version INTO v_version FROM public.gc_estimates WHERE id = p_id;
  IF v_version IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  UPDATE public.gc_estimate_links
    SET revoked_at = now()
    WHERE estimate_id = p_id AND revoked_at IS NULL;
  v_token := encode(gen_random_bytes(32), 'hex');
  INSERT INTO public.gc_estimate_links (estimate_id, token_hash, version, expires_at, created_by)
  VALUES (p_id, public.gc_token_hash(v_token), v_version, now() + make_interval(days => v_days), auth.uid());
  RETURN jsonb_build_object('ok', true, 'token', v_token, 'expires_at', now() + make_interval(days => v_days), 'version', v_version);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_estimate_share_revoke(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v jsonb := public.gc_estimate_gate();
  n int;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_estimate_visible(p_id) THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  UPDATE public.gc_estimate_links SET revoked_at = now()
   WHERE estimate_id = p_id AND revoked_at IS NULL;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('ok', true, 'revoked', n);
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
    'status', e.status
  );
END
$fn$;

REVOKE ALL ON FUNCTION public.gc_token_hash(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_estimate_bump_version() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_estimate_lines_bump() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_link_client() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_link_miss() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_link_find(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.gc_estimate_public_payload(public.gc_estimate_links) FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.gc_estimate_public_open(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.gc_estimate_public_accept(text, text, text, boolean) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.gc_estimate_public_decline(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.gc_estimate_public_open(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gc_estimate_public_accept(text, text, text, boolean) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gc_estimate_public_decline(text, text) TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.gc_estimate_share_create(uuid, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.gc_estimate_share_revoke(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.gc_estimate_share_status(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.gc_estimate_share_create(uuid, integer) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gc_estimate_share_revoke(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gc_estimate_share_status(uuid) TO authenticated, service_role;

REVOKE ALL ON TABLE public.gc_estimate_links FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.gc_estimate_link_misses FROM PUBLIC, anon, authenticated;

COMMIT;
