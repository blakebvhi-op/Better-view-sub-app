-- =============================================================================
-- NOT RUN. Do not apply this from a deploy, a migration runner, or this repo.
-- Blake needs to review it in the Supabase SQL editor and run it by hand.
-- Nothing in this file has been executed against the live database.
-- =============================================================================
--
-- Why this file exists
-- --------------------
-- Until launch (2026-12-18 00:00 America/Chicago), the apps tell people the
-- product is free. On launch, a pre-launch company gets a full 14-day trial
-- that starts that midnight, so it ends 2027-01-01 00:00 America/Chicago.
-- A company created on or after launch keeps 14 days from its own created_at
-- (an account created 2026-12-20 ends 2027-01-03).
--
-- The browser can only fix what it draws. The paywall and the
-- subscription_required errors are decided on the server. See the notes at
-- the bottom for what was inferred and what is not in this repo.
--
-- Run order
-- ---------
-- 1. Run the INSPECT block. Confirm the tables it prints are the subcontractor
--    companies table (the app reads public.companies) and the contractor
--    companies table (only reached through gc_me / gc_signup). If a table
--    that is not a company billing table shows up, do not continue; edit the
--    filter below.
-- 2. Run the APPLY block in one transaction. Read the NOTICE lines. ROLLBACK
--    instead of COMMIT if the row counts look wrong.
-- 3. Re-check with the INSPECT block's preview SELECT (it is repeated at the
--    bottom of APPLY, before COMMIT).
--
-- This only lengthens trial_ends_at for rows still in status 'trialing' that
-- were created before launch. It does not clear blocked, so a paused company
-- stays paused. It does not change active, past_due, or canceled rows, prices,
-- or Stripe ids.
--
-- After launch, the column default below is now() + 14 days, which matches
-- "14 days from creation". Before launch it is launch + 14 days, which matches
-- "trial starts on launch day". signup_create_company and gc_signup were not
-- visible. If either function writes trial_ends_at itself, the default never
-- runs and that assignment has to be changed to the same GREATEST expression.
-- Do not replace those functions from this file; their bodies are not here.

-- ----- 1. INSPECT (safe to run on its own; changes nothing) -------------------

SELECT c.table_schema, c.table_name,
       bool_or(c.column_name = 'created_at')     AS has_created_at,
       bool_or(c.column_name = 'trial_ends_at')   AS has_trial_ends_at,
       bool_or(c.column_name = 'status')          AS has_status,
       bool_or(c.column_name = 'blocked')         AS has_blocked
FROM information_schema.columns c
JOIN information_schema.tables t
  ON t.table_schema = c.table_schema AND t.table_name = c.table_name
WHERE c.table_schema = 'public'
  AND t.table_type = 'BASE TABLE'
  AND c.table_name IN (
    SELECT table_name FROM information_schema.columns
    WHERE table_schema = 'public' AND column_name = 'trial_ends_at')
GROUP BY c.table_schema, c.table_name
ORDER BY c.table_name;

-- Preview who would change. trial_end is 2026-12-18 00:00 Chicago plus 14 days,
-- which is 2027-01-01 00:00 Chicago.
-- Replace public.companies if INSPECT shows a different name, and run the same
-- SELECT for the contractor table once you know its name.

-- SELECT id, created_at, status, blocked, trial_ends_at,
--        GREATEST(COALESCE(trial_ends_at, timestamptz '2027-01-01 00:00:00 America/Chicago'),
--                 timestamptz '2027-01-01 00:00:00 America/Chicago') AS new_trial_ends_at
-- FROM public.companies
-- WHERE created_at < timestamptz '2026-12-18 00:00:00 America/Chicago'
--   AND status = 'trialing'
--   AND (trial_ends_at IS NULL OR trial_ends_at < timestamptz '2027-01-01 00:00:00 America/Chicago');

-- ----- 2. APPLY (review, then run). NOT RUN. ---------------------------------

BEGIN;

DO $$
DECLARE
  launch    timestamptz := timestamptz '2026-12-18 00:00:00 America/Chicago';
  trial_end timestamptz := launch + interval '14 days';
  r         record;
  n         int;
