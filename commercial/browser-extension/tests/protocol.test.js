import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeRequest, parseResponse, cleanText, validateBrowserCommand, enrichNativeRequest, contentActionPayload, extensionClientId, confirmCreatedTab, sitePermissionPattern, classifyInjectionError, sanitizeTaskProgress, tabQueryScope, isSensitivePageWithUserExclusions, AUTHORIZED_FIXTURE_ORIGIN } from '../src/protocol.js';

test('request has versioned ID and object payload', () => {
  const request = makeRequest('observe', { tabId: 3 }, 'req-1');
  assert.deepEqual(request, { version: 1, id: 'req-1', method: 'observe', payload: { tabId: 3 } });
  assert.throws(() => makeRequest('bad method', {}));
  assert.throws(() => makeRequest('observe', []));
});

test('response must match version and request ID', () => {
  assert.deepEqual(parseResponse({ version: 1, id: 'x', ok: true, result: { ready: true } }, 'x'), { ready: true });
  assert.throws(() => parseResponse({ version: 2, id: 'x', ok: true }, 'x'), /Invalid native response/);
  assert.throws(() => parseResponse({ version: 1, id: 'other', ok: true }, 'x'), /Invalid native response/);
  assert.throws(() => parseResponse({ version: 1, id: 'x', ok: false, error: { code: 'unpaired', message: 'Pair first' } }, 'x'), /Pair first/);
});

test('text sanitizer bounds controls and length', () => {
  assert.equal(cleanText(' a\n\u0000b  ', 3), 'a b');
  assert.equal(cleanText('x'.repeat(300)).length, 160);
});

test('native-origin commands accept only scoped observe, action and cancel shapes', () => {
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c1', method: 'observe', payload: { tabId: 7, query: 'Save' } }), true);
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c1a', method: 'observe', payload: { query: 'Docs', includeTabs: true } }), true);
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c1b', method: 'observe', payload: { query: 'Docs', includeTabs: 'yes' } }), false);
  const safeAct = { tabId: 7, documentToken: 'doc', observationToken: 'obs-1', action: { action: 'click', targetId: 'd2', targetRole: 'button', targetLabel: 'Save' } };
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c2', method: 'act', payload: safeAct }), true);
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c2-stale', method: 'act', payload: { ...safeAct, observationToken: '' } }), false);
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c2-role', method: 'act', payload: { ...safeAct, action: { ...safeAct.action, targetRole: 99 } } }), false);
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c3', method: 'cancel', payload: {} }), true);
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c4', method: 'act', payload: { tabId: 7, documentToken: 'doc', action: { action: 'click', targetId: 'd2', javascript: 'alert(1)' } } }), false);
  assert.equal(validateBrowserCommand({ taskId: 't1', commandId: 'c5', method: 'observe', payload: { tabId: 7, allTabs: true } }), false);
});

test('per-install client identity enriches every RPC without mutating request or page payload', () => {
  const clientID = extensionClientId(new Uint8Array(16));
  assert.equal(clientID, '0'.repeat(32));
  assert.match(clientID, /^[0-9a-f]{32}$/);
  const request = makeRequest('pair', { code: '123456' }, 'pair-1');
  const nativeRequest = enrichNativeRequest(request, clientID, '0.1.7');
  assert.deepEqual(nativeRequest.payload, { code: '123456', clientID, extensionVersion: '0.1.7' });
  assert.deepEqual(request.payload, { code: '123456' });
  const pagePayload = contentActionPayload({ action: 'fill', targetId: 'd1', targetRole: 'textbox', targetLabel: 'Disposable note', value: 'hello', clientID: 'leak' }, 'doc', 'obs-1', false, ['private.example']);
  assert.deepEqual(pagePayload, { action: 'fill', targetId: 'd1', targetRole: 'textbox', targetLabel: 'Disposable note', value: 'hello',
    documentToken: 'doc', observationToken: 'obs-1', allowSensitiveFixture: false, excludedDomains: ['private.example'] });
  assert.equal(Object.hasOwn(pagePayload, 'clientID'), false);
  assert.throws(() => enrichNativeRequest(request, clientID, 'unknown'));
});

