const { test, expect } = require('@playwright/test');

const NET = 'No connection. Check your signal and try again. Nothing was lost.';
const BANNER = 'Showing what was saved on this phone';

function cors(route, status, body) {
  const payload = typeof body === 'string' ? body : JSON.stringify(body);
  return route.fulfill({
    status,
    contentType: 'application/json',
    headers: {
      'access-control-allow-origin': '*',
      'access-control-allow-headers': '*',
      'access-control-allow-methods': 'GET,POST,PUT,PATCH,DELETE,OPTIONS',
    },
    body: route.request().method() === 'OPTIONS' ? '' : payload,
  });
}

function watchPage(page) {
  const problems = [];
  page.on('pageerror', err => problems.push(String(err && err.message || err)));
  page.on('console', msg => {
    if (msg.type() !== 'error') return;
    const text = msg.text();
    if (/Failed to load resource|net::ERR_|favicon|fonts\.google|fonts\.gstatic/i.test(text)) return;
    problems.push(text);
  });
  return problems;
}

async function seed(page, sessionKey, session, cacheKey, cache) {
  await page.addInitScript(({ sessionKey, session, cacheKey, cache }) => {
    localStorage.setItem(sessionKey, JSON.stringify(session));
    if (cache) localStorage.setItem(cacheKey, JSON.stringify(cache));
  }, { sessionKey, session, cacheKey, cache });
}

function subSession() {
  return { access_token: 'access-test', refresh_token: 'refresh-test', expires_at: 9999999999, user: { id: 'user-1', email: 'ada@example.com' } };
}
function subCache() {
  return {
    v: 1, userId: 'user-1', savedAt: '2026-12-01T00:00:00.000Z',
    profile: { id: 'user-1', company_id: 'co-1', role: 'owner', display_name: 'Ada Owner' },
    company: { id: 'co-1', name: 'Cached Roofing LLC', phone: '555-0100', email: 'ada@example.com', address: '1 Cache St', logo_path: '', setup_done: true },
    billing: { ok: true, enforced: false, access: true, exempt: true, status: 'active', plan: 'month', has_customer: false },
    orders: [{ id: 'wo-9', contractor_id: 'c-9', source: 'manual', title: 'Cached gutter job', address: '9 Saved Lane', scope: '', line_items: [], photos: [], pay_amount: 100, scheduled_date: '2026-12-01', status: 'accepted' }],
    pays: [],
    contractors: [{ id: 'c-9', name: 'Cached General Contracting', contact_name: '', phone: '', email: '', address: '', notes: '', link_status: 'manual' }],
    team: [{ id: 'user-1', role: 'owner', display_name: 'Ada Owner', email: 'ada@example.com' }],
    invites: [], saved: [], threads: [], msgOff: false,
  };
}
function gcSession() {
  return { access_token: 'access-gc', refresh_token: 'refresh-gc', expires_at: 9999999999, user: { id: 'user-gc', email: 'gabe@example.com' } };
}
function gcCache() {
  return {
    v: 1, userId: 'user-gc', savedAt: '2026-12-01T00:00:00.000Z',
    me: { id: 'user-gc', company_id: 'gc-1', display_name: 'Gabe Builder', role: 'owner' },
    company: { id: 'gc-1', name: 'Cached Builders Inc', phone: '', email: '', address: '', logo_path: '', setup_done: true },
    billing: { ok: true, enforced: false, access: true, exempt: true, status: 'active' },
    subs: [], orders: [],
    customers: [{ id: 'cu-1', name: 'Cached Customer', phone: '', email: '', address: '5 Oak', notes: '' }],
    jobs: [{ id: 'j-1', customer_id: 'cu-1', title: 'Cached porch job', address: '5 Oak', description: '', notes: '', status: 'open', contract_amount: 1000, start_date: '2026-12-01', end_date: null, checklist: [], photos: [] }],
    threads: [], msgOff: false,
  };
}

async function abortSupabase(page) {
  await page.route('**/*supabase.co/**', route => route.abort('failed'));
}
async function failAuth(page, mode) {
  await page.route('**/*supabase.co/**', route => {
    const url = route.request().url();
    if (route.request().method() === 'OPTIONS') return cors(route, 200, {});
    if (url.includes('grant_type=refresh_token')) {
      if (mode === '401') return cors(route, 401, { error: 'invalid_grant', error_description: 'Invalid Refresh Token', msg: 'Invalid Refresh Token' });
      return cors(route, 400, { error: 'invalid_grant', error_description: 'Invalid Refresh Token: Refresh Token Not Found' });
    }
    return cors(route, 401, { message: 'JWT expired', code: 'PGRST301' });
  });
}

