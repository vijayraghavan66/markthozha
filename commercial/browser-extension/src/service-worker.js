import { makeRequest, parseResponse, cleanText, validateBrowserCommand, enrichNativeRequest, contentActionPayload, extensionClientId, confirmCreatedTab, classifyInjectionError, sanitizeTaskProgress, tabQueryScope, isSensitivePageWithUserExclusions, AUTHORIZED_FIXTURE_ORIGIN } from './protocol.js';

const HOST = 'com.vijayraghavan.thozha';
const ACTIONS = new Set(['click', 'fill', 'select', 'scroll', 'key']);
const pending = new Map();
let port = null;
let reconnectDelay = 250;
let reconnectTimer = null;
let pollTimer = null;
let pollActive = false;
let pollBlocked = false;
let clientIdPromise = null;
const cancelledTasks = new Map();
const CANCELLED_TTL_MS = 60_000;
const MAX_CANCELLED_TASKS = 512;

async function getClientId() {
  if (!clientIdPromise) {
    clientIdPromise = (async () => {
      const existing = await chrome.storage.local.get('clientID');
      if (typeof existing.clientID === 'string' && /^[0-9a-f]{32}$/.test(existing.clientID)) return existing.clientID;
      const generated = extensionClientId();
      await chrome.storage.local.set({ clientID: generated });
      const stored = await chrome.storage.local.get('clientID');
      return typeof stored.clientID === 'string' && /^[0-9a-f]{32}$/.test(stored.clientID) ? stored.clientID : generated;
    })().catch(error => { clientIdPromise = null; throw error; });
  }
  return clientIdPromise;
}
function isCancelled(taskId) {
  const expires = cancelledTasks.get(taskId);
  if (!expires) return false;
  if (Date.now() >= expires) { cancelledTasks.delete(taskId); return false; }
  return true;
}
function rememberCancelled(taskId) {
  const now = Date.now();
  for (const [id, expires] of cancelledTasks) if (expires <= now) cancelledTasks.delete(id);
  if (!cancelledTasks.has(taskId) && cancelledTasks.size >= MAX_CANCELLED_TASKS) {
    const oldest = cancelledTasks.keys().next().value;
    if (oldest) cancelledTasks.delete(oldest);
  }
  cancelledTasks.set(taskId, now + CANCELLED_TTL_MS);
}

function connectNative() {
  if (port) return port;
  try {
    const next = chrome.runtime.connectNative(HOST);
    port = next;
    reconnectDelay = 250;
    next.onMessage.addListener(onNativeMessage);
    next.onDisconnect.addListener(() => {
      const error = chrome.runtime.lastError?.message || 'Native connection closed';
      port = null;
      for (const [id, entry] of pending) { clearTimeout(entry.timer); entry.reject(Object.assign(new Error(error), { code: 'disconnected' })); pending.delete(id); }
      scheduleReconnect();
    });
    void pollLoop();
    return next;
  } catch {
    scheduleReconnect();
    throw Object.assign(new Error('Thozha native companion is unavailable'), { code: 'disconnected' });
  }
}

function scheduleReconnect() {
  if (reconnectTimer) return;
  const delay = reconnectDelay;
  reconnectDelay = Math.min(10000, reconnectDelay * 2);
  reconnectTimer = setTimeout(() => { reconnectTimer = null; try { connectNative(); } catch {} }, delay);
}

function postNative(request) {
  const current = connectNative();
  current.postMessage(request);
}

function sendNativeRequest(request, timeoutMs = 10000) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => { pending.delete(request.id); reject(Object.assign(new Error('Native companion request timed out'), { code: 'timeout' })); }, timeoutMs);
    pending.set(request.id, { resolve, reject, timer });
    try { postNative(request); }
    catch (error) { clearTimeout(timer); pending.delete(request.id); reject(error); }
  });
}

async function nativeCall(method, payload = {}, timeoutMs = 10000) {
  const clientID = await getClientId();
  const request = enrichNativeRequest(makeRequest(method, payload), clientID, chrome.runtime.getManifest().version);
  return sendNativeRequest(request, timeoutMs);
}

