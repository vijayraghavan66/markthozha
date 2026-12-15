(() => {
  if (globalThis.__thozhaContentV1) return;
  globalThis.__thozhaContentV1 = true;

  const MAX = 80;
  const SENSITIVE_URL_PARTS = ['bank', 'paypal', 'stripe.com/dashboard', '1password', 'bitwarden', 'lastpass',
    'okta', 'onelogin', 'accounts.google', 'login.', 'signin', 'auth.', 'sso.', 'vault', 'mail.google',
    'outlook.office', 'zoho', 'slack.com', 'atlassian', 'jira', 'confluence', 'github.com/orgs', 'gitlab',
    'sharepoint', 'workday', 'health', 'patient', 'localhost', '127.0.0.1', '.internal', '.corp', '.local', 'intranet'];
  const SENSITIVE_TITLE_PARTS = ['password', 'sign in', 'log in', 'bank'];
  const FIXTURE_ORIGIN = 'http://127.0.0.1:18766';
  let ids = new WeakMap();
  let nodes = new Map();
  let nextId = 0;
  let documentPath = '';
  let token = '';
  let observationToken = '';
  let observationIssuedAt = 0;
  const OBSERVATION_TTL_MS = 60000;
  const ensureDocumentIdentity = () => {
    // Keep the raw route only inside this isolated script; the opaque token is
    // the only document identity ever sent to the native app.
    const key = `${location.href}${performance.timeOrigin}`;
    if (key !== documentPath) {
      documentPath = key; token = crypto.randomUUID(); ids = new WeakMap(); nodes = new Map(); nextId = 0;
    }
    return token;
  };

  const clean = (value, cap = 180) => String(value ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, cap);
  const visible = el => {
    if (!(el instanceof Element) || !el.isConnected) return false;
    const style = getComputedStyle(el);
    if (style.display === 'none' || style.visibility === 'hidden' || Number(style.opacity) === 0) return false;
    const rect = el.getBoundingClientRect();
    return rect.width > 0 && rect.height > 0 && rect.bottom > 0 && rect.right > 0 && rect.top < innerHeight && rect.left < innerWidth;
  };
  const labelOf = el => {
    const labels = [];
    if (el.labels) for (const label of el.labels) labels.push(label.innerText);
    const labelledBy = el.getAttribute('aria-labelledby');
    if (labelledBy) for (const id of labelledBy.split(/\s+/)) {
      const label = document.getElementById(id); if (label) labels.push(label.innerText);
    }
    return clean(el.getAttribute('aria-label') || labels.join(' ') || el.innerText || el.getAttribute('title') || el.getAttribute('placeholder') || '');
  };
  const roleOf = el => clean(el.getAttribute('role') || ({ BUTTON: 'button', A: 'link', INPUT: 'textbox', TEXTAREA: 'textbox', SELECT: 'combobox' }[el.tagName]) || el.tagName.toLowerCase(), 40);
  const sensitive = el => {
    const labels = el.labels ? [...el.labels].map(label => label.innerText || '').join(' ') : '';
    const labelledBy = (el.getAttribute('aria-labelledby') || '').split(/\s+/)
      .map(id => document.getElementById(id)?.innerText || '').join(' ');
    const hints = `${el.name} ${el.id} ${el.autocomplete} ${el.getAttribute('aria-label') || ''} ${el.getAttribute('placeholder') || ''} ${labels} ${labelledBy}`;
    return el.matches('input[type=hidden], input[type=password], input[type=file], input[autocomplete*=password i], input[autocomplete*=cc- i], input[autocomplete*=one-time-code i]') ||
      /password|passcode|secret|token|csrf|xsrf|auth(?:entication|orization)?[\s_-]*code|one.?time|\botp\b|credit.?card|debit.?card|\bcard(?:\s*(?:number|no|cvv|cvc))?\b|\bcvv\b|\bcvc\b|social.?security|\bssn\b|national.?id|tax.?id|routing.?number|bank.?account|\biban\b/i.test(hints);
  };
  const elementId = el => {
    let id = ids.get(el);
    if (!id) { id = `d${nextId++}`; ids.set(el, id); nodes.set(id, el); }
    return id;
  };
  const CANDIDATE_SELECTOR = 'a[href],button,input,textarea,select,summary,[contenteditable=""],[contenteditable=true],' +
    '[role=button],[role=link],[role=checkbox],[role=radio],[role=option],[role=menuitem],[role=status],' +
    '[role=searchbox],[role=textbox],[role=combobox],[role=tab],[role=switch],[role=menuitemcheckbox],[role=treeitem]';
  const CLICKABLE_SELECTOR = 'a[href],button,summary,input[type=button],input[type=submit],input[type=checkbox],input[type=radio],' +
    '[role=button],[role=link],[role=checkbox],[role=radio],[role=option],[role=menuitem],[role=tab],[role=switch],' +
    '[role=menuitemcheckbox],[role=treeitem],[role=combobox]';
  // Interactive controls in the viewport come first, so the cap keeps what the user can see.
  const candidates = () => [...document.querySelectorAll(CANDIDATE_SELECTOR)];
  const isEditableRich = el => el?.isContentEditable === true &&
    !(el instanceof HTMLInputElement) && !(el instanceof HTMLTextAreaElement);
  function relevantText(query) {
    const lines = String(document.body?.innerText || '').split(/\n+/).map(x => clean(x, 300)).filter(Boolean);
    const bounded = lines.length > 1000 ? lines.slice(0, 1000) : lines;
    const terms = clean(query, 80).toLocaleLowerCase().split(/\s+/).filter(x => x.length > 2);
    if (!terms.length) return clean(bounded.slice(0, 20).join('\n'), 4000);
    const scored = bounded.map((line, index) => ({ line, index, score: terms.reduce((n, term) => n + (line.toLocaleLowerCase().includes(term) ? 1 : 0), 0) }));
    const relevant = scored.filter(x => x.score > 0).sort((a, b) => b.score - a.score || a.index - b.index).slice(0, 24);
    return clean((relevant.length ? relevant : scored.slice(0, 12)).map(x => x.line).join('\n'), 4000);
  }

  function isSensitivePage(allowSensitiveFixture = false, excludedDomains = []) {
    if (fixtureOriginAllowed(allowSensitiveFixture)) return false;
    // Match host + path only. Query strings and fragments carry tracking tokens
    // (e.g. Amazon's `ref_=nav_signin`) that falsely flagged ordinary sites.
    let url;
    try { const u = new URL(String(location.href || '')); url = (u.hostname + u.pathname).toLowerCase(); }
    catch { return true; }
    const title = String(document.title || '').toLowerCase();
    return SENSITIVE_URL_PARTS.some(part => url.includes(part)) || SENSITIVE_TITLE_PARTS.some(part => title.includes(part)) ||
      (Array.isArray(excludedDomains) && excludedDomains.slice(0, 64).some(domain =>
        typeof domain === 'string' && domain.trim().length > 1 && domain.length <= 120 && url.includes(domain.toLowerCase().trim())));
  }

  function fixtureOriginAllowed(allowSensitiveFixture) {
    if (allowSensitiveFixture !== true) return false;
    try { return new URL(location.href).origin === FIXTURE_ORIGIN; } catch { return false; }
  }

  function observe(query = '', allowSensitiveFixture = false, excludedDomains = []) {
    const documentToken = ensureDocumentIdentity();
    // One observation owns one short-lived target map. This releases detached
    // SPA nodes and makes every previous target ID stale after re-observation.
    ids = new WeakMap(); nodes = new Map(); nextId = 0;
    observationToken = crypto.randomUUID();
    observationIssuedAt = Date.now();
    if (isSensitivePage(allowSensitiveFixture, excludedDomains)) {
      return { sensitive: true };
    }
    const elements = [];
    for (const el of candidates()) {
      if (!visible(el) || sensitive(el)) continue;
      const label = labelOf(el);
      if (!label) continue;
      const rect = el.getBoundingClientRect();
      elements.push({
        id: elementId(el), role: roleOf(el), label,
        disabled: Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true'),
        checked: 'checked' in el ? Boolean(el.checked) : el.getAttribute('aria-checked'),
        selected: 'selected' in el ? Boolean(el.selected) : el.getAttribute('aria-selected'),
        bounds: { x: Math.round(rect.x), y: Math.round(rect.y), width: Math.round(rect.width), height: Math.round(rect.height) }
      });
      if (elements.length >= MAX) break;
    }
    const text = relevantText(query);
    const safeURL = new URL(location.href);
    safeURL.search = ''; safeURL.hash = '';
    return {
      documentToken,
      observationToken,
      title: clean(document.title, 240),
      url: clean(safeURL.href, 1000),
      readyState: document.readyState,
      text,
      elements
    };
  }

  function stateFingerprint(el) {
    return JSON.stringify({ hasValue: 'value' in el ? Boolean(el.value) : (el.isContentEditable ? Boolean(el.textContent) : null),
      expanded: el.getAttribute?.('aria-expanded'),
      checked: 'checked' in el ? Boolean(el.checked) : el.getAttribute('aria-checked'),
      selected: 'selected' in el ? Boolean(el.selected) : el.getAttribute('aria-selected'),
      disabled: Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true') });
  }

  function act({ action, targetId, value, documentToken: requestedToken,
                 observationToken: requestedObservationToken, targetRole, targetLabel,
                 allowSensitiveFixture = false, excludedDomains = [] }) {
    if (requestedToken !== ensureDocumentIdentity()) throw new Error('Page changed; observe it again before acting');
    if (!requestedObservationToken || requestedObservationToken !== observationToken || (Date.now() - observationIssuedAt) > OBSERVATION_TTL_MS) {
      throw new Error('Observation expired; observe the page again before acting');
    }
    if (isSensitivePage(allowSensitiveFixture, excludedDomains)) throw new Error('Sensitive website content is not available to Thozha');
    const isPageScroll = action === 'scroll' && targetId === '__page__';
    const isActiveKey = action === 'key' && targetId === '__active__';
    const el = isPageScroll ? (document.scrollingElement || document.documentElement)
      : (isActiveKey ? (document.activeElement || document.body) : nodes.get(targetId));
    if (!el || !el.isConnected || (!isActiveKey && !visible(el))) throw new Error('Element is stale; observe again before acting');
    if (!isPageScroll && !isActiveKey && (roleOf(el) !== clean(targetRole, 40) || labelOf(el) !== clean(targetLabel, 180))) {
      throw new Error('Element identity changed; observe the page again before acting');
    }
    if (sensitive(el)) throw new Error('Sensitive fields are never available to Thozha');
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') throw new Error('Element is disabled');
    const before = stateFingerprint(el);
    const beforeValue = 'value' in el ? el.value : undefined;
    const beforeScroll = 'scrollTop' in el ? el.scrollTop : undefined;
    switch (action) {
      case 'click':
        if (!el.matches(CLICKABLE_SELECTOR)) throw new Error('Target is not an interactive control');
        el.scrollIntoView?.({ block: 'center', inline: 'nearest' });
        el.focus?.({ preventScroll: true });
        el.click(); break;
      case 'fill': {
        if (typeof value !== 'string' || value.length > 2000) throw new Error('Invalid field value');
        if (isEditableRich(el)) {
          // Rich editors (chat boxes, comment fields) are contenteditable, not <input>.
          el.focus?.({ preventScroll: true });
          el.textContent = value;
          el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: value }));
          break;
        }
        const fillable = el instanceof HTMLTextAreaElement ||
          el instanceof HTMLInputElement && ['text', 'email', 'search', 'tel', 'url'].includes(String(el.type || '').toLowerCase());
        if (!fillable) throw new Error('Only non-sensitive text fields can be filled');
        // Focus first so a following `key` (e.g. Enter) lands in this field.
        el.focus?.({ preventScroll: true });
        const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value')?.set;
        if (!setter) throw new Error('Field cannot be set safely');
        setter.call(el, value); el.dispatchEvent(new Event('input', { bubbles: true, composed: true })); el.dispatchEvent(new Event('change', { bubbles: true }));
        break;
      }
      case 'select':
        if (!(el instanceof HTMLSelectElement) || typeof value !== 'string' || value.length > 200) throw new Error('Target is not a selectable list');
        if (![...el.options].some(option => option.value === value && !option.disabled)) throw new Error('Option is unavailable');
        el.value = value; el.dispatchEvent(new Event('input', { bubbles: true })); el.dispatchEvent(new Event('change', { bubbles: true })); break;
      case 'scroll': {
        const delta = Number(value);
        if (!Number.isFinite(delta) || Math.abs(delta) > 1200) throw new Error('Scroll amount is out of range');
        el.scrollBy({ top: delta, behavior: 'instant' }); break;
      }
      case 'key': {
        const allowedKeys = new Set(['Enter', 'Escape', 'Tab', 'ArrowDown', 'ArrowUp']);
        if (typeof value !== 'string' || !allowedKeys.has(value)) throw new Error('Unsupported browser key');
        const codes = { Enter: 13, Escape: 27, Tab: 9, ArrowDown: 40, ArrowUp: 38 };
        const opts = { key: value, code: value, keyCode: codes[value], which: codes[value], bubbles: true, cancelable: true, composed: true };
        let notCancelled = el.dispatchEvent(new KeyboardEvent('keydown', opts));
        if (value === 'Enter') notCancelled = el.dispatchEvent(new KeyboardEvent('keypress', opts)) && notCancelled;
        el.dispatchEvent(new KeyboardEvent('keyup', opts));
        // Only submit natively when the page did not handle Enter itself (avoids double submits).
        // Enter in multi-line fields inserts a newline; it never submits the form.
        const singleLine = el.tagName === 'INPUT';
        if (value === 'Enter' && notCancelled && singleLine && el.form && typeof el.form.requestSubmit === 'function') el.form.requestSubmit();
        break;
      }
      default: throw new Error('Unsupported browser action');
    }
    const afterScroll = 'scrollTop' in el ? el.scrollTop : undefined;
    return {
      dispatched: true,
      stateChanged: before !== stateFingerprint(el) || beforeValue !== ('value' in el ? el.value : undefined) || beforeScroll !== afterScroll,
      documentToken: ensureDocumentIdentity(),
    };
  }

  chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    try {
      if (message?.type === 'thozha.observe.v2') sendResponse({ ok: true, result: observe(message.query, message.allowSensitiveFixture, message.excludedDomains) });
      else if (message?.type === 'thozha.act.v2') sendResponse({ ok: true, result: act(message.payload || {}) });
    } catch (error) { sendResponse({ ok: false, error: clean(error.message, 240) }); }
  });
})();