BEGIN
  -- New rows: trial ends 14 days after the later of insert time and launch.
  -- Existing explicit assignments inside signup_create_company / gc_signup
  -- override this default. Those function bodies were not in the repo.
  FOR r IN
    SELECT c.table_schema, c.table_name
    FROM information_schema.columns c
    JOIN information_schema.tables t
      ON t.table_schema = c.table_schema AND t.table_name = c.table_name
    WHERE c.table_schema = 'public'
      AND t.table_type = 'BASE TABLE'
      AND c.column_name = 'trial_ends_at'
      AND EXISTS (
        SELECT 1 FROM information_schema.columns c2
        WHERE c2.table_schema = c.table_schema AND c2.table_name = c.table_name
          AND c2.column_name = 'created_at')
      AND EXISTS (
        SELECT 1 FROM information_schema.columns c3
        WHERE c3.table_schema = c.table_schema AND c3.table_name = c.table_name
          AND c3.column_name = 'status')
  LOOP
    EXECUTE format(
      'ALTER TABLE %I.%I ALTER COLUMN trial_ends_at SET DEFAULT (GREATEST(now(), %L::timestamptz) + interval ''14 days'')',
      r.table_schema, r.table_name, launch);

    -- Lengthen only. A trial an admin already extended past launch+14 days stays.
    -- blocked is not touched, so a paused company stays paused.
    EXECUTE format(
      'UPDATE %I.%I
          SET trial_ends_at = %L::timestamptz
        WHERE created_at < %L::timestamptz
          AND status = ''trialing''
          AND (trial_ends_at IS NULL OR trial_ends_at < %L::timestamptz)',
      r.table_schema, r.table_name, trial_end, launch, trial_end);

    GET DIAGNOSTICS n = ROW_COUNT;
    RAISE NOTICE 'trial-from-launch: %.% updated % trialing pre-launch row(s); default is now GREATEST(now(), launch) + 14 days',
      r.table_schema, r.table_name, n;
  END LOOP;
END $$;

-- Look at the NOTICE output above before committing.
-- If it named a table that is not a company billing table, ROLLBACK instead.
COMMIT;

-- ----- 3. What the client is doing, and what this file could not see ----------
--
-- Sub app (index.html)
--   Countdown text: billingLine() and trialBanner() read S.billing.trial_ends_at
--   and S.billing.access. daysUntil() is computed in the browser from that timestamp.
--   Paywall: locked() is access === false AND (enforced OR blocked). The paused
--   screen is a separate branch on billing.blocked inside viewPaywall().
--   Those fields are not calculated from scratch in the browser. loadBilling()
--   sets them from sb.rpc('billing_state'). A failed call leaves billing null,
--   and null does not lock anyone out.
--   created_at: loadProfile() reads public.companies
--   (id, name, phone, email, address, logo_path, setup_done, created_at).
--   The client then sets the effective trial end to
--   max(server trial_ends_at, max(created_at, launch) + 14 days) for status
--   'trialing' only, and only while that end is still in the future. It does
--   not clear blocked and does not mark a lapsed trial as open.
--   Writes that the server rejects use error code subscription_required.
--   Company creation is sb.rpc('signup_create_company').
--
-- Contractor app (contractor/index.html)
--   The same countdown, paywall, and paused-screen rules read S.billing from
--   sb.rpc('gc_me'), which returns { profile, company, billing }.
--   The contractor app never reads a table. Every call is a gc_* function.
--   Company creation is sb.rpc('gc_signup').
--   gc_me's company object is what the client uses for created_at. If that
--   JSON does not include created_at, the contractor screen cannot shift the
--   trial until this SQL has updated trial_ends_at (billing_state / gc_me
--   then return the longer timestamp and the existing countdown shows it).
--   If created_at is missing from gc_me, add it to that function's company
--   json. The function body was not available, so this file does not replace
--   gc_me, billing_state, gc_signup, or signup_create_company.
--
-- Admin (admin/index.html), not changed by the app patch
--   admin_overview returns subs[] and gcs[] with created_at, trial_ends_at,
--   status, blocked, exempt, and access. admin_company_set actions include
--   pause, unpause, extend_trial, and end_trial. The demo copy of access is:
--     not blocked
--     AND (billing switch off OR exempt OR status in ('active','past_due')
--          OR (status = 'trialing' AND trial_ends_at > now())
--          OR current_period_end > now())
--   Billing switches: admin_setting_set keys sub_billing and gc_billing.
--   The contractor file comments app_settings.gc_billing_enforced. Whether
--   that is the same row as gc_billing was not visible.
--
-- Not in the repo (no .sql files were checked in before this one)
--   The bodies of billing_state, signup_create_company, gc_me, gc_signup,
--   admin_overview, and admin_company_set.
--   The contractor company table name. INSPECT prints it because it is
--   whichever base table has trial_ends_at, created_at, and status.
--   Whether access is a stored column or always derived from trial_ends_at.
--   The client and the admin demo both treat access as derived. If billing_state
--   or gc_me caches access in its own column, lengthening trial_ends_at is not
--   enough and that function has to be updated by hand.