function onNativeMessage(message) {
  if (!message || message.version !== 1 || typeof message.id !== 'string') return;
  const entry = pending.get(message.id);
  if (!entry) return;
  pending.delete(message.id); clearTimeout(entry.timer);
  try { entry.resolve(parseResponse(message, message.id)); }
  catch (error) { entry.reject(error); }
}

async function activeTab(expectedTabId) {
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!tab?.id) throw Object.assign(new Error('No active browser tab'), { code: 'no_active_tab' });
  if (expectedTabId !== undefined && expectedTabId !== tab.id) {
    throw Object.assign(new Error('Requested tab is not the active user-authorized tab'), { code: 'tab_not_authorized' });
  }
  return tab;
}

function sendContentAction(tabId, action, documentToken, observationToken, allowSensitiveFixture, excludedDomains = []) {
  return chrome.tabs.sendMessage(tabId, {
    type: 'thozha.act.v2',
    payload: contentActionPayload(action, documentToken, observationToken, allowSensitiveFixture, excludedDomains)
  });
}

async function injectAndObserve(tabId, query, allowSensitiveFixture, excludedDomains = []) {
  try { await chrome.scripting.executeScript({ target: { tabId }, files: ['src/content.js'] }); }
  catch (error) {
    const safe = classifyInjectionError(error);
    throw Object.assign(new Error(safe.message), { code: safe.code });
  }
  const reply = await chrome.tabs.sendMessage(tabId, {
    type: 'thozha.observe.v2', query: cleanText(query, 80), allowSensitiveFixture, excludedDomains
  });
  if (!reply?.ok) throw Object.assign(new Error(reply?.error || 'Page observation failed'), { code: 'observe_failed' });
  if (reply.result?.sensitive === true) {
    throw Object.assign(new Error('This website is excluded from browser observation for privacy.'), { code: 'sensitive_site' });
  }
  return { ...reply.result, tabId };
}

function allowSensitiveFixture(payload, tab) {
  return payload?.sensitiveFixtureOrigin === AUTHORIZED_FIXTURE_ORIGIN &&
    (() => { try { return new URL(tab?.url || '').origin === AUTHORIZED_FIXTURE_ORIGIN; } catch { return false; } })();
}

function ensurePageNotSensitive(tab, fixtureAuthorized, excludedDomains = []) {
  if (isSensitivePageWithUserExclusions(tab?.url, tab?.title, excludedDomains, fixtureAuthorized)) {
    throw Object.assign(new Error('This website is excluded from browser observation for privacy.'), { code: 'sensitive_site' });
  }
}

async function listCurrentWindowTabs(query = '', currentTab = null, excludedDomains = [], fixtureOrigin = null) {
  if (!await chrome.permissions.contains({ permissions: ['tabs'] })) {
    throw Object.assign(new Error('Tab listing permission has not been granted'), { code: 'permission_unavailable' });
  }
  const scope = tabQueryScope(query);
  const active = currentTab || (['active', 'relative', 'index'].includes(scope.kind)
    ? (await chrome.tabs.query({ active: true, currentWindow: true }))[0] : null);
  let tabs = [];
  if (scope.kind === 'all') {
    tabs = await chrome.tabs.query({ currentWindow: true });
  } else if (scope.kind === 'title') {
    tabs = await chrome.tabs.query({ currentWindow: true, title: scope.pattern });
  } else if (scope.kind === 'relative' || scope.kind === 'index') {
    const index = scope.kind === 'index' ? scope.index : (active?.index ?? 0) + scope.offset;
    if (Number.isInteger(index) && index >= 0) tabs = await chrome.tabs.query({ currentWindow: true, index });
  } else if (scope.kind === 'last') {
    // Chrome exposes no last-index query. Read the window list locally, then
    // retain only the active and final tabs before the native boundary.
    const all = await chrome.tabs.query({ currentWindow: true });
    const last = all.reduce((best, tab) => !best || tab.index > best.index ? tab : best, null);
    tabs = last ? [last] : [];
  } else {
    tabs = active ? [active] : [];
  }
  const selected = new Map();
  // Only include the active tab when the request is explicitly about the
  // current tab (or explicitly asks for all tabs). A named/relative tab task
  // must not leak the unrelated active page's title or URL into the model.
  if (active?.id && (scope.kind === 'active' || scope.kind === 'all')) selected.set(active.id, active);
  for (const tab of tabs) if (tab?.id) selected.set(tab.id, tab);
  return [...selected.values()].filter(tab => {
    let origin = null;
    try { origin = new URL(tab?.url || '').origin; } catch {}
    const authorizedFixture = fixtureOrigin === AUTHORIZED_FIXTURE_ORIGIN && origin === fixtureOrigin;
    if (fixtureOrigin && !authorizedFixture) return false;
    return !isSensitivePageWithUserExclusions(tab?.url, tab?.title, excludedDomains, authorizedFixture);
  })
    .slice(0, scope.kind === 'all' ? 100 : 4).map(tab => {
    let url = '';
    try { const parsed = new URL(tab.url || ''); parsed.search = ''; parsed.hash = ''; url = parsed.href; } catch {}
    return { tabId: tab.id, title: cleanText(tab.title || 'Untitled tab', 160), url, active: Boolean(tab.active) };
  });
}

