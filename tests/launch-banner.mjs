/**
 * Headless checks for the free-until-launch banner and the launch-aligned trial.
 * Date is overridden in the page (demo mode's short timers stall under a frozen Playwright clock).
 * Run: node tests/launch-banner.mjs
 */
import { chromium } from 'playwright';
import { mkdir } from 'node:fs/promises';
import path from 'node:path';

const ROOT = process.env.BASE_URL || 'http://127.0.0.1:8765';
const OUT = process.env.SHOT_DIR || '/opt/cursor/artifacts';
const LAUNCH_COPY = 'Free to use until launch on Friday, December 18, 2026.';
const PHONE = { width: 390, height: 844 };
const DESK = { width: 1280, height: 800 };

const noon = ymd => {
  // noon America/Chicago. December and January are CST (UTC-6). November 2026 is not used here.
  const [y, m, d] = ymd.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d, 18, 0, 0)).toISOString();
};

function lum(rgb) {
  const m = /rgba?\((\d+),\s*(\d+),\s*(\d+)/.exec(rgb);
  if (!m) throw new Error('color ' + rgb);
  const lin = n => { const s = n / 255; return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4; };
  const [r, g, b] = [+m[1], +m[2], +m[3]].map(lin);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}
function contrast(a, b) {
  const [L1, L2] = [lum(a), lum(b)].sort((x, y) => y - x);
  return (L1 + 0.05) / (L2 + 0.05);
}
function overlaps(a, b) {
  if (!a || !b) return false;
  return a.x < b.x + b.width - 1 && a.x + a.width > b.x + 1 && a.y < b.y + b.height - 1 && a.y + a.height > b.y + 1;
}

async function pin(page, iso) {
  const ms = new Date(iso).getTime();
  await page.addInitScript(fixed => {
    const Orig = Date;
    function Fake(...args) {
      if (new.target) return args.length ? Reflect.construct(Orig, args) : new Orig(fixed);
      return Orig(args.length ? args[0] : fixed);
    }
    Fake.prototype = Orig.prototype;
    Object.setPrototypeOf(Fake, Orig);
    Fake.now = () => fixed;
    Fake.parse = Orig.parse;
    Fake.UTC = Orig.UTC;
    window.Date = Fake;
  }, ms);
}

async function signIn(page) {
  await page.locator('form[data-form=signin] button.btn').click();
  await page.waitForFunction(() => {
    const h = document.querySelector('header h1, h1.sheeth');
    return h && h.textContent && h.textContent.trim().length > 0 && !/Sign in/.test(h.textContent);
  }, null, { timeout: 10000 });
}

const results = [];
function check(name, ok, detail) {
  results.push({ name, ok, detail: detail || '' });
  if (!ok) console.error('FAIL', name, detail || '');
  else console.log('ok  ', name);
}

async function shot(page, name) {
  const file = path.join(OUT, name + '.png');
  await page.screenshot({ path: file, fullPage: false });
  return file;
}

async function bannerFacts(page) {
  return page.locator('.launchbanner').evaluateAll(els => els.map(el => {
    const s = getComputedStyle(el);
    const r = el.getBoundingClientRect();
    return {
      text: el.textContent,
      bg: s.backgroundColor, color: s.color, position: s.position,
      box: { x: r.x, y: r.y, width: r.width, height: r.height }
    };
  }));
}

async function layoutOk(page, label) {
  const facts = await bannerFacts(page);
  check(label + ' banner present', facts.length > 0, 'count ' + facts.length);
  if (!facts.length) return facts;
  const nav = await page.locator('nav').boundingBox();
  const header = await page.locator('header').boundingBox();
  for (const f of facts) {
    const ratio = contrast(f.color, f.bg);
    check(label + ' contrast >= 4.5', ratio >= 4.5, ratio.toFixed(2) + ' ' + f.color + ' on ' + f.bg);
    check(label + ' amber fill', f.bg === 'rgb(242, 169, 59)', f.bg);
    check(label + ' dark text', f.color === 'rgb(29, 21, 3)', f.color);
    check(label + ' in flow', f.position !== 'fixed' && f.position !== 'sticky' && f.position !== 'absolute', f.position);
    check(label + ' not over nav', !overlaps(f.box, nav));
    check(label + ' not over header', !overlaps(f.box, header));
    check(label + ' readable width', f.box.width >= 280, String(Math.round(f.box.width)));
  }
  return facts;
}

async function openPlan(page) {
  const plan = page.locator('[data-act=openplan]').last();
  await plan.scrollIntoViewIfNeeded();
  await plan.click();
  await page.locator('header h1', { hasText: 'Subscription' }).waitFor();
}

async function runCase(browser, spec) {
  const errors = [];
  const context = await browser.newContext({ viewport: spec.viewport, timezoneId: 'America/Chicago', deviceScaleFactor: 1 });
  const page = await context.newPage();
  page.on('pageerror', err => errors.push('pageerror: ' + err.message));
  page.on('console', msg => { if (msg.type() === 'error') errors.push('console: ' + msg.text()); });
  await pin(page, spec.when);
  const url = ROOT + spec.path + (spec.path.includes('?') ? '&' : '?') + 'demo=1' + (spec.created ? '&created=' + spec.created : '');
  await page.goto(url, { waitUntil: 'domcontentloaded' });
  await signIn(page);
  const body = await page.locator('body').innerText();
  const bad = ['This account is paused', 'used up', 'Your free trial has ended', 'Trial ended'];
  if (spec.paywall) {
    check(spec.name + ' paywall', body.includes('Your free trial has ended'), body.slice(0, 180));
    check(spec.name + ' not paused', !body.includes('This account is paused') && !/used up/i.test(body));
    check(spec.name + ' no launch sentence', !body.includes(LAUNCH_COPY));
    if (spec.shot) await shot(page, spec.shot);
  } else {
    for (const phrase of bad) check(spec.name + ' hides "' + phrase + '"', !body.includes(phrase));
    if (spec.banner) {
      const facts = await layoutOk(page, spec.name);
      const texts = facts.map(f => f.text);
      check(spec.name + ' exact banner', texts.length > 0 && texts.every(t => t === spec.banner), JSON.stringify(texts));
      const chip = page.locator('[data-act=openplan]').first();
      if (await chip.count()) {
        const chipBox = await chip.boundingBox();
        const bannerBox = facts[0] && facts[0].box;
        check(spec.name + ' banner next to chip', !!(bannerBox && chipBox && !overlaps(bannerBox, chipBox) && Math.abs((bannerBox.y + bannerBox.height) - chipBox.y) < 40), JSON.stringify({ banner: bannerBox, chip: chipBox }));
      }
    }
    if (spec.homeShot) await shot(page, spec.homeShot);
    if (spec.planIncludes) {
      if (!body.includes('Subscription')) {
        await page.locator('[data-act=tab][data-id=account]').click();
      }
      await openPlan(page);
      const planText = await page.locator('main').innerText();
      for (const bit of spec.planIncludes) check(spec.name + ' plan has ' + bit, planText.includes(bit), planText.split('\n').slice(0, 8).join(' | '));
      const facts = await layoutOk(page, spec.name + ' plan');
      if (spec.banner) {
        const texts = facts.map(f => f.text);
        check(spec.name + ' plan banner exact', texts.length === 1 && texts[0] === spec.banner, JSON.stringify(texts));
      }
      if (spec.shot) await shot(page, spec.shot);
    } else if (spec.shot) {
      await shot(page, spec.shot);
    }
  }
  const realErrors = errors.filter(e => !/fonts\.googleapis|fonts\.gstatic|favicon|manifest/.test(e));
  check(spec.name + ' no console errors', realErrors.length === 0, realErrors.join(' || ') || (errors.length ? 'ignored font/icon: ' + errors.length : ''));
  await context.close();
}

const cases = [];
for (const [vpName, viewport] of [['phone', PHONE], ['desk', DESK]]) {
  for (const [app, path] of [['sub', '/index.html'], ['gc', '/contractor/index.html']]) {
    const base = app + '-' + vpName;
    cases.push({
      name: base + ' before', path, created: '2026-11-01', when: noon('2026-12-04'), viewport,
      banner: LAUNCH_COPY, planIncludes: [LAUNCH_COPY, 'January 1, 2027'],
      shot: base + '-before-plan', homeShot: base + '-before-home'
    });
    cases.push({
      name: base + ' dec18', path, created: '2026-11-01', when: noon('2026-12-18'), viewport,
      banner: 'Free trial: 14 days left', planIncludes: ['Free trial: 14 days left', 'January 1, 2027'],
      shot: base + '-dec18-plan', homeShot: vpName === 'phone' ? base + '-dec18-home' : null
    });
    cases.push({
      name: base + ' dec31', path, created: '2026-11-01', when: noon('2026-12-31'), viewport,
      banner: 'Free trial: ends tomorrow', planIncludes: ['Free trial: ends tomorrow', 'January 1, 2027'],
      shot: vpName === 'phone' ? base + '-dec31-plan' : null
    });
    cases.push({
      name: base + ' jan2', path, created: '2026-11-01', when: noon('2027-01-02'), viewport,
      paywall: true, shot: vpName === 'phone' ? base + '-jan2-paywall' : null
    });
    cases.push({
      name: base + ' post dec20 on jan2', path, created: '2026-12-20', when: noon('2027-01-02'), viewport,
      banner: 'Free trial: ends tomorrow', planIncludes: ['Free trial: ends tomorrow', 'January 3, 2027'],
      shot: vpName === 'phone' ? base + '-postlaunch-jan2-plan' : null
    });
  }
}

const browser = await chromium.launch({ headless: true });
try {
  await mkdir(OUT, { recursive: true });
  for (const spec of cases) await runCase(browser, spec);
} finally {
  await browser.close();
}
const failed = results.filter(r => !r.ok);
console.log('\n' + results.length + ' checks, ' + failed.length + ' failed');
if (failed.length) {
  for (const f of failed) console.log(' - ' + f.name + (f.detail ? ': ' + f.detail : ''));
  process.exit(1);
}