test('sensitive pages are denied before observer collection with exact disposable-fixture exception', () => {
  assert.equal(isSensitivePageWithUserExclusions('https://cliq.zoho.com/client/', 'Chats'), true);
  assert.equal(isSensitivePageWithUserExclusions('https://example.com/', 'Work dashboard', ['example.com']), true);
  assert.equal(isSensitivePageWithUserExclusions('http://127.0.0.1:18766/', 'Fixture', [], true), false);
  assert.equal(isSensitivePageWithUserExclusions('http://127.0.0.1:9999/', 'Fixture', [], true), true);
});

test('sensitive-page checks use host labels, title phrases, and user-domain boundaries', () => {
  assert.equal(isSensitivePageWithUserExclusions('https://secure.bank.example/', 'Account'), true);
  assert.equal(isSensitivePageWithUserExclusions('https://mail.google.com/', 'Inbox'), true);
  assert.equal(isSensitivePageWithUserExclusions('https://github.com/orgs/acme', 'Code'), true);
  assert.equal(isSensitivePageWithUserExclusions('https://notbank.example/', 'Home'), false);
  assert.equal(isSensitivePageWithUserExclusions('https://example.com/', 'Banking news'), false);
  assert.equal(isSensitivePageWithUserExclusions('https://example.com/', 'Bank account'), true);
  assert.equal(isSensitivePageWithUserExclusions('https://mail.example.com/', '', ['example.com']), true);
  assert.equal(isSensitivePageWithUserExclusions('https://notexample.com/', '', ['example.com']), false);
  assert.equal(isSensitivePageWithUserExclusions('https://example.com.attacker.test/', '', ['example.com']), false);
});

test('tab request scopes distinguish explicit all-tabs from named and adjacent tabs', () => {
  assert.deepEqual(tabQueryScope(''), { kind: 'all' });
  assert.deepEqual(tabQueryScope('List all tabs'), { kind: 'all' });
  assert.deepEqual(tabQueryScope('Switch to the Gmail tab'), { kind: 'title', pattern: '*gmail*' });
  assert.deepEqual(tabQueryScope('Go to the previous tab'), { kind: 'relative', offset: -1 });
  assert.deepEqual(tabQueryScope('Open a tab'), { kind: 'active' });
});

test('navigation commands require one active tab and credential-free HTTP(S) URL', () => {
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'navigate', payload: { tabId: 1, url: 'https://example.com/docs' } }), true);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'navigate', payload: { url: 'file:///etc/passwd' } }), false);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'navigate', payload: { tabId: 1, url: 'javascript:alert(1)' } }), false);
});

test('open-tab commands accept only a credential-free HTTP(S) URL', () => {
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'openTab', payload: { url: 'https://example.com/new' } }), true);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'openTab', payload: { url: 'file:///etc/passwd' } }), false);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'openTab', payload: { url: 'https://user:secret@example.com/' } }), false);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'openTab', payload: { url: 'https://example.com/', tabId: 3 } }), false);
});

test('new-tab confirmation works without optional URL access and rejects visible mismatches', () => {
  assert.equal(confirmCreatedTab({ id: 12, active: true }, 'https://example.com/new'), true);
  assert.equal(confirmCreatedTab({ id: 12, active: true, url: 'https://example.com/new' }, 'https://example.com/new'), true);
  assert.equal(confirmCreatedTab({ id: 12, active: true, url: 'https://other.example/' }, 'https://example.com/new'), false);
  assert.equal(confirmCreatedTab({ id: 12, active: false }, 'https://example.com/new'), false);
});

test('current-site permission is exact-origin, HTTP(S)-only, and credential-free', () => {
  assert.equal(sitePermissionPattern('http://127.0.0.1:18766/fixture'), 'http://127.0.0.1:18766/*');
  assert.equal(sitePermissionPattern('https://example.com/path?q=secret'), 'https://example.com/*');
  for (const url of ['file:///etc/hosts', 'chrome-extension://id/popup.html', 'https://user:pass@example.com/', 'not a url']) {
    assert.equal(sitePermissionPattern(url), null, url);
  }
});

test('page-injection errors distinguish permission denial without leaking page URLs', () => {
  const denied = classifyInjectionError(new Error('Cannot access contents of url "http://127.0.0.1:18766/private"'));
  assert.equal(denied.code, 'permission_unavailable');
  assert.doesNotMatch(denied.message, /127\.0\.0\.1|private/);
  assert.equal(classifyInjectionError(new Error('Script execution context was destroyed')).code, 'injection_failed');
});