async function executeBrowserRequest(method, payload, taskId) {
  if (isCancelled(taskId)) throw Object.assign(new Error('Task was cancelled'), { code: 'cancelled' });
  if (method === 'listTabs') return { tabs: await listCurrentWindowTabs(payload.query || '', null, payload.excludedDomains, payload.sensitiveFixtureOrigin) };
  if (method === 'observe' && payload.includeTabs === true) {
    if (payload.query !== undefined && typeof payload.query !== 'string') throw new Error('Invalid observation query');
    // Tab selection is a metadata-only observation. Resolve the requested tabs
    // without collecting the active page or any of its DOM/content.
    return { tabListingOnly: true,
      tabs: await listCurrentWindowTabs(payload.query || '', null, payload.excludedDomains, payload.sensitiveFixtureOrigin) };
  }
  if (method === 'activateTab') {
    if (!Number.isInteger(payload.tabId)) throw Object.assign(new Error('Invalid tab ID'), { code: 'invalid_request' });
    if (!await chrome.permissions.contains({ permissions: ['tabs'] })) throw Object.assign(new Error('Tab switching permission has not been granted'), { code: 'permission_unavailable' });
    commitBoundary(taskId);
    const updated = await chrome.tabs.update(payload.tabId, { active: true });
    return { confirmed: updated.active === true, tabId: updated.id };
  }
  if (method === 'openTab') {
    if (typeof payload.url !== 'string' || payload.url.length > 2048) throw Object.assign(new Error('Invalid tab URL'), { code: 'invalid_request' });
    let target;
    try { target = new URL(payload.url); } catch { throw Object.assign(new Error('Invalid tab URL'), { code: 'invalid_request' }); }
    if (!['http:', 'https:'].includes(target.protocol) || target.username || target.password) throw Object.assign(new Error('Only credential-free HTTP(S) tabs are allowed'), { code: 'invalid_request' });
    commitBoundary(taskId);
    const created = await chrome.tabs.create({ url: target.href, active: true });
    return { confirmed: confirmCreatedTab(created, target.href), tabId: created.id };
  }
  const tab = await activeTab(payload.tabId);
  if (method === 'navigate') {
    if (typeof payload.url !== 'string' || payload.url.length > 2048) throw Object.assign(new Error('Invalid navigation URL'), { code: 'invalid_request' });
    let target;
    try { target = new URL(payload.url); } catch { throw Object.assign(new Error('Invalid navigation URL'), { code: 'invalid_request' }); }
    if (!['http:', 'https:'].includes(target.protocol) || target.username || target.password) throw Object.assign(new Error('Only HTTP(S) navigation is allowed'), { code: 'invalid_request' });
    commitBoundary(taskId);
    const updated = await chrome.tabs.update(tab.id, { url: target.href });
    const actual = new URL(updated.url || 'about:blank');
    const confirmed = actual.origin === target.origin && actual.pathname === target.pathname && actual.search === target.search && actual.hash === target.hash;
    return { dispatched: true, confirmed, url: `${actual.origin}${actual.pathname}`, tabId: tab.id };
  }
  if (method === 'observe') {
    if (payload.query !== undefined && typeof payload.query !== 'string') throw new Error('Invalid observation query');
    const fixtureAuthorized = allowSensitiveFixture(payload, tab);
    ensurePageNotSensitive(tab, fixtureAuthorized, payload.excludedDomains);
    const observation = await injectAndObserve(tab.id, payload.query, fixtureAuthorized, payload.excludedDomains);
    return observation;
  }
  if (method !== 'act' || typeof payload.documentToken !== 'string' || payload.documentToken.length > 80 ||
      typeof payload.observationToken !== 'string' || payload.observationToken.length > 80 || !payload.observationToken ||
      !payload.action || typeof payload.action !== 'object' || Array.isArray(payload.action) ||
      !ACTIONS.has(payload.action.action) || typeof payload.action.targetId !== 'string' ||
      !(payload.action.action === 'scroll' && payload.action.targetId === '__page__' || payload.action.action === 'key' && payload.action.targetId === '__active__' && ['Enter', 'Escape', 'Tab', 'ArrowDown', 'ArrowUp'].includes(payload.action.value) || payload.action.action !== 'key' && /^d\d{1,5}$/.test(payload.action.targetId)) ||
      typeof payload.action.targetRole !== 'string' || payload.action.targetRole.length > 40 ||
      typeof payload.action.targetLabel !== 'string' || payload.action.targetLabel.length > 180 ||
      (payload.action.value !== undefined && (typeof payload.action.value !== 'string' || payload.action.value.length > 2000))) {
    throw Object.assign(new Error('Invalid browser command'), { code: 'invalid_request' });
  }
  const fixtureAuthorized = allowSensitiveFixture(payload, tab);
  ensurePageNotSensitive(tab, fixtureAuthorized, payload.excludedDomains);
  commitBoundary(taskId);
  const reply = await sendContentAction(tab.id, payload.action, payload.documentToken,
                                        payload.observationToken, fixtureAuthorized, payload.excludedDomains);
  if (!reply?.ok) throw Object.assign(new Error(reply?.error || 'Browser action failed'), { code: 'action_failed' });
  return reply.result;
}

