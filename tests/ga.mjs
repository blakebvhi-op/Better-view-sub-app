/**
 * GA4 loader checks.
 * Run: node --test tests/ga.mjs
 */
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const LOADER = '<script src="/ga.js" defer></script>';
const GA_HOSTS = [
  'https://www.googletagmanager.com',
  'https://*.google-analytics.com',
  'https://*.analytics.google.com',
];

function isCustomerEstimate(file) {
  return file.endsWith('/estimate/index.html');
}

function htmlFiles(dir, out = []) {
  for (const name of readdirSync(dir)) {
    if (name === '.git' || name === 'node_modules') continue;
    const p = join(dir, name);
    if (statSync(p).isDirectory()) htmlFiles(p, out);
    else if (name.endsWith('.html')) out.push(p);
  }
  return out;
}

function cspDirective(policy, name) {
  const part = policy.split(';').map(s => s.trim()).find(s => s === name || s.startsWith(name + ' '));
  return part || '';
}

function runGa(source, href, extras = {}) {
  const url = new URL(href);
  const location = {
    href: url.href,
    protocol: url.protocol,
    host: url.host,
    hostname: url.hostname,
    pathname: url.pathname,
    search: url.search,
    hash: url.hash,
    origin: url.origin,
  };
  const network = [];
  const document = {
    referrer: extras.referrer || '',
    head: { appendChild(el) { network.push(el.src); return el; } },
    createElement() { return { async: false, src: '' }; },
    getElementsByTagName() { return []; },
    querySelector() { return extras.titleEl || null; },
  };
  function applyUrl(next) {
    if (!next) return;
    const u = new URL(next, location.origin);
    location.href = u.href;
    location.protocol = u.protocol;
    location.host = u.host;
    location.hostname = u.hostname;
    location.pathname = u.pathname;
    location.search = u.search;
    location.hash = u.hash;
    location.origin = u.origin;
  }
  const history = {
    pushState(_s, _t, next) { applyUrl(next); },
    replaceState(_s, _t, next) { applyUrl(next); },
  };
  const listeners = {};
  const sandbox = {
    Date, URL, encodeURIComponent, setTimeout, clearTimeout, queueMicrotask, Promise,
    document, location, history,
    navigator: { sendBeacon(u) { network.push(String(u)); return true; } },
    fetch(u) { network.push(String(u)); return Promise.resolve(); },
    XMLHttpRequest: function () { return { open(_m, u) { network.push(String(u)); }, send() {} }; },
    addEventListener(type, fn) { (listeners[type] ||= []).push(fn); },
    MutationObserver: extras.MutationObserver,
  };
  sandbox.window = sandbox;
  vm.runInNewContext(source, sandbox, { filename: 'ga.js' });
  return { sandbox, network, listeners, location, history };
}

function dump(dataLayer) {
  if (!dataLayer) return '';
  return JSON.stringify(dataLayer.map(args => Array.from(args)));
}

function pageViews(dataLayer) {
  return (dataLayer || []).map(args => Array.from(args)).filter(a => a[0] === 'event' && a[1] === 'page_view');
}

const gaSource = readFileSync(join(root, 'ga.js'), 'utf8');
const REAL_ID = 'G-CHBKZ7E2HM';
const placeholder = gaSource.replace("var MEASUREMENT_ID = '" + REAL_ID + "';", "var MEASUREMENT_ID = 'G-XXXXXXXXXX';");
const emptyId = gaSource.replace("var MEASUREMENT_ID = '" + REAL_ID + "';", "var MEASUREMENT_ID = '';");

test('measurement ID lives on one assignment line', () => {
  assert.notEqual(placeholder, gaSource);
  assert.notEqual(emptyId, gaSource);
  const hits = gaSource.split('\n').map((line, i) => ({ line: i + 1, text: line })).filter(x => x.text.includes(REAL_ID));
  assert.equal(hits.length, 1);
  assert.match(hits[0].text, /^var MEASUREMENT_ID = 'G-CHBKZ7E2HM';$/);
  assert.match(gaSource, /MEASUREMENT_ID === 'G-' \+ 'XXXXXXXXXX'/);
  assert.match(gaSource, /!MEASUREMENT_ID/);
});