test('task progress allowlists display fields and rejects invalid state or identity', () => {
  assert.deepEqual(sanitizeTaskProgress({ taskId:'task-1', state:'running', message:'Working', method:'observe', objective:'secret', pageText:'private' }),
    { taskId:'task-1', state:'running', message:'Working', method:'observe' });
  assert.equal(sanitizeTaskProgress({ taskId:'task-1', state:'unknown', message:'x' }), null);
  assert.equal(sanitizeTaskProgress({ taskId:'../other', state:'running' }), null);
});

test('page scroll can target the document without inventing an element ID', () => {
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'act', payload: {
    tabId: 1, documentToken: 'doc', observationToken: 'obs-1',
    action: { action: 'scroll', targetId: '__page__', targetRole: 'document', targetLabel: '', value: '500' }
  } }), true);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'act', payload: {
    tabId: 1, documentToken: 'doc', observationToken: 'obs-1', action: { action: 'click', targetId: '__page__' }
  } }), false);
});

test('tab discovery and switching accept only numeric IDs and bounded methods', () => {
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'listTabs', payload: {} }), true);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'listTabs', payload: { query: 'Switch to Reports', excludedDomains: ['private.example'] } }), true);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'activateTab', payload: { tabId: 12 } }), true);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'activateTab', payload: { tabId: true } }), false);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'listTabs', payload: { allWindows: true } }), false);
  assert.equal(validateBrowserCommand({ taskId: 't', commandId: 'c', method: 'listTabs', payload: { query: 'x'.repeat(513) } }), false);
});

test('content labels never fall back to input values and hides sensitive input types', () => {
  const source = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../src/content.js'), 'utf8');
  const labelBody = source.match(/const labelOf = el => \{([\s\S]*?)\n  \};/);
  assert.ok(labelBody, 'label extraction function exists');
  assert.doesNotMatch(labelBody[1], /\bel\.value\b/, 'field values must not become labels');
  assert.match(source, /input\[type=hidden\]/);
  assert.match(source, /one-time-code/);
  assert.match(source, /safeURL\.search = ''/);
  assert.match(source, /safeURL\.hash = ''/);
  assert.match(source, /token = crypto\.randomUUID\(\)/);
});

test('form filter excludes authentication, identity and bank fields using labels and identifiers', () => {
  const source = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../src/content.js'), 'utf8');
  const match = source.match(/const sensitive = el => \{([\s\S]*?)\n  \};/);
  assert.ok(match, 'sensitive-field predicate exists');
  const sensitive = new Function('el', 'document', match[1]);
  const field = ({ name = '', id = '', autocomplete = '', aria = '', placeholder = '', label = '' } = {}) => ({
    name, id, autocomplete, labels: label ? [{ innerText: label }] : [],
    getAttribute(key) { return key === 'aria-label' ? aria : key === 'placeholder' ? placeholder : ''; },
    matches() { return false; }
  });
  for (const el of [
    field({ label: 'Social Security Number' }), field({ name: 'routing_number' }),
    field({ id: 'bank-account-number' }), field({ autocomplete: 'one-time-code' }),
    field({ aria: 'Authentication code' }), field({ label: 'Debit card CVC' })
  ]) assert.equal(sensitive(el, { getElementById() { return null; } }), true);
  assert.equal(sensitive(field({ label: 'City', name: 'shipping_city' }), { getElementById() { return null; } }), false);
  assert.doesNotMatch(match[1], /\bel\.value\b/, 'sensitivity classification must not read field values');
});

test('manifest declares optional host access exactly once', () => {
  const source = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../manifest.json'), 'utf8');
  assert.equal([...source.matchAll(/"optional_host_permissions"\s*:/g)].length, 1);
});

test('active-element key commands are valid only for allow-listed keys on __active__', () => {
  const base = { taskId: 't1', commandId: 'k1', method: 'act', payload: { tabId: 7, documentToken: 'doc', observationToken: 'obs',
    action: { action: 'key', targetId: '__active__', targetRole: 'document', targetLabel: '', value: 'Enter' } } };
  assert.equal(validateBrowserCommand(base), true);
  const wrongTarget = structuredClone(base); wrongTarget.payload.action.targetId = 'd12'; wrongTarget.payload.action.targetLabel = 'x';
  assert.equal(validateBrowserCommand(wrongTarget), false);
});