function validCommand(command) {
  return validateBrowserCommand(command);
}

async function completeCommand(command, result, error) {
  const payload = { taskId: command.taskId, commandId: command.commandId,
    ...(error ? { ok: false, error: { code: error.code || 'failed', message: cleanText(error.message, 240) } } : { ok: true, result }) };
  await nativeCall('complete', payload);
}

// Cancellation protocol v2: one data command runs at a time on `runChain` while the poll
// loop keeps polling, so a priority `cancel` is received mid-execution. Each data command
// has an explicit commit boundary; cancellation before it is honoured truthfully
// (`pre_commit`), after it the action may already have taken effect (`committed`).
let runChain = Promise.resolve();
let activeCommand = null; // { taskId, commandId, phase: 'pre_commit' | 'committed' }

function commitBoundary(taskId) {
  if (isCancelled(taskId)) throw Object.assign(new Error('Task was cancelled'), { code: 'cancelled' });
  if (activeCommand && activeCommand.taskId === taskId) activeCommand.phase = 'committed';
}

async function handleControl(command) {
  rememberCancelled(command.taskId);
  const active = activeCommand && activeCommand.taskId === command.taskId ? activeCommand : null;
  const ack = { cancelled: true, ...(active ? { activeCommandId: active.commandId, phase: active.phase } : {}) };
  try { await completeCommand(command, ack); } catch {}
  chrome.runtime.sendMessage({ type: 'thozha.task', taskId: command.taskId, state: 'cancelled' }).catch(() => {});
}

