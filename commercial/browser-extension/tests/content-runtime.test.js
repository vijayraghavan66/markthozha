import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

class Element {
  constructor(tagName, label = '', attributes = {}) {
    this.tagName = tagName.toUpperCase(); this.innerText = label; this.attributes = attributes;
    this.id = attributes.id || ''; this.name = attributes.name || ''; this.autocomplete = attributes.autocomplete || '';
    this.labels = attributes.label ? [{ innerText: attributes.label }] : [];
    this.isConnected = true; this.disabled = false; this.checked = false; this.selected = false;
  }
  getAttribute(name) { return this.attributes[name] ?? null; }
  getBoundingClientRect() { return { x: 10, y: 10, width: 120, height: 30, bottom: 40, right: 130, top: 10, left: 10 }; }
  scrollBy() {}
  dispatchEvent(event) { this.dispatched.push(event.type); return true; }
  matches(selector) {
    if (selector.includes('input[type=hidden]') && this.tagName === 'INPUT' && this.type === 'hidden') return true;
    if (selector.includes('input[type=password]') && this.tagName === 'INPUT' && this.type === 'password') return true;
    if (selector.includes('input[type=file]') && this.tagName === 'INPUT' && this.type === 'file') return true;
    if (selector.includes('autocomplete*=password') && this.autocomplete.includes('password')) return true;
    if (selector.includes('autocomplete*=cc-') && this.autocomplete.includes('cc-')) return true;
    if (selector.includes('autocomplete*=one-time-code') && this.autocomplete.includes('one-time-code')) return true;
    return selector.split(',').some(raw => {
      const s = raw.trim();
      if (s === 'button') return this.tagName === 'BUTTON';
      if (s === 'input') return this.tagName === 'INPUT';
      if (s === 'textarea') return this.tagName === 'TEXTAREA';
      if (s === 'select') return this.tagName === 'SELECT';
      if (s === '[role=button]') return this.getAttribute('role') === 'button';
      if (s === 'input[type=button]') return this.tagName === 'INPUT' && this.type === 'button';
      if (s === 'input[type=submit]') return this.tagName === 'INPUT' && this.type === 'submit';
      return false;
    });
  }
}
class HTMLInputElement extends Element {
  constructor(label, attrs = {}) { super('input', '', attrs); this.type = attrs.type || 'text'; this.value = attrs.value || ''; this.dispatched = []; this.attributes.label = label; this.labels = [{ innerText: label }]; }
}
Object.defineProperty(HTMLInputElement.prototype, 'value', {
  get() { return this._value || ''; }, set(value) { this._value = value; }, configurable: true
});
class HTMLTextAreaElement extends Element { constructor() { super('textarea'); this.dispatched = []; } }
class HTMLSelectElement extends Element { constructor() { super('select'); this.options = []; this.dispatched = []; } }
class FixtureButton extends Element {
  constructor(label, onClick) { super('button', label); this.onClick = onClick; }
  click() { this.onClick?.(); }
}

