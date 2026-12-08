/* Google Analytics 4 for subbitcrm.com.
   The measurement ID on the next line is the only place it is set. */
var MEASUREMENT_ID = 'G-CHBKZ7E2HM';

/* Loads the standard gtag.js snippet. It does nothing when the ID is empty or still the placeholder.
   It also does nothing on localhost (and 127.0.0.1 / ::1) and on *.workers.dev, except
   https://subbit-staging.subbitsupport.workers.dev/?ga_debug=1 which loads with debug_mode
   so the hit shows in GA DebugView.
   The query string is read only to notice that flag. Page views carry the path only:
   query strings, hashes, and document titles are never sent. */
(function () {
  if (!MEASUREMENT_ID || MEASUREMENT_ID === 'G-' + 'XXXXXXXXXX') return;
  if (!/^G-[A-Za-z0-9]+$/.test(MEASUREMENT_ID)) return;

  var host = String(location.hostname || '').toLowerCase().replace(/\.+$/, '');
  if (host.charAt(0) === '[') host = host.slice(1, -1);
  var stagingDebug = host === 'subbit-staging.subbitsupport.workers.dev' && /(?:^|[?&])ga_debug=1(?:&|$)/.test(String(location.search || ''));
  if (host === 'localhost' || host === '127.0.0.1' || host === '::1' || host.slice(-10) === '.localhost') return;
  if ((host === 'workers.dev' || host.slice(-12) === '.workers.dev') && !stagingDebug) return;

  if (window.__subbitGa) return;
  window.__subbitGa = 1;

  window.dataLayer = window.dataLayer || [];
  function gtag() { window.dataLayer.push(arguments); }
  window.gtag = gtag;

  function cleanPath() {
    var path = location.pathname || '/';
    if (path.charAt(0) !== '/') path = '/' + path;
    return path;
  }
  function cleanReferrer() {
    var ref = document.referrer;
    if (!ref) return '';
    try {
      var u = new URL(ref);
      return u.protocol + '//' + u.host + (u.pathname || '/');
    } catch (e) {
      return '';
    }
  }
  function safeFields() {
    var path = cleanPath();
    var fields = {
      page_path: path,
      page_location: location.protocol + '//' + location.host + path,
      page_title: path
    };
    var ref = cleanReferrer();
    if (ref) fields.page_referrer = ref;
    return fields;
  }

  gtag('js', new Date());
  var initial = safeFields();
  initial.send_page_view = false;
  if (stagingDebug) initial.debug_mode = true;
  gtag('config', MEASUREMENT_ID, initial);

  var queued = false;
  function sendPageView() {
    var fields = safeFields();
    gtag('set', fields);
    gtag('event', 'page_view', fields);
  }
  function schedule() {
    if (queued) return;
    queued = true;
    var run = window.queueMicrotask || function (fn) { setTimeout(fn, 0); };
    run(function () {
      queued = false;
      try { sendPageView(); } catch (e) {}
    });
  }

  function wrap(name) {
    var orig = history[name];
    if (typeof orig !== 'function') return;
    history[name] = function () {
      var result = orig.apply(this, arguments);
      try { schedule(); } catch (e) {}
      return result;
    };
  }
  wrap('pushState');
  wrap('replaceState');
  window.addEventListener('popstate', schedule);
  window.addEventListener('hashchange', schedule);

  if (typeof MutationObserver === 'function' && document.querySelector) {
    var titleEl = document.querySelector('title');
    if (titleEl) {
      new MutationObserver(function () {
        try { gtag('set', safeFields()); } catch (e) {}
      }).observe(titleEl, { subtree: true, childList: true, characterData: true });
    }
  }

  var script = document.createElement('script');
  script.async = true;
  script.src = 'https://www.googletagmanager.com/gtag/js?id=' + encodeURIComponent(MEASUREMENT_ID);
  var existing = document.getElementsByTagName && document.getElementsByTagName('script');
  var first = existing && existing[0];
  sendPageView();
  if (first && first.parentNode && first.parentNode.insertBefore) first.parentNode.insertBefore(script, first);
  else document.head.appendChild(script);
})();