async function handleCommand(command) {
  if (!validCommand(command)) {
    if (typeof command?.taskId === 'string' && /^[a-zA-Z0-9_-]{1,96}$/.test(command.taskId) &&
        typeof command?.commandId === 'string' && /^[a-zA-Z0-9_-]{1,96}$/.test(command.commandId)) {
      await completeCommand(command, null, Object.assign(new Error('Invalid native browser command'), { code: 'invalid_request' })).catch(() => {});
    }
    return;
  }
  if (command.method === 'cancel') return handleControl(command);
  if (isCancelled(command.taskId)) {
    // Never executed: report it so the app records "cancelled before execution" truthfully.
    await completeCommand(command, null, Object.assign(new Error('Task was cancelled'), { code: 'cancelled' })).catch(() => {});
    return;
  }
  chrome.runtime.sendMessage({ type: 'thozha.task', taskId: command.taskId, state: 'running', method: command.method }).catch(() => {});
  activeCommand = { taskId: command.taskId, commandId: command.commandId, phase: 'pre_commit' };
  try {
    const result = await executeBrowserRequest(command.method, command.payload, command.taskId);
    await completeCommand(command, result);
  } catch (error) {
    await completeCommand(command, null, error).catch(() => {});
  } finally {
    if (activeCommand?.commandId === command.commandId) activeCommand = null;
  }
}

function dispatchCommand(command) {
  if (command?.method === 'cancel') return handleCommand(command); // control lane: never queued behind work
  runChain = runChain.then(() => handleCommand(command), () => handleCommand(command));
  return null;
}

async function pollLoop() {
  if (pollActive || pollBlocked || !port) return;
  pollActive = true;
  try {
    while (port && !pollBlocked) {
      const result = await nativeCall('poll', {}, 15000);
      const progress = sanitizeTaskProgress(result?.progress);
      if (progress) {
        chrome.runtime.sendMessage({ type: 'thozha.task', ...progress }).catch(() => {});
        if (['done', 'unverified', 'failed', 'cancelled', 'interrupted'].includes(progress.state)) cancelledTasks.delete(progress.taskId);
      }
      if (result?.command) { const control = dispatchCommand(result.command); if (control) await control; }
      // Keep polling briefly while a command runs so a cancel arrives mid-execution.
      if (result?.idle) await new Promise(resolve => { pollTimer = setTimeout(resolve, activeCommand || result?.busy ? 100 : 500); });
    }
  } catch (error) {
    if (error.code === 'not_paired') pollBlocked = true;
    else if (port) await new Promise(resolve => { pollTimer = setTimeout(resolve, error.code === 'native_unavailable' ? 2000 : 1000); });
  } finally {
    pollActive = false; pollTimer = null;
    // A reconnect may finish while the previous loop still holds the guard.
    // Re-arm after the old loop has unwound instead of leaving a live port idle.
    if (port && !pollBlocked && !pollTimer) setTimeout(() => { if (port && !pollBlocked) void pollLoop(); }, 0);
  }
}

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type === 'thozha.rpc') {
    const request = message.method === 'inspectActiveTab'
      ? executeBrowserRequest('observe', message.payload || {}, 'popup-diagnostic')
      : message.method === 'clickActiveElement'
        ? executeBrowserRequest('act', message.payload || {}, 'popup-diagnostic')
        : message.method === 'listTabs'
          ? executeBrowserRequest('listTabs', {}, 'popup-diagnostic')
          : message.method === 'activateTab'
            ? executeBrowserRequest('activateTab', message.payload || {}, 'popup-diagnostic')
        : nativeCall(message.method, message.payload || {});
    request.then(
      result => {
        sendResponse({ ok: true, result });
        if (message.method === 'pair') { cancelledTasks.clear(); pollBlocked = false; void pollLoop(); }
        if (message.method === 'unpair') { cancelledTasks.clear(); pollBlocked = true; }
      },
      error => sendResponse({ ok: false, error: cleanText(error.message, 240), code: error.code || 'failed' })
    );
    return true;
  }
});

chrome.runtime.onStartup.addListener(() => { try { connectNative(); } catch {} });
chrome.runtime.onInstalled.addListener(() => { try { connectNative(); } catch {} });
try { connectNative(); } catch {}
