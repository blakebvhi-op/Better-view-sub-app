/* Job-request contact rules for /jobs/.
   A contractor who is already connected keeps the card the subcontractor saved.
   A blank phone, email, or address never wipes a saved value.
   Until request_peek returns profile_save (sql/bug02-job-link-no-overwrite.sql),
   this page does not call request_profile_save at all, so the old function
   cannot overwrite a card. New contractors are still created by request_join. */
(function (root, factory) {
  var api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.SubbitRequestProfile = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  // Matches request_submit after the BUG-02 script. The live function still
  // keeps 200 characters until that script is run, so name, phone, and email
  // are placed first and the address last.
  var REQUESTED_BY_MAX = 600;

  function clean(v, max) {
    var t = String(v == null ? '' : v).trim();
    return max && t.length > max ? t.slice(0, max) : t;
  }

  // 'fill' is set by the updated request_peek for a card that is not connected.
  // Missing, or 'locked', means do not send request_profile_save.
  function saveMode(info) {
    return info && info.profile_save === 'fill' ? 'fill' : 'locked';
  }

  function shouldFillEmptyCard(info) {
    return saveMode(info) === 'fill' && !clean(info.contact_name);
  }

  function shouldPushProfileEdit(info) {
    return saveMode(info) === 'fill';
  }

  function requestedBy(profile) {
    var p = profile || {};
    var parts = [p.name, p.phone, p.email, p.address].map(function (v) { return clean(v); }).filter(Boolean);
    return parts.join(' · ').slice(0, REQUESTED_BY_MAX);
  }

  // Same merge the SQL uses. A locked card is returned unchanged.
  // A blank incoming field keeps the saved value. Company name is never here.
  function mergeCardContact(card, incoming, mode) {
    var base = {
      contact_name: card && card.contact_name || '',
      phone: card && card.phone || '',
      email: card && card.email || '',
      address: card && card.address || ''
    };
    if (mode !== 'fill') return base;
    var inc = incoming || {};
    var name = clean(inc.name, 120);
    var phone = clean(inc.phone, 40);
    var email = clean(inc.email, 160);
    var address = clean(inc.address, 300);
    return {
      contact_name: name || base.contact_name,
      phone: phone || base.phone,
      email: email || base.email,
      address: address || base.address
    };
  }

  return {
    REQUESTED_BY_MAX: REQUESTED_BY_MAX,
    shouldFillEmptyCard: shouldFillEmptyCard,
    shouldPushProfileEdit: shouldPushProfileEdit,
    requestedBy: requestedBy,
    mergeCardContact: mergeCardContact
  };
});
