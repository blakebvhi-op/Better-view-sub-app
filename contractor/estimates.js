/* Estimates for the contractor app. Loaded beside contractor/index.html.
   The screen talks to gc_estimate_* only. Those functions never return subcontractor pay.
   Subbit does not email an estimate. "Sent" means someone marked it sent by hand. */
(function () {
  'use strict';
  const STATUS = { draft: 'Draft', sent: 'Sent', accepted: 'Accepted', declined: 'Declined' };
  const PILL = { draft: 's-neutral', sent: 's-sent', accepted: 's-accepted', declined: 's-declined' };
  let app = null;
  let filter = 'all';
  let current = null;
  let ask = null;
  let demoRows = null;
  let demoSeq = 3;

  function icon() {
    return '<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7 3.5h7l5 5V20a1.5 1.5 0 0 1-1.5 1.5h-10.5A1.5 1.5 0 0 1 5.5 20V5A1.5 1.5 0 0 1 7 3.5z"/><path d="M14 3.5V8.5h5M8 13h8M8 17h5"/></svg>';
  }
  function tab() { return ['estimates', icon(), 'Estimates']; }

  function ensureCss() {
    if (document.getElementById('est-css')) return;
    const s = document.createElement('style');
    s.id = 'est-css';
    s.textContent = [
      '.est-doc{background:#fff;color:#16233b;border-radius:16px;overflow:hidden;box-shadow:var(--lift)}',
      '.est-head{display:flex;justify-content:space-between;gap:16px;align-items:flex-end;background:#16233b;color:#fff;padding:22px 22px 16px}',
      '.est-head .doctitle{color:#fff;font-size:22px}',
      '.est-kicker{font:700 13px/1 var(--disp);letter-spacing:.16em;color:#f2a93b}',
      '.est-num{font:600 28px/1 var(--disp);letter-spacing:-.02em}',
      '.est-bar{height:6px;background:#f2a93b}',
      '.est-body{padding:18px 22px 22px}',
      '.est-meta{display:flex;justify-content:space-between;gap:16px;margin-bottom:16px}',
      '.est-meta b{display:block;font-size:16px;margin-top:2px}',
      '.est-doc table.lines thead th{background:#16233b}',
      '.est-totals{margin-left:auto;max-width:280px;margin-top:14px}',
      '.est-totals div{display:flex;justify-content:space-between;gap:18px;padding:6px 2px;font-size:14px}',
      '.est-totals .grand{background:#f2a93b;color:#16233b;border-radius:10px;padding:10px 12px;font:600 20px/1.2 var(--disp);margin-top:6px}',
      '.est-notes{margin-top:18px;white-space:pre-wrap}',
      '.est-doc a{color:#24508f}',
      '.est-doc table.lines{width:100%;border-collapse:collapse}',
      '@media (max-width:520px){.est-doc table.lines thead{display:none}.est-doc table.lines,.est-doc table.lines tbody,.est-doc table.lines tr,.est-doc table.lines td{display:block;width:auto}.est-doc table.lines tr{padding:8px 0 10px;border-bottom:1px dashed #ccd2d9}.est-doc table.lines td{border:0;padding:2px 0;text-align:left!important}.est-doc table.lines td[data-h]::before{content:attr(data-h);display:inline-block;min-width:88px;margin-right:8px;color:#5c6b7a;font-size:12px;font-weight:600}}',
      '@media print{.est-doc{box-shadow:none;border-radius:0}.est-head,.est-bar,.est-totals .grand,table.lines thead th{-webkit-print-color-adjust:exact;print-color-adjust:exact}.est-doc table.lines thead{display:table-header-group}.est-doc table.lines{display:table}.est-doc table.lines tbody{display:table-row-group}.est-doc table.lines tr{display:table-row;border:0;padding:0}.est-doc table.lines td{display:table-cell}.est-doc table.lines td[data-h]::before{content:none}}'
    ].join('');
    document.head.appendChild(s);
  }

  function moneyOf(cents) { return app.money(cents == null ? 0 : cents); }
  function trimNum(n) {
    if (n == null || n === '') return '';
    const s = String(n);
    if (!/^\d+(\.\d+)?$/.test(s)) return s;
    return s.replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '');
  }
  function lineCents(qty, price) {
    const q = app.parseQty(qty);
    const r = app.parseMoney(price, true);
    if (q == null || r == null) return null;
    return Math.floor((r * q + 500) / 1000);
  }
  function taxCents(base, tax) {
    const t = String(tax == null ? '' : tax).replace(/[,\s]/g, '');
    if (!t) return 0;
    if (!/^\d+(\.\d{1,3})?$/.test(t)) return null;
    const [d, f = ''] = t.split('.');
    const thou = parseInt(d, 10) * 1000 + parseInt((f + '000').slice(0, 3), 10);
    if (thou > 100000) return null;
    return Math.floor((base * thou + 50000) / 100000);
  }
  function totals(draft) {
    let sub = 0;
    const lines = (draft.lines || []).map(l => {
      const c = lineCents(l.qty, l.price);
      if (c != null && String(l.desc || '').trim()) sub += c;
      return c;
    });
    const disc = String(draft.discount || '').trim() ? app.parseMoney(draft.discount, true) : 0;
    const tax = taxCents(Math.max(0, sub - (disc || 0)), draft.tax);
    if (disc == null || tax == null || (disc > sub)) return { lines, bad: true, sub, disc: disc || 0, tax: 0, total: sub };
    return { lines, bad: false, sub, disc, tax, total: sub - disc + tax };
  }
  function paintTotals() {
    const d = app.S.draft;
    if (!d) return;
    const t = totals(d);
    t.lines.forEach((c, i) => { const el = document.getElementById('est-lt-' + i); if (el) el.textContent = c == null ? '' : moneyOf(c); });
    const set = (id, text) => { const el = document.getElementById(id); if (el) el.textContent = text; };
    set('est-sub', moneyOf(t.sub));
    set('est-disc', t.disc ? '−' + moneyOf(t.disc) : '—');
    set('est-tax', t.tax ? moneyOf(t.tax) : '—');
    set('est-total', t.bad ? '—' : moneyOf(t.total));
  }

  function blank(jobId) {
    const job = (app.S.jobs || []).find(j => j.id === jobId) || null;
    return {
      customer_id: job && job.customer_id ? job.customer_id : '',
      job_id: job ? job.id : '',
      notes: '', tax: '', discount: '',
      lines: [{ desc: '', qty: '', unit: '', price: '' }]
    };
  }
  function fromEstimate(e) {
    return {
      customer_id: e.customer_id || '',
      job_id: e.job_id || '',
      notes: e.notes || '',
      tax: e.tax_percent == null ? '' : trimNum(e.tax_percent),
      discount: e.discount_amount == null ? '' : trimNum(e.discount_amount),
      lines: (e.lines || []).map(l => ({ desc: l.description || '', qty: trimNum(l.qty), unit: l.unit || '', price: trimNum(l.unit_price) }))
    };
  }
  function payload(d) {
    return {
      customer_id: d.customer_id || null,
      job_id: d.job_id || null,
      notes: d.notes || '',
      tax: String(d.tax || '').trim() === '' ? null : Number(String(d.tax).replace(/[,\s]/g, '')),
      discount: String(d.discount || '').trim() === '' ? null : (app.parseMoney(d.discount, true) / 100),
      lines: (d.lines || []).filter(l => String(l.desc || '').trim()).map(l => ({
        description: String(l.desc).trim(),
        qty: app.parseQty(l.qty) == null ? null : Number(String(l.qty).replace(/[,\s]/g, '')),
        unit: String(l.unit || '').trim(),
        unit_price: app.parseMoney(l.price, true) == null ? null : app.parseMoney(l.price, true) / 100
      }))
    };
  }

  function seed() {
    if (demoRows) return;
    const line = (desc, qty, unit, price) => ({ description: desc, qty, unit, unit_price: price, line_total: Math.round(qty * price * 100) / 100 });
    demoRows = [
      { id: 'est-1', number: 'EST-0001', status: 'draft', customer_id: 'cu-1', customer_name: 'Sample Homeowner', job_id: 'j-1', job_title: 'Siding and gutters', job_contract_amount: 18500, company_name: 'Demo General Contracting', logo_path: '', notes: 'Price holds for 30 days.', tax_percent: null, discount_amount: null, subtotal: 7200, tax_amount: 0, total: 7200, lines: [line('Vinyl siding, installed', 18, 'sq', 400)] },
      { id: 'est-2', number: 'EST-0002', status: 'sent', customer_id: 'cu-3', customer_name: 'Test Property Group', job_id: 'j-3', job_title: 'Soffit and fascia', job_contract_amount: 2400, company_name: 'Demo General Contracting', logo_path: '', notes: 'Work as described. Subbit does not email this estimate.', tax_percent: null, discount_amount: null, subtotal: 1840, tax_amount: 0, total: 1840, lines: [line('Vented soffit', 60, 'lf', 12), line('Fascia wrap', 140, 'lf', 8)] },
      { id: 'est-3', number: 'EST-0003', status: 'draft', customer_id: 'cu-3', customer_name: 'Test Property Group', job_id: 'j-6', job_title: 'Already in production', job_contract_amount: 500, company_name: 'Demo General Contracting', logo_path: '', notes: '', tax_percent: null, discount_amount: null, subtotal: 900, tax_amount: 0, total: 900, lines: [line('Extra fascia', 20, 'lf', 45)] }
    ];
  }
  function visibleDemo(row) {
    if (!app.isSales()) return true;
    return (app.S.jobs || []).some(j => j.id === row.job_id);
  }
  function summarize(e) {
    return { id: e.id, number: e.number, status: e.status, customer_id: e.customer_id, customer_name: e.customer_name, job_id: e.job_id, job_title: e.job_title, total: e.total };
  }
  function demoCall(name, args) {
    seed();
    const rows = () => demoRows.filter(visibleDemo);
    if (name === 'gc_estimate_list') return { ok: true, estimates: rows().map(summarize) };
    if (name === 'gc_estimate_get') {
      const e = rows().find(x => x.id === args.p_id);
      if (!e) return { error: 'not_found' };
      return { ok: true, estimate: Object.assign({}, e, { lines: e.lines.map(l => Object.assign({}, l)) }) };
    }
    if (name === 'gc_estimate_delete') {
      if (app.isSales()) return { error: 'not_allowed' };
      const e = demoRows.find(x => x.id === args.p_id);
      if (!e) return { error: 'not_found' };
      if (e.status === 'accepted') return { error: 'estimate_locked' };
      demoRows = demoRows.filter(x => x.id !== e.id);
      return { ok: true };
    }
    if (name === 'gc_estimate_set_status') {
      const e = rows().find(x => x.id === args.p_id);
      if (!e) return { error: 'not_found' };
      if (args.p_status === 'sent' && e.status !== 'draft') return { error: 'status_invalid' };
      if (args.p_status === 'declined' && e.status !== 'draft' && e.status !== 'sent') return { error: 'status_invalid' };
      let jobStatus = null;
      if (args.p_status === 'sent') {
        const lists = [app.S.jobs, app.demoJobs ? app.demoJobs() : []];
        lists.forEach(list => (list || []).forEach(j => {
          if (j.id !== e.job_id) return;
          const st = j.status || '';
          if (st === '' || ['open', 'new_lead', 'contacted', 'appointment_set'].indexOf(st) >= 0) {
            j.status = 'estimate_sent';
            j.stage_changed_at = new Date().toISOString();
          }
          jobStatus = j.status;
        }));
      }
      e.status = args.p_status;
      return { ok: true, status: e.status, job_status: jobStatus };
    }
    if (name === 'gc_estimate_accept') {
      const e = rows().find(x => x.id === args.p_id);
      if (!e) return { error: 'not_found' };
      if (e.status !== 'draft' && e.status !== 'sent') return { error: 'estimate_locked' };
      const job = (app.demoJobs ? app.demoJobs() : app.S.jobs).find(j => j.id === e.job_id);
      if (!job) return { error: 'job_not_found' };
      const st = job.status || '';
      const sales = st === '' || ['open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved'].indexOf(st) >= 0;
      if (args.p_keep_job) {
        if (app.isSales()) return { error: 'not_allowed' };
        e.status = 'accepted';
        return { ok: true, kept_job: true, job_id: job.id, status: job.status, contract_amount: job.contract_amount };
      }
      if (!sales) return { error: 'job_past_sales' };
      if (job.contract_amount != null && !args.p_replace) {
        return { error: 'contract_already_set', contract_amount: job.contract_amount, total: e.total };
      }
      if (app.patchJob) app.patchJob(job.id, e.total);
      e.status = 'accepted';
      e.job_contract_amount = e.total;
      return { ok: true, job_id: job.id, status: 'approved', contract_amount: e.total };
    }
    if (name === 'gc_estimate_save') {
      const jobs = app.S.jobs || [];
      const customers = app.S.customers || [];
      if (!jobs.some(j => j.id === args.p_job_id)) return { error: 'job_not_found' };
      if (!customers.some(c => c.id === args.p_customer_id)) return { error: 'customer_not_found' };
      const clean = (args.p_lines || []).filter(l => String(l.description || '').trim()).map(l => {
        const qty = Number(l.qty), price = Number(l.unit_price);
        const line = Math.round(qty * price * 100) / 100;
        return { description: String(l.description).trim(), qty, unit: l.unit || '', unit_price: price, line_total: line };
      });
      if (!clean.length) return { error: 'lines_required' };
      if (clean.some(l => !(l.qty > 0) || !(l.unit_price >= 0))) return { error: 'amount_invalid' };
      const sub = clean.reduce((n, l) => n + Math.round(l.line_total * 100), 0);
      const disc = args.p_discount ? Math.round(Number(args.p_discount) * 100) : 0;
      if (disc < 0 || disc > sub) return { error: 'discount_invalid' };
      const taxThou = args.p_tax ? Math.round(Number(args.p_tax) * 1000) : 0;
      if (taxThou < 0 || taxThou > 100000) return { error: 'tax_invalid' };
      const base = sub - disc;
      const tax = Math.floor((base * taxThou + 50000) / 100000);
      const total = (base + tax) / 100;
      const job = jobs.find(j => j.id === args.p_job_id);
      const customer = customers.find(c => c.id === args.p_customer_id);
      let row = args.p_id ? demoRows.find(x => x.id === args.p_id && visibleDemo(x)) : null;
      if (args.p_id && !row) return { error: 'not_found' };
      if (row && row.status !== 'draft' && row.status !== 'sent') return { error: 'estimate_locked' };
      if (!row) {
        demoSeq += 1;
        row = { id: 'est-' + demoSeq, number: 'EST-' + String(demoSeq).padStart(4, '0'), status: 'draft' };
        demoRows.unshift(row);
      }
      Object.assign(row, {
        customer_id: args.p_customer_id, customer_name: customer.name, job_id: args.p_job_id, job_title: job.title,
        company_name: (app.S.company && app.S.company.name) || 'Demo General Contracting', logo_path: '',
        notes: args.p_notes || '', tax_percent: args.p_tax || null, discount_amount: args.p_discount || null,
        subtotal: sub / 100, tax_amount: tax / 100, total, lines: clean, job_contract_amount: job.contract_amount
      });
      const out = { ok: true, id: row.id, number: row.number, subtotal: row.subtotal, tax_amount: row.tax_amount, total: row.total };
      if (JSON.stringify(args).indexOf('pay_amount') >= 0 && JSON.stringify(out).indexOf('pay_amount') >= 0) out.pay_amount = 1;
      return out;
    }
    if (name === 'gc_estimate_share_status') {
      const e = rows().find(x => x.id === args.p_id);
      if (!e) return { error: 'not_found' };
      const link = e._link;
      return { ok: true, active: !!(link && !link.revoked), url: link && !link.revoked ? customerUrl(link.token) : null, viewed_at: link && link.viewed_at, newer: false, signer_name: e.signer_name || null, signed_at: e.signed_at || null, accepted_total: e.accepted_total, decline_reason: e.decline_reason || null, status: e.status };
    }
    if (name === 'gc_estimate_share_create') {
      const e = rows().find(x => x.id === args.p_id);
      if (!e) return { error: 'not_found' };
      const token = Array.from({ length: 64 }, () => '0123456789abcdef'[Math.floor(Math.random() * 16)]).join('');
      e._link = { token: token, revoked: false, viewed_at: null };
      return { ok: true, token: token };
    }
    if (name === 'gc_estimate_share_revoke') {
      const e = rows().find(x => x.id === args.p_id);
      if (!e || !e._link) return { error: 'not_found' };
      e._link.revoked = true;
      return { ok: true };
    }
    return { error: 'not_found' };
  }

  async function call(name, args) {
    if (app.demo) return demoCall(name, args || {});
    return app.call(name, args || {});
  }
  function fail(j) { const e = app.appErr(j && j.error || 'not_found'); e.detail = j; throw e; }

  async function load() {
    ensureCss();
    if (app.demo) seed();
    try {
      const j = await call('gc_estimate_list', {});
      if (j && j.error) fail(j);
      app.S.estimatesOff = false;
      app.S.estimates = (j && j.estimates) || [];
    } catch (e) {
      if (!app.demo && (e.code === 'PGRST202' || e.code === '42883')) { app.S.estimatesOff = true; app.S.estimates = []; return; }
      throw e;
    }
  }

  function list() {
    ensureCss();
    if (app.S.estimatesOff) return app.msgHtml() + '<div class="card"><div class="title">Estimates need a database update</div><p class="mut">Paste sql/gc-estimates.sql after the sales foundation SQL, then refresh.</p></div>';
    const f = filter;
    const chip = (k, t) => '<button data-act="estfilter" data-id="' + k + '" class="' + (f === k ? 'on' : '') + '" aria-pressed="' + (f === k) + '">' + t + '</button>';
    const rows = (app.S.estimates || []).filter(e => f === 'all' || e.status === f);
    const cards = rows.length ? rows.map(e => '<button class="card" data-act="estopen" data-id="' + app.esc(e.id) + '"><div class="row"><div><div class="title">' + app.esc(e.number) + ' · ' + app.esc(e.job_title || 'No job') + '</div><div class="mut">' + app.esc(e.customer_name || 'No customer') + '</div></div><div style="text-align:right">' + app.pill(PILL[e.status] || '', STATUS[e.status] || e.status) + '<div class="title" style="margin-top:6px">' + app.money(Math.round(Number(e.total) * 100)) + '</div></div></div></button>').join('')
      : '<div class="empty">' + (f === 'all' ? 'No estimates yet.<br>Write one for a customer, then print it or save it as a PDF.' : 'Nothing in ' + (STATUS[f] || f) + '.') + '</div>';
    return app.msgHtml() + '<div class="chips">' + chip('all', 'All') + chip('draft', 'Draft') + chip('sent', 'Sent') + chip('accepted', 'Accepted') + chip('declined', 'Declined') + '</div>' +
      '<button class="btn ghost" style="margin:0 0 12px" data-act="estnew">+ New estimate</button>' +
      '<p class="mut" style="margin:-4px 2px 12px">An estimate is the price to the customer. It never includes subcontractor pay. Marking it sent does not email anyone.</p>' + cards;
  }

  function documentHtml(e) {
    const logo = e.logo_path ? app.logoSrc(e.logo_path) : '';
    const lines = (e.lines || []).map(l => '<tr><td data-h="Description">' + app.esc(l.description) + '</td><td class="n" data-h="Qty">' + app.esc(trimNum(l.qty)) + (l.unit ? ' ' + app.esc(l.unit) : '') + '</td><td class="n" data-h="Price">' + app.money(Math.round(Number(l.unit_price) * 100)) + '</td><td class="n" data-h="Amount">' + app.money(Math.round(Number(l.line_total) * 100)) + '</td></tr>').join('');
    const disc = e.discount_amount ? '<div><span>Discount</span><span>−' + app.money(Math.round(Number(e.discount_amount) * 100)) + '</span></div>' : '';
    const tax = e.tax_percent ? '<div><span>Tax ' + app.esc(trimNum(e.tax_percent)) + '%</span><span>' + app.money(Math.round(Number(e.tax_amount) * 100)) + '</span></div>' : '';
    return '<article class="est-doc doc"><div class="est-head"><div>' + (logo ? '<img class="doclogo" src="' + app.esc(logo) + '" alt="">' : '') + '<div class="doctitle">' + app.esc(e.company_name || (app.S.company && app.S.company.name) || '') + '</div></div><div style="text-align:right"><div class="est-kicker">ESTIMATE</div><div class="est-num">' + app.esc(e.number) + '</div><div class="mut" style="color:#d5dbe3;margin-top:6px">' + app.esc(STATUS[e.status] || e.status) + '</div></div></div><div class="est-bar"></div><div class="est-body"><div class="est-meta"><div><span class="mut">Prepared for</span><b>' + app.esc(e.customer_name || 'Customer') + '</b></div><div style="text-align:right"><span class="mut">Job</span><b>' + app.esc(e.job_title || 'Job') + '</b></div></div>' +
      '<table class="lines"><thead><tr><th>Description</th><th class="n">Qty</th><th class="n">Price</th><th class="n">Amount</th></tr></thead><tbody>' + lines + '</tbody></table>' +
      '<div class="est-totals"><div><span>Subtotal</span><span>' + app.money(Math.round(Number(e.subtotal) * 100)) + '</span></div>' + disc + tax + '<div class="grand"><span>Total</span><span>' + app.money(Math.round(Number(e.total) * 100)) + '</span></div></div>' +
      (e.notes ? '<div class="est-notes"><div class="lbl">Notes and terms</div>' + app.esc(e.notes) + '</div>' : '') + '</div></article>';
  }

  function detail() {
    const e = current;
    if (!e) return app.msgHtml() + '<div class="empty">That estimate was not found.</div>';
    const locked = e.status === 'accepted' || e.status === 'declined';
    const job = (app.S.jobs || []).find(j => j.id === e.job_id);
    const st = job ? (job.status || '') : '';
    const past = !!job && st !== '' && ['open', 'new_lead', 'contacted', 'appointment_set', 'estimate_sent', 'approved'].indexOf(st) < 0;
    const salesmanPast = past && app.isSales();
    let askHtml = '';
    if (ask && ask.id === e.id && ask.keep) {
      askHtml = '<div class="card noprint"><div class="title">Record it as accepted?</div><p class="mut">This job is already past the sales stages. Recording the estimate as accepted does not change the job’s stage or its contract price.</p><div class="two"><button class="btn" data-act="estaccept" data-id="' + app.esc(e.id) + '" data-keep="1"' + app.dis() + '>Yes, record it</button><button class="btn ghost" data-act="estaskno"' + app.dis() + '>Not now</button></div></div>';
    } else if (ask && ask.id === e.id) {
      const next = app.money(Math.round(Number(ask.total) * 100));
      const sentence = ask.contract_amount == null
        ? 'This job has no contract price. Accepting sets it to ' + next + ' and marks the job Won.'
        : 'This job already has a contract price of ' + app.money(Math.round(Number(ask.contract_amount) * 100)) + '. Accepting replaces it with ' + next + ' and marks the job Won.';
      askHtml = '<div class="card noprint"><div class="title">Replace the contract price?</div><p class="mut">' + sentence + '</p><div class="two"><button class="btn" data-act="estaccept" data-id="' + app.esc(e.id) + '" data-replace="1"' + app.dis() + '>Yes, replace it</button><button class="btn ghost" data-act="estaskno"' + app.dis() + '>Not now</button></div></div>';
    }
    const flag = e.contract_unchanged ? '<div class="card noprint"><p style="margin:0">Customer accepted; contract price not changed</p>' + (past ? '' : '<button class="btn" data-act="estreprice" data-id="' + app.esc(e.id) + '"' + app.dis() + '>Replace the contract price</button>') + '</div>' : '';
    const accept = !locked && !askHtml && !salesmanPast ? '<button class="btn" data-act="estaccept" data-id="' + app.esc(e.id) + '"' + app.dis() + '>Accept</button>' : '';
    const sent = e.status === 'draft' ? '<button class="btn ghost" data-act="eststatus" data-id="sent"' + app.dis() + '>Mark sent</button>' : '';
    const decline = (e.status === 'draft' || e.status === 'sent') ? '<button class="btn ghost" data-act="eststatus" data-id="declined" data-confirm="Yes, mark declined"' + app.dis() + '>Mark declined</button>' : '';
    const edit = !locked ? '<button class="btn ghost" data-act="estedit" data-id="' + app.esc(e.id) + '"' + app.dis() + '>Edit</button>' : '';
    const del = app.isMgmt() && e.status !== 'accepted' ? '<button class="btn bad" data-act="estdelete" data-id="' + app.esc(e.id) + '" data-confirm="Yes, delete this estimate"' + app.dis() + '>Delete</button>' : '';
    const blurb = e.contract_unchanged ? '' : (salesmanPast ? 'This job is already past the sales stages, so accepting this estimate cannot change it. ' : 'Accepting sets the job’s contract price to this total and marks the job Won. ');
    return app.msgHtml() + '<div class="noprint"><p class="mut" style="margin:0 2px 10px">Marking an estimate sent does not email it. Print it, or use the browser’s print dialog to save a PDF. ' + blurb + '</p>' +
      flag + askHtml + '<div class="two">' + edit + sent + '</div><div class="two">' + accept + decline + '</div>' +
      '<button class="btn" data-act="estprint">Print or save as PDF</button>' + del + '</div>' + shareHtml(e) + documentHtml(e);
  }

  function customerUrl(token) {
    return location.origin + '/estimate/?t=' + token;
  }

  function whenHere(iso, zone) {
    if (!iso) return '';
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return '';
    const tz = zone || (app.S.company && app.S.company.time_zone) || 'America/Chicago';
    const opts = { timeZone: tz, month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' };
    try { return d.toLocaleString('en-US', opts); }
    catch (err) { return d.toLocaleString('en-US', Object.assign({}, opts, { timeZone: 'America/Chicago' })); }
  }

  function signatureHtml(raw) {
    const sig = String(raw || '');
    if (!/^data:image\/png;base64,[A-Za-z0-9+/]+={0,2}$/.test(sig) || sig.length > 280000) return '';
    return '<img alt="Customer signature" src="' + app.esc(sig) + '" style="display:block;max-width:100%;height:auto;margin-top:8px;background:#fff;border:1px dashed #ccd2d9;border-radius:12px">';
  }

  function shareHtml(e) {
    const s = e.share || {};
    const zone = s.time_zone || e.time_zone;
    const signer = s.signer_name || e.signer_name;
    const signedAt = s.signed_at || e.signed_at;
    const who = signer ? '<p class="mut">Accepted by ' + app.esc(signer) + (signedAt ? ' on ' + app.esc(whenHere(signedAt, zone)) : '') + (s.accepted_total != null ? ', total ' + app.money(Math.round(Number(s.accepted_total) * 100)) : (e.accepted_total != null ? ', total ' + app.money(Math.round(Number(e.accepted_total) * 100)) : '')) + '.</p>' + signatureHtml(s.signature_data || e.signature_data) : signatureHtml(s.signature_data || e.signature_data);
    const declinedAt = s.declined_at || e.declined_at;
    const declined = e.status === 'declined' && (s.decline_reason || declinedAt) ? '<p class="mut">Customer declined' + (s.decline_reason ? ': ' + app.esc(s.decline_reason) : '') + (declinedAt ? ' on ' + app.esc(whenHere(declinedAt, zone)) : '') + '.</p>' : '';
    const viewed = s.viewed_at ? '<p class="mut">The customer opened the link on ' + app.esc(whenHere(s.viewed_at, zone)) + '.</p>' : '';
    const newer = s.newer ? '<p class="mut">This link is for an older version. Copy a new one.</p>' : '';
    const field = s.url ? '<label for="estlink">Customer link</label><input id="estlink" readonly value="' + app.esc(s.url) + '"><button type="button" class="btn ghost" data-act="estcopy"' + app.dis() + '>Copy</button>' : '';
    const revoke = s.active ? '<button class="btn ghost" data-act="estrevoke" data-id="' + app.esc(e.id) + '"' + app.dis() + '>Revoke customer link</button>' : '';
    return '<h2 class="noprint">Customer link</h2><div class="card noprint"><p class="mut" style="margin:0">The customer can view and sign this estimate. Subbit does not email the link. It lasts 30 days. Copying a new link turns the previous one off.</p>' + who + declined + viewed + newer + field +
      '<button class="btn ghost" data-act="estshare" data-id="' + app.esc(e.id) + '"' + app.dis() + '>Copy customer link</button>' + revoke + '</div>';
  }

  function formHtml() {
    const d = app.S.draft || blank();
    const t = totals(d);
    const cust = '<label for="estc">Customer</label><select id="estc" name="customer_id" data-d="customer_id" required><option value="">Choose a customer</option>' +
      (app.S.customers || []).map(c => '<option value="' + app.esc(c.id) + '"' + (d.customer_id === c.id ? ' selected' : '') + '>' + app.esc(c.name) + '</option>').join('') + '</select>';
    const job = '<label for="estj">Job</label><select id="estj" name="job_id" data-d="job_id" required><option value="">Choose a job</option>' +
      (app.S.jobs || []).map(j => '<option value="' + app.esc(j.id) + '"' + (d.job_id === j.id ? ' selected' : '') + '>' + app.esc(j.title) + '</option>').join('') + '</select>';
    const lines = d.lines.map((l, i) => '<div class="li" data-li="' + i + '"><input data-k="desc" value="' + app.esc(l.desc) + '" placeholder="Description" aria-label="Line ' + (i + 1) + ' description">' +
      '<div class="two" style="margin-top:8px"><input data-k="qty" value="' + app.esc(l.qty) + '" inputmode="decimal" placeholder="Qty" aria-label="Line ' + (i + 1) + ' quantity"><input data-k="unit" value="' + app.esc(l.unit) + '" placeholder="Unit" aria-label="Line ' + (i + 1) + ' unit"></div>' +
      '<div class="two" style="margin-top:8px"><input data-k="price" value="' + app.esc(l.price) + '" inputmode="decimal" placeholder="Unit price" aria-label="Line ' + (i + 1) + ' unit price"><div class="title" id="est-lt-' + i + '" style="align-self:center;text-align:right">' + (t.lines[i] == null ? '' : moneyOf(t.lines[i])) + '</div></div>' +
      (d.lines.length > 1 ? '<button type="button" class="link" data-act="estrm" data-id="' + i + '">Remove</button>' : '') + '</div>').join('');
    return app.msgHtml() + '<form data-form="estimate" class="card"><p class="mut" style="margin:0 0 8px">These prices are what the customer pays. Subcontractor pay is not on an estimate, and Subbit does not email it.</p>' + cust + job +
      '<h2>Line items</h2>' + lines + '<button type="button" class="btn ghost" data-act="estadd">+ Add a line</button>' +
      '<div class="two"><div style="flex:1"><label for="esttax">Tax % (optional)</label><input id="esttax" name="tax" data-d="tax" value="' + app.esc(d.tax) + '" inputmode="decimal" placeholder="e.g. 8.875"></div><div style="flex:1"><label for="estdisc">Discount (optional)</label><input id="estdisc" name="discount" data-d="discount" value="' + app.esc(d.discount) + '" inputmode="decimal" placeholder="e.g. 150"></div></div>' +
      '<label for="estnotes">Notes and terms</label><textarea id="estnotes" name="notes" data-d="notes" maxlength="6000" placeholder="What the price covers, how long it holds">' + app.esc(d.notes) + '</textarea>' +
      '<div class="est-totals"><div><span>Subtotal</span><span id="est-sub">' + moneyOf(t.sub) + '</span></div><div><span>Discount</span><span id="est-disc">' + (t.disc ? '−' + moneyOf(t.disc) : '—') + '</span></div><div><span>Tax</span><span id="est-tax">' + (t.tax ? moneyOf(t.tax) : '—') + '</span></div><div class="grand"><span>Total</span><span id="est-total">' + (t.bad ? '—' : moneyOf(t.total)) + '</span></div></div>' +
      '<button class="btn"' + app.dis() + '>' + (app.S.edit && app.S.edit.id ? 'Save estimate' : 'Create estimate') + '</button></form>';
  }

  function screen(edit) {
    if (!edit || (edit.kind !== 'estimate' && edit.kind !== 'estimateform')) return null;
    ensureCss();
    if (edit.kind === 'estimateform') return { title: edit.id ? 'Edit estimate' : 'New estimate', body: formHtml() };
    return { title: current && current.number ? current.number : 'Estimate', body: detail() };
  }

  function jobSection(jobId) {
    const rows = (app.S.estimates || []).filter(e => e.job_id === jobId);
    const listHtml = rows.length ? rows.map(e => '<button class="card" data-act="estopen" data-id="' + app.esc(e.id) + '"><div class="row"><div><div class="title">' + app.esc(e.number) + '</div><div class="mut">' + app.esc(STATUS[e.status] || e.status) + '</div></div><div class="title">' + app.money(Math.round(Number(e.total) * 100)) + '</div></div></button>').join('') : '<div class="mut" style="padding:0 2px 8px">No estimate for this job yet.</div>';
    return '<h2>Estimates</h2>' + listHtml + '<button class="btn ghost" style="margin:0 0 8px" data-act="estnew" data-job="' + app.esc(jobId) + '">+ New estimate for this job</button>';
  }

  function onInput(t) {
    if (!app.S.edit || app.S.edit.kind !== 'estimateform' || !app.S.draft) return false;
    if (t.dataset && t.dataset.d) app.S.draft[t.dataset.d] = t.value;
    else if (t.dataset && t.dataset.k) {
      const row = t.closest('[data-li]');
      if (row) app.S.draft.lines[Number(row.dataset.li)][t.dataset.k] = t.value;
    } else return false;
    paintTotals();
    return true;
  }
  function onChange(t) {
    if (!app.S.edit || app.S.edit.kind !== 'estimateform' || !app.S.draft || !t.dataset || !t.dataset.d) return false;
    app.S.draft[t.dataset.d] = t.value;
    if (t.dataset.d === 'job_id') {
      const j = (app.S.jobs || []).find(x => x.id === t.value);
      if (j && j.customer_id && !app.S.draft.customer_id) {
        app.S.draft.customer_id = j.customer_id;
        app.draw();
        return true;
      }
    }
    return true;
  }

  function onClick(a, id, b) {
    if (!a || a.indexOf('est') !== 0) return false;
    if (a === 'estfilter') { filter = id; app.draw(); return true; }
    if (a === 'estprint') { window.print(); return true; }
    if (a === 'estshare') {
      app.run(async () => {
        const j = await call('gc_estimate_share_create', { p_id: id || current.id, p_days: 30 });
        if (j.error) fail(j);
        if (!j.token) fail({ error: 'not_found' });
        const url = customerUrl(j.token);
        current.share = Object.assign({}, current.share, { active: true, url: url, newer: false });
        const copied = app.copyText ? await app.copyText(url) : false;
        app.flash(copied ? 'good' : 'note', copied ? 'Link copied. Subbit does not email it. It expires in 30 days.' : 'Link ready. Subbit does not email it. Press and hold the link, or use Copy.');
      });
      return true;
    }
    if (a === 'estcopy') {
      const url = current && current.share && current.share.url;
      if (!url) return true;
      app.run(async () => {
        const copied = app.copyText ? await app.copyText(url) : false;
        app.flash(copied ? 'good' : 'note', copied ? 'Link copied.' : 'Press and hold the link to copy it.');
      });
      return true;
    }
    if (a === 'estrevoke') {
      app.run(async () => {
        const j = await call('gc_estimate_share_revoke', { p_id: id || current.id });
        if (j.error) fail(j);
        if (current.share) { current.share.active = false; current.share.url = null; }
        app.flash('good', 'Customer link revoked.');
      });
      return true;
    }
    if (a === 'estaskno') { ask = null; app.draw(); return true; }
    if (a === 'estreprice') {
      const job = (app.S.jobs || []).find(j => current && j.id === current.job_id);
      ask = { id: current.id, contract_amount: job && job.contract_amount != null ? job.contract_amount : null, total: current.total };
      app.draw();
      return true;
    }
    if (a === 'estadd') { app.S.draft.lines.push({ desc: '', qty: '', unit: '', price: '' }); app.draw(); return true; }
    if (a === 'estrm') { app.S.draft.lines.splice(Number(id), 1); if (!app.S.draft.lines.length) app.S.draft.lines.push({ desc: '', qty: '', unit: '', price: '' }); app.draw(); return true; }
    if (a === 'estnew') {
      ask = null; current = null;
      app.go({ kind: 'estimateform', id: null });
      app.S.draft = blank(b && b.dataset.job);
      app.draw();
      return true;
    }
    if (a === 'estopen' || a === 'estedit') {
      app.run(async () => {
        const j = await call('gc_estimate_get', { p_id: id });
        if (j.error) fail(j);
        current = j.estimate; ask = null;
        try {
          const s = await call('gc_estimate_share_status', { p_id: current.id });
          if (s && !s.error) current.share = s;
        } catch (err) { /* the share SQL is not installed yet */ }
        if (a === 'estedit') { app.go({ kind: 'estimateform', id: current.id }); app.S.draft = fromEstimate(current); }
        else app.go({ kind: 'estimate', id: current.id });
      });
      return true;
    }
    if (a === 'eststatus') {
      app.run(async () => {
        const j = await call('gc_estimate_set_status', { p_id: current.id, p_status: id });
        if (j.error) fail(j);
        const again = await call('gc_estimate_get', { p_id: current.id });
        if (again.error) fail(again);
        current = again.estimate;
        await load();
        app.flash('good', id === 'declined' ? 'Marked declined.' : (j.job_status === 'estimate_sent' ? 'Marked sent. The job is now Estimate Sent. Nothing was emailed.' : 'Marked sent. Nothing was emailed.'));
      });
      return true;
    }
    if (a === 'estaccept') {
      app.run(async () => {
        const j = await call('gc_estimate_accept', { p_id: id || current.id, p_replace: !!(b && b.dataset.replace), p_keep_job: !!(b && b.dataset.keep) });
        if (j && j.error === 'contract_already_set') { ask = { id: current.id, contract_amount: j.contract_amount, total: j.total }; app.flash('note', 'This job already has a contract price. Confirm below to replace it.'); return; }
        if (j && j.error === 'job_past_sales' && app.isMgmt()) { ask = { id: current.id, keep: true }; app.flash('note', 'This job is already past the sales stages. You can record the estimate as accepted without changing the job.'); return; }
        if (j.error) fail(j);
        const replaced = !!(current && current.contract_unchanged && b && b.dataset.replace);
        ask = null;
        if (j.kept_job) {
          await app.reload();
          const again = await call('gc_estimate_get', { p_id: current.id });
          current = again.estimate || current;
          app.flash('good', 'Recorded as accepted. The job stage and price were left as they are.');
          return;
        }
        if (app.patchJob) app.patchJob(j.job_id, Number(j.contract_amount));
        await app.reload();
        const again = await call('gc_estimate_get', { p_id: current.id });
        current = again.estimate || current;
        app.flash('good', replaced ? 'Contract price replaced. The job is Won.' : 'Accepted. The job is Won and its contract price is this total.');
      });
      return true;
    }
    if (a === 'estdelete') {
      app.run(async () => {
        const j = await call('gc_estimate_delete', { p_id: id });
        if (j.error) fail(j);
        current = null;
        await load();
        app.back();
      }, 'Estimate deleted.');
      return true;
    }
    return false;
  }

  function onSubmit(kind, f) {
    if (kind !== 'estimate') return false;
    const d = app.S.draft;
    d.customer_id = f.customer_id || '';
    d.job_id = f.job_id || '';
    d.notes = f.notes || '';
    d.tax = f.tax || '';
    d.discount = f.discount || '';
    const editing = !!(app.S.edit && app.S.edit.id);
    app.run(async () => {
      const body = payload(d);
      if (String(d.tax || '').trim() && taxCents(0, d.tax) == null) throw app.appErr('tax_invalid');
      if (String(d.discount || '').trim() && app.parseMoney(d.discount, true) == null) throw app.appErr('discount_invalid');
      if (!body.lines.length) throw app.appErr('lines_required');
      if (body.lines.some(l => l.qty == null || l.unit_price == null)) throw app.appErr('price_invalid');
      const j = await call('gc_estimate_save', {
        p_id: app.S.edit.id || null, p_customer_id: body.customer_id, p_job_id: body.job_id,
        p_notes: body.notes, p_tax_percent: body.tax, p_discount: body.discount, p_lines: body.lines
      });
      if (j.error) fail(j);
      if (j.pay_amount != null || (j.lines && JSON.stringify(j.lines).indexOf('pay_amount') >= 0)) throw app.appErr('not_allowed');
      const got = await call('gc_estimate_get', { p_id: j.id });
      if (got.error) fail(got);
      current = got.estimate;
      app.S.draft = null;
      await load();
      app.go({ kind: 'estimate', id: j.id }, null, true);
      app.flash('good', editing ? 'Estimate saved. Nothing was emailed.' : 'Estimate ' + j.number + ' created. Nothing was emailed.');
    });
    return true;
  }

  function bind(next) {
    app = next;
    app.ERR.lines_required = 'Add at least one line with a description, a quantity, and a price.';
    app.ERR.estimate_locked = 'This estimate was already accepted or declined and can\'t be edited.';
    app.ERR.tax_invalid = 'Enter the tax as a percent, like 8.875, or leave it blank.';
    app.ERR.discount_invalid = 'Enter the discount as a dollar amount that is not more than the subtotal.';
    app.ERR.price_invalid = 'Enter each quantity and unit price as a number, like 18 and 400.00.';
    app.ERR.contract_already_set = 'This job already has a contract price. Confirm to replace it.';
    app.ERR.job_past_sales = 'This job is already past the sales stages, so accepting this estimate cannot change its stage or price.';
    app.WRITE_ACTS.estaccept = 1;
    app.WRITE_ACTS.estshare = 1;
    app.WRITE_ACTS.estcopy = 1;
    app.WRITE_ACTS.estrevoke = 1;
    app.WRITE_ACTS.estdelete = 1;
    app.WRITE_ACTS.eststatus = 1;
    ensureCss();
  }

  window.SubbitEstimates = { bind, tab, list, screen, jobSection, onClick, onSubmit, onInput, onChange, load };
})();