test.describe('subcontractor app', () => {
  test('stays signed in offline, shows saved data, then recovers', async ({ page }) => {
    const problems = watchPage(page);
    await seed(page, 'subapp_session_v1', subSession(), 'subapp_cache_v1', subCache());
    await abortSupabase(page);
    await page.goto('/?app=open');
    await expect(page.getByText(BANNER)).toBeVisible();
    await expect(page.getByText('Cached General Contracting')).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Sign in' })).toHaveCount(0);
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    expect(page.url()).toContain('app=open');
    const kept = await page.evaluate(() => localStorage.getItem('subapp_session_v1'));
    expect(JSON.parse(kept).refresh_token).toBe('refresh-test');

    const banner = page.locator('.offban');
    await expect(banner).toHaveCSS('background-color', 'rgb(242, 169, 59)');
    await expect(banner).toHaveCSS('color', 'rgb(29, 21, 3)');

    await page.getByRole('button', { name: '+ Add contractor' }).click();
    await page.locator('#kn').fill('Kept Contractor');
    await page.getByRole('button', { name: 'Save contractor' }).click({ force: true });
    await expect(page.getByText(NET)).toBeVisible();
    await expect(page.locator('#kn')).toHaveValue('Kept Contractor');
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    expect(JSON.parse(await page.evaluate(() => localStorage.getItem('subapp_session_v1'))).access_token).toBe('access-test');

    await page.getByRole('button', { name: 'Account' }).click();
    await expect(page.getByText('Free to use until launch on Friday, December 18, 2026.')).toBeVisible();
    const stacked = await page.evaluate(() => {
      const off = document.querySelector('.offban').getBoundingClientRect();
      const launch = document.querySelector('.launchbanner').getBoundingClientRect();
      const overlap = !(off.bottom <= launch.top || launch.bottom <= off.top || off.right <= launch.left || launch.right <= off.left);
      const cs = getComputedStyle(document.querySelector('.launchbanner'));
      return { overlap, bg: cs.backgroundColor, edge: cs.borderLeftColor };
    });
    expect(stacked.overlap).toBe(false);
    expect(stacked.bg).toBe('rgb(22, 35, 59)');
    expect(stacked.edge).toBe('rgb(242, 169, 59)');
    await page.locator('input[data-change="logo"]').setInputFiles({
      name: 'logo.png', mimeType: 'image/png',
      buffer: Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64'),
    });
    await expect(page.getByText(NET)).toBeVisible();

    await page.unroute('**/*supabase.co/**');
    await page.route('**/*supabase.co/**', route => {
      const url = route.request().url();
      if (route.request().method() === 'OPTIONS') return cors(route, 200, {});
      if (url.includes('grant_type=refresh_token')) return cors(route, 200, { access_token: 'new-access', refresh_token: 'new-refresh', expires_in: 3600, token_type: 'bearer', user: { id: 'user-1', email: 'ada@example.com' } });
      if (url.includes('/rpc/billing_state')) return cors(route, 200, { ok: true, enforced: false, access: true, exempt: true, status: 'active' });
      if (url.includes('/rpc/msg_overview')) return cors(route, 200, { threads: [] });
      if (url.includes('/work_orders')) return cors(route, 200, [{ id: 'wo-new', contractor_id: 'c-9', source: 'manual', title: 'Fresh gutter job', address: '1 New St', scope: '', line_items: [], photos: [], pay_amount: 50, scheduled_date: '2026-12-20', status: 'accepted' }]);
      if (url.includes('/contractors')) return cors(route, 200, [{ id: 'c-9', name: 'Fresh General Contracting', contact_name: '', phone: '', email: '', address: '', notes: '', link_status: 'manual' }]);
      if (url.includes('/profiles')) return cors(route, 200, [{ id: 'user-1', role: 'owner', display_name: 'Ada Owner', email: 'ada@example.com' }]);
      if (url.includes('/companies')) return cors(route, 200, [{ id: 'co-1', name: 'Cached Roofing LLC', phone: '', email: '', address: '', logo_path: '', setup_done: true }]);
      return cors(route, 200, []);
    });
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await expect(page.locator('.offban')).toHaveCount(0);
    await page.getByRole('button', { name: 'Contractors' }).click();
    await expect(page.getByText('Fresh General Contracting')).toBeVisible();
    expect(JSON.parse(await page.evaluate(() => localStorage.getItem('subapp_session_v1'))).access_token).toBe('new-access');
    expect(problems, problems.join('\n')).toEqual([]);
  });

  test('navigator.onLine false does not sign out, and polling stays quiet', async ({ page }) => {
    const problems = watchPage(page);
    await page.clock.install();
    await page.addInitScript(() => {
      Object.defineProperty(Navigator.prototype, 'onLine', { configurable: true, get: () => false });
    });
    await seed(page, 'subapp_session_v1', subSession(), 'subapp_cache_v1', subCache());
    let hits = 0;
    await page.route('**/*supabase.co/**', route => { hits += 1; return route.abort('failed'); });
    await page.goto('/?app=open');
    await expect(page.getByText(BANNER)).toBeVisible();
    await expect(page.getByText('Cached gutter job').or(page.getByText('Cached General Contracting'))).toBeVisible();
    expect(hits).toBe(0);
    const before = hits;
    await page.clock.fastForward(30000);
    expect(hits).toBe(before);
    expect(JSON.parse(await page.evaluate(() => localStorage.getItem('subapp_session_v1'))).access_token).toBe('access-test');
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    expect(problems, problems.join('\n')).toEqual([]);
  });

  test('invalid refresh and 401 still go to Sign in', async ({ page }) => {
    for (const mode of ['invalid_grant', '401']) {
      const problems = watchPage(page);
      await seed(page, 'subapp_session_v1', subSession(), 'subapp_cache_v1', subCache());
      await failAuth(page, mode);
      await page.goto('/?app=open');
      await expect(page.getByRole('heading', { name: 'Sign in' })).toBeVisible();
      await expect(page.getByText('Cached General Contracting')).toHaveCount(0);
      await expect(page.locator('body')).not.toContainText('Failed to fetch');
      expect(await page.evaluate(() => localStorage.getItem('subapp_session_v1'))).toBeNull();
      expect(problems, problems.join('\n')).toEqual([]);
      await page.unroute('**/*supabase.co/**');
    }
  });

  test('sign-in offline keeps what was typed and skips the raw error', async ({ page }) => {
    const problems = watchPage(page);
    await abortSupabase(page);
    await page.goto('/?app=open');
    await expect(page.getByRole('heading', { name: 'Sign in' })).toBeVisible();
    await page.getByRole('button', { name: 'Sign in' }).click();
    await expect(page.getByText(NET)).toHaveCount(0);
    await page.locator('#em').fill('ada@example.com');
    await page.locator('#pw').fill('secret-pass');
    await page.getByRole('button', { name: 'Sign in' }).click();
    await expect(page.getByText(NET)).toBeVisible();
    await expect(page.locator('#em')).toHaveValue('ada@example.com');
    await expect(page.locator('#pw')).toHaveValue('secret-pass');
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    await expect(page.getByRole('heading', { name: 'Sign in' })).toBeVisible();
    expect(problems, problems.join('\n')).toEqual([]);
  });

  test('demo mode still signs in while the network is down', async ({ page }) => {
    const problems = watchPage(page);
    await page.addInitScript(() => {
      Object.defineProperty(Navigator.prototype, 'onLine', { configurable: true, get: () => false });
    });
    await abortSupabase(page);
    await page.goto('/?demo=1&app=open');
    await page.getByRole('button', { name: 'Sign in' }).click();
    await expect(page.getByText('DEMO MODE')).toBeVisible();
    await expect(page.getByText('Demo General Contracting')).toBeVisible();
    await page.getByRole('button', { name: 'Account' }).click();
    await expect(page.getByText('Free to use until launch on Friday, December 18, 2026.')).toBeVisible();
    await expect(page.locator('.offban')).toHaveCount(0);
    await expect(page.locator('.offban')).toHaveCount(0);
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    expect(page.url()).toContain('app=open');
    expect(problems, problems.join('\n')).toEqual([]);
  });
});