test('every HTML page loads /ga.js from the head', () => {
  const files = htmlFiles(root);
  assert.ok(files.length >= 8, 'expected the marketing pages and app shells');
  for (const file of files) {
    const html = readFileSync(file, 'utf8');
    const headEnd = html.toLowerCase().indexOf('</head>');
    assert.ok(headEnd > 0, file);
    const head = html.slice(0, headEnd);
    if (isCustomerEstimate(file)) {
      assert.equal(head.includes(LOADER), false, file);
      assert.equal(html.includes('googletagmanager'), false, file);
      assert.equal(html.includes('google-analytics'), false, file);
      continue;
    }
    assert.equal(head.split(LOADER).length - 1, 1, file);
  }
});

test('CSP allows the Google Analytics script and connect hosts', () => {
  for (const file of htmlFiles(root)) {
    if (isCustomerEstimate(file)) continue;
    const html = readFileSync(file, 'utf8');
    const m = html.match(/Content-Security-Policy" content="([^"]+)"/);
    if (!m) continue;
    for (const name of ['script-src', 'connect-src']) {
      const directive = cspDirective(m[1], name);
      assert.ok(directive, file + ' missing ' + name);
      for (const host of GA_HOSTS) assert.ok(directive.includes(host), file + ' ' + name + ' missing ' + host);
    }
  }
});

test('privacy page says the site uses Google Analytics', () => {
  const html = readFileSync(join(root, 'privacy.html'), 'utf8');
  assert.match(html, /The site uses Google Analytics to understand visits \(<a href="https:\/\/policies\.google\.com\/privacy">Google's privacy policy<\/a>\)\./);
  assert.doesNotMatch(html, /do not use tracking or analytics cookies/i);
  assert.doesNotMatch(html, /does not use advertising or analytics cookies/i);
});

test('loader reads the query only for ga_debug and never the hash or document title', () => {
  assert.match(gaSource, /location\.search/);
  assert.doesNotMatch(gaSource, /location\.(href|hash)/);
  assert.doesNotMatch(gaSource, /document\.title/);
  assert.doesNotMatch(gaSource, /localStorage|sessionStorage/);
});

test('empty or placeholder ID makes no network request', () => {
  const dirty = 'https://subbitcrm.com/jobs/?t=sekret-token&email=pat@example.com#access_token=jwt-secret';
  for (const source of [placeholder, emptyId]) {
    const ran = runGa(source, dirty, { referrer: 'https://subbitcrm.com/?email=pat@example.com' });
    assert.deepEqual(ran.network, []);
    assert.equal(ran.sandbox.dataLayer, undefined);
    assert.equal(ran.sandbox.gtag, undefined);
  }
});

test('localhost and workers.dev hosts other than staging debug make no network request', () => {
  const pages = [
    'https://preview.subbit.workers.dev/contractor/?app=open&token=sekret',
    'https://preview.subbit.workers.dev/?ga_debug=1',
    'https://Preview.Workers.Dev/',
    'https://workers.dev/?ga_debug=1',
    'https://not-subbit-staging.subbitsupport.workers.dev/?ga_debug=1',
    'https://subbit-staging.subbitsupport.workers.dev/',
    'https://subbit-staging.subbitsupport.workers.dev/?ga_debug=2',
    'https://subbit-staging.subbitsupport.workers.dev/jobs/?t=sekret&ga_debug=10',
    'http://localhost:8765/?ga_debug=1&email=pat@example.com',
    'http://127.0.0.1:4173/jobs/?t=sekret-token&ga_debug=1',
    'http://[::1]/?ga_debug=1',
    'http://app.localhost/?ga_debug=1',
  ];
  for (const href of pages) {
    const ran = runGa(gaSource, href);
    assert.deepEqual(ran.network, [], href);
    assert.equal(ran.sandbox.dataLayer, undefined, href);
  }
});

test('staging with ?ga_debug=1 loads gtag in debug_mode and still strips the query', () => {
  const href = 'https://subbit-staging.subbitsupport.workers.dev/jobs/?t=sekret-token&ga_debug=1&email=pat@example.com#access_token=jwt-secret';
  const ran = runGa(gaSource, href, {
    referrer: 'https://subbit-staging.subbitsupport.workers.dev/jobs/?ga_debug=1&t=sekret-token',
  });
  assert.deepEqual(ran.network, ['https://www.googletagmanager.com/gtag/js?id=' + REAL_ID]);
  const text = dump(ran.sandbox.dataLayer);
  for (const secret of ['sekret', 'pat@example', 'jwt-secret', 'access_token', 'ga_debug']) {
    assert.equal(text.includes(secret), false, secret + ' leaked: ' + text);
  }
  const views = pageViews(ran.sandbox.dataLayer);
  assert.equal(views.length, 1);
  assert.equal(views[0][2].page_path, '/jobs/');
  assert.equal(views[0][2].page_location, 'https://subbit-staging.subbitsupport.workers.dev/jobs/');
  assert.equal(views[0][2].page_referrer, 'https://subbit-staging.subbitsupport.workers.dev/jobs/');
  const config = Array.from(ran.sandbox.dataLayer.find(a => a[0] === 'config'));
  assert.equal(config[1], REAL_ID);
  assert.equal(config[2].send_page_view, false);
  assert.equal(config[2].debug_mode, true);
});

test('a real ID on the production host loads gtag and strips query, hash, and title', async () => {
  const href = 'https://subbitcrm.com/jobs/index.html?t=sekret-token&ga_debug=1&email=pat@example.com#access_token=jwt-secret';
  const ran = runGa(gaSource, href, {
    referrer: 'https://subbitcrm.com/jobs/?t=sekret-token&email=pat@example.com#x',
  });
  assert.deepEqual(ran.network, ['https://www.googletagmanager.com/gtag/js?id=' + REAL_ID]);
  const text = dump(ran.sandbox.dataLayer);
  for (const secret of ['sekret', 'pat@example', 'jwt-secret', 'access_token', 'Acme', 'ga_debug']) {
    assert.equal(text.includes(secret), false, secret + ' leaked: ' + text);
  }
  const views = pageViews(ran.sandbox.dataLayer);
  assert.equal(views.length, 1);
  assert.equal(views[0][2].page_path, '/jobs/index.html');
  assert.equal(views[0][2].page_location, 'https://subbitcrm.com/jobs/index.html');
  assert.equal(views[0][2].page_title, '/jobs/index.html');
  assert.equal(views[0][2].page_referrer, 'https://subbitcrm.com/jobs/');
  const config = Array.from(ran.sandbox.dataLayer.find(a => a[0] === 'config'));
  assert.equal(config[1], REAL_ID);
  assert.equal(config[2].send_page_view, false);
  assert.equal(config[2].debug_mode, undefined);

  ran.history.pushState({}, '', '/contractor/?app=open&name=Acme%20Plumbing&job=123#access_token=jwt-secret');
  ran.history.replaceState({}, '', '/contractor/?token=sekret');
  await new Promise(resolve => queueMicrotask(resolve));
  const after = pageViews(ran.sandbox.dataLayer);
  assert.equal(after.length, 2);
  assert.equal(after[1][2].page_path, '/contractor/');
  assert.equal(after[1][2].page_location, 'https://subbitcrm.com/contractor/');
  const again = dump(ran.sandbox.dataLayer);
  for (const secret of ['sekret', 'pat@example', 'jwt-secret', 'access_token', 'Acme', 'ga_debug']) {
    assert.equal(again.includes(secret), false, secret);
  }

  ran.location.pathname = '/';
  ran.listeners.hashchange[0]();
  await new Promise(resolve => queueMicrotask(resolve));
  const hashed = pageViews(ran.sandbox.dataLayer);
  assert.equal(hashed.length, 3);
  assert.equal(hashed[2][2].page_location, 'https://subbitcrm.com/');
  assert.equal(hashed[2][2].page_path, '/');
});
