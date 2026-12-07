-- NOT RUN - Blake runs this in the Supabase SQL editor
--
-- BUG-02. A job-request link (/jobs/?t=<token>) must not overwrite the
-- contractor card a subcontractor already saved for a contractor who is
-- connected on Subbit (contractors.link_status = 'active'). Invoices bill
-- to that card (name, address, phone, email). Blank phone, email, or
-- address on a request must not wipe a saved value. A contractor who is
-- not connected can still have empty contact fields filled, and a later
-- profile save can update those fields when the new value is not blank.
-- New contractors are still created by request_join; this script does not
-- change that function.
--
-- The submitted name, phone, email, and address are stored on the job
-- request itself (work_orders.requested_by) so the subcontractor can read
-- them and update the card by hand. This script raises the stored length
-- from 200 to 600 characters. The column is already text; no new column.
--
-- The function bodies were NOT in the git repo. These replacements were
-- written from the live definitions of public.request_profile_save,
-- public.request_peek, and public.request_submit on the production project
-- "Better view sub app" (ref uirtgwirsaddtolzahjx), read on 2026-12-05.
-- Compare them with the database before running. Assumptions to re-check:
--   public.contractors.request_token  text
--   public.contractors.link_status    text   'active' means connected; other values (seen: 'manual') are not
--   public.contractors.contact_name, phone, email, address   text, nullable
--   public.contractors.id              uuid
--   public.companies                   row used by request_peek (id, name, logo_path)
--   public.work_orders.requested_by    text, nullable, no length check
--   public._clean_items(jsonb)         already used by request_submit
-- This script does not GRANT. CREATE OR REPLACE keeps the existing EXECUTE
-- grants (anon, authenticated, service_role). The functions stay
-- SECURITY DEFINER with search_path = public, which is how the public job
-- page is already able to call them. No new definer function is added.
-- Idempotent: safe to run more than once.

CREATE OR REPLACE FUNCTION public.request_profile_save(p_token text, p_contact text, p_phone text, p_email text, p_address text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_c contractors;
  v_contact text := nullif(left(btrim(coalesce(p_contact, '')), 120), '');
  v_phone text := nullif(left(btrim(coalesce(p_phone, '')), 40), '');
  v_email text := nullif(left(btrim(coalesce(p_email, '')), 160), '');
  v_address text := nullif(left(btrim(coalesce(p_address, '')), 300), '');
begin
  if length(coalesce(p_token, '')) < 32 then return jsonb_build_object('error', 'invalid_request_link'); end if;
  if v_contact is null then return jsonb_build_object('error', 'requester_required'); end if;
  select * into v_c from contractors where request_token = p_token;
  if v_c.id is null then return jsonb_build_object('error', 'invalid_request_link'); end if;

  -- Already connected: leave the saved card alone. The job request stores
  -- the submitted details on work_orders.requested_by instead.
  if v_c.link_status = 'active' then
    return jsonb_build_object('ok', true, 'updated', false);
  end if;

  -- Not connected. A blank argument keeps the value already on the card.
  update contractors set
    contact_name = coalesce(v_contact, contact_name),
    phone = coalesce(v_phone, phone),
    email = coalesce(v_email, email),
    address = coalesce(v_address, address),
    updated_at = now()
  where id = v_c.id;
  return jsonb_build_object('ok', true, 'updated', true);
end
$function$;

CREATE OR REPLACE FUNCTION public.request_peek(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_c contractors; v_co companies;
begin
  if length(coalesce(p_token, '')) < 32 then return jsonb_build_object('error', 'invalid_request_link'); end if;
  select * into v_c from contractors where request_token = p_token;
  if v_c.id is null then return jsonb_build_object('error', 'invalid_request_link'); end if;
  select * into v_co from companies where id = v_c.company_id;
  -- profile_save tells the job page whether it may call request_profile_save.
  -- 'locked' = connected card, do not write. 'fill' = not connected.
  -- Older pages ignore the extra key. Until this function is replaced, the
  -- page treats a missing key as locked and does not write.
  return jsonb_build_object('ok', true, 'sub_company_name', v_co.name, 'sub_logo_path', v_co.logo_path, 'contractor_name', v_c.name,
    'contact_name', v_c.contact_name, 'phone', v_c.phone, 'email', v_c.email, 'address', v_c.address,
    'profile_save', case when v_c.link_status = 'active' then 'locked' else 'fill' end);
end
$function$;

CREATE OR REPLACE FUNCTION public.request_submit(p_token text, p_title text, p_address text, p_scope text, p_line_items jsonb, p_scheduled_date date, p_offered_pay numeric, p_requested_by text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_c contractors; v_items jsonb; v_id uuid;
begin
  if length(coalesce(p_token, '')) < 32 then return jsonb_build_object('error', 'invalid_request_link'); end if;
  select * into v_c from contractors where request_token = p_token;
  if v_c.id is null then return jsonb_build_object('error', 'invalid_request_link'); end if;
  if coalesce(btrim(p_title), '') = '' then return jsonb_build_object('error', 'title_required'); end if;
  if coalesce(btrim(p_requested_by), '') = '' then return jsonb_build_object('error', 'requester_required'); end if;
  if p_offered_pay is not null and (p_offered_pay < 0 or p_offered_pay > 9999999) then return jsonb_build_object('error', 'amount_invalid'); end if;
  v_items := _clean_items(p_line_items);
  if jsonb_array_length(v_items) > 60 or length(coalesce(p_scope, '')) > 6000 then return jsonb_build_object('error', 'too_long'); end if;
  if (select count(*) from work_orders where contractor_id = v_c.id and source = 'request' and status = 'sent') >= 25 then
    return jsonb_build_object('error', 'too_many_waiting');
  end if;
  -- 600 so name, phone, email, and address fit on the job request.
  -- The previous body kept 200. Signature is unchanged, so the current page works either way.
  insert into work_orders(company_id, contractor_id, source, title, address, scope, line_items, pay_amount, scheduled_date, status, requested_by)
  values (v_c.company_id, v_c.id, 'request', left(btrim(p_title), 200), nullif(left(btrim(p_address), 300), ''), nullif(btrim(p_scope), ''),
          v_items, round(coalesce(p_offered_pay, 0), 2), p_scheduled_date, 'sent', left(btrim(p_requested_by), 600))
  returning id into v_id;
  return jsonb_build_object('ok', true);
end
$function$;