test.describe('contractor app', () => {
  test('stays signed in offline, blocks a save, then recovers', async ({ page }) => {
    const problems = watchPage(page);
    await seed(page, 'subbit_gc_session_v1', gcSession(), 'subbit_gc_cache_v1', gcCache());
    await abortSupabase(page);
    await page.goto('/contractor/?app=open');
    await expect(page.getByText(BANNER)).toBeVisible();
    await expect(page.getByText('Cached porch job')).toBeVisible();
    await page.getByRole('button', { name: 'Account' }).click();
    await expect(page.getByText('Free to use until launch on Friday, December 18, 2026.')).toBeVisible();
    const stacked = await page.evaluate(() => {
      const off = document.querySelector('.offban').getBoundingClientRect();
      const launch = document.querySelector('.launchbanner').getBoundingClientRect();
      return !(off.bottom <= launch.top || launch.bottom <= off.top || off.right <= launch.left || launch.right <= off.left);
    });
    expect(stacked).toBe(false);
    await page.getByRole('button', { name: 'Jobs' }).click();
    await expect(page.getByRole('heading', { name: 'Sign in' })).toHaveCount(0);
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    expect(JSON.parse(await page.evaluate(() => localStorage.getItem('subbit_gc_session_v1'))).refresh_token).toBe('refresh-gc');

    await page.getByRole('button', { name: '+ New job' }).click();
    await page.locator('#jt').fill('Kept porch title');
    await page.locator('#jp').fill('abc');
    await page.getByRole('button', { name: 'Create job' }).click({ force: true });
    await expect(page.getByText('Enter the contract price as a number, like 18500 or 18500.00.')).toBeVisible();
    await expect(page.locator('#jt')).toHaveValue('Kept porch title');
    await page.locator('#jp').fill('1200');
    await page.getByRole('button', { name: 'Create job' }).click({ force: true });
    await expect(page.getByText(NET)).toBeVisible();
    await expect(page.locator('#jt')).toHaveValue('Kept porch title');
    await expect(page.locator('body')).not.toContainText('Failed to fetch');

    await page.unroute('**/*supabase.co/**');
    await page.route('**/*supabase.co/**', route => {
      const url = route.request().url();
      if (route.request().method() === 'OPTIONS') return cors(route, 200, {});
      if (url.includes('grant_type=refresh_token')) return cors(route, 200, { access_token: 'new-gc', refresh_token: 'new-gc-refresh', expires_in: 3600, token_type: 'bearer', user: { id: 'user-gc', email: 'gabe@example.com' } });
      if (url.includes('/rpc/gc_me')) return cors(route, 200, {
        profile: { id: 'user-gc', company_id: 'gc-1', display_name: 'Gabe Builder', role: 'owner' },
        company: { id: 'gc-1', name: 'Fresh Builders Inc', phone: '', email: '', address: '', logo_path: '', setup_done: true },
        billing: { ok: true, enforced: false, access: true, exempt: true, status: 'active' },
      });
      if (url.includes('/rpc/gc_data')) return cors(route, 200, {
        subs: [], work_orders: [],
        customers: [{ id: 'cu-1', name: 'Cached Customer', phone: '', email: '', address: '5 Oak', notes: '' }],
        jobs: [{ id: 'j-1', customer_id: 'cu-1', title: 'Fresh porch job', address: '5 Oak', description: '', notes: '', status: 'open', contract_amount: 1000, start_date: '2026-12-01', end_date: null, checklist: [], photos: [] }],
      });
      if (url.includes('/rpc/gc_msg_overview')) return cors(route, 200, { threads: [] });
      return cors(route, 200, {});
    });
    await page.getByRole('button', { name: 'Back' }).click();
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await expect(page.locator('.offban')).toHaveCount(0);
    await expect(page.getByText('Fresh porch job')).toBeVisible();
    expect(JSON.parse(await page.evaluate(() => localStorage.getItem('subbit_gc_session_v1'))).access_token).toBe('new-gc');
    expect(problems, problems.join('\n')).toEqual([]);
  });

  test('invalid_grant still signs the contractor out', async ({ page }) => {
    const problems = watchPage(page);
    await seed(page, 'subbit_gc_session_v1', gcSession(), 'subbit_gc_cache_v1', gcCache());
    await failAuth(page, 'invalid_grant');
    await page.goto('/contractor/');
    await expect(page.getByRole('heading', { name: 'Sign in' })).toBeVisible();
    await expect(page.getByText('Cached porch job')).toHaveCount(0);
    expect(await page.evaluate(() => localStorage.getItem('subbit_gc_session_v1'))).toBeNull();
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    expect(problems, problems.join('\n')).toEqual([]);
  });

  test('contractor sign-in offline shows the plain message', async ({ page }) => {
    const problems = watchPage(page);
    await abortSupabase(page);
    await page.goto('/contractor/');
    await page.locator('#em').fill('gabe@example.com');
    await page.locator('#pw').fill('secret-pass');
    await page.getByRole('button', { name: 'Sign in' }).click();
    await expect(page.getByText(NET)).toBeVisible();
    await expect(page.locator('#em')).toHaveValue('gabe@example.com');
    await expect(page.locator('#pw')).toHaveValue('secret-pass');
    await expect(page.getByRole('heading', { name: 'Sign in' })).toBeVisible();
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    expect(problems, problems.join('\n')).toEqual([]);
  });

  test('contractor demo mode is unaffected offline', async ({ page }) => {
    const problems = watchPage(page);
    await page.addInitScript(() => {
      Object.defineProperty(Navigator.prototype, 'onLine', { configurable: true, get: () => false });
    });
    await abortSupabase(page);
    await page.goto('/contractor/?demo=1');
    await page.getByRole('button', { name: 'Sign in' }).click();
    await expect(page.getByText('DEMO MODE')).toBeVisible();
    await expect(page.getByText('Siding and gutters')).toBeVisible();
    await page.getByRole('button', { name: 'Account' }).click();
    await expect(page.getByText('Free to use until launch on Friday, December 18, 2026.')).toBeVisible();
    await expect(page.locator('.offban')).toHaveCount(0);
    await expect(page.locator('.offban')).toHaveCount(0);
    await expect(page.locator('body')).not.toContainText('Failed to fetch');
    expect(problems, problems.join('\n')).toEqual([]);
  });
});
