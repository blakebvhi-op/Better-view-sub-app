/* Sales pipeline for the contractor app. Loaded after contractor/index.html.
   Demo and the live gc_pipeline / gc_job_set_stage calls share these stage rules.
   Won is status "approved". Ready to Schedule is "sent_to_production". */
(function (factory) {
  const api = factory();
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  if (typeof window !== 'undefined') {
    window.SubbitSales = api;
    api.install();
  }
})(function () {
  const STALE_DAYS = 14;
  const ZONE = 'America/Chicago';
  const OPEN = ['new_lead', 'contacted', 'appointment_set', 'estimate_sent'];
  const SALES = OPEN.concat(['approved', 'lost']);
  const PROD = ['sent_to_production', 'scheduled', 'in_progress', 'complete', 'paid'];
  const ORDER = SALES.concat(PROD);
  const LABEL = {
    new_lead: 'New Lead', contacted: 'Contacted', appointment_set: 'Appointment Set',
    estimate_sent: 'Estimate Sent', approved: 'Won', lost: 'Lost',
    sent_to_production: 'Ready to Schedule', scheduled: 'Scheduled', in_progress: 'In Progress',
    complete: 'Complete', paid: 'Paid'
  };
  const DOT = {
    new_lead: '#8c96a1', contacted: '#24508f', appointment_set: '#1b3157', estimate_sent: '#f2a93b',
    approved: '#16233b', lost: '#b8322a', sent_to_production: '#5d6975', scheduled: '#24508f',
    in_progress: '#8a5a0b', complete: '#16233b', paid: '#1b3157'
  };
  const LOST = [
    ['price', 'Price'],
    ['other_contractor', 'Went with another contractor'],
    ['no_response', 'No response'],
    ['not_ready', 'Not ready'],
    ['other', 'Other']
  ];
  const LOST_OK = { price: 1, other_contractor: 1, no_response: 1, not_ready: 1, other: 1 };
  const SETTABLE = { new_lead: 1, contacted: 1, appointment_set: 1, estimate_sent: 1, approved: 1, lost: 1, scheduled: 1, in_progress: 1, complete: 1, paid: 1 };
  let afterLoad = null;

  function stageOf(status, startDate) {
    const s = status == null ? '' : String(status).trim();
    if (!s) return 'new_lead';
    if (s === 'open') return startDate ? 'scheduled' : 'new_lead';
    if (ORDER.indexOf(s) >= 0 || s === 'cancelled') return s;
    return 'new_lead';
  }

  function chicagoDate(ms) {
    return new Intl.DateTimeFormat('en-CA', { timeZone: ZONE, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(ms));
  }

  function inChicagoMonth(iso, nowMs) {
    if (!iso) return false;
    const t = new Date(iso).getTime();
    if (!Number.isFinite(t)) return false;
    return chicagoDate(t).slice(0, 7) === chicagoDate(nowMs).slice(0, 7);
  }

  function annotate(job, nowMs, staleDays) {
    const stage = stageOf(job.status, job.start_date);
    const changed = job.stage_changed_at ? new Date(job.stage_changed_at).getTime() : null;
    const days = changed == null || !Number.isFinite(changed) ? 0 : Math.max(0, Math.floor((nowMs - changed) / 864e5));
    const stale = stage === 'estimate_sent' && changed != null && changed < nowMs - (staleDays == null ? STALE_DAYS : staleDays) * 864e5;
    const today = chicagoDate(nowMs);
    const follow = job.next_follow_up ? String(job.next_follow_up).slice(0, 10) : '';
    return {
      stage: stage, days_in_stage: days, stale: stale,
      follow_up_overdue: !!(follow && follow < today)
    };
  }

  function amountOf(job) {
    const n = Number(job.contract_amount);
    return Number.isFinite(n) ? n : 0;
  }

  function summarize(jobs, nowMs, staleDays) {
    const days = staleDays == null ? STALE_DAYS : staleDays;
    const rows = (jobs || []).filter(j => j.status !== 'cancelled').map(j => {
      const extra = annotate(j, nowMs, days);
      return Object.assign({}, j, extra);
    });
    const stages = ORDER.map(key => {
      const mine = rows.filter(j => j.stage === key);
      return {
        key: key, label: LABEL[key], lane: SALES.indexOf(key) >= 0 ? 'sales' : 'production',
        count: mine.length, amount: mine.reduce((t, j) => t + amountOf(j), 0)
      };
    });
    const open = rows.filter(j => OPEN.indexOf(j.stage) >= 0);
    const won = rows.filter(j => inChicagoMonth(j.won_at, nowMs));
    const lost = rows.filter(j => inChicagoMonth(j.lost_at, nowMs));
    const denom = won.length + lost.length;
    return {
      ok: true,
      stale_days: days,
      month_label: new Intl.DateTimeFormat('en-US', { timeZone: ZONE, month: 'long', year: 'numeric' }).format(new Date(nowMs)),
      header: {
        open_count: open.length,
        open_amount: open.reduce((t, j) => t + amountOf(j), 0),
        won_count: won.length,
        won_amount: won.reduce((t, j) => t + amountOf(j), 0),
        lost_count: lost.length,
        win_rate: denom ? Math.round((won.length / denom) * 10000) / 10000 : null
      },
      stages: stages,
      jobs: rows
    };
  }

  function resolveRep(role, callerId, requestedRep) {
    if (role === 'salesman') {
      if (requestedRep && requestedRep !== callerId) return { error: 'rep_not_allowed' };
      return { rep: callerId };
    }
    if (role !== 'owner' && role !== 'manager') return { error: 'not_allowed' };
    return { rep: requestedRep || callerId };
  }

  function dollars(n) {
    return moneyShort(cents(n || 0));
  }

  function headerBits(h) {
    h = h || {};
    const rate = h.win_rate == null || h.win_rate === '' ? 'no decisions yet' : Math.round(Number(h.win_rate) * 100) + '% win rate';
    return {
      open: (Number(h.open_count) || 0) + ' open · ' + dollars(h.open_amount),
      won: 'Won this month ' + dollars(h.won_amount) + ' · ' + rate
    };
  }

  function dot(key) {
    return '<i class="pdot" style="background:' + DOT[key] + '" aria-hidden="true"></i>';
  }

  function markers(j) {
    return (j.stale ? '<span class="pill stale">Stale</span>' : '') + (j.follow_up_overdue ? '<span class="pill overdue">Overdue</span>' : '');
  }

  function homeCard() {
    if (typeof S === 'undefined') return '';
    const p = S.pipeline;
    if (p && p.missing) return '<div class="card"><div class="title">Pipeline</div><p class="mut" style="margin:6px 0 0">The database is missing the pipeline update. Run sql/sales-pipeline-schedule.sql, then refresh.</p></div>';
    if (!p || !p.header) return '';
    const h = headerBits(p.header);
    const rows = (p.stages || []).map(s => '<div class="pipe-row">' + dot(s.key) + '<span>' + esc(s.label) + '</span><b>' + (Number(s.count) || 0) + '</b><b>' + esc(dollars(s.amount)) + '</b></div>').join('');
    return '<button class="card pipe-card" data-act="openpipeline"><div class="row" style="align-items:flex-start"><div><div class="title">Pipeline</div><div class="mut">' + esc(h.open) + '</div><div class="mut">' + esc(h.won) + '</div></div>' + (typeof ICON !== 'undefined' ? ICON.chev : '') + '</div><div class="pipe-list">' + rows + '</div></button>';
  }

  function pipelineBody() {
    const p = S.pipeline || { stages: [], jobs: [], header: {} };
    if (p.missing) return '<div class="card"><p class="mut">Run sql/sales-pipeline-schedule.sql, then refresh.</p></div>';
    const h = headerBits(p.header);
    const jobs = p.jobs || [];
    const sections = (p.stages || []).map(s => {
      const mine = jobs.filter(j => j.stage === s.key);
      const cards = mine.length ? mine.map(j => {
        const who = j.customer_name || custName(j);
        return '<button class="card" data-act="openjob" data-id="' + esc(j.id) + '"><div class="row"><div><div class="title">' + esc(j.title) + '</div>' +
          (who ? '<div class="mut">' + esc(who) + '</div>' : '') +
          '<div class="mut">' + (j.days_in_stage ? esc(j.days_in_stage) + ' days in stage' : 'Just moved') + (j.rep_name ? ' · ' + esc(j.rep_name) : '') + '</div></div><div style="text-align:right">' +
          '<div class="title">' + esc(j.contract_amount == null ? '—' : dollars(j.contract_amount)) + '</div>' + markers(j) + '</div></div></button>';
      }).join('') : '<div class="mut" style="padding:0 2px 8px">None.</div>';
      return '<h2>' + dot(s.key) + ' ' + esc(s.label) + ' <span class="mut">' + (Number(s.count) || 0) + ' · ' + esc(dollars(s.amount)) + '</span></h2>' + cards;
    }).join('');
    return '<div class="card pipe-head"><div class="title">' + esc(h.open) + '</div><div class="mut">' + esc(h.won) + '</div><p class="mut" style="margin:8px 0 0">Open pipeline is New Lead through Estimate Sent. Won and the win rate are ' + esc(p.month_label || 'this month') + '.</p></div>' + sections;
  }

  function jobPanel(j) {
    if (!j) return '';
    const stage = j.stage || stageOf(j.status, j.start_date);
    const sales = typeof isSales === 'function' && isSales();
    const lockedProd = sales && PROD.indexOf(j.status) >= 0;
    const opts = (sales ? SALES : SALES.concat(['scheduled', 'in_progress', 'complete', 'paid']));
    const current = stage === 'sent_to_production' ? '<option value="sent_to_production" selected>Ready to Schedule</option>' : '';
    const select = lockedProd
      ? '<p style="margin:0"><span class="pill">' + esc(LABEL[stage] || stage) + '</span></p><p class="mut" style="margin:8px 0 0">An owner or manager moves production stages.</p>'
      : '<label for="pipestage">Stage</label><select id="pipestage" name="stage">' + current + opts.map(k => '<option value="' + k + '"' + (k === stage ? ' selected' : '') + '>' + esc(LABEL[k]) + '</option>').join('') + '</select>' +
        '<div id="lostbox"' + (stage === 'lost' ? '' : ' hidden') + '><label for="lostreason">Why it was lost</label><select id="lostreason" name="lost_reason"><option value="">Choose a reason</option>' +
        LOST.map(r => '<option value="' + r[0] + '"' + (j.lost_reason === r[0] ? ' selected' : '') + '>' + esc(r[1]) + '</option>').join('') + '</select></div>';
    const follow = j.next_follow_up ? String(j.next_follow_up).slice(0, 10) : '';
    const send = j.status === 'approved'
      ? '<button type="button" class="btn" data-act="sendprod" data-confirm="Yes, send to production"' + dis() + '>Send to production</button><p class="mut" style="margin:8px 0 0">This marks the job Ready to Schedule so it can be put on the install calendar.</p>'
      : '';
    return '<h2>Pipeline</h2><form data-form="pipestage" class="card">' + markers(j) + select +
      '<label for="pipefollow">Next follow-up</label><input id="pipefollow" name="next_follow_up" type="date" value="' + esc(follow) + '">' +
      (j.follow_up_overdue ? '<p class="mut" style="margin:6px 0 0">That follow-up date has passed.</p>' : '') +
      (j.stale ? '<p class="mut" style="margin:6px 0 0">This estimate has sat more than ' + esc(String((S.pipeline && S.pipeline.stale_days) || STALE_DAYS)) + ' days.</p>' : '') +
      '<button class="btn ghost"' + dis() + '>' + (lockedProd ? 'Save follow-up' : 'Save stage') + '</button>' + send + '</form>';
  }

  function seesJob(j) {
    if (!isSales()) return true;
    return !!(S.me && j && (j.created_by === S.me.id || j.assigned_to === S.me.id));
  }

  function applyStage(j, stage, reason, follow, setFollow) {
    if (!j || !seesJob(j)) throw appErr('job_not_found');
    if (isSales() && stage && (['scheduled', 'in_progress', 'complete', 'paid'].indexOf(stage) >= 0 || ['sent_to_production', 'scheduled', 'in_progress', 'complete', 'paid'].indexOf(j.status) >= 0)) {
      throw appErr('production_manager_only');
    }
    if (stage === 'lost' && !LOST_OK[reason]) throw appErr('lost_reason_required');
    if (stage && !SETTABLE[stage]) throw appErr('stage_invalid');
    if (!stage && !setFollow) throw appErr('stage_invalid');
    if (stage && stage !== j.status) {
      j.status = stage;
      j.stage_changed_at = new Date().toISOString();
      if (stage === 'approved') { j.won_at = new Date().toISOString(); j.lost_at = null; j.lost_reason = null; }
      else if (stage === 'lost') { j.lost_at = new Date().toISOString(); j.won_at = null; j.lost_reason = reason; }
      else if (['scheduled', 'in_progress', 'complete', 'paid', 'sent_to_production'].indexOf(stage) >= 0) { j.lost_at = null; j.lost_reason = null; }
      else { j.won_at = null; j.lost_at = null; j.lost_reason = null; }
    } else if (stage === 'lost') j.lost_reason = reason;
    if (setFollow) j.next_follow_up = follow || null;
  }

  async function saveStage(id, stage, reason, follow) {
    if (DEMO) {
      const j = demoDb.jobs.find(x => x.id === id);
      applyStage(j, stage, reason, follow, true);
      return { ok: true };
    }
    return sb.rpc('gc_job_set_stage', {
      p_id: id, p_stage: stage || null, p_lost_reason: reason || null,
      p_next_follow_up: follow || null, p_set_follow_up: true
    });
  }

  async function sendProduction(id) {
    if (DEMO) {
      const j = demoDb.jobs.find(x => x.id === id);
      if (!j || !seesJob(j)) throw appErr('job_not_found');
      if (j.status !== 'approved') throw appErr('job_not_approved');
      j.status = 'sent_to_production';
      j.stage_changed_at = new Date().toISOString();
      j.lost_at = null;
      j.lost_reason = null;
      return { ok: true, status: 'sent_to_production' };
    }
    return sb.rpc('gc_job_send_to_production', { p_id: id });
  }

  function refreshPipeline() {
    if (DEMO) {
      const now = Date.now();
      const visible = S.jobs.filter(j => j.status !== 'cancelled' && seesJob(j));
      S.pipeline = summarize(visible, now, STALE_DAYS);
      S.pipeline.role = (S.me && S.me.role) || 'owner';
      const by = {};
      S.pipeline.jobs.forEach(j => { by[j.id] = j; });
      S.jobs.forEach(j => {
        const a = by[j.id];
        if (!a) return;
        j.stage = a.stage; j.stale = a.stale; j.follow_up_overdue = a.follow_up_overdue; j.days_in_stage = a.days_in_stage;
      });
      return Promise.resolve();
    }
    return sb.rpc('gc_pipeline').then(p => {
      S.pipeline = p || {};
      const by = {};
      (S.pipeline.jobs || []).forEach(j => { by[j.id] = j; });
      S.jobs.forEach(j => {
        const a = by[j.id];
        if (!a) return;
        ['stage', 'stale', 'follow_up_overdue', 'days_in_stage', 'next_follow_up', 'lost_reason', 'won_at', 'lost_at', 'stage_changed_at', 'rep_name'].forEach(k => { j[k] = a[k]; });
      });
    }).catch(e => {
      if (e.code === 'PGRST202' || e.code === '42883') { S.pipeline = { missing: true, stages: [], jobs: [], header: {} }; return; }
      throw e;
    });
  }

  function seedDemo() {
    if (typeof demoDb === 'undefined' || demoDb._pipeSeed) return;
    demoDb._pipeSeed = true;
    const ago = n => new Date(Date.now() - n * 864e5).toISOString();
    const add = row => { if (!demoDb.jobs.some(j => j.id === row.id)) demoDb.jobs.push(row); };
    add({ id: 'j-pipe-contact', customer_id: 'cu-1', title: 'Call back on the porch', address: '123 Sample St, Anytown, WI', description: '', notes: '', contract_amount: 6400, start_date: null, end_date: null, status: 'contacted', photos: [], checklist: [], created_by: 'demo', assigned_to: 'demo', stage_changed_at: ago(3), next_follow_up: day(-1), lost_reason: null, won_at: null, lost_at: null });
    add({ id: 'j-pipe-est', customer_id: 'cu-2', title: 'Estimate for the addition', address: '456 Example Ave, Anytown, WI', description: '', notes: '', contract_amount: 11200, start_date: null, end_date: null, status: 'estimate_sent', photos: [], checklist: [], created_by: 'demo', assigned_to: 'demo', stage_changed_at: ago(20), next_follow_up: day(4), lost_reason: null, won_at: null, lost_at: null });
    add({ id: 'j-pipe-appt', customer_id: 'cu-1', title: 'Appointment at Sample St', address: '123 Sample St, Anytown, WI', description: '', notes: '', contract_amount: 15000, start_date: null, end_date: null, status: 'appointment_set', photos: [], checklist: [], created_by: 'demo', assigned_to: 'demo', stage_changed_at: ago(1), next_follow_up: null, lost_reason: null, won_at: null, lost_at: null });
    add({ id: 'j-pipe-won', customer_id: 'cu-2', title: 'Won gutter package', address: '456 Example Ave, Anytown, WI', description: '', notes: '', contract_amount: 8900, start_date: null, end_date: null, status: 'approved', photos: [], checklist: [], created_by: 'demo', assigned_to: 'demo', stage_changed_at: ago(0), next_follow_up: null, lost_reason: null, won_at: ago(0), lost_at: null });
    add({ id: 'j-pipe-lost', customer_id: 'cu-1', title: 'Lost the shed bid', address: '123 Sample St, Anytown, WI', description: '', notes: '', contract_amount: 4200, start_date: null, end_date: null, status: 'lost', photos: [], checklist: [], created_by: 'demo', assigned_to: 'demo', stage_changed_at: ago(0), next_follow_up: null, lost_reason: 'price', won_at: null, lost_at: ago(0) });
    add({ id: 'j-pipe-sales', customer_id: 'cu-3', title: 'Sam estimate, soffit color', address: '12 Test Ct, Anytown, WI', description: '', notes: '', contract_amount: 7600, start_date: null, end_date: null, status: 'estimate_sent', photos: [], checklist: [], created_by: 'demo-sales', assigned_to: 'demo-sales', stage_changed_at: ago(2), next_follow_up: day(2), lost_reason: null, won_at: null, lost_at: null });
    add({ id: 'j-pipe-ready', customer_id: 'cu-2', title: 'Ready for the install crew', address: '456 Example Ave, Anytown, WI', description: '', notes: '', contract_amount: 5400, start_date: null, end_date: null, status: 'sent_to_production', photos: [], checklist: [], created_by: 'demo', assigned_to: 'demo', stage_changed_at: ago(1), next_follow_up: null, lost_reason: null, won_at: ago(2), lost_at: null });
    demoDb.jobs.forEach(j => { if (!j.stage_changed_at) j.stage_changed_at = ago(2); });
  }

  function css() {
    if (document.getElementById('sales-pipe-css')) return;
    const tag = document.createElement('style');
    tag.id = 'sales-pipe-css';
    tag.textContent = ''
      + '.pipe-list{margin-top:12px;display:flex;flex-direction:column;gap:6px}'
      + '.pipe-row{display:grid;grid-template-columns:14px minmax(0,1fr) auto auto;gap:8px;align-items:center;font-size:14px}'
      + '.pipe-row b{font-weight:650;font-variant-numeric:tabular-nums}'
      + '.pdot{display:inline-block;width:8px;height:8px;border-radius:50%;vertical-align:middle}'
      + 'h2 .pdot{margin-right:6px}'
      + '.pill.stale{background:#f2a93b;color:#1d1503}'
      + '.pill.overdue{background:#fbe7e5;color:#b8322a}'
      + '.pipe-head .title{font-size:20px}'
      + '.schedtoggle{display:flex;gap:0;background:#16233b;border-radius:14px;padding:4px;margin:0 0 12px}'
      + '.schedtoggle button{flex:1;border:0;background:transparent;color:#d7dde4;border-radius:11px;padding:12px 8px;font-family:var(--disp);font-weight:650;font-size:16px;cursor:pointer}'
      + '.schedtoggle button.on{background:#f2a93b;color:#1d1503}'
      + '.sales-board{display:flex;gap:8px;overflow-x:auto;padding-bottom:8px;scroll-snap-type:x proximity}'
      + '.sales-col{flex:0 0 180px;scroll-snap-align:start;min-width:0}'
      + '.sales-col h2{font-size:15px}'
      + '.appt{padding:10px 12px}'
      + '.appt .title{font-size:15px}'
      + '.tbadge{display:inline-block;font-size:11px;font-weight:700;line-height:1;padding:4px 7px;border-radius:7px;color:#fff}'
      + '.tbadge.amber{background:#f2a93b;color:#1d1503}'
      + '.chiprow{display:flex;gap:6px;overflow-x:auto;padding-bottom:8px;margin:0 0 8px}'
      + '.chiprow button{flex:none;border:0;background:#e0e4e9;border-radius:999px;padding:7px 12px;font-weight:650;font-size:13px;cursor:pointer;color:#16233b}'
      + '.chiprow button.on{background:#16233b;color:#fff}'
      + '.type-row{display:flex;gap:8px;align-items:center;margin-top:10px}'
      + '.type-row input[type=text]{flex:1}'
      + '.swatch{width:28px;height:28px;border-radius:8px;border:0;padding:0;cursor:pointer}'
      + '@media (min-width:900px){.inapp main.sales-wide{max-width:1180px}}';
    document.head.appendChild(tag);
  }

  function install() {
    css();
    seedDemo();
    if (typeof JOB_LABEL !== 'undefined') {
      JOB_LABEL.new_lead = 'New lead';
      JOB_LABEL.contacted = 'Contacted';
      JOB_LABEL.appointment_set = 'Appointment set';
      JOB_LABEL.estimate_sent = 'Estimate sent';
      JOB_LABEL.approved = 'Won';
      JOB_LABEL.lost = 'Lost';
      JOB_LABEL.sent_to_production = 'Ready to schedule';
      JOB_LABEL.paid = 'Paid';
      JOB_PILL.new_lead = 's-neutral';
      JOB_PILL.contacted = 's-accepted';
      JOB_PILL.appointment_set = 's-accepted';
      JOB_PILL.estimate_sent = 's-sent';
      JOB_PILL.lost = 's-declined';
      JOB_PILL.paid = 's-complete';
    }
    const orig = api.loadData.bind(api);
    api.loadData = async function () {
      await orig();
      await refreshPipeline();
      if (afterLoad) await afterLoad();
    };
    document.addEventListener('click', onClick, true);
    document.addEventListener('submit', onSubmit, true);
    document.addEventListener('change', ev => {
      if (ev.target && ev.target.id === 'pipestage') {
        const box = document.getElementById('lostbox');
        if (box) box.hidden = ev.target.value !== 'lost';
      }
    });
  }

  const OWNS = { openpipeline: 1, sendprod: 1 };
  function onClick(ev) {
    const b = ev.target.closest('[data-act]');
    if (!b) return;
    if (b.dataset.act === 'signout') { S.schedKind = 'install'; S.salesWeek = null; S.salesSuggest = null; return; }
    if (!OWNS[b.dataset.act]) return;
    ev.preventDefault();
    ev.stopImmediatePropagation();
    if (b.dataset.confirm && !b.classList.contains('armed')) {
      b.dataset.label = b.textContent;
      b.textContent = b.dataset.confirm;
      b.classList.add('armed');
      return;
    }
    const act = b.dataset.act;
    if (act === 'openpipeline') { go({ kind: 'pipeline' }); render(); return; }
    if (act === 'sendprod') {
      const id = S.edit && S.edit.id;
      if (!id) return;
      if (offlineNow()) { noteOffline(); return; }
      run(async () => { await sendProduction(id); await api.loadData(); }, 'Sent to production. It is Ready to Schedule.');
    }
  }

  function onSubmit(ev) {
    const form = ev.target.closest('[data-form]');
    if (!form || form.dataset.form !== 'pipestage') return;
    ev.preventDefault();
    ev.stopImmediatePropagation();
    if (offlineNow()) { noteOffline(); return; }
    const id = S.edit && S.edit.id;
    const stageEl = form.querySelector('[name=stage]');
    let stage = stageEl ? stageEl.value : '';
    if (stage === 'sent_to_production') stage = '';
    const reason = (form.querySelector('[name=lost_reason]') || {}).value || '';
    const follow = (form.querySelector('[name=next_follow_up]') || {}).value || '';
    run(async () => { await saveStage(id, stage, reason, follow); await api.loadData(); }, 'Stage saved.');
  }

  function ownsEdit(e) { return !!(e && e.kind === 'pipeline'); }
  function editTitle() { return 'Pipeline'; }
  function editBody() { return pipelineBody(); }

  return {
    STALE_DAYS: STALE_DAYS, LABEL: LABEL, stageOf: stageOf, annotate: annotate, summarize: summarize,
    resolveRep: resolveRep, chicagoDate: chicagoDate, install: install, homeCard: homeCard,
    jobPanel: jobPanel, ownsEdit: ownsEdit, editTitle: editTitle, editBody: editBody,
    onAfterLoad: fn => { afterLoad = fn; }, applyStage: applyStage
  };
});
