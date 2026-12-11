/* Sales schedule. Separate from the install calendar. Appointment types come
   from the company list. A salesman can book only their own calendar. */
(function () {
  if (typeof window === 'undefined' || !window.SubbitSales) return;
  const COLORS = ['#16233b', '#24508f', '#1b3157', '#5d6975', '#8a5a0b', '#f2a93b', '#b8322a', '#2b3648'];

  function mondayOf(ymdStr) {
    const d = pd(ymdStr);
    const delta = d.getDay() === 0 ? -6 : 1 - d.getDay();
    return addDays(ymdStr, delta);
  }

  function atTime(ymdStr, h, min) {
    const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(ymdStr);
    return new Date(+m[1], +m[2] - 1, +m[3], h, min || 0, 0).toISOString();
  }

  function ymdFromIso(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (!Number.isFinite(d.getTime())) return '';
    return ymd(d.getFullYear(), d.getMonth(), d.getDate());
  }

  function clock(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (!Number.isFinite(d.getTime())) return '';
    return d.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
  }

  function localInput(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (!Number.isFinite(d.getTime())) return '';
    const p = n => String(n).padStart(2, '0');
    return d.getFullYear() + '-' + p(d.getMonth() + 1) + '-' + p(d.getDate()) + 'T' + p(d.getHours()) + ':' + p(d.getMinutes());
  }

  function fromLocal(value) {
    if (!value) return null;
    const d = new Date(value);
    return Number.isFinite(d.getTime()) ? d.toISOString() : null;
  }

  function weekRange(monday) {
    const start = pd(monday);
    const end = pd(addDays(monday, 7));
    return { from: start.toISOString(), to: end.toISOString() };
  }

  function seedDemo() {
    if (typeof demoDb === 'undefined' || demoDb._schedSeed) return;
    demoDb._schedSeed = true;
    demoDb.salesTypes = [
      { id: 'ty-sales', name: 'Sales Appt', color: '#16233b', sort_order: 10, active: true },
      { id: 'ty-insp', name: 'Inspection', color: '#24508f', sort_order: 20, active: true },
      { id: 'ty-fu', name: 'Follow-Up', color: '#f2a93b', sort_order: 30, active: true },
      { id: 'ty-design', name: 'Design Appt', color: '#5d6975', sort_order: 40, active: true }
    ];
    demoDb.salesAppts = [
      { id: 'ap-1', title: 'Measure the front', type_id: 'ty-sales', rep_id: 'demo', customer_id: 'cu-1', job_id: 'j-pipe-appt', starts_at: atTime(day(0), 10, 0), notes: 'Bring the color deck.', status: 'open' },
      { id: 'ap-2', title: 'Roof inspection', type_id: 'ty-insp', rep_id: 'demo-sales', customer_id: 'cu-3', job_id: 'j-pipe-sales', starts_at: atTime(day(1), 14, 0), notes: '', status: 'open' },
      { id: 'ap-3', title: 'Call about color', type_id: 'ty-fu', rep_id: 'demo', customer_id: 'cu-1', job_id: null, starts_at: null, notes: 'Waiting on the homeowner.', status: 'open' },
      { id: 'ap-4', title: 'Design the porch', type_id: 'ty-design', rep_id: 'demo-mgr', customer_id: 'cu-2', job_id: null, starts_at: atTime(day(2), 9, 30), notes: '', status: 'open' },
      { id: 'ap-guest', title: 'Meet at Sample St', type_id: 'ty-sales', rep_id: 'demo-sales', customer_id: 'cu-1', job_id: 'j-1', starts_at: atTime(day(0), 11, 0), notes: 'Booked by the owner.', status: 'open' }
    ];
    if (!S.salesType) S.salesType = 'all';
    if (!S.salesRep) S.salesRep = 'all';
  }

  function typeById(id) {
    return (demoDb.salesTypes || []).find(t => t.id === id) || null;
  }

  function repName(id) {
    const t = (demoDb.team || []).find(x => x.id === id);
    if (t) return t.display_name;
    if (S.me && S.me.id === id) return S.me.display_name;
    return 'Rep';
  }

  function visibleAppts() {
    return (demoDb.salesAppts || []).filter(a => a.status !== 'cancelled' && (!isSales() || a.rep_id === (S.me && S.me.id)));
  }

  function refreshBoard() {
    if (DEMO) {
      const types = (demoDb.salesTypes || []).slice().sort((a, b) => a.sort_order - b.sort_order || a.name.localeCompare(b.name));
      const reps = isSales()
        ? [{ id: S.me.id, name: S.me.display_name }]
        : (demoDb.team || []).map(t => ({ id: t.id, name: t.display_name }));
      const appointments = visibleAppts().map(a => {
        const ty = typeById(a.type_id) || { name: 'Appointment', color: '#16233b', active: true };
        const cu = demoDb.customers.find(c => c.id === a.customer_id);
        const job = demoDb.jobs.find(j => j.id === a.job_id);
        return Object.assign({}, a, {
          type_name: ty.name, type_color: ty.color, type_active: ty.active !== false,
          rep_name: repName(a.rep_id),
          customer_name: cu ? cu.name : '', customer_phone: cu ? cu.phone : '', customer_address: cu ? cu.address : '',
          job_title: job ? job.title : ''
        });
      });
      S.board = { ok: true, role: (S.me && S.me.role) || 'owner', me: S.me && S.me.id, types: types, reps: reps, appointments: appointments };
      return Promise.resolve();
    }
    const monday = S.salesWeek || mondayOf(day(0));
    const range = weekRange(monday);
    // Pull a wide window so Prev and Next do not refetch on every tap, plus every backlog row.
    const from = new Date(new Date(range.from).getTime() - 21 * 864e5).toISOString();
    const to = new Date(new Date(range.to).getTime() + 28 * 864e5).toISOString();
    return sb.rpc('gc_sales_board', { p_from: from, p_to: to }).then(b => { S.board = b || { types: [], reps: [], appointments: [] }; }).catch(e => {
      if (e.code === 'PGRST202' || e.code === '42883') { S.board = { missing: true, types: [], reps: [], appointments: [] }; return; }
      throw e;
    });
  }

  function scheduleToggle() {
    const sales = S.schedKind === 'sales';
    return '<div class="schedtoggle" role="group" aria-label="Which schedule"><button type="button" data-act="schedkind" data-id="sales" class="' + (sales ? 'on' : '') + '" aria-pressed="' + sales + '">Sales Schedule</button><button type="button" data-act="schedkind" data-id="install" class="' + (sales ? '' : 'on') + '" aria-pressed="' + !sales + '">Install Schedule</button></div>';
  }

  function chip(act, id, label, on) {
    return '<button type="button" data-act="' + act + '" data-id="' + esc(id) + '" class="' + (on ? 'on' : '') + '" aria-pressed="' + on + '">' + esc(label) + '</button>';
  }

  function badge(name, color) {
    const amber = String(color || '').toLowerCase() === '#f2a93b';
    return '<span class="tbadge' + (amber ? ' amber' : '') + '" style="' + (amber ? '' : 'background:' + esc(color || '#16233b')) + '">' + esc(name || 'Appointment') + '</span>';
  }

  function card(a) {
    const when = a.starts_at ? clock(a.starts_at) : 'Backlog';
    return '<button class="card appt" data-act="openappt" data-id="' + esc(a.id) + '"><div class="title">' + esc(a.title) + '</div><div style="margin-top:6px">' + badge(a.type_name, a.type_color) + '</div><div class="mut" style="margin-top:6px">' + esc(when) + (a.status === 'done' ? ' · Done' : '') + '</div><div class="mut">' + esc(a.rep_name || '') + (a.customer_name ? ' · ' + esc(a.customer_name) : '') + (a.job_title ? '<br>' + esc(a.job_title) : '') + '</div></button>';
  }

  function salesBody() {
    const b = S.board;
    if (b && b.missing) return '<div class="card"><p class="mut">Run sql/sales-pipeline-schedule.sql, then refresh.</p></div>';
    if (!b) return '<div class="card"><p class="mut">Loading the sales schedule…</p></div>';
    if (!S.salesWeek) S.salesWeek = mondayOf(day(0));
    if (!S.salesType) S.salesType = 'all';
    if (!S.salesRep) S.salesRep = 'all';
    const monday = S.salesWeek;
    const types = b.types || [];
    const used = {};
    (b.appointments || []).forEach(a => { used[a.type_id] = 1; });
    const chipTypes = types.filter(t => t.active !== false || used[t.id]);
    const typeChips = '<div class="chiprow" role="group" aria-label="Appointment type">' + chip('appttype', 'all', 'All', S.salesType === 'all') + chipTypes.map(t => chip('appttype', t.id, t.name, S.salesType === t.id)).join('') + '</div>';
    const repChips = isSales() ? '' : '<div class="chiprow" role="group" aria-label="Rep">' + chip('apptrep', 'all', 'All reps', S.salesRep === 'all') + (b.reps || []).map(r => chip('apptrep', r.id, r.name, S.salesRep === r.id)).join('') + '</div>';
    let rows = (b.appointments || []).slice();
    if (S.salesType !== 'all') rows = rows.filter(a => a.type_id === S.salesType);
    if (!isSales() && S.salesRep !== 'all') rows = rows.filter(a => a.rep_id === S.salesRep);
    const backlog = rows.filter(a => !a.starts_at);
    const labelEnd = pd(addDays(monday, 6));
    const label = pd(monday).toLocaleDateString('en-US', { month: 'short', day: 'numeric' }) + ' – ' + labelEnd.toLocaleDateString('en-US', { month: 'short', day: 'numeric' });
    const head = '<div class="row" style="align-items:center;margin-bottom:8px"><button class="link" data-act="apptnav" data-id="-1" aria-label="Previous week">‹ Prev</button><div class="title">' + esc(label) + '</div><button class="link" data-act="appttoday">Today</button><button class="link" data-act="apptnav" data-id="1" aria-label="Next week">Next ›</button></div>';
    let cols = '<div class="sales-col"><h2>Backlog</h2>' + (backlog.length ? backlog.map(card).join('') : '<div class="mut">Nothing waiting.</div>') + '<button class="btn ghost" data-act="newappt" data-backlog="1">+ Add</button></div>';
    for (let n = 0; n < 7; n++) {
      const k = addDays(monday, n);
      const mine = rows.filter(a => a.starts_at && ymdFromIso(a.starts_at) === k);
      cols += '<div class="sales-col"><h2>' + esc(pd(k).toLocaleDateString('en-US', { weekday: 'short', month: 'short', day: 'numeric' })) + (k === day(0) ? ' ' : '') + '</h2>' +
        (k === day(0) ? '<div class="mut" style="margin:-6px 0 8px">Today</div>' : '') +
        (mine.length ? mine.map(card).join('') : '<div class="mut">Nothing scheduled.</div>') +
        '<button class="btn ghost" data-act="newappt" data-date="' + k + '">+ Add</button></div>';
    }
    const suggest = S.salesSuggest ? '<div class="card"><div class="title">Move this job to Appointment Set?</div><p class="mut" style="margin:6px 0 0">' + esc(S.salesSuggest.title || 'This job') + ' is still earlier in the pipeline.</p><div class="two"><button class="btn" data-act="suggestmove"' + dis() + '>Move it</button><button class="btn ghost" data-act="suggestno">Not now</button></div></div>' : '';
    const typesLink = isOwner() ? '<button class="link" data-act="opentypes">Appointment types</button>' : '';
    return typeChips + repChips + '<div class="card" style="padding-bottom:6px">' + head + '</div>' + suggest + '<div class="sales-board">' + cols + '</div>' + typesLink;
  }

  function apptById(id) {
    return ((S.board && S.board.appointments) || []).find(a => a.id === id) || null;
  }

  function apptForm() {
    const a = S.apptDraft || {};
    const types = ((S.board && S.board.types) || []).filter(t => t.active !== false || t.id === a.type_id);
    const reps = (S.board && S.board.reps) || [];
    const repField = isSales() ? '' : '<label for="apprep">Rep</label><select id="apprep" name="rep_id">' + reps.map(r => '<option value="' + esc(r.id) + '"' + ((a.rep_id || (S.me && S.me.id)) === r.id ? ' selected' : '') + '>' + esc(r.name) + '</option>').join('') + '</select>';
    const owns = (id, list) => !id || list.some(x => x.id === id);
    const guest = isSales() && a.id && (!owns(a.customer_id, S.customers) || !owns(a.job_id, S.jobs));
    const who = guest
      ? '<div class="card" style="box-shadow:none;background:var(--mist);margin-top:12px"><div class="mut">Job</div><div class="title">' + esc(a.job_title || 'No job') + '</div><div class="mut" style="margin-top:8px">Customer</div><div>' + esc(a.customer_name || 'No customer') + '</div>' + (a.customer_phone ? '<div>' + esc(a.customer_phone) + '</div>' : '') + (a.customer_address ? '<div>' + esc(a.customer_address) + '</div>' : '') + '<p class="mut" style="margin:8px 0 0">This visit is on your calendar. The rest of the job stays with the rep who owns it.</p></div><input type="hidden" name="customer_id" value="' + esc(a.customer_id || '') + '"><input type="hidden" name="job_id" value="' + esc(a.job_id || '') + '">'
      : '<label for="appcu">Customer</label><select id="appcu" name="customer_id"><option value="">No customer</option>' + S.customers.map(c => '<option value="' + esc(c.id) + '"' + (a.customer_id === c.id ? ' selected' : '') + '>' + esc(c.name) + '</option>').join('') + '</select>' +
        '<label for="appjob">Job</label><select id="appjob" name="job_id"><option value="">No job</option>' + S.jobs.map(j => '<option value="' + esc(j.id) + '"' + (a.job_id === j.id ? ' selected' : '') + '>' + esc(j.title) + '</option>').join('') + '</select>';
    return msgHtml() + '<form data-form="salesappt" class="card"><label for="apptitle">Title</label><input id="apptitle" name="title" required maxlength="200" value="' + esc(a.title || '') + '">' +
      '<label for="apptype">Type</label><select id="apptype" name="type_id">' + types.map(t => '<option value="' + esc(t.id) + '"' + (a.type_id === t.id ? ' selected' : '') + '>' + esc(t.name) + '</option>').join('') + '</select>' +
      repField +
      '<label for="appwhen">Date and time</label><input id="appwhen" name="starts_at" type="datetime-local" value="' + esc(localInput(a.starts_at)) + '"><p class="mut" style="margin:6px 0 0">Leave the time empty to keep it in the backlog.</p>' +
      who +
      '<label for="appnotes">Notes</label><textarea id="appnotes" name="notes" maxlength="4000">' + esc(a.notes || '') + '</textarea>' +
      '<label for="appstat">Status</label><select id="appstat" name="status"><option value="open"' + (a.status !== 'done' && a.status !== 'cancelled' ? ' selected' : '') + '>Open</option><option value="done"' + (a.status === 'done' ? ' selected' : '') + '>Done</option><option value="cancelled"' + (a.status === 'cancelled' ? ' selected' : '') + '>Cancelled</option></select>' +
      '<button class="btn"' + dis() + '>Save appointment</button></form>';
  }

  function typesBody() {
    const types = ((S.board && S.board.types) || []).slice().sort((a, b) => a.sort_order - b.sort_order);
    const rows = types.map(t => '<div class="card" data-type="' + esc(t.id) + '"><div class="type-row"><button type="button" class="swatch" style="background:' + esc(t.color) + '" data-act="typecolor" data-id="' + esc(t.id) + '" aria-label="Change color"></button><input type="text" maxlength="40" value="' + esc(t.name) + '" data-name="' + esc(t.id) + '" aria-label="Type name"><button class="link" data-act="typeup" data-id="' + esc(t.id) + '" aria-label="Move ' + esc(t.name) + ' up">Up</button><button class="link" data-act="typedown" data-id="' + esc(t.id) + '" aria-label="Move ' + esc(t.name) + ' down">Down</button></div><div class="two"><button class="btn ghost" data-act="typesave" data-id="' + esc(t.id) + '"' + dis() + '>' + (t.active === false ? 'Save and keep inactive' : 'Save') + '</button><button class="btn ghost" data-act="typetoggle" data-id="' + esc(t.id) + '"' + dis() + '>' + (t.active === false ? 'Activate' : 'Deactivate') + '</button></div></div>').join('');
    return msgHtml() + '<p class="mut">Deactivating a type hides it from new appointments. Appointments that already use it keep the name.</p>' + rows +
      '<h2>New type</h2><form data-form="salestype" class="card"><label for="ntname">Name</label><input id="ntname" name="name" maxlength="40" required><label for="ntcolor">Color</label><select id="ntcolor" name="color">' + COLORS.map(c => '<option value="' + c + '">' + c + '</option>').join('') + '</select><button class="btn"' + dis() + '>Add type</button></form>';
  }

  function enforceRep(requested) {
    const role = (S.me && S.me.role) || 'owner';
    const decided = SubbitSales.resolveRep(role, S.me && S.me.id, requested || null);
    if (decided.error) throw appErr(decided.error);
    if (!isSales() && requested && !(demoDb.team || []).some(t => t.id === requested)) throw appErr('rep_not_allowed');
    return decided.rep;
  }

  async function saveAppt(draft) {
    const rep = DEMO ? enforceRep(isSales() ? null : draft.rep_id) : (isSales() ? null : (draft.rep_id || null));
    if (DEMO) {
      const ty = typeById(draft.type_id);
      if (!ty || (ty.active === false && ty.id !== (draft.kept_type || ''))) {
        const existing = demoDb.salesAppts.find(a => a.id === draft.id);
        if (!ty || !existing || existing.type_id !== draft.type_id || ty.active === false && existing.type_id !== draft.type_id) throw appErr('type_inactive');
      }
      if (!String(draft.title || '').trim()) throw appErr('title_required');
      let row = draft.id ? demoDb.salesAppts.find(a => a.id === draft.id) : null;
      if (draft.id && (!row || (isSales() && row.rep_id !== S.me.id))) throw appErr('not_found');
      const owns = (rec) => rec && (rec.created_by === S.me.id || rec.assigned_to === S.me.id);
      if (isSales()) {
        const cu = draft.customer_id ? demoDb.customers.find(c => c.id === draft.customer_id) : null;
        const job = draft.job_id ? demoDb.jobs.find(j => j.id === draft.job_id) : null;
        if (draft.customer_id && (!row || row.customer_id !== draft.customer_id) && !owns(cu)) throw appErr('customer_not_found');
        if (draft.job_id && (!row || row.job_id !== draft.job_id) && !owns(job)) throw appErr('job_not_found');
        if (row && !draft.customer_id && row.customer_id && !owns(demoDb.customers.find(c => c.id === row.customer_id))) draft.customer_id = row.customer_id;
        if (row && !draft.job_id && row.job_id && !owns(demoDb.jobs.find(j => j.id === row.job_id))) draft.job_id = row.job_id;
      }
      if (!row) {
        if (ty && ty.active === false) throw appErr('type_inactive');
        row = { id: uuid() };
        demoDb.salesAppts.push(row);
      } else if (ty && ty.active === false && row.type_id !== draft.type_id) throw appErr('type_inactive');
      Object.assign(row, {
        title: String(draft.title).trim(), type_id: draft.type_id, rep_id: rep,
        customer_id: draft.customer_id || null, job_id: draft.job_id || null,
        starts_at: draft.starts_at || null, notes: draft.notes || '', status: draft.status || 'open'
      });
      let suggest = null;
      if (row.starts_at && row.job_id && row.status !== 'cancelled') {
        const job = demoDb.jobs.find(j => j.id === row.job_id);
        const ownsJob = job && (!isSales() || job.created_by === S.me.id || job.assigned_to === S.me.id);
        if (ownsJob && ['new_lead', 'contacted'].indexOf(SubbitSales.stageOf(job.status, job.start_date)) >= 0) suggest = job;
      }
      return { id: row.id, suggest_stage: suggest ? 'appointment_set' : null, suggest_job_id: suggest ? suggest.id : null, suggest_title: suggest ? suggest.title : '' };
    }
    const saved = await sb.rpc('gc_sales_appointment_save', {
      p_id: draft.id || null, p_title: draft.title, p_type_id: draft.type_id, p_rep_id: rep,
      p_customer_id: draft.customer_id || null, p_job_id: draft.job_id || null,
      p_starts_at: draft.starts_at || null, p_notes: draft.notes || '', p_status: draft.status || 'open'
    });
    if (saved && saved.suggest_job_id) {
      const job = jobById(saved.suggest_job_id);
      saved.suggest_title = job ? job.title : '';
    }
    return saved;
  }

  async function saveType(payload) {
    if (!isOwner()) throw appErr('owner_only');
    if (DEMO) {
      if (payload.direction) {
        const list = demoDb.salesTypes.slice().sort((a, b) => a.sort_order - b.sort_order || a.id.localeCompare(b.id));
        const i = list.findIndex(t => t.id === payload.id);
        const j = payload.direction === 'up' ? i - 1 : i + 1;
        if (i < 0) throw appErr('not_found');
        if (j < 0 || j >= list.length) return { ok: true };
        const tmp = list[i].sort_order;
        list[i].sort_order = list[j].sort_order;
        list[j].sort_order = tmp;
        return { ok: true };
      }
      const name = String(payload.name || '').trim();
      if (!name) throw appErr('type_name_required');
      if (!/^#[0-9A-Fa-f]{6}$/.test(payload.color || '')) throw appErr('type_color_invalid');
      if (demoDb.salesTypes.some(t => t.name.toLowerCase() === name.toLowerCase() && t.id !== payload.id)) throw appErr('type_name_taken');
      if (!payload.id) {
        const sort = demoDb.salesTypes.reduce((m, t) => Math.max(m, t.sort_order), 0) + 10;
        demoDb.salesTypes.push({ id: uuid(), name: name, color: payload.color, sort_order: sort, active: payload.active !== false });
      } else {
        const t = typeById(payload.id);
        if (!t) throw appErr('not_found');
        t.name = name; t.color = payload.color; if (payload.active != null) t.active = payload.active;
      }
      return { ok: true };
    }
    return sb.rpc('gc_sales_type_save', {
      p_id: payload.id || null, p_name: payload.name || null, p_color: payload.color || null,
      p_active: payload.active == null ? null : payload.active, p_direction: payload.direction || null
    });
  }

  function readTypeCard(id) {
    const name = document.querySelector('[data-name="' + id + '"]');
    const sw = document.querySelector('[data-act="typecolor"][data-id="' + id + '"]');
    const t = ((S.board && S.board.types) || []).find(x => x.id === id) || typeById(id);
    return { id: id, name: name ? name.value : (t && t.name), color: (t && t.color) || '#16233b', active: t ? t.active !== false : true };
  }

  const OWNS = { schedkind: 1, appttype: 1, apptrep: 1, apptnav: 1, appttoday: 1, openappt: 1, newappt: 1, opentypes: 1, suggestmove: 1, suggestno: 1, typeup: 1, typedown: 1, typesave: 1, typetoggle: 1, typecolor: 1 };

  function onClick(ev) {
    const b = ev.target.closest('[data-act]');
    if (!b || !OWNS[b.dataset.act]) return;
    ev.preventDefault();
    ev.stopImmediatePropagation();
    const act = b.dataset.act, id = b.dataset.id;
    if (act === 'schedkind') {
      S.schedKind = id === 'sales' ? 'sales' : 'install';
      S.msg = null;
      if (S.schedKind === 'sales' && !S.salesWeek) S.salesWeek = mondayOf(day(0));
      render();
      const main = document.querySelector('#app main');
      if (main && S.schedKind === 'sales') main.classList.add('sales-wide');
      return;
    }
    if (act === 'appttype') { S.salesType = id; render(); return; }
    if (act === 'apptrep') { S.salesRep = id; render(); return; }
    if (act === 'apptnav') { S.salesWeek = addDays(S.salesWeek || mondayOf(day(0)), 7 * Number(id)); render(); return; }
    if (act === 'appttoday') { S.salesWeek = mondayOf(day(0)); render(); return; }
    if (act === 'newappt') {
      const ty = ((S.board && S.board.types) || []).find(t => t.active !== false);
      S.apptDraft = { title: '', type_id: ty ? ty.id : '', rep_id: S.me && S.me.id, customer_id: '', job_id: '', starts_at: b.dataset.date ? atTime(b.dataset.date, 9, 0) : null, notes: '', status: 'open' };
      go({ kind: 'salappt' }); render(); return;
    }
    if (act === 'openappt') {
      const a = apptById(id);
      if (!a) return;
      S.apptDraft = Object.assign({}, a);
      go({ kind: 'salappt' }); render(); return;
    }
    if (act === 'opentypes') { go({ kind: 'saltypes' }); render(); return; }
    if (act === 'suggestno') { S.salesSuggest = null; render(); return; }
    if (act === 'suggestmove') {
      const s = S.salesSuggest;
      if (!s) return;
      if (offlineNow()) { noteOffline(); return; }
      run(async () => {
        if (DEMO) {
          const j = demoDb.jobs.find(x => x.id === s.jobId);
          SubbitSales.applyStage(j, 'appointment_set', null, null, false);
        } else await sb.rpc('gc_job_set_stage', { p_id: s.jobId, p_stage: 'appointment_set', p_lost_reason: null, p_next_follow_up: null, p_set_follow_up: false });
        S.salesSuggest = null;
        await api.loadData();
      }, 'Moved to Appointment Set.');
      return;
    }
    if (act === 'typecolor') {
      const t = typeById(id) || ((S.board.types || []).find(x => x.id === id));
      if (!t) return;
      const i = COLORS.indexOf(String(t.color).toLowerCase());
      t.color = COLORS[(i + 1) % COLORS.length];
      const live = (S.board.types || []).find(x => x.id === id);
      if (live) live.color = t.color;
      render(); return;
    }
    if (act === 'typeup' || act === 'typedown' || act === 'typesave' || act === 'typetoggle') {
      if (offlineNow()) { noteOffline(); return; }
      const card = readTypeCard(id);
      if (act === 'typetoggle') card.active = card.active === false ? true : false;
      const payload = act === 'typeup' || act === 'typedown'
        ? { id: id, direction: act === 'typeup' ? 'up' : 'down' }
        : card;
      if (act === 'typetoggle') payload.active = card.active;
      run(async () => { await saveType(payload); await refreshBoard(); }, act === 'typetoggle' ? (payload.active ? 'Type activated.' : 'Type deactivated. Existing appointments still show it.') : 'Saved.');
    }
  }

  function onSubmit(ev) {
    const form = ev.target.closest('[data-form]');
    if (!form) return;
    if (form.dataset.form !== 'salesappt' && form.dataset.form !== 'salestype') return;
    ev.preventDefault();
    ev.stopImmediatePropagation();
    if (offlineNow()) { noteOffline(); return; }
    const f = fields(form);
    if (form.dataset.form === 'salestype') {
      run(async () => { await saveType({ name: f.name, color: f.color, active: true }); await refreshBoard(); }, 'Type added.');
      return;
    }
    const draft = {
      id: S.apptDraft && S.apptDraft.id, title: f.title, type_id: f.type_id,
      rep_id: f.rep_id || (S.me && S.me.id), customer_id: f.customer_id, job_id: f.job_id,
      starts_at: fromLocal(f.starts_at), notes: f.notes, status: f.status || 'open',
      kept_type: S.apptDraft && S.apptDraft.type_id
    };
    run(async () => {
      const saved = await saveAppt(draft);
      S.apptDraft = null;
      await api.loadData();
      if (saved && saved.suggest_stage) S.salesSuggest = { jobId: saved.suggest_job_id, title: saved.suggest_title };
      back();
    }, 'Appointment saved.');
  }

  function ownsEdit(e) { return !!(e && (e.kind === 'salappt' || e.kind === 'saltypes')); }
  function editTitle(e) { return e.kind === 'saltypes' ? 'Appointment types' : ((S.apptDraft && S.apptDraft.id) ? 'Appointment' : 'New appointment'); }
  function editBody(e) { return e.kind === 'saltypes' ? typesBody() : apptForm(); }

  seedDemo();
  SubbitSales.onAfterLoad(() => refreshBoard());
  const prevOwns = SubbitSales.ownsEdit;
  const prevTitle = SubbitSales.editTitle;
  const prevBody = SubbitSales.editBody;
  SubbitSales.ownsEdit = e => ownsEdit(e) || prevOwns(e);
  SubbitSales.editTitle = e => ownsEdit(e) ? editTitle(e) : prevTitle(e);
  SubbitSales.editBody = e => ownsEdit(e) ? editBody(e) : prevBody(e);
  SubbitSales.scheduleToggle = scheduleToggle;
  SubbitSales.salesBody = salesBody;
  document.addEventListener('click', onClick, true);
  document.addEventListener('submit', onSubmit, true);
  const origRender = render;
  render = function () {
    origRender();
    const main = document.querySelector('#app main');
    if (main && S.view === 'app' && !S.edit && S.tab === 'schedule' && S.schedKind === 'sales') main.classList.add('sales-wide');
  };
})();
