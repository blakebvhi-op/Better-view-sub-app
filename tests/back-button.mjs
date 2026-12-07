/**
 * History back for both Subbit apps.
 * Run: node tests/back-button.mjs
 * Serves the repo on port 8765 and drives system Chrome. The `playwright` package has to be
 * resolvable from this file. This repo has no package.json, so a deploy does not install it.
 */
import { chromium } from 'playwright';
import { spawn } from 'child_process';
import { setTimeout as delay } from 'timers/promises';

const repo = '/agent/repos/Better-view-sub-app';
const port = 8765;
const base = `http://127.0.0.1:${port}`;

const results = [];
function check(name, ok, detail) {
  results.push({ name, ok, detail });
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? ' — ' + detail : ''}`);
}

function params(url) {
  return new URL(url).searchParams;
}

async function heading(page) {
  return page.evaluate(() => {
    const nodes = [...document.querySelectorAll('header h1, h1.sheeth, #landing h1, h1')];
    const shown = (el) => {
      for (let p = el; p; p = p.parentElement) {
        const cs = getComputedStyle(p);
        if (cs.display === 'none' || cs.visibility === 'hidden') return false;
      }
      return true;
    };
    const el = nodes.find(shown);
    return el ? el.textContent.replace(/\s+/g, ' ').trim() : '';
  });
}

async function waitHead(page, re, timeout = 10000) {
  const src = re.source;
  const flags = re.flags;
  await page.waitForFunction(({ src, flags }) => {
    const nodes = [...document.querySelectorAll('header h1, h1.sheeth, #landing h1, h1')];
    const shown = (el) => {
      for (let p = el; p; p = p.parentElement) {
        const cs = getComputedStyle(p);
        if (cs.display === 'none' || cs.visibility === 'hidden') return false;
      }
      return true;
    };
    const el = nodes.find(shown);
    const t = el ? el.textContent.replace(/\s+/g, ' ').trim() : '';
    return new RegExp(src, flags).test(t);
  }, { src, flags }, { timeout });
  return heading(page);
}

async function stateN(page) {
  return page.evaluate(() => (history.state && history.state.n) || 0);
}

function track(page, bag) {
  page.on('pageerror', (e) => bag.page.push(String(e)));
  page.on('console', (msg) => {
    if (msg.type() === 'error') bag.console.push(msg.text());
  });
}

async function signIn(page, appHeading) {
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  return waitHead(page, appHeading);
}

const srv = spawn('python3', ['-m', 'http.server', String(port), '--bind', '127.0.0.1'], { cwd: repo, stdio: 'ignore' });
let browser;
try {
  for (let i = 0; i < 40; i++) {
    try {
      const r = await fetch(base + '/');
      if (r.ok) break;
    } catch (_) {}
    await delay(100);
  }

  browser = await chromium.launch({
    executablePath: '/usr/bin/google-chrome',
    args: ['--no-sandbox', '--disable-dev-shm-usage'],
  });
  const context = await browser.newContext({ viewport: { width: 390, height: 844 } });

  {
    const bag = { page: [], console: [] };
    const page = await context.newPage();
    track(page, bag);
    await page.goto(base + '/privacy.html');
    await page.goto(base + '/?demo=1');
    const sign = await waitHead(page, /^Sign in$/);
    check('sub demo opens on Sign in', sign === 'Sign in', sign);
    check('sub demo keeps demo=1', params(page.url()).get('demo') === '1', page.url());
    check('sub demo shell keeps app=open', params(page.url()).get('app') === 'open', page.url());
    const landingHidden = await page.evaluate(() => getComputedStyle(document.getElementById('landing')).display === 'none');
    check('sub demo hides marketing page', landingHidden);

    await signIn(page, /^Contractors$/);
    check('sub signed in on Contractors', (await heading(page)) === 'Contractors');
    check('sub demo bar', (await page.locator('.demo').textContent()).includes('DEMO MODE'));

    await page.getByRole('button', { name: /Example Builders/ }).click();
    check('sub contractor card', (await waitHead(page, /^Contractor$/)) === 'Contractor', 'n=' + await stateN(page));
    await page.getByRole('button', { name: /Soffit and fascia wrap/ }).click();
    check('sub work order', (await waitHead(page, /^Work order$/)) === 'Work order', 'n=' + await stateN(page));
    await page.getByRole('button', { name: 'View invoice' }).click();
    const inv = await waitHead(page, /^Invoice /);
    check('sub invoice', inv === 'Invoice INV-1001', inv + ' n=' + await stateN(page));

    await page.goBack();
    check('sub browser back invoice → work order', (await waitHead(page, /^Work order$/)) === 'Work order', 'n=' + await stateN(page));
    await page.goBack();
    check('sub browser back work order → contractor', (await waitHead(page, /^Contractor$/)) === 'Contractor', 'n=' + await stateN(page));
    await page.goForward();
    check('sub browser forward → work order', (await waitHead(page, /^Work order$/)) === 'Work order', 'n=' + await stateN(page));
    await page.getByRole('button', { name: 'Back', exact: true }).click();
    check('sub in-app Back → contractor', (await waitHead(page, /^Contractor$/)) === 'Contractor', 'n=' + await stateN(page));
    await page.goBack();
    check('sub browser back after in-app Back → list, not a skip', (await waitHead(page, /^Contractors$/)) === 'Contractors', 'n=' + await stateN(page));
    await page.goBack();
    await page.waitForURL(/privacy\.html/, { timeout: 5000 });
    check('sub top-level Back leaves the app', /privacy\.html/.test(page.url()), page.url());

    await page.goto(base + '/?demo=1');
    await waitHead(page, /^Sign in$/);
    await signIn(page, /^Contractors$/);
    await page.getByRole('button', { name: /Demo General Contracting/ }).click();
    await waitHead(page, /^Contractor$/);
    await page.getByRole('button', { name: /Messages/ }).first().click();
    check('sub chat', (await waitHead(page, /^Messages$/)) === 'Messages');
    await page.goBack();
    check('sub chat back → contractor card', (await waitHead(page, /^Contractor$/)) === 'Contractor');

    await page.getByRole('button', { name: /Siding repair, north wall/ }).click();
    await waitHead(page, /^Work order$/);
    await page.getByRole('button', { name: 'Account', exact: true }).click();
    check('sub tab to Account', (await waitHead(page, /^Account$/)) === 'Account');
    await page.waitForFunction(() => history.state && history.state.layer === 'tab' && history.state.tab === 'account');
    await page.goBack();
    const afterTab = await waitHead(page, /^Contractors$/);
    check('sub Back after a tab switch returns to Contractors, not the work order', afterTab === 'Contractors' && !/privacy\.html/.test(page.url()), afterTab + ' ' + page.url());
    await page.goBack();
    await page.waitForURL(/privacy\.html/, { timeout: 5000 });
    check('sub Back from the first screen still leaves the app', /privacy\.html/.test(page.url()), page.url());

    check('sub no page errors', bag.page.length === 0, bag.page.join(' | '));
    check('sub no console errors', bag.console.length === 0, bag.console.join(' | '));
    await page.close();
  }

  {
    const bag = { page: [], console: [] };
    const page = await context.newPage();
    track(page, bag);
    await page.goto(base + '/');
    await waitHead(page, /Work Order and Invoice Software/);
    await page.goto(base + '/?app=signup&demo=1');
    check('sub marketing signup shows Create account', (await waitHead(page, /^Create your account$/)) === 'Create your account', page.url());
    await page.goBack();
    const backSign = await waitHead(page, /^Sign in$/);
    const landingOff = await page.evaluate(() => getComputedStyle(document.getElementById('landing')).display === 'none');
    check('sub Back from Create account (arrived from marketing) is Sign in', backSign === 'Sign in' && landingOff, backSign + ' ' + page.url());
    await page.goBack();
    check('sub second Back returns to marketing', /Work Order and Invoice Software/.test(await waitHead(page, /Work Order and Invoice Software/)), page.url());

    await page.goto(base + '/?demo=1');
    await waitHead(page, /^Sign in$/);
    await page.getByRole('button', { name: 'Start a new company account' }).click();
    await waitHead(page, /^Create your account$/);
    check('sub Create account URL', params(page.url()).get('app') === 'signup' && params(page.url()).get('demo') === '1', page.url());
    await page.reload();
    check('sub refresh stays on Create account', (await waitHead(page, /^Create your account$/)) === 'Create your account', page.url());
    check('sub refresh keeps app=signup and demo=1', params(page.url()).get('app') === 'signup' && params(page.url()).get('demo') === '1', page.url());
    await page.goBack();
    check('sub Back from refreshed Create account is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in', page.url());

    await page.goto(base + '/?demo=1');
    await waitHead(page, /^Sign in$/);
    await page.getByRole('button', { name: 'Forgot password?' }).click();
    check('sub forgot screen', (await waitHead(page, /^Reset your password$/)) === 'Reset your password', page.url());
    check('sub forgot URL', params(page.url()).get('app') === 'forgot', page.url());
    await page.goBack();
    check('sub Back from forgot is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in');

    await page.getByRole('button', { name: 'Join your company with an invite' }).click();
    check('sub join screen', (await waitHead(page, /^Join your company$/)) === 'Join your company', page.url());
    await page.goBack();
    check('sub Back from Join is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in');

    await page.goto(base + '/?demo=1&join=ABC123');
    const joinHead = await waitHead(page, /^Join /);
    const code = await page.locator('#jc').inputValue();
    check('sub invite link opens Join', /Join /.test(joinHead), joinHead);
    check('sub invite URL is app=join and keeps demo', params(page.url()).get('app') === 'join' && params(page.url()).get('demo') === '1' && !params(page.url()).get('join'), page.url());
    check('sub invite code filled', code === 'ABC123', code);
    await page.reload();
    check('sub refresh stays on Join', /Join /.test(await waitHead(page, /^Join /)), page.url());
    check('sub refresh keeps invite code', (await page.locator('#jc').inputValue()) === 'ABC123');
    await page.goBack();
    check('sub Back from invite Join is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in');

    await page.goto(base + '/?app=signin&demo=1');
    await waitHead(page, /^Sign in$/);
    check('sub ?app=signin becomes app=open and keeps demo', params(page.url()).get('app') === 'open' && params(page.url()).get('demo') === '1', page.url());
    await page.reload();
    const still = await waitHead(page, /^Sign in$/);
    const stillHidden = await page.evaluate(() => getComputedStyle(document.getElementById('landing')).display === 'none');
    check('sub refresh of app=open stays on Sign in, not marketing', still === 'Sign in' && stillHidden, page.url());

    check('sub auth no page errors', bag.page.length === 0, bag.page.join(' | '));
    check('sub auth no console errors', bag.console.length === 0, bag.console.join(' | '));
    await page.close();
  }

  {
    const bag = { page: [], console: [] };
    const page = await context.newPage();
    track(page, bag);
    await page.goto(base + '/');
    await page.goto(base + '/contractor/?demo=1');
    check('gc demo opens on Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in', page.url());
    check('gc demo keeps demo=1 and app=open', params(page.url()).get('demo') === '1' && params(page.url()).get('app') === 'open', page.url());
    await signIn(page, /^Jobs$/);
    check('gc signed in on Jobs', (await heading(page)) === 'Jobs');
    check('gc demo bar', (await page.locator('.demo').textContent()).includes('DEMO MODE'));

    await page.getByRole('button', { name: /Soffit and fascia/ }).click();
    check('gc job', (await waitHead(page, /^Job$/)) === 'Job', 'n=' + await stateN(page));
    await page.getByRole('button', { name: /Soffit and fascia wrap/ }).click();
    check('gc work order', (await waitHead(page, /^Work order$/)) === 'Work order', 'n=' + await stateN(page));
    await page.getByRole('button', { name: 'Review invoice' }).click();
    const inv = await waitHead(page, /^Invoice /);
    check('gc invoice', inv === 'Invoice INV-1042', inv + ' n=' + await stateN(page));

    await page.goBack();
    check('gc browser back invoice → work order', (await waitHead(page, /^Work order$/)) === 'Work order', 'n=' + await stateN(page));
    await page.goBack();
    check('gc browser back work order → job', (await waitHead(page, /^Job$/)) === 'Job', 'n=' + await stateN(page));
    await page.goBack();
    check('gc browser back job → list', (await waitHead(page, /^Jobs$/)) === 'Jobs', 'n=' + await stateN(page));

    await page.getByRole('button', { name: /Soffit and fascia/ }).click();
    await waitHead(page, /^Job$/);
    await page.getByRole('button', { name: /Soffit and fascia wrap/ }).click();
    await waitHead(page, /^Work order$/);
    await page.getByRole('button', { name: 'Back', exact: true }).click();
    check('gc in-app Back → job', (await waitHead(page, /^Job$/)) === 'Job', 'n=' + await stateN(page));
    await page.goBack();
    check('gc browser back after in-app Back → list', (await waitHead(page, /^Jobs$/)) === 'Jobs', 'n=' + await stateN(page));
    await page.goForward();
    check('gc browser forward restores the job', (await waitHead(page, /^Job$/)) === 'Job');

    await page.goto(base + '/contractor/?demo=1');
    await waitHead(page, /^Sign in$/);
    await signIn(page, /^Jobs$/);
    await page.getByRole('button', { name: '+ New job' }).click();
    await waitHead(page, /^New job$/);
    await page.locator('#jt').fill('Keep this title');
    await page.locator('#jt').dispatchEvent('input');
    await page.goBack();
    check('gc back from unsaved job → list', (await waitHead(page, /^Jobs$/)) === 'Jobs');
    await page.goForward();
    await waitHead(page, /^New job$/);
    const kept = await page.locator('#jt').inputValue();
    check('gc forward restores unsaved job title', kept === 'Keep this title', kept);

    await page.locator('nav [data-act="tab"][data-id="subs"]').click();
    await waitHead(page, /^Subcontractors$/);
    await page.getByRole('button', { name: /Demo Siding Crew LLC/ }).click();
    await waitHead(page, /^Subcontractor$/);
    await page.getByRole('button', { name: /Messages/ }).first().click();
    check('gc chat', (await waitHead(page, /^Messages$/)) === 'Messages');
    await page.goBack();
    check('gc chat back → subcontractor card', (await waitHead(page, /^Subcontractor$/)) === 'Subcontractor');

    await page.goto(base + '/');
    await waitHead(page, /Work Order and Invoice Software/);
    await page.goto(base + '/contractor/?demo=1');
    await waitHead(page, /^Sign in$/);
    await signIn(page, /^Jobs$/);
    await page.goBack();
    try {
      await page.waitForURL(/\/$/, { timeout: 4000 });
      check('gc top-level Back leaves to the marketing page', /\/$/.test(new URL(page.url()).pathname), page.url());
    } catch (e) {
      check('gc top-level Back leaves to the marketing page', false, (await heading(page)) + ' ' + page.url());
    }

    check('gc no page errors', bag.page.length === 0, bag.page.join(' | '));
    check('gc no console errors', bag.console.length === 0, bag.console.join(' | '));
    await page.close();
  }

  {
    const bag = { page: [], console: [] };
    const page = await context.newPage();
    track(page, bag);
    await page.goto(base + '/');
    await page.goto(base + '/contractor/?app=signup&demo=1');
    check('gc marketing signup shows Create account', (await waitHead(page, /^Create your contractor account$/)) === 'Create your contractor account', page.url());
    await page.goBack();
    check('gc Back from Create account is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in', page.url());
    await page.goBack();
    check('gc second Back returns to marketing', /Work Order and Invoice Software/.test(await waitHead(page, /Work Order and Invoice Software/)), page.url());

    await page.goto(base + '/contractor/?demo=1');
    await waitHead(page, /^Sign in$/);
    await page.getByRole('button', { name: 'Create a contractor account' }).click();
    await waitHead(page, /^Create your contractor account$/);
    check('gc Create account URL', params(page.url()).get('app') === 'signup' && params(page.url()).get('demo') === '1', page.url());
    await page.reload();
    check('gc refresh stays on Create account', (await waitHead(page, /^Create your contractor account$/)) === 'Create your contractor account', page.url());
    check('gc refresh keeps app=signup and demo=1', params(page.url()).get('app') === 'signup' && params(page.url()).get('demo') === '1', page.url());
    await page.goBack();
    check('gc Back from refreshed Create account is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in');

    await page.goto(base + '/contractor/?demo=1');
    await waitHead(page, /^Sign in$/);
    await page.getByRole('button', { name: 'Forgot password?' }).click();
    check('gc forgot screen', (await waitHead(page, /^Reset your password$/)) === 'Reset your password', page.url());
    await page.goBack();
    check('gc Back from forgot is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in');

    check('gc auth no page errors', bag.page.length === 0, bag.page.join(' | '));
    check('gc auth no console errors', bag.console.length === 0, bag.console.join(' | '));
    await page.close();
  }

  {
    const bag = { page: [], console: [] };
    const ctx = await browser.newContext({ viewport: { width: 390, height: 844 } });
    await ctx.addInitScript(() => {
      localStorage.setItem('subapp_session_v1', JSON.stringify({
        access_token: 'test-token', refresh_token: 'test-refresh',
        expires_at: Math.floor(Date.now() / 1000) + 86400,
        user: { id: 'user-1', email: 'you@example.com' }
      }));
    });
    const page = await ctx.newPage();
    track(page, bag);
    await page.route('https://uirtgwirsaddtolzahjx.supabase.co/**', async route => {
      const url = route.request().url();
      let body = [];
      if (url.includes('/rpc/billing_state')) body = { ok: true, enforced: false, access: true, exempt: false, status: 'active' };
      else if (url.includes('/rpc/msg_overview')) body = { threads: [] };
      else if (url.includes('/rest/v1/profiles')) body = [{ id: 'user-1', company_id: 'co-1', role: 'owner', display_name: 'Signed In User', email: 'you@example.com' }];
      else if (url.includes('/rest/v1/companies')) body = [{ id: 'co-1', name: 'Signed In Co', phone: '', email: '', address: '', logo_path: '', setup_done: true }];
      await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(body) });
    });
    const loaded = page.waitForResponse(r => r.url().includes('/work_orders'), { timeout: 10000 });
    await page.goto(base + '/');
    await loaded;
    await waitHead(page, /Work Order and Invoice Software/);
    const bare = new URL(page.url());
    const marketing = await page.evaluate(() => getComputedStyle(document.getElementById('landing')).display !== 'none' && getComputedStyle(document.getElementById('app')).display === 'none');
    check('signed-in bare / stays / while marketing shows', bare.pathname === '/' && !bare.searchParams.has('app') && marketing, page.url());
    const loadedAgain = page.waitForResponse(r => r.url().includes('/work_orders'), { timeout: 10000 });
    await page.reload();
    await loadedAgain;
    await waitHead(page, /Work Order and Invoice Software/);
    const after = new URL(page.url());
    const marketingAfter = await page.evaluate(() => getComputedStyle(document.getElementById('landing')).display !== 'none');
    check('signed-in refresh of bare / stays on marketing', after.pathname === '/' && !after.searchParams.has('app') && marketingAfter, page.url());
    await page.locator('a.lp-in', { hasText: 'Open Subbit' }).click();
    await waitHead(page, /^Contractors$/);
    const opened = new URL(page.url());
    const shell = await page.evaluate(() => getComputedStyle(document.getElementById('landing')).display === 'none' && getComputedStyle(document.getElementById('app')).display !== 'none');
    check('Open Subbit writes ?app=open and shows the app', opened.searchParams.get('app') === 'open' && shell, page.url());
    await page.reload();
    await waitHead(page, /^Contractors$/);
    const kept = new URL(page.url());
    const shellAfter = await page.evaluate(() => getComputedStyle(document.getElementById('landing')).display === 'none');
    check('refresh of ?app=open stays in the app', kept.searchParams.get('app') === 'open' && shellAfter, page.url());
    check('signed-in home no page errors', bag.page.length === 0, bag.page.join(' | '));
    check('signed-in home no console errors', bag.console.length === 0, bag.console.join(' | '));
    await ctx.close();
  }

  {
    const bag = { page: [], console: [] };
    const page = await context.newPage();
    track(page, bag);
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto(base + '/jobs/?c=demo');
    await page.waitForFunction(() => /profile|Send a job|Demo Subcontracting/i.test(document.body.innerText), null, { timeout: 8000 });
    check('jobs link page loads', /profile|Send a job|Demo Subcontracting/i.test(await page.locator('body').innerText()));
    check('jobs page no page errors', bag.page.length === 0, bag.page.join(' | '));
    await page.close();
  }

  const PHONE = { width: 390, height: 844 };
  const DESK = { width: 1280, height: 800 };

  async function layer(page) {
    return page.evaluate(() => history.state && { layer: history.state.layer || '', tab: history.state.tab || '', depth: history.state.depth, n: history.state.n || 0 });
  }
  async function waitLayer(page, want) {
    await page.waitForFunction(w => {
      const s = history.state;
      return s && s.layer === w.layer && (w.tab == null || s.tab === w.tab) && (w.depth == null || s.depth === w.depth);
    }, want);
    return layer(page);
  }
  async function tab(page, id) {
    await page.locator('nav [data-act=tab][data-id="' + id + '"]').click();
  }
  function inApp(url) {
    const u = new URL(url);
    return u.searchParams.get('app') === 'open' && u.searchParams.get('demo') === '1';
  }

  for (const vp of [
    { name: 'phone', viewport: PHONE },
    { name: 'desk', viewport: DESK },
  ]) {
    const bag = { page: [], console: [] };
    const ctx = await browser.newContext({ viewport: vp.viewport });
    const page = await ctx.newPage();
    track(page, bag);
    const tag = vp.name;

    await page.goto(base + '/privacy.html');
    await page.goto(base + '/?demo=1');
    await waitHead(page, /^Sign in$/);
    await signIn(page, /^Contractors$/);
    check(tag + ' sub lands on Contractors', (await heading(page)) === 'Contractors');

    await tab(page, 'orders');
    check(tag + ' sub bottom nav Work orders', (await waitHead(page, /^Work orders$/)) === 'Work orders');
    await page.locator('[data-act=filter][data-id=done]').click();
    await page.locator('[data-act=filter][data-id=all]').click();
    check(tag + ' sub top chips stay on Work orders', (await heading(page)) === 'Work orders');
    await tab(page, 'schedule');
    check(tag + ' sub bottom nav Schedule', (await waitHead(page, /^Schedule$/)) === 'Schedule');
    await page.locator('[data-act=calmode][data-id=week]').click();
    await page.locator('[data-act=calmode][data-id=month]').click();
    await tab(page, 'billing');
    check(tag + ' sub bottom nav Invoices', (await waitHead(page, /^Invoices$/)) === 'Invoices');
    await tab(page, 'account');
    check(tag + ' sub bottom nav Account', (await waitHead(page, /^Account$/)) === 'Account');
    const stepped = await layer(page);
    check(tag + ' sub several tabs are one history step', stepped.layer === 'tab' && stepped.tab === 'account' && stepped.depth === 1, JSON.stringify(stepped));
    await page.goBack();
    check(tag + ' sub one Back after tabs is Contractors', (await waitHead(page, /^Contractors$/)) === 'Contractors', page.url());
    check(tag + ' sub that Back stays in the app', inApp(page.url()), page.url());
    const home = await layer(page);
    check(tag + ' sub Back landed on the first screen', home.layer === 'home' && home.depth === 0, JSON.stringify(home));
    await page.goBack();
    await page.waitForURL(/privacy\.html/, { timeout: 5000 });
    check(tag + ' sub Back from the first screen leaves', /privacy\.html/.test(page.url()), page.url());

    await page.goto(base + '/privacy.html');
    await page.goto(base + '/?demo=1');
    await waitHead(page, /^Sign in$/);
    await signIn(page, /^Contractors$/);
    await page.locator('[data-act=showwaiting]').click();
    check(tag + ' sub waiting banner opens Work orders', (await waitHead(page, /^Work orders$/)) === 'Work orders');
    await page.goBack();
    check(tag + ' sub Back from that section is Contractors', (await waitHead(page, /^Contractors$/)) === 'Contractors');
    check(tag + ' sub still in the app after that Back', inApp(page.url()), page.url());

    await tab(page, 'orders');
    await waitHead(page, /^Work orders$/);
    await page.getByRole('button', { name: /Tear-off and re-roof/ }).click();
    check(tag + ' sub work order from the Work orders tab', (await waitHead(page, /^Work order$/)) === 'Work order');
    await page.getByRole('button', { name: 'Back', exact: true }).click();
    check(tag + ' sub header Back stays on Work orders', (await waitHead(page, /^Work orders$/)) === 'Work orders');
    await page.goBack();
    check(tag + ' sub next Back is Contractors, not a skipped screen', (await waitHead(page, /^Contractors$/)) === 'Contractors');

    await page.getByRole('button', { name: /Example Builders/ }).click();
    await waitHead(page, /^Contractor$/);
    await page.locator('[data-act=cview][data-id=invoices]').click();
    await page.locator('[data-act=cview][data-id=prices]').click();
    await page.locator('[data-act=cview][data-id=details]').click();
    check(tag + ' sub card chips do not add Back steps', (await heading(page)) === 'Contractor');
    await page.goBack();
    check(tag + ' sub one Back from the card is the list', (await waitHead(page, /^Contractors$/)) === 'Contractors');

    await page.getByRole('button', { name: /Example Builders/ }).click();
    await waitHead(page, /^Contractor$/);
    await page.getByRole('button', { name: /Soffit and fascia wrap/ }).click();
    await waitHead(page, /^Work order$/);
    await page.getByRole('button', { name: 'View invoice' }).click();
    check(tag + ' sub deep invoice', (await waitHead(page, /^Invoice /)) === 'Invoice INV-1001');
    await page.goBack();
    check(tag + ' sub deep Back invoice to work order', (await waitHead(page, /^Work order$/)) === 'Work order');
    await page.goBack();
    check(tag + ' sub deep Back work order to card', (await waitHead(page, /^Contractor$/)) === 'Contractor');
    await tab(page, 'account');
    await waitLayer(page, { layer: 'tab', tab: 'account', depth: 1 });
    check(tag + ' sub tab from a work order opens Account', (await waitHead(page, /^Account$/)) === 'Account');
    await page.goBack();
    check(tag + ' sub Back from that tab is Contractors, not the work order', (await waitHead(page, /^Contractors$/)) === 'Contractors', page.url());
    check(tag + ' sub that return stays in the app', inApp(page.url()), page.url());
    await tab(page, 'account');
    await waitHead(page, /^Account$/);
    await tab(page, 'contractors');
    await waitLayer(page, { layer: 'home', tab: 'contractors', depth: 0 });
    check(tag + ' sub choosing the landing tab shows Contractors', (await heading(page)) === 'Contractors');
    await page.goBack();
    await page.waitForURL(/privacy\.html/, { timeout: 5000 });
    check(tag + ' sub Back from the landing tab leaves, it does not reopen Account', /privacy\.html/.test(page.url()), page.url());

    await page.goto(base + '/');
    await page.goto(base + '/contractor/?demo=1');
    await waitHead(page, /^Sign in$/);
    await signIn(page, /^Jobs$/);
    check(tag + ' gc lands on Jobs', (await heading(page)) === 'Jobs');
    await page.locator('[data-act=jfilter][data-id=done]').click();
    await page.locator('[data-act=jfilter][data-id=all]').click();
    check(tag + ' gc filters on the first screen stay on Jobs', (await heading(page)) === 'Jobs');
    const rooted = await layer(page);
    check(tag + ' gc filters did not push history', rooted.layer === 'home' && rooted.depth === 0, JSON.stringify(rooted));

    await tab(page, 'schedule');
    check(tag + ' gc bottom nav Schedule', (await waitHead(page, /^Schedule$/)) === 'Schedule');
    await page.locator('[data-act=calmode][data-id=week]').click();
    await tab(page, 'customers');
    check(tag + ' gc bottom nav Customers', (await waitHead(page, /^Customers$/)) === 'Customers');
    await tab(page, 'subs');
    check(tag + ' gc bottom nav Subcontractors', (await waitHead(page, /^Subcontractors$/)) === 'Subcontractors');
    await page.locator('[data-act=subtab][data-id=orders]').click();
    await page.locator('[data-act=subtab][data-id=invoices]').click();
    await page.locator('[data-act=subtab][data-id=subs]').click();
    check(tag + ' gc top tabs stay on Subcontractors', (await heading(page)) === 'Subcontractors');
    const chipOn = await page.locator('[data-act=subtab][data-id=subs]').getAttribute('aria-pressed');
    check(tag + ' gc last top tab is selected', chipOn === 'true', chipOn);
    await tab(page, 'account');
    check(tag + ' gc bottom nav Account', (await waitHead(page, /^Account$/)) === 'Account');
    const gcStep = await layer(page);
    check(tag + ' gc several tabs are one history step', gcStep.layer === 'tab' && gcStep.tab === 'account' && gcStep.depth === 1, JSON.stringify(gcStep));
    await page.goBack();
    check(tag + ' gc one Back after tabs is Jobs', (await waitHead(page, /^Jobs$/)) === 'Jobs', page.url());
    check(tag + ' gc that Back stays in the app', inApp(page.url()) && /\/contractor\//.test(page.url()), page.url());
    await page.goBack();
    await page.waitForURL(u => { const x = new URL(u); return x.pathname === '/' && !x.searchParams.has('app'); }, { timeout: 5000 });
    check(tag + ' gc Back from the first screen leaves to marketing', new URL(page.url()).pathname === '/', page.url());

    await page.goto(base + '/');
    await page.goto(base + '/contractor/?demo=1');
    await waitHead(page, /^Sign in$/);
    await signIn(page, /^Jobs$/);
    await page.locator('[data-act=gosub][data-id=invoices]').click();
    check(tag + ' gc invoice banner opens Subcontractors', (await waitHead(page, /^Subcontractors$/)) === 'Subcontractors');
    const invPressed = await page.locator('[data-act=subtab][data-id=invoices]').getAttribute('aria-pressed');
    check(tag + ' gc invoice banner selects the Invoices tab', invPressed === 'true', invPressed);
    await page.goBack();
    check(tag + ' gc Back from that section is Jobs', (await waitHead(page, /^Jobs$/)) === 'Jobs');
    await page.locator('[data-act=showdeclined]').click();
    check(tag + ' gc declined banner opens Subcontractors', (await waitHead(page, /^Subcontractors$/)) === 'Subcontractors');
    await page.goBack();
    check(tag + ' gc Back from the declined list is Jobs', (await waitHead(page, /^Jobs$/)) === 'Jobs');
    check(tag + ' gc still in the app', inApp(page.url()), page.url());

    await tab(page, 'subs');
    await waitHead(page, /^Subcontractors$/);
    await page.locator('[data-act=subtab][data-id=orders]').click();
    await page.locator('[data-act=filter][data-id=open]').click();
    await page.getByRole('button', { name: /Vinyl siding, 18 sq/ }).click();
    check(tag + ' gc work order from the top tab', (await waitHead(page, /^Work order$/)) === 'Work order');
    await page.getByRole('button', { name: 'Back', exact: true }).click();
    check(tag + ' gc header Back returns to Subcontractors', (await waitHead(page, /^Subcontractors$/)) === 'Subcontractors');
    const ordersPressed = await page.locator('[data-act=subtab][data-id=orders]').getAttribute('aria-pressed');
    check(tag + ' gc header Back keeps the Work orders tab', ordersPressed === 'true', ordersPressed);
    await page.goBack();
    check(tag + ' gc next Back is Jobs', (await waitHead(page, /^Jobs$/)) === 'Jobs');

    await page.getByRole('button', { name: /Soffit and fascia/ }).click();
    await waitHead(page, /^Job$/);
    await page.getByRole('button', { name: /Soffit and fascia wrap/ }).click();
    await waitHead(page, /^Work order$/);
    await page.getByRole('button', { name: 'Review invoice' }).click();
    check(tag + ' gc deep invoice', (await waitHead(page, /^Invoice /)) === 'Invoice INV-1042');
    await page.goBack();
    check(tag + ' gc deep Back invoice to work order', (await waitHead(page, /^Work order$/)) === 'Work order');
    await page.goBack();
    check(tag + ' gc deep Back work order to job', (await waitHead(page, /^Job$/)) === 'Job');
    await page.goBack();
    check(tag + ' gc deep Back job to the list', (await waitHead(page, /^Jobs$/)) === 'Jobs');
    await page.getByRole('button', { name: /Soffit and fascia/ }).click();
    await waitHead(page, /^Job$/);
    await tab(page, 'account');
    await waitLayer(page, { layer: 'tab', tab: 'account', depth: 1 });
    check(tag + ' gc tab from a job opens Account', (await heading(page)) === 'Account');
    await page.goBack();
    check(tag + ' gc Back from that tab is Jobs, not the job', (await waitHead(page, /^Jobs$/)) === 'Jobs', page.url());
    check(tag + ' gc that return stays in the app', inApp(page.url()), page.url());
    await tab(page, 'customers');
    await waitHead(page, /^Customers$/);
    await tab(page, 'jobs');
    await waitLayer(page, { layer: 'home', tab: 'jobs', depth: 0 });
    check(tag + ' gc choosing the landing tab shows Jobs', (await heading(page)) === 'Jobs');
    await page.goBack();
    await page.waitForURL(u => { const x = new URL(u); return x.pathname === '/' && !x.searchParams.has('app'); }, { timeout: 5000 });
    check(tag + ' gc Back from the landing tab leaves, it does not reopen Customers', new URL(page.url()).pathname === '/', page.url());

    await page.goto(base + '/?demo=1&app=signup');
    check(tag + ' sub auth signup unchanged', (await waitHead(page, /^Create your account$/)) === 'Create your account', page.url());
    await page.goBack();
    check(tag + ' sub auth Back from signup is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in', page.url());
    await page.goto(base + '/?demo=1');
    await waitHead(page, /^Sign in$/);
    await page.getByRole('button', { name: 'Forgot password?' }).click();
    check(tag + ' sub auth forgot unchanged', (await waitHead(page, /^Reset your password$/)) === 'Reset your password');
    await page.goBack();
    check(tag + ' sub auth Back from forgot is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in');
    await page.goto(base + '/contractor/?demo=1&app=signup');
    check(tag + ' gc auth signup unchanged', (await waitHead(page, /^Create your contractor account$/)) === 'Create your contractor account');
    await page.goBack();
    check(tag + ' gc auth Back from signup is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in');
    await page.goto(base + '/contractor/?demo=1');
    await waitHead(page, /^Sign in$/);
    await page.getByRole('button', { name: 'Forgot password?' }).click();
    await page.goBack();
    check(tag + ' gc auth Back from forgot is Sign in', (await waitHead(page, /^Sign in$/)) === 'Sign in');

    check(tag + ' tab switch no page errors', bag.page.length === 0, bag.page.join(' | '));
    check(tag + ' tab switch no console errors', bag.console.length === 0, bag.console.join(' | '));
    await ctx.close();
  }
} finally {
  if (browser) await browser.close();
  srv.kill('SIGTERM');
}

const failed = results.filter((r) => !r.ok);
console.log(`\n${results.length - failed.length}/${results.length} passed`);
if (failed.length) {
  console.log('FAILED:');
  for (const f of failed) console.log(' - ' + f.name + (f.detail ? ' — ' + f.detail : ''));
  process.exit(1);
}
