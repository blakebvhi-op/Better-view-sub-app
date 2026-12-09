const { test, expect } = require('@playwright/test');

async function signIn(page) {
  await page.locator('form[data-form=signin] button.btn').click();
  await expect(page.locator('header h1')).toHaveText('Jobs');
}

test('customer accepts an estimate on a phone without an account', async ({ page }) => {
  await page.goto('/estimate/?demo=1&t=DEMOEST');
  await expect(page.getByText('Demo General Contracting')).toBeVisible();
  await expect(page.getByText('Test Property Group')).toBeVisible();
  await expect(page.getByText('Vented soffit')).toBeVisible();
  await expect(page.getByText('Subtotal')).toBeVisible();
  await expect(page.getByText('Tax 1%')).toBeVisible();
  await expect(page.getByText('Total', { exact: true })).toBeVisible();
  await expect(page.getByText('Work as described.')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Print' })).toBeVisible();
  await expect(page.getByText(/pay|margin|subcontractor/i)).toHaveCount(0);
  const colors = await page.evaluate(() => {
    const head = document.querySelector('.head');
    const bar = document.querySelector('.bar');
    const total = document.querySelector('.total');
    const body = getComputedStyle(document.body);
    return {
      bg: body.backgroundColor,
      head: getComputedStyle(head).backgroundColor,
      bar: getComputedStyle(bar).backgroundColor,
      total: getComputedStyle(total).backgroundColor,
      link: getComputedStyle(document.querySelector('a') || head).color
    };
  });
  expect(colors.bg).toBe('rgb(238, 241, 244)');
  expect(colors.head).toBe('rgb(22, 35, 59)');
  expect(colors.bar).toBe('rgb(242, 169, 59)');
  expect(colors.total).toBe('rgb(242, 169, 59)');
  await page.locator('#nm').fill('Pat Example');
  await page.locator('#pad').click({ position: { x: 30, y: 40 } });
  await page.locator('#agree').check();
  await page.getByRole('button', { name: 'Accept and sign' }).click();
  await expect(page.getByText(/Accepted on .+ by Pat Example/)).toBeVisible();
  await expect(page.getByRole('button', { name: 'Accept and sign' })).toHaveCount(0);
  const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(wide).toBeLessThanOrEqual(1);
});

test('customer declines, and an old link cannot be signed', async ({ page }) => {
  await page.goto('/estimate/?demo=1&t=DEMODECLINE');
  await page.locator('#why').fill('Too expensive');
  await page.getByRole('button', { name: 'Decline' }).click();
  await expect(page.getByText('Declined: Too expensive')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Accept and sign' })).toHaveCount(0);

  await page.goto('/estimate/?demo=1&t=DEMODONE');
  const accepted = page.locator('.ok');
  await expect(accepted).toContainText('Dec 1, 2026');
  await expect(accepted).toContainText('10:30');
  await expect(accepted).not.toContainText('Dec 2');

  await page.goto('/estimate/?demo=1&t=DEMOOLD');
  await expect(page.getByText('older version')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Accept and sign' })).toHaveCount(0);
});

test('the contractor can copy a customer link without sending email', async ({ page }) => {
  await page.goto('/contractor/?demo=1&role=salesman');
  await signIn(page);
  await page.getByRole('button', { name: 'Estimates' }).click();
  await page.getByRole('button', { name: /EST-0002/ }).click();
  await page.getByRole('button', { name: 'Copy customer link' }).click();
  await expect(page.getByText('Subbit does not email it.')).toBeVisible();
  await expect(page.locator('#estlink')).toHaveValue(/\/estimate\/\?t=[0-9a-f]{64}$/);
  await expect(page.getByRole('button', { name: 'Copy', exact: true })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Revoke customer link' })).toBeVisible();
});

test('a live share response that only has a token still shows the customer URL', async ({ page }) => {
  const token = 'ab'.repeat(32);
  await page.addInitScript(() => {
    localStorage.setItem('subbit_gc_session_v1', JSON.stringify({
      access_token: 'access-gc', refresh_token: 'refresh-gc', expires_at: 9999999999,
      user: { id: 'user-gc', email: 'gabe@example.com' }
    }));
  });
  await page.route('**/*supabase.co/**', route => {
    const url = route.request().url();
    const headers = {
      'access-control-allow-origin': '*',
      'access-control-allow-headers': '*',
      'access-control-allow-methods': 'GET,POST,PUT,PATCH,DELETE,OPTIONS'
    };
    if (route.request().method() === 'OPTIONS') {
      return route.fulfill({ status: 200, headers, body: '' });
    }
    let body = {};
    if (url.includes('/rpc/gc_estimate_share_create')) body = { token };
    else if (url.includes('/rpc/gc_me')) body = {
      profile: { id: 'user-gc', role: 'owner', display_name: 'Gabe Builder', email: 'gabe@example.com' },
      company: { id: 'gc-1', name: 'Fresh Builders', setup_done: true, phone: '', email: '', address: '', logo_path: '' }
    };
    else if (url.includes('/rpc/gc_data')) body = {
      subs: [], work_orders: [],
      customers: [{ id: 'cu-1', name: 'Ada Customer' }],
      jobs: [{ id: 'j-1', customer_id: 'cu-1', title: 'Porch', status: 'open', contract_amount: 20, created_by: 'user-gc', assigned_to: 'user-gc' }]
    };
    else if (url.includes('/rpc/gc_estimate_list')) body = {
      ok: true,
      estimates: [{ id: 'est-1', number: 'EST-0009', status: 'sent', customer_name: 'Ada Customer', job_id: 'j-1', job_title: 'Porch', total: 20 }]
    };
    else if (url.includes('/rpc/gc_estimate_get')) body = {
      ok: true,
      estimate: { id: 'est-1', number: 'EST-0009', status: 'sent', customer_name: 'Ada Customer', job_id: 'j-1', job_title: 'Porch', company_name: 'Fresh Builders', notes: 'Terms', subtotal: 20, tax_amount: 0, total: 20, lines: [{ description: 'Soffit', qty: 1, unit: 'ea', unit_price: 20, line_total: 20 }] }
    };
    else if (url.includes('/rpc/gc_estimate_share_status')) body = { ok: true, active: false };
    else if (url.includes('/rpc/gc_msg_overview')) body = { threads: [] };
    else if (url.includes('/rpc/gc_team_list')) body = { members: [], invites: [] };
    else if (url.includes('/rpc/gc_pipeline')) body = { jobs: [], stages: [], header: {} };
    return route.fulfill({ status: 200, contentType: 'application/json', headers, body: JSON.stringify(body) });
  });
  await page.goto('/contractor/?app=open');
  await expect(page.locator('header h1')).toHaveText('Jobs');
  await page.getByRole('button', { name: 'Estimates' }).click();
  await page.getByRole('button', { name: /EST-0009/ }).click();
  await page.getByRole('button', { name: 'Copy customer link' }).click();
  await expect(page.locator('#estlink')).toHaveValue(new RegExp('/estimate/\\?t=' + token));
  await expect(page.locator('#estlink')).not.toHaveValue(/undefined/);
});

test('a customer signature that did not change the price is flagged for staff', async ({ page }) => {
  const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
  await page.addInitScript(() => {
    localStorage.setItem('subbit_gc_session_v1', JSON.stringify({
      access_token: 'access-gc', refresh_token: 'refresh-gc', expires_at: 9999999999,
      user: { id: 'user-gc', email: 'gabe@example.com' }
    }));
  });
  await page.route('**/*supabase.co/**', route => {
    const url = route.request().url();
    const headers = {
      'access-control-allow-origin': '*',
      'access-control-allow-headers': '*',
      'access-control-allow-methods': 'GET,POST,PUT,PATCH,DELETE,OPTIONS'
    };
    if (route.request().method() === 'OPTIONS') return route.fulfill({ status: 200, headers, body: '' });
    let body = {};
    if (url.includes('/rpc/gc_me')) body = {
      profile: { id: 'user-gc', role: 'owner', display_name: 'Gabe Builder', email: 'gabe@example.com' },
      company: { id: 'gc-1', name: 'Fresh Builders', setup_done: true, phone: '', email: '', address: '', logo_path: '' }
    };
    else if (url.includes('/rpc/gc_data')) body = {
      subs: [], work_orders: [],
      customers: [{ id: 'cu-1', name: 'Ada Customer' }],
      jobs: [{ id: 'j-1', customer_id: 'cu-1', title: 'Porch', status: 'approved', contract_amount: 2142, created_by: 'user-gc', assigned_to: 'user-gc' }]
    };
    else if (url.includes('/rpc/gc_estimate_list')) body = {
      ok: true,
      estimates: [{ id: 'est-1', number: 'EST-0009', status: 'accepted', customer_name: 'Ada Customer', job_id: 'j-1', job_title: 'Porch', total: 10 }]
    };
    else if (url.includes('/rpc/gc_estimate_get')) body = {
      ok: true,
      estimate: {
        id: 'est-1', number: 'EST-0009', status: 'accepted', customer_name: 'Ada Customer', job_id: 'j-1', job_title: 'Porch',
        company_name: 'Fresh Builders', notes: 'Terms', subtotal: 10, tax_amount: 0, total: 10,
        lines: [{ description: 'Soffit', qty: 1, unit: 'ea', unit_price: 10, line_total: 10 }],
        signer_name: 'Ada Customer', signed_at: '2026-12-02T04:30:00Z', signature_data: png,
        contract_unchanged: true, time_zone: 'America/Chicago', accepted_total: 10
      }
    };
    else if (url.includes('/rpc/gc_estimate_share_status')) body = { ok: true, active: false, time_zone: 'America/Chicago' };
    else if (url.includes('/rpc/gc_msg_overview')) body = { threads: [] };
    else if (url.includes('/rpc/gc_team_list')) body = { members: [], invites: [] };
    else if (url.includes('/rpc/gc_pipeline')) body = { jobs: [], stages: [], header: {} };
    return route.fulfill({ status: 200, contentType: 'application/json', headers, body: JSON.stringify(body) });
  });
  await page.goto('/contractor/?app=open');
  await page.getByRole('button', { name: 'Estimates' }).click();
  await page.getByRole('button', { name: /EST-0009/ }).click();
  await expect(page.getByText('Customer accepted; contract price not changed')).toBeVisible();
  await expect(page.getByRole('img', { name: 'Customer signature' })).toBeVisible();
  await expect(page.getByText('Dec 1, 2026')).toBeVisible();
  await expect(page.getByText('Dec 2, 2026')).toHaveCount(0);
  await page.getByRole('button', { name: 'Replace the contract price' }).click();
  await expect(page.getByRole('button', { name: 'Yes, replace it' })).toBeVisible();
  const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  expect(wide).toBeLessThanOrEqual(1);
});

test('a signature that is not a PNG is refused, and a blank one is allowed', async ({ page }) => {
  await page.route('**/*supabase.co/**', route => {
    const url = route.request().url();
    const headers = {
      'access-control-allow-origin': '*',
      'access-control-allow-headers': '*',
      'access-control-allow-methods': 'GET,POST,PUT,PATCH,DELETE,OPTIONS'
    };
    if (route.request().method() === 'OPTIONS') return route.fulfill({ status: 200, headers, body: '' });
    let body = {
      ok: true, company_name: 'Fresh Builders', customer_name: 'Ada Customer', number: 'EST-0009',
      notes: 'Terms', subtotal: 250, tax_percent: 0.8, tax_amount: 2, discount_amount: null, total: 252,
      lines: [{ description: 'Soffit', qty: 1, unit: 'ea', line_total: 250 }],
      status: 'sent', can_sign: true, newer: false, time_zone: 'America/Chicago'
    };
    if (url.includes('/rpc/gc_estimate_public_accept')) {
      const posted = route.request().postData() || '';
      body = posted.includes('data:image')
        ? { error: 'bad_signature' }
        : { ok: true, accepted_at: '2026-12-02T04:30:00Z', signer_name: 'Ada Customer' };
    }
    return route.fulfill({ status: 200, contentType: 'application/json', headers, body: JSON.stringify(body) });
  });
  await page.goto('/estimate/?t=' + 'ab'.repeat(32));
  await expect(page.getByText('Subtotal')).toBeVisible();
  await expect(page.getByText('Tax 0.8%')).toBeVisible();
  await page.locator('#nm').fill('Ada Customer');
  await page.locator('#agree').check();
  const pad = await page.locator('#pad').boundingBox();
  await page.mouse.move(pad.x + 20, pad.y + 30);
  await page.mouse.down();
  await page.mouse.move(pad.x + 90, pad.y + 70);
  await page.mouse.up();
  const refused = new Promise(resolve => {
    page.once('dialog', dialog => { resolve(dialog.message()); dialog.accept(); });
  });
  await page.getByRole('button', { name: 'Accept and sign' }).click();
  expect(await refused).toBe('The signature couldn\'t be read. Please clear it and sign again, or leave it blank and type your name.');
  await expect(page.getByRole('button', { name: 'Accept and sign' })).toBeVisible();
  await page.locator('#clear').click();
  await page.getByRole('button', { name: 'Accept and sign' }).click();
  await expect(page.locator('.ok')).toContainText('Dec 1, 2026');
  await expect(page.locator('.ok')).toContainText('Ada Customer');
  await expect(page.getByRole('button', { name: 'Accept and sign' })).toHaveCount(0);
});
