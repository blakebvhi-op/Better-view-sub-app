-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake pastes this file into the Supabase SQL editor and runs it by hand.
-- Nothing in this file has been executed against the production project
-- uirtgwirsaddtolzahjx, and it does not call Stripe or Resend.
-- =============================================================================
--
-- Contractor sales foundation
-- ---------------------------
-- Adds a contractor team (owner, manager, salesman), assignment of a rep on
-- customers and jobs, and server-side role checks on every gc_* function the
-- contractor app calls. Hiding a button is not the control. A salesman who
-- calls a function directly still cannot receive another rep's customers,
-- subcontractor pay, pay requests, invoices, or company billing.
--
-- Run order
-- ---------
-- Run this file by itself, as one script, after the contractor tables and the
-- existing gc_* functions are already installed (gc_data, gc_me, gc_job_save,
-- gc_wo_save, gc_msg_*, and the rest). It does not replace
-- sql/bug02-job-link-no-overwrite.sql or sql/trial-from-launch.sql. Those
-- files touch different objects. Either can be applied before or after this
-- one.
--
-- The SQL editor runs the script in a transaction when you keep the BEGIN and
-- COMMIT below. If it reports that a transaction is already open, delete the
-- single BEGIN line and the single COMMIT line at the bottom and run the
-- file again. The script is idempotent: a failed attempt can be pasted again.
-- A database that already has an earlier copy of this file can paste
-- sql/gc-sales-foundation-qa.sql instead. That follow-up only replaces the
-- salesman message filter. A fresh database runs this file and skips the follow-up.
--
-- What this file expects to already exist (checked, then left in place)
-- ---------------------------------------------------------------------
-- Tables: gc_companies, gc_profiles, gc_customers, gc_jobs.
-- Functions, with these argument lists (read from staging subbit-staging on
-- 2026-12-08, not from production). If a signature differs, the script stops
-- and changes nothing:
--   gc_billing_ok()
--   gc_company_id()
--   gc_connect(text)
--   gc_connect_code_get(boolean)
--   gc_customer_delete(uuid)
--   gc_customer_save(uuid, text, text, text, text, text)
--   gc_data()
--   gc_job_delete(uuid)
--   gc_job_save(uuid, uuid, text, text, text, text, numeric, date, date)
--   gc_job_set(uuid, text, jsonb, jsonb)          -- replaced in full
--   gc_link_claim(text)
--   gc_me()
--   gc_msg_list(uuid, uuid)
--   gc_msg_overview()
--   gc_msg_send(uuid, uuid, text, jsonb)
--   gc_pay_set(uuid, text)
--   gc_profile_save(text, text, text, text, text, text, boolean)
--   gc_signup(text, text)
--   gc_unlink(uuid)
--   gc_wo_cancel(uuid)
--   gc_wo_save(uuid, uuid, text, text, text, jsonb, jsonb, numeric, date, uuid)
-- Helpers already used by those functions stay as they are:
--   _gc_clean_checklist(jsonb), _clean_photo_urls(jsonb), and the others.
--
-- Names the pipeline / schedule work must keep calling
-- ----------------------------------------------------
--   public.gc_my_role()                  -> text
--       The caller's gc_profiles.role: 'owner', 'manager', or 'salesman'.
--       NULL when the caller has no contractor profile. SECURITY DEFINER,
--       so it works from another SECURITY DEFINER function and from the API.
--   public.gc_is_manager_or_owner()      -> boolean
--       True only when gc_my_role() is 'owner' or 'manager'.
--   public.gc_job_send_to_production(p_id uuid) -> jsonb
--       Moves a job from status 'approved' to 'sent_to_production'.
--       A salesman may call it only for a job they created or are assigned to.
--       An owner or manager may call it for any job in the company.
--       Any other status returns {"error":"job_not_approved"}.
--       The pipeline screen adds the button. This file does not.
--
-- Seat counting (no limit yet)
-- ----------------------------
--   public.gc_seat_count(p_company uuid) -> integer
--       Profiles in the company, plus invites that are unused and unexpired.
--   public.gc_lock_company_seats(p_company uuid) -> integer
--       Locks that gc_companies row (SELECT ... FOR UPDATE) and returns
--       gc_seat_count. gc_team_create_invite and gc_team_join call it before
--       they take a seat, so two invites cannot both pass a future limit.
--   These two are not granted to the API. A later billing change should call
--   gc_lock_company_seats and, while that lock is held, reject the insert
--   when the count is over the limit. Do not count seats without the lock.
--
-- Salesman rules enforced in the functions
-- ----------------------------------------
--   Sees and edits customers and jobs they created or are assigned to, including
--   the contract price on those jobs. Can create customers and jobs.
--   Cannot delete anything.
--   Never receives pay_amount, pay_request, invoice fields, Stripe ids, or the
--   billing object from gc_me. Company phone, email, address, and logo are
--   company settings and are omitted from gc_me for a salesman.
--   Messages on their own jobs are returned only when gc_companies.salesman_messages
--   is true (default false). Other threads are not returned. Invoice, pay-request,
--   payment, and pay-amount events are still removed, and so is any message row
--   that carries pay or invoice fields. A normal text message stays.
--   Cannot connect subcontractors, save work orders, set pay, change company
--   settings, or manage the team.
--   Owner and manager keep the previous behavior, plus the new fields.
--
-- New API (all return jsonb with "error" set, same as the other gc_* functions)
-- -----------------------------------------------------------------------------
--   gc_team_invite_peek(p_code text)                  anon + authenticated
--   gc_team_join(p_code text, p_display_name text)
--   gc_team_create_invite(p_role text)                owner: manager|salesman
--                                                     manager: salesman only
--   gc_team_cancel_invite(p_id uuid)
--   gc_team_list()                                    members, open invites, seats
--   gc_team_set_role(p_user_id uuid, p_role text)     owner changes managers;
--                                                     a manager changes salesmen only
--   gc_team_remove_member(p_user_id uuid)             same split
--   gc_assign_rep(p_kind text, p_id uuid, p_user_id uuid)
--       p_kind is 'customer' or 'job'. p_user_id NULL clears the rep.
--       Owner or manager only. The user must be in the same company.
--   gc_set_salesman_messages(p_on boolean)            owner or manager
--
-- Existing rows: created_by and assigned_to are set to that company's owner,
-- so a salesman does not inherit the company's history. New rows stamp the
-- caller. A salesman cannot change either column.

BEGIN;