function loadContent(url = 'http://127.0.0.1:18766/') {
  let listener;
  let uuid = 0;
  const reads = { selectorQueries: 0, bodyText: 0 };
  const state = { text: 'State: ready' };
  const status = new Element('p', state.text, { id: 'state', role: 'status' });
  const note = new HTMLInputElement('Disposable note', { id: 'note', autocomplete: 'off' });
  const secret = new HTMLInputElement('One-time code', { id: 'secret', autocomplete: 'one-time-code', value: 'fixture-secret' });
  const toggle = new FixtureButton('Toggle fixture', () => { state.text = 'State: advanced'; status.innerText = state.text; });
  const save = new FixtureButton('Save note', () => { state.text = `State: ${note.value}`; status.innerText = state.text; });
  const label = new Element('label', 'Disposable note', { id: 'note-label' });
  const elements = [toggle, note, save, secret, status];
  const doc = {
    title: 'Thozha Disposable Browser Fixture', readyState: 'complete',
    body: { get innerText() { reads.bodyText++; return `Thozha Disposable Browser Fixture\n${state.text}\nToggle fixture\nDisposable note\nSave note\nOne-time code`; } },
    scrollingElement: new Element('html'), documentElement: new Element('html'),
    querySelectorAll() { reads.selectorQueries++; return elements; }, getElementById(id) { return id === label.id ? label : null; }
  };
  const context = {
    document: doc, location: { href: url }, performance: { timeOrigin: 1 },
    crypto: { randomUUID: () => `fixture-document-token-${++uuid}` }, URL, innerHeight: 800, innerWidth: 1200,
    Element, HTMLInputElement, HTMLTextAreaElement, HTMLSelectElement,
    Event: class { constructor(type) { this.type = type; } },
    KeyboardEvent: class { constructor(type, o = {}) { this.type = type; Object.assign(this, o); } }, getComputedStyle: () => ({ display: 'block', visibility: 'visible', opacity: '1' }),
    chrome: { runtime: { onMessage: { addListener(fn) { listener = fn; } } } }
  };
  const file = path.join(path.dirname(fileURLToPath(import.meta.url)), '../src/content.js');
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), context, { filename: 'content.js' });
  return { state, note, secret, toggle, status, reads, listener, context };
}

test('content observer hides one-time code and fills an HTML-default text input', () => {
  const fixture = loadContent();
  let observed;
  fixture.listener({ type: 'thozha.observe.v2', query: 'Disposable note', allowSensitiveFixture: true }, {}, reply => { observed = reply; });
  assert.equal(observed.ok, true, observed.error);
  assert.equal(observed.result.title, 'Thozha Disposable Browser Fixture');
  assert.equal(typeof observed.result.observationToken, 'string');
  assert.match(observed.result.text, /Disposable note/);
  assert.ok(observed.result.elements.some(e => e.label === 'Disposable note'));
  assert.equal(observed.result.elements.some(e => e.label === 'One-time code'), false);
  const input = observed.result.elements.find(e => e.label === 'Disposable note');
  let fill;
  fixture.listener({ type: 'thozha.act.v2', payload: {
    action: 'fill', targetId: input.id, targetRole: input.role, targetLabel: input.label,
    value: 'Acceptance note', documentToken: observed.result.documentToken,
    observationToken: observed.result.observationToken, allowSensitiveFixture: true
  } }, {}, reply => { fill = reply; });
  assert.equal(fill.ok, true, fill.error);
  assert.equal(fill.result.dispatched, true);
  assert.equal(fixture.note.value, 'Acceptance note');
  assert.deepEqual(fixture.note.dispatched, ['input', 'change']);
});

test('content observation returns the newly rendered status after a click', () => {
  const fixture = loadContent();
  let before;
  fixture.listener({ type: 'thozha.observe.v2', query: 'Toggle fixture State', allowSensitiveFixture: true }, {}, reply => { before = reply.result; });
  const toggle = before.elements.find(e => e.label === 'Toggle fixture');
  fixture.listener({ type: 'thozha.act.v2', payload: {
    action: 'click', targetId: toggle.id, targetRole: toggle.role, targetLabel: toggle.label,
    documentToken: before.documentToken, observationToken: before.observationToken, allowSensitiveFixture: true
  } }, {}, () => {});
  let after;
  fixture.listener({ type: 'thozha.observe.v2', query: 'Toggle fixture State', allowSensitiveFixture: true }, {}, reply => { after = reply.result; });
  assert.match(after.text, /State: advanced/);
  assert.ok(after.elements.some(e => e.role === 'status' && e.label === 'State: advanced'));
});