SET LOCAL lock_timeout = '8s';
SET LOCAL statement_timeout = '120s';

DO $pre$
BEGIN
  IF to_regclass('public.gc_companies') IS NULL
     OR to_regclass('public.gc_profiles') IS NULL
     OR to_regclass('public.gc_customers') IS NULL
     OR to_regclass('public.gc_jobs') IS NULL THEN
    RAISE EXCEPTION 'contractor tables are missing. This file updates an existing contractor schema.';
  END IF;
  IF to_regprocedure('public.gc_data()') IS NULL
     AND to_regprocedure('public.gc_data_impl()') IS NULL THEN
    RAISE EXCEPTION 'public.gc_data() is missing. Run this only after the contractor functions are installed.';
  END IF;
END
$pre$;

-- ----- schema ----------------------------------------------------------------

ALTER TABLE public.gc_companies
  ADD COLUMN IF NOT EXISTS salesman_messages boolean NOT NULL DEFAULT false;

ALTER TABLE public.gc_customers ADD COLUMN IF NOT EXISTS created_by uuid;
ALTER TABLE public.gc_customers ADD COLUMN IF NOT EXISTS assigned_to uuid;
ALTER TABLE public.gc_jobs ADD COLUMN IF NOT EXISTS created_by uuid;
ALTER TABLE public.gc_jobs ADD COLUMN IF NOT EXISTS assigned_to uuid;

ALTER TABLE public.gc_profiles DROP CONSTRAINT IF EXISTS gc_profiles_role_check;
ALTER TABLE public.gc_profiles
  ADD CONSTRAINT gc_profiles_role_check
  CHECK (role = ANY (ARRAY['owner'::text, 'manager'::text, 'salesman'::text]));

ALTER TABLE public.gc_jobs DROP CONSTRAINT IF EXISTS gc_jobs_status_check;
ALTER TABLE public.gc_jobs
  ADD CONSTRAINT gc_jobs_status_check
  CHECK (status = ANY (ARRAY['open'::text, 'in_progress'::text, 'approved'::text, 'sent_to_production'::text, 'complete'::text, 'cancelled'::text]));

CREATE TABLE IF NOT EXISTS public.gc_team_invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gc_company_id uuid NOT NULL REFERENCES public.gc_companies(id) ON DELETE CASCADE,
  role text NOT NULL,
  code text NOT NULL,
  expires_at timestamptz NOT NULL,
  created_by uuid,
  used_by uuid,
  used_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT gc_team_invites_role_check CHECK (role = ANY (ARRAY['manager'::text, 'salesman'::text])),
  CONSTRAINT gc_team_invites_code_key UNIQUE (code)
);

ALTER TABLE public.gc_team_invites ENABLE ROW LEVEL SECURITY;