test('reused DOM IDs and changed role or label cannot reuse a stale observation generation', () => {
  const fixture = loadContent();
  let first, second;
  fixture.listener({ type: 'thozha.observe.v2', query: 'Toggle fixture', allowSensitiveFixture: true }, {}, reply => { first = reply.result; });
  fixture.listener({ type: 'thozha.observe.v2', query: 'Toggle fixture', allowSensitiveFixture: true }, {}, reply => { second = reply.result; });
  const oldTarget = first.elements.find(e => e.label === 'Toggle fixture');
  const currentTarget = second.elements.find(e => e.label === 'Toggle fixture');
  assert.equal(oldTarget.id, currentTarget.id, 'the fixture deliberately reuses d0');
  assert.notEqual(first.observationToken, second.observationToken);
  let stale;
  fixture.listener({ type: 'thozha.act.v2', payload: {
    action: 'click', targetId: oldTarget.id, targetRole: oldTarget.role, targetLabel: oldTarget.label,
    documentToken: first.documentToken, observationToken: first.observationToken, allowSensitiveFixture: true
  } }, {}, reply => { stale = reply; });
  assert.equal(stale.ok, false);
  assert.match(stale.error, /Observation expired/);
  assert.equal(fixture.state.text, 'State: ready');

  let fresh;
  fixture.listener({ type: 'thozha.observe.v2', query: 'Toggle fixture', allowSensitiveFixture: true }, {}, reply => { fresh = reply.result; });
  const target = fresh.elements.find(e => e.label === 'Toggle fixture');
  fixture.toggle.innerText = 'Different control';
  let changedLabel;
  fixture.listener({ type: 'thozha.act.v2', payload: {
    action: 'click', targetId: target.id, targetRole: target.role, targetLabel: target.label,
    documentToken: fresh.documentToken, observationToken: fresh.observationToken, allowSensitiveFixture: true
  } }, {}, reply => { changedLabel = reply; });
  assert.equal(changedLabel.ok, false);
  assert.match(changedLabel.error, /Element identity changed/);
  assert.equal(fixture.state.text, 'State: ready');
});

test('sensitive-site observation exits before reading body text or querying elements', () => {
  const fixture = loadContent('https://cliq.zoho.com/client/');
  let reply;
  fixture.listener({ type: 'thozha.observe.v2', query: 'send message' }, {}, value => { reply = value; });
  assert.equal(reply.ok, true);
  assert.equal(reply.result.sensitive, true);
  assert.equal(Object.hasOwn(reply.result, 'text'), false);
  assert.equal(Object.hasOwn(reply.result, 'title'), false);
  assert.equal(fixture.reads.bodyText, 0);
  assert.equal(fixture.reads.selectorQueries, 0);
});

function pressEnter(fixture, { pageHandles }) {
  let submits = 0;
  fixture.note.form = { requestSubmit() { submits++; } };
  if (pageHandles) fixture.note.dispatchEvent = function (e) { this.dispatched.push(e.type); return e.type !== 'keydown'; };
  let obs;
  fixture.listener({ type: 'thozha.observe.v2', query: 'Disposable note', allowSensitiveFixture: true }, {}, r => { obs = r.result; });
  const input = obs.elements.find(e => e.label === 'Disposable note');
  let reply;
  fixture.listener({ type: 'thozha.act.v2', payload: {
    action: 'key', targetId: input.id, targetRole: input.role, targetLabel: input.label, value: 'Enter',
    documentToken: obs.documentToken, observationToken: obs.observationToken, allowSensitiveFixture: true
  } }, {}, r => { reply = r; });
  return { reply, submits };
}

test('Enter submits a single-line form exactly once when the page does not handle it', () => {
  const { reply, submits } = pressEnter(loadContent(), { pageHandles: false });
  assert.equal(reply.ok, true, reply.error);
  assert.equal(submits, 1);
});

test('Enter does not double-submit when the page handled keydown itself', () => {
  const { reply, submits } = pressEnter(loadContent(), { pageHandles: true });
  assert.equal(reply.ok, true, reply.error);
  assert.equal(submits, 0);
});