DO $fk$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_customers_created_by_fkey') THEN
    ALTER TABLE public.gc_customers
      ADD CONSTRAINT gc_customers_created_by_fkey
      FOREIGN KEY (created_by) REFERENCES public.gc_profiles(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_customers_assigned_to_fkey') THEN
    ALTER TABLE public.gc_customers
      ADD CONSTRAINT gc_customers_assigned_to_fkey
      FOREIGN KEY (assigned_to) REFERENCES public.gc_profiles(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_jobs_created_by_fkey') THEN
    ALTER TABLE public.gc_jobs
      ADD CONSTRAINT gc_jobs_created_by_fkey
      FOREIGN KEY (created_by) REFERENCES public.gc_profiles(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_jobs_assigned_to_fkey') THEN
    ALTER TABLE public.gc_jobs
      ADD CONSTRAINT gc_jobs_assigned_to_fkey
      FOREIGN KEY (assigned_to) REFERENCES public.gc_profiles(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_team_invites_created_by_fkey') THEN
    ALTER TABLE public.gc_team_invites
      ADD CONSTRAINT gc_team_invites_created_by_fkey
      FOREIGN KEY (created_by) REFERENCES public.gc_profiles(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'gc_team_invites_used_by_fkey') THEN
    ALTER TABLE public.gc_team_invites
      ADD CONSTRAINT gc_team_invites_used_by_fkey
      FOREIGN KEY (used_by) REFERENCES public.gc_profiles(id) ON DELETE SET NULL;
  END IF;
END
$fk$;

CREATE INDEX IF NOT EXISTS gc_customers_created_by_idx ON public.gc_customers (created_by);
CREATE INDEX IF NOT EXISTS gc_customers_assigned_to_idx ON public.gc_customers (assigned_to);
CREATE INDEX IF NOT EXISTS gc_jobs_created_by_idx ON public.gc_jobs (created_by);
CREATE INDEX IF NOT EXISTS gc_jobs_assigned_to_idx ON public.gc_jobs (assigned_to);
CREATE INDEX IF NOT EXISTS gc_team_invites_company_idx ON public.gc_team_invites (gc_company_id);
CREATE INDEX IF NOT EXISTS gc_team_invites_open_idx
  ON public.gc_team_invites (gc_company_id)
  WHERE used_at IS NULL;

-- Existing customers and jobs belong to the company owner, not to a future salesman.
UPDATE public.gc_customers c
SET created_by = o.id,
    assigned_to = COALESCE(c.assigned_to, o.id)
FROM (
  SELECT DISTINCT ON (gc_company_id) gc_company_id, id
  FROM public.gc_profiles
  WHERE role = 'owner'
  ORDER BY gc_company_id, created_at, id
) o
WHERE c.gc_company_id = o.gc_company_id
  AND c.created_by IS NULL;

UPDATE public.gc_jobs j
SET created_by = o.id,
    assigned_to = COALESCE(j.assigned_to, o.id)
FROM (
  SELECT DISTINCT ON (gc_company_id) gc_company_id, id
  FROM public.gc_profiles
  WHERE role = 'owner'
  ORDER BY gc_company_id, created_at, id
) o
WHERE j.gc_company_id = o.gc_company_id
  AND j.created_by IS NULL;

-- ----- role and seat helpers -------------------------------------------------
-- gc_my_role() and gc_is_manager_or_owner() are the stable names.

CREATE OR REPLACE FUNCTION public.gc_my_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT p.role FROM public.gc_profiles p WHERE p.id = auth.uid();
$fn$;

COMMENT ON FUNCTION public.gc_my_role() IS
  'Contractor role of auth.uid(): owner, manager, or salesman. NULL when that login has no gc_profiles row. Call this from other SECURITY DEFINER functions. Do not read gc_profiles.role yourself.';

CREATE OR REPLACE FUNCTION public.gc_is_manager_or_owner()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT public.gc_my_role() IN ('owner', 'manager');
$fn$;

COMMENT ON FUNCTION public.gc_is_manager_or_owner() IS
  'True when public.gc_my_role() is owner or manager. False for a salesman and for a login with no contractor profile.';

CREATE OR REPLACE FUNCTION public.gc_seat_count(p_company uuid)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT (
    (SELECT count(*) FROM public.gc_profiles p WHERE p.gc_company_id = p_company)
    + (SELECT count(*) FROM public.gc_team_invites i
        WHERE i.gc_company_id = p_company
          AND i.used_at IS NULL
          AND i.expires_at > now())
  )::integer;
$fn$;

COMMENT ON FUNCTION public.gc_seat_count(uuid) IS
  'Members plus unused, unexpired contractor invites. Call only while gc_lock_company_seats holds the company row, or the count can race.';

CREATE OR REPLACE FUNCTION public.gc_lock_company_seats(p_company uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_id uuid;
BEGIN
  IF p_company IS NULL THEN RETURN NULL; END IF;
  SELECT c.id INTO v_id
  FROM public.gc_companies c
  WHERE c.id = p_company
  FOR UPDATE;
  IF v_id IS NULL THEN RETURN NULL; END IF;
  RETURN public.gc_seat_count(v_id);
END
$fn$;

COMMENT ON FUNCTION public.gc_lock_company_seats(uuid) IS
  'Locks the gc_companies row and returns gc_seat_count. Invite create and join call this before taking a seat. A future seat limit belongs immediately after this call, before the insert.';

CREATE OR REPLACE FUNCTION public.gc_salesman_sees_customer(p_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT EXISTS (
    SELECT 1 FROM public.gc_customers c
    WHERE c.id = p_id
      AND c.gc_company_id = public.gc_company_id()
      AND (c.created_by = auth.uid() OR c.assigned_to = auth.uid())
  );
$fn$;

CREATE OR REPLACE FUNCTION public.gc_salesman_sees_job(p_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT EXISTS (
    SELECT 1 FROM public.gc_jobs j
    WHERE j.id = p_id
      AND j.gc_company_id = public.gc_company_id()
      AND (j.created_by = auth.uid() OR j.assigned_to = auth.uid())
  );
$fn$;

-- True only for a work-order thread on the caller's own job, and only when
-- the company has turned salesman messages on. A general thread (no work
-- order) is never included, because those messages are not "on their job".
CREATE OR REPLACE FUNCTION public.gc_salesman_may_message(p_work_order_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT p_work_order_id IS NOT NULL
    AND COALESCE((SELECT c.salesman_messages FROM public.gc_companies c WHERE c.id = public.gc_company_id()), false)
    AND EXISTS (
      SELECT 1
      FROM public.work_orders w
      JOIN public.gc_jobs j ON j.id = w.gc_job_id AND j.gc_company_id = w.gc_company_id
      WHERE w.id = p_work_order_id
        AND w.gc_company_id = public.gc_company_id()
        AND (j.created_by = auth.uid() OR j.assigned_to = auth.uid())
    );
$fn$;

CREATE OR REPLACE FUNCTION public.gc_strip_keys(p jsonb, p_keys text[])
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO 'public'
AS $fn$
DECLARE
  k text;
  v jsonb;
  r jsonb := '{}'::jsonb;
  elem jsonb;
  arr jsonb := '[]'::jsonb;
BEGIN
  IF p IS NULL OR jsonb_typeof(p) = 'null' THEN RETURN p; END IF;
  IF jsonb_typeof(p) = 'array' THEN
    FOR elem IN SELECT value FROM jsonb_array_elements(p) LOOP
      arr := arr || jsonb_build_array(public.gc_strip_keys(elem, p_keys));
    END LOOP;
    RETURN arr;
  ELSIF jsonb_typeof(p) = 'object' THEN
    FOR k, v IN SELECT key, value FROM jsonb_each(p) LOOP
      IF k = ANY (p_keys) THEN CONTINUE; END IF;
      r := r || jsonb_build_object(k, public.gc_strip_keys(v, p_keys));
    END LOOP;
    RETURN r;
  END IF;
  RETURN p;
END
$fn$;

-- Keys a salesman must never receive, wherever they sit in the payload.
-- contract_amount is not in this list: the salesman sees the price on their own jobs.
CREATE OR REPLACE FUNCTION public.gc_pay_keys()
RETURNS text[]
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public'
AS $fn$
  SELECT ARRAY[
    'pay_amount', 'pay_request', 'stripe_customer_id', 'stripe_subscription_id',
    'subscription_status', 'billing_plan', 'trial_ends_at', 'current_period_end',
    'billing_exempt', 'invoice_number', 'invoice_date', 'due_terms'
  ];
$fn$;

CREATE OR REPLACE FUNCTION public.gc_attach_assignment(p jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_cust jsonb;
  v_jobs jsonb;
BEGIN
  SELECT coalesce(jsonb_agg(
           elem || jsonb_build_object('created_by', c.created_by, 'assigned_to', c.assigned_to)
           ORDER BY lower(c.name)), '[]'::jsonb)
    INTO v_cust
  FROM jsonb_array_elements(coalesce(p->'customers', '[]'::jsonb)) elem
  JOIN public.gc_customers c ON c.id = (elem->>'id')::uuid;

  SELECT coalesce(jsonb_agg(
           elem || jsonb_build_object('created_by', j.created_by, 'assigned_to', j.assigned_to)
           ORDER BY j.start_date NULLS LAST, j.created_at), '[]'::jsonb)
    INTO v_jobs
  FROM jsonb_array_elements(coalesce(p->'jobs', '[]'::jsonb)) elem
  JOIN public.gc_jobs j ON j.id = (elem->>'id')::uuid;

  RETURN p || jsonb_build_object(
    'customers', coalesce(v_cust, '[]'::jsonb),
    'jobs', coalesce(v_jobs, '[]'::jsonb));
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_data_for_salesman(p jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_uid uuid := auth.uid();
  v_gc uuid := public.gc_company_id();
  v_cust jsonb;
  v_jobs jsonb;
  v_job_ids uuid[];
  v_orders jsonb;
  v_subs jsonb;
BEGIN
  SELECT coalesce(jsonb_agg(
           elem || jsonb_build_object('created_by', c.created_by, 'assigned_to', c.assigned_to)
           ORDER BY lower(c.name)), '[]'::jsonb)
    INTO v_cust
  FROM jsonb_array_elements(coalesce(p->'customers', '[]'::jsonb)) elem
  JOIN public.gc_customers c ON c.id = (elem->>'id')::uuid
  WHERE c.gc_company_id = v_gc
    AND (c.created_by = v_uid OR c.assigned_to = v_uid);

  SELECT coalesce(jsonb_agg(
           elem || jsonb_build_object('created_by', j.created_by, 'assigned_to', j.assigned_to)
           ORDER BY j.start_date NULLS LAST, j.created_at), '[]'::jsonb),
         coalesce(array_agg(j.id), ARRAY[]::uuid[])
    INTO v_jobs, v_job_ids
  FROM jsonb_array_elements(coalesce(p->'jobs', '[]'::jsonb)) elem
  JOIN public.gc_jobs j ON j.id = (elem->>'id')::uuid
  WHERE j.gc_company_id = v_gc
    AND (j.created_by = v_uid OR j.assigned_to = v_uid);

  SELECT coalesce(jsonb_agg(public.gc_strip_keys(elem - 'pay_amount' - 'pay_request', public.gc_pay_keys())), '[]'::jsonb)
    INTO v_orders
  FROM jsonb_array_elements(coalesce(p->'work_orders', '[]'::jsonb)) elem
  WHERE elem->>'job_id' IS NOT NULL
    AND (elem->>'job_id')::uuid = ANY (coalesce(v_job_ids, ARRAY[]::uuid[]));

  SELECT coalesce(jsonb_agg(elem), '[]'::jsonb)
    INTO v_subs
  FROM jsonb_array_elements(coalesce(p->'subs', '[]'::jsonb)) elem
  WHERE elem->>'sub_company_id' IN (
    SELECT wo->>'sub_company_id' FROM jsonb_array_elements(coalesce(v_orders, '[]'::jsonb)) wo
  );

  RETURN public.gc_strip_keys(jsonb_build_object(
    'ok', true,
    'subs', coalesce(v_subs, '[]'::jsonb),
    'work_orders', coalesce(v_orders, '[]'::jsonb),
    'customers', coalesce(v_cust, '[]'::jsonb),
    'jobs', coalesce(v_jobs, '[]'::jsonb)
  ), public.gc_pay_keys());
END
$fn$;

-- Shared gate for a signed-in member of a company whose subscription allows use.
-- Does not decide the role. Callers do that.
CREATE OR REPLACE FUNCTION public.gc_gate()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN jsonb_build_object('error', 'not_authenticated');
  END IF;
  IF public.gc_my_role() IS NULL OR public.gc_company_id() IS NULL THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  IF NOT public.gc_billing_ok() THEN
    RETURN jsonb_build_object('error', 'subscription_required');
  END IF;
  RETURN NULL;
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_require_mgmt()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  RETURN NULL;
END
$fn$;

-- Stamp created_by / assigned_to. A salesman cannot choose another creator.
CREATE OR REPLACE FUNCTION public.gc_stamp_creator()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $fn$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;
  IF public.gc_is_manager_or_owner() THEN
    IF NEW.created_by IS NULL THEN NEW.created_by := auth.uid(); END IF;
    IF NEW.assigned_to IS NULL THEN NEW.assigned_to := NEW.created_by; END IF;
  ELSE
    NEW.created_by := auth.uid();
    IF NEW.assigned_to IS NULL OR NOT EXISTS (
      SELECT 1 FROM public.gc_profiles p
      WHERE p.id = NEW.assigned_to AND p.gc_company_id = NEW.gc_company_id
    ) THEN
      NEW.assigned_to := auth.uid();
    END IF;
  END IF;
  RETURN NEW;
END
$fn$;

-- A salesman update cannot move created_by or assigned_to. Owner and manager can.
-- auth.uid() NULL is the SQL editor (this migration's backfill), which is allowed.
CREATE OR REPLACE FUNCTION public.gc_guard_rep_columns()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $fn$
BEGIN
  IF auth.uid() IS NULL OR public.gc_is_manager_or_owner() THEN
    RETURN NEW;
  END IF;
  NEW.created_by := OLD.created_by;
  NEW.assigned_to := OLD.assigned_to;
  RETURN NEW;
END
$fn$;

DROP TRIGGER IF EXISTS gc_customers_stamp_creator ON public.gc_customers;
CREATE TRIGGER gc_customers_stamp_creator
  BEFORE INSERT ON public.gc_customers
  FOR EACH ROW EXECUTE FUNCTION public.gc_stamp_creator();

DROP TRIGGER IF EXISTS gc_jobs_stamp_creator ON public.gc_jobs;
CREATE TRIGGER gc_jobs_stamp_creator
  BEFORE INSERT ON public.gc_jobs
  FOR EACH ROW EXECUTE FUNCTION public.gc_stamp_creator();

DROP TRIGGER IF EXISTS gc_customers_guard_rep ON public.gc_customers;
CREATE TRIGGER gc_customers_guard_rep
  BEFORE UPDATE ON public.gc_customers
  FOR EACH ROW EXECUTE FUNCTION public.gc_guard_rep_columns();

DROP TRIGGER IF EXISTS gc_jobs_guard_rep ON public.gc_jobs;
CREATE TRIGGER gc_jobs_guard_rep
  BEFORE UPDATE ON public.gc_jobs
  FOR EACH ROW EXECUTE FUNCTION public.gc_guard_rep_columns();

-- ----- keep the current function bodies, under a private name ---------------
-- The public name becomes the role check. The renamed body is not granted to
-- the API, so a salesman cannot call it to skip the check. Running this file
-- again does not rename the wrapper over the saved body.

DO $rename$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT * FROM (VALUES
      ('gc_billing_ok()', 'gc_billing_ok_impl()'),
      ('gc_company_id()', 'gc_company_id_impl()'),
      ('gc_connect(text)', 'gc_connect_impl(text)'),
      ('gc_connect_code_get(boolean)', 'gc_connect_code_get_impl(boolean)'),
      ('gc_customer_delete(uuid)', 'gc_customer_delete_impl(uuid)'),
      ('gc_customer_save(uuid, text, text, text, text, text)', 'gc_customer_save_impl(uuid, text, text, text, text, text)'),
      ('gc_data()', 'gc_data_impl()'),
      ('gc_job_delete(uuid)', 'gc_job_delete_impl(uuid)'),
      ('gc_job_save(uuid, uuid, text, text, text, text, numeric, date, date)', 'gc_job_save_impl(uuid, uuid, text, text, text, text, numeric, date, date)'),
      ('gc_link_claim(text)', 'gc_link_claim_impl(text)'),
      ('gc_me()', 'gc_me_impl()'),
      ('gc_msg_list(uuid, uuid)', 'gc_msg_list_impl(uuid, uuid)'),
      ('gc_msg_overview()', 'gc_msg_overview_impl()'),
      ('gc_msg_send(uuid, uuid, text, jsonb)', 'gc_msg_send_impl(uuid, uuid, text, jsonb)'),
      ('gc_pay_set(uuid, text)', 'gc_pay_set_impl(uuid, text)'),
      ('gc_profile_save(text, text, text, text, text, text, boolean)', 'gc_profile_save_impl(text, text, text, text, text, text, boolean)'),
      ('gc_signup(text, text)', 'gc_signup_impl(text, text)'),
      ('gc_unlink(uuid)', 'gc_unlink_impl(uuid)'),
      ('gc_wo_cancel(uuid)', 'gc_wo_cancel_impl(uuid)'),
      ('gc_wo_save(uuid, uuid, text, text, text, jsonb, jsonb, numeric, date, uuid)', 'gc_wo_save_impl(uuid, uuid, text, text, text, jsonb, jsonb, numeric, date, uuid)')
    ) AS v(src, dst)
  LOOP
    IF to_regprocedure('public.' || r.dst) IS NULL THEN
      IF to_regprocedure('public.' || r.src) IS NULL THEN
        RAISE EXCEPTION 'missing function public.% . This file does not invent contractor behavior. Compare the function list in the header with the database.', r.src;
      END IF;
      EXECUTE 'ALTER FUNCTION public.' || r.src || ' RENAME TO ' || split_part(r.dst, '(', 1);
    END IF;
  END LOOP;
END
$rename$;

-- gc_company_id and gc_billing_ok return no billing fields and no customer rows.
-- Every other function calls them. A salesman must still pass the subscription
-- gate, so these two stay available to any contractor profile. The wrapper is
-- the reviewed entry point; the body is unchanged.

CREATE OR REPLACE FUNCTION public.gc_company_id()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT public.gc_company_id_impl();
$fn$;

CREATE OR REPLACE FUNCTION public.gc_billing_ok()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT public.gc_billing_ok_impl();
$fn$;

CREATE OR REPLACE FUNCTION public.gc_signup(p_company_name text, p_display_name text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN jsonb_build_object('error', 'not_authenticated');
  END IF;
  -- Joining an invite is gc_team_join. Signup always creates an owner company,
  -- and only for a login that is not already on a contractor team.
  IF public.gc_my_role() IS NOT NULL THEN
    RETURN jsonb_build_object('error', 'already_has_company');
  END IF;
  RETURN public.gc_signup_impl(p_company_name, p_display_name);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_me()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb;
  v_co uuid;
BEGIN
  v := public.gc_me_impl();
  IF v ? 'error' THEN RETURN v; END IF;
  IF public.gc_my_role() IS NULL THEN RETURN v; END IF;
  v_co := public.gc_company_id();
  IF public.gc_is_manager_or_owner() THEN
    RETURN jsonb_set(
      v,
      '{company,salesman_messages}',
      to_jsonb(COALESCE((SELECT c.salesman_messages FROM public.gc_companies c WHERE c.id = v_co), false)),
      true);
  END IF;
  IF public.gc_my_role() IS DISTINCT FROM 'salesman' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  -- No billing object, and no company settings. The message flag is included
  -- so the app can hide the thread list when the owner has left it off.
  RETURN jsonb_build_object(
    'ok', true,
    'profile', v->'profile',
    'company', jsonb_build_object(
      'id', v->'company'->'id',
      'name', v->'company'->'name',
      'setup_done', COALESCE(v->'company'->'setup_done', 'false'::jsonb),
      'salesman_messages', COALESCE((SELECT c.salesman_messages FROM public.gc_companies c WHERE c.id = v_co), false)
    )
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_data()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb;
BEGIN
  v := public.gc_data_impl();
  IF v ? 'error' THEN RETURN v; END IF;
  IF public.gc_is_manager_or_owner() THEN
    RETURN public.gc_attach_assignment(v);
  END IF;
  IF public.gc_my_role() IS DISTINCT FROM 'salesman' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  RETURN public.gc_data_for_salesman(v);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_customer_save(p_id uuid, p_name text, p_phone text, p_email text, p_address text, p_notes text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_is_manager_or_owner() THEN
    IF public.gc_my_role() IS DISTINCT FROM 'salesman' THEN
      RETURN jsonb_build_object('error', 'not_allowed');
    END IF;
    IF p_id IS NOT NULL AND NOT public.gc_salesman_sees_customer(p_id) THEN
      RETURN jsonb_build_object('error', 'customer_not_found');
    END IF;
  END IF;
  RETURN public.gc_customer_save_impl(p_id, p_name, p_phone, p_email, p_address, p_notes);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_customer_delete(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_customer_delete_impl(p_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_job_save(
  p_id uuid, p_customer_id uuid, p_title text, p_address text, p_description text, p_notes text,
  p_contract_amount numeric, p_start_date date, p_end_date date)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF NOT public.gc_is_manager_or_owner() THEN
    IF public.gc_my_role() IS DISTINCT FROM 'salesman' THEN
      RETURN jsonb_build_object('error', 'not_allowed');
    END IF;
    IF p_id IS NOT NULL AND NOT public.gc_salesman_sees_job(p_id) THEN
      RETURN jsonb_build_object('error', 'job_not_found');
    END IF;
    IF p_customer_id IS NOT NULL AND NOT public.gc_salesman_sees_customer(p_customer_id) THEN
      RETURN jsonb_build_object('error', 'customer_not_found');
    END IF;
  END IF;
  RETURN public.gc_job_save_impl(p_id, p_customer_id, p_title, p_address, p_description, p_notes, p_contract_amount, p_start_date, p_end_date);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_job_delete(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_job_delete_impl(p_id);
END
$fn$;

-- Replaced in full so the status list includes approved and sent_to_production.
-- A salesman may update the checklist and photos on their own job. Any status
-- change, including sent_to_production, is refused here. That step is
-- gc_job_send_to_production, and only from approved.
CREATE OR REPLACE FUNCTION public.gc_job_set(p_id uuid, p_status text, p_checklist jsonb, p_photos jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_gc uuid := public.gc_company_id();
  v_id uuid;
  v_status text;
  v_list jsonb;
  v_photos jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF v_gc IS NULL OR public.gc_my_role() IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  IF NOT public.gc_billing_ok() THEN RETURN jsonb_build_object('error', 'subscription_required'); END IF;
  IF public.gc_my_role() = 'salesman' THEN
    IF NOT public.gc_salesman_sees_job(p_id) THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
    IF p_status IS NOT NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  ELSIF NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  IF p_status IS NOT NULL AND p_status NOT IN ('open', 'in_progress', 'approved', 'sent_to_production', 'complete', 'cancelled') THEN
    RETURN jsonb_build_object('error', 'status_invalid');
  END IF;
  IF p_status = 'sent_to_production' THEN
    SELECT j.status INTO v_status FROM public.gc_jobs j WHERE j.id = p_id AND j.gc_company_id = v_gc;
    IF v_status IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
    IF v_status <> 'approved' THEN RETURN jsonb_build_object('error', 'job_not_approved'); END IF;
  END IF;
  IF p_checklist IS NOT NULL THEN v_list := _gc_clean_checklist(p_checklist); END IF;
  IF p_photos IS NOT NULL THEN v_photos := _clean_photo_urls(p_photos); END IF;
  IF jsonb_array_length(coalesce(v_list, '[]'::jsonb)) > 100 OR jsonb_array_length(coalesce(v_photos, '[]'::jsonb)) > 60 THEN
    RETURN jsonb_build_object('error', 'too_long');
  END IF;
  UPDATE public.gc_jobs SET
    status = coalesce(p_status, status),
    checklist = CASE WHEN p_checklist IS NULL THEN checklist ELSE v_list END,
    photos = CASE WHEN p_photos IS NULL THEN photos ELSE v_photos END,
    updated_at = now()
  WHERE id = p_id AND gc_company_id = v_gc
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  RETURN jsonb_build_object('ok', true);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_job_send_to_production(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_gc uuid := public.gc_company_id();
  v_status text;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF v_gc IS NULL OR public.gc_my_role() IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  IF NOT public.gc_billing_ok() THEN RETURN jsonb_build_object('error', 'subscription_required'); END IF;
  IF public.gc_my_role() = 'salesman' THEN
    IF NOT public.gc_salesman_sees_job(p_id) THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  ELSIF NOT public.gc_is_manager_or_owner() THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  SELECT j.status INTO v_status
  FROM public.gc_jobs j
  WHERE j.id = p_id AND j.gc_company_id = v_gc
  FOR UPDATE;
  IF v_status IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  IF v_status <> 'approved' THEN RETURN jsonb_build_object('error', 'job_not_approved'); END IF;
  UPDATE public.gc_jobs
  SET status = 'sent_to_production', updated_at = now()
  WHERE id = p_id AND gc_company_id = v_gc
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('ok', true, 'id', v_id, 'status', 'sent_to_production');
END
$fn$;

COMMENT ON FUNCTION public.gc_job_send_to_production(uuid) IS
  'Sets gc_jobs.status from approved to sent_to_production. Salesman: only a job they created or are assigned to. Owner and manager: any job in the company. The pipeline button should call this function, not gc_job_set.';

CREATE OR REPLACE FUNCTION public.gc_connect(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_connect_impl(p_code);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_connect_code_get(p_new boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_connect_code_get_impl(p_new);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_link_claim(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_link_claim_impl(p_code);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_unlink(p_contractor_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_unlink_impl(p_contractor_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_profile_save(
  p_company_name text, p_display_name text, p_phone text, p_email text, p_address text, p_logo_path text, p_setup_done boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_profile_save_impl(p_company_name, p_display_name, p_phone, p_email, p_address, p_logo_path, p_setup_done);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_wo_save(
  p_id uuid, p_contractor_id uuid, p_title text, p_address text, p_scope text, p_line_items jsonb, p_photos jsonb,
  p_pay_amount numeric, p_scheduled_date date, p_job_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_wo_save_impl(p_id, p_contractor_id, p_title, p_address, p_scope, p_line_items, p_photos, p_pay_amount, p_scheduled_date, p_job_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_wo_cancel(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_wo_cancel_impl(p_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_pay_set(p_work_order_id uuid, p_status text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  RETURN public.gc_pay_set_impl(p_work_order_id, p_status);
END
$fn$;

-- True when a preview line is an invoice, pay-request, payment, or pay-amount event.
-- A person's own sentence is not passed here. Dollar amounts in an event count too.
CREATE OR REPLACE FUNCTION public.gc_text_leaks_pay(p text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public'
AS $fn$
  SELECT coalesce(p, '') ~* '(invoice|pay[[:space:]]*requests?|payments?|pay[[:space:]]*amounts?)'
      OR coalesce(p, '') ~ '\$[[:space:]]*[0-9]';
$fn$;

-- Drop the whole row. kind event/system plus an invoice or pay line, or any
-- pay or invoice key anywhere in the JSON (including a text row that carries
-- those fields). A normal text message with none of those keys stays.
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

CREATE OR REPLACE FUNCTION public.gc_msg_send(p_contractor_id uuid, p_work_order_id uuid, p_body text, p_photos jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_gate();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF public.gc_my_role() = 'salesman' AND NOT public.gc_salesman_may_message(p_work_order_id) THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  IF NOT public.gc_is_manager_or_owner() AND public.gc_my_role() IS DISTINCT FROM 'salesman' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  RETURN public.gc_msg_send_impl(p_contractor_id, p_work_order_id, p_body, p_photos);
END
$fn$;

-- ----- team -----------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.gc_team_invite_peek(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_role text;
  v_name text;
BEGIN
  SELECT i.role, c.name INTO v_role, v_name
  FROM public.gc_team_invites i
  JOIN public.gc_companies c ON c.id = i.gc_company_id
  WHERE i.code = upper(btrim(coalesce(p_code, '')))
    AND i.used_at IS NULL
    AND i.expires_at > now();
  IF v_role IS NULL THEN RETURN jsonb_build_object('error', 'invalid_team_code'); END IF;
  RETURN jsonb_build_object('ok', true, 'company_name', v_name, 'role', v_role);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_team_create_invite(p_role text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
  v_gc uuid := public.gc_company_id();
  v_role text := public.gc_my_role();
  v_code text;
  v_exp timestamptz := now() + interval '7 days';
  v_seats integer;
  v_try integer := 0;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF p_role IS NULL OR p_role NOT IN ('manager', 'salesman') THEN
    RETURN jsonb_build_object('error', 'role_invalid');
  END IF;
  IF p_role = 'manager' AND v_role <> 'owner' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  -- Lock first. v_seats is the count a future limit will read. No limit yet.
  v_seats := public.gc_lock_company_seats(v_gc);
  IF v_seats IS NULL THEN RETURN jsonb_build_object('error', 'not_allowed'); END IF;
  LOOP
    v_try := v_try + 1;
    v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
    BEGIN
      INSERT INTO public.gc_team_invites (gc_company_id, role, code, expires_at, created_by)
      VALUES (v_gc, p_role, v_code, v_exp, auth.uid());
      EXIT;
    EXCEPTION WHEN unique_violation THEN
      IF v_try >= 5 THEN RAISE; END IF;
    END;
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'code', v_code, 'role', p_role, 'expires', v_exp, 'seats', v_seats + 1);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_team_cancel_invite(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
  v_id uuid;
  v_role text;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  SELECT i.role INTO v_role
  FROM public.gc_team_invites i
  WHERE i.id = p_id AND i.gc_company_id = public.gc_company_id() AND i.used_at IS NULL;
  IF v_role IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  IF v_role = 'manager' AND public.gc_my_role() <> 'owner' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  DELETE FROM public.gc_team_invites WHERE id = p_id RETURNING id INTO v_id;
  RETURN jsonb_build_object('ok', true);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_team_join(p_code text, p_display_name text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v_uid uuid := auth.uid();
  v_co uuid;
  v_inv public.gc_team_invites;
  v_seats integer;
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('error', 'not_authenticated'); END IF;
  IF coalesce(btrim(p_display_name), '') = '' THEN
    RETURN jsonb_build_object('error', 'display_name_required');
  END IF;
  IF EXISTS (SELECT 1 FROM public.gc_profiles p WHERE p.id = v_uid) THEN
    RETURN jsonb_build_object('error', 'already_has_company');
  END IF;
  SELECT i.gc_company_id INTO v_co
  FROM public.gc_team_invites i
  WHERE i.code = upper(btrim(coalesce(p_code, '')))
    AND i.used_at IS NULL
    AND i.expires_at > now();
  IF v_co IS NULL THEN RETURN jsonb_build_object('error', 'invalid_team_code'); END IF;
  -- Company row first, then the invite row. Same order as create, so the two
  -- cannot deadlock, and the seat count includes a join that committed first.
  v_seats := public.gc_lock_company_seats(v_co);
  IF v_seats IS NULL THEN RETURN jsonb_build_object('error', 'invalid_team_code'); END IF;
  SELECT * INTO v_inv
  FROM public.gc_team_invites i
  WHERE i.code = upper(btrim(coalesce(p_code, '')))
    AND i.used_at IS NULL
    AND i.expires_at > now()
  FOR UPDATE;
  IF v_inv.id IS NULL THEN RETURN jsonb_build_object('error', 'invalid_team_code'); END IF;
  IF EXISTS (SELECT 1 FROM public.gc_profiles p WHERE p.id = v_uid) THEN
    RETURN jsonb_build_object('error', 'already_has_company');
  END IF;
  INSERT INTO public.gc_profiles (id, gc_company_id, role, display_name, email)
  VALUES (
    v_uid, v_inv.gc_company_id, v_inv.role, left(btrim(p_display_name), 120),
    (SELECT u.email FROM auth.users u WHERE u.id = v_uid)
  );
  UPDATE public.gc_team_invites SET used_by = v_uid, used_at = now() WHERE id = v_inv.id;
  RETURN jsonb_build_object('ok', true, 'company_id', v_inv.gc_company_id, 'role', v_inv.role, 'seats', v_seats + 1);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_team_list()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
  v_gc uuid := public.gc_company_id();
  v_members jsonb;
  v_invites jsonb;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'role', p.role, 'display_name', p.display_name, 'email', p.email, 'created_at', p.created_at
         ) ORDER BY CASE p.role WHEN 'owner' THEN 0 WHEN 'manager' THEN 1 ELSE 2 END, lower(coalesce(p.display_name, p.email))), '[]'::jsonb)
    INTO v_members
  FROM public.gc_profiles p
  WHERE p.gc_company_id = v_gc;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', i.id, 'role', i.role, 'code', i.code, 'expires_at', i.expires_at, 'created_at', i.created_at
         ) ORDER BY i.created_at DESC), '[]'::jsonb)
    INTO v_invites
  FROM public.gc_team_invites i
  WHERE i.gc_company_id = v_gc AND i.used_at IS NULL AND i.expires_at > now();

  RETURN jsonb_build_object(
    'ok', true,
    'seats', public.gc_seat_count(v_gc),
    'members', coalesce(v_members, '[]'::jsonb),
    'invites', coalesce(v_invites, '[]'::jsonb),
    'salesman_messages', COALESCE((SELECT c.salesman_messages FROM public.gc_companies c WHERE c.id = v_gc), false)
  );
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_team_set_role(p_user_id uuid, p_role text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
  v_target text;
  v_id uuid;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF p_role IS NULL OR p_role NOT IN ('manager', 'salesman') THEN
    RETURN jsonb_build_object('error', 'role_invalid');
  END IF;
  IF p_user_id = auth.uid() THEN RETURN jsonb_build_object('error', 'cannot_change_self'); END IF;
  IF p_role = 'manager' AND public.gc_my_role() <> 'owner' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  SELECT p.role INTO v_target
  FROM public.gc_profiles p
  WHERE p.id = p_user_id AND p.gc_company_id = public.gc_company_id();
  IF v_target IS NULL OR v_target = 'owner' THEN
    RETURN jsonb_build_object('error', 'not_found');
  END IF;
  -- A manager's role changes only when the caller is the owner.
  IF v_target = 'manager' AND public.gc_my_role() <> 'owner' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  UPDATE public.gc_profiles SET role = p_role
  WHERE id = p_user_id AND gc_company_id = public.gc_company_id() AND role <> 'owner'
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  RETURN jsonb_build_object('ok', true);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_team_remove_member(p_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
  v_target text;
  v_id uuid;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF p_user_id = auth.uid() THEN RETURN jsonb_build_object('error', 'cannot_change_self'); END IF;
  SELECT p.role INTO v_target
  FROM public.gc_profiles p
  WHERE p.id = p_user_id AND p.gc_company_id = public.gc_company_id();
  IF v_target IS NULL OR v_target = 'owner' THEN
    RETURN jsonb_build_object('error', 'not_found');
  END IF;
  IF v_target = 'manager' AND public.gc_my_role() <> 'owner' THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;
  DELETE FROM public.gc_profiles
  WHERE id = p_user_id AND gc_company_id = public.gc_company_id() AND role <> 'owner'
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'not_found'); END IF;
  RETURN jsonb_build_object('ok', true);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_assign_rep(p_kind text, p_id uuid, p_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
  v_gc uuid := public.gc_company_id();
  v_id uuid;
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('customer', 'job') THEN
    RETURN jsonb_build_object('error', 'not_found');
  END IF;
  IF p_user_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.gc_profiles p WHERE p.id = p_user_id AND p.gc_company_id = v_gc
  ) THEN
    RETURN jsonb_build_object('error', 'not_found');
  END IF;
  IF p_kind = 'customer' THEN
    UPDATE public.gc_customers
    SET assigned_to = p_user_id, updated_at = now()
    WHERE id = p_id AND gc_company_id = v_gc
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'customer_not_found'); END IF;
  ELSE
    UPDATE public.gc_jobs
    SET assigned_to = p_user_id, updated_at = now()
    WHERE id = p_id AND gc_company_id = v_gc
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RETURN jsonb_build_object('error', 'job_not_found'); END IF;
  END IF;
  RETURN jsonb_build_object('ok', true, 'id', v_id, 'assigned_to', p_user_id);
END
$fn$;

CREATE OR REPLACE FUNCTION public.gc_set_salesman_messages(p_on boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
DECLARE
  v jsonb := public.gc_require_mgmt();
BEGIN
  IF v IS NOT NULL THEN RETURN v; END IF;
  UPDATE public.gc_companies
  SET salesman_messages = COALESCE(p_on, false)
  WHERE id = public.gc_company_id();
  RETURN jsonb_build_object('ok', true, 'salesman_messages', COALESCE(p_on, false));
END
$fn$;

-- ----- grants ----------------------------------------------------------------
-- The saved bodies (*_impl) are revoked from the API roles. The owner of the
-- function (the role that runs this script) can still call them, which is how
-- the wrappers reach the old behavior.

DO $grant$
DECLARE
  sig text;
  impls text[] := ARRAY[
    'gc_billing_ok_impl()',
    'gc_company_id_impl()',
    'gc_connect_impl(text)',
    'gc_connect_code_get_impl(boolean)',
    'gc_customer_delete_impl(uuid)',
    'gc_customer_save_impl(uuid, text, text, text, text, text)',
    'gc_data_impl()',
    'gc_job_delete_impl(uuid)',
    'gc_job_save_impl(uuid, uuid, text, text, text, text, numeric, date, date)',
    'gc_link_claim_impl(text)',
    'gc_me_impl()',
    'gc_msg_list_impl(uuid, uuid)',
    'gc_msg_overview_impl()',
    'gc_msg_send_impl(uuid, uuid, text, jsonb)',
    'gc_pay_set_impl(uuid, text)',
    'gc_profile_save_impl(text, text, text, text, text, text, boolean)',
    'gc_signup_impl(text, text)',
    'gc_unlink_impl(uuid)',
    'gc_wo_cancel_impl(uuid)',
    'gc_wo_save_impl(uuid, uuid, text, text, text, jsonb, jsonb, numeric, date, uuid)'
  ];
  api text[] := ARRAY[
    'gc_my_role()',
    'gc_is_manager_or_owner()',
    'gc_company_id()',
    'gc_billing_ok()',
    'gc_signup(text, text)',
    'gc_me()',
    'gc_data()',
    'gc_customer_save(uuid, text, text, text, text, text)',
    'gc_customer_delete(uuid)',
    'gc_job_save(uuid, uuid, text, text, text, text, numeric, date, date)',
    'gc_job_delete(uuid)',
    'gc_job_set(uuid, text, jsonb, jsonb)',
    'gc_job_send_to_production(uuid)',
    'gc_connect(text)',
    'gc_connect_code_get(boolean)',
    'gc_link_claim(text)',
    'gc_unlink(uuid)',
    'gc_profile_save(text, text, text, text, text, text, boolean)',
    'gc_wo_save(uuid, uuid, text, text, text, jsonb, jsonb, numeric, date, uuid)',
    'gc_wo_cancel(uuid)',
    'gc_pay_set(uuid, text)',
    'gc_msg_list(uuid, uuid)',
    'gc_msg_overview()',
    'gc_msg_send(uuid, uuid, text, jsonb)',
    'gc_team_join(text, text)',
    'gc_team_create_invite(text)',
    'gc_team_cancel_invite(uuid)',
    'gc_team_list()',
    'gc_team_set_role(uuid, text)',
    'gc_team_remove_member(uuid)',
    'gc_assign_rep(text, uuid, uuid)',
    'gc_set_salesman_messages(boolean)'
  ];
  hidden text[] := ARRAY[
    'gc_seat_count(uuid)',
    'gc_lock_company_seats(uuid)',
    'gc_salesman_sees_customer(uuid)',
    'gc_salesman_sees_job(uuid)',
    'gc_salesman_may_message(uuid)',
    'gc_strip_keys(jsonb, text[])',
    'gc_pay_keys()',
    'gc_text_leaks_pay(text)',
    'gc_message_leaks_pay(jsonb)',
    'gc_attach_assignment(jsonb)',
    'gc_data_for_salesman(jsonb)',
    'gc_gate()',
    'gc_require_mgmt()',
    'gc_stamp_creator()',
    'gc_guard_rep_columns()'
  ];
BEGIN
  FOREACH sig IN ARRAY impls LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || sig || ' FROM PUBLIC, anon, authenticated, service_role';
  END LOOP;
  FOREACH sig IN ARRAY hidden LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || sig || ' FROM PUBLIC, anon, authenticated, service_role';
  END LOOP;
  FOREACH sig IN ARRAY api LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || sig || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || sig || ' TO authenticated, service_role';
  END LOOP;
  EXECUTE 'REVOKE ALL ON FUNCTION public.gc_team_invite_peek(text) FROM PUBLIC';
  EXECUTE 'GRANT EXECUTE ON FUNCTION public.gc_team_invite_peek(text) TO anon, authenticated, service_role';
  EXECUTE 'REVOKE ALL ON TABLE public.gc_team_invites FROM PUBLIC, anon, authenticated';
END
$grant$;

COMMIT;
