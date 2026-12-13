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

function loadContent() {
  let listener;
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
    body: { get innerText() { return `Thozha Disposable Browser Fixture\n${state.text}\nToggle fixture\nDisposable note\nSave note\nOne-time code`; } },
    scrollingElement: new Element('html'), documentElement: new Element('html'),
    querySelectorAll() { return elements; }, getElementById(id) { return id === label.id ? label : null; }
  };
  const context = {
    document: doc, location: { href: 'http://127.0.0.1:18766/' }, performance: { timeOrigin: 1 },
    crypto: { randomUUID: () => 'fixture-document-token' }, URL, innerHeight: 800, innerWidth: 1200,
    Element, HTMLInputElement, HTMLTextAreaElement, HTMLSelectElement,
    Event: class { constructor(type) { this.type = type; } }, getComputedStyle: () => ({ display: 'block', visibility: 'visible', opacity: '1' }),
    chrome: { runtime: { onMessage: { addListener(fn) { listener = fn; } } } }
  };
  const file = path.join(path.dirname(fileURLToPath(import.meta.url)), '../src/content.js');
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), context, { filename: 'content.js' });
  return { state, note, secret, listener };
}

test('content observer hides one-time code and fills an HTML-default text input', () => {
  const fixture = loadContent();
  let observed;
  fixture.listener({ type: 'thozha.observe', query: 'Disposable note' }, {}, reply => { observed = reply; });
  assert.equal(observed.ok, true, observed.error);
  assert.equal(observed.result.title, 'Thozha Disposable Browser Fixture');
  assert.match(observed.result.text, /Disposable note/);
  assert.ok(observed.result.elements.some(e => e.label === 'Disposable note'));
  assert.equal(observed.result.elements.some(e => e.label === 'One-time code'), false);
  const input = observed.result.elements.find(e => e.label === 'Disposable note');
  let fill;
  fixture.listener({ type: 'thozha.act', payload: {
    action: 'fill', targetId: input.id, value: 'Acceptance note', documentToken: observed.result.documentToken
  } }, {}, reply => { fill = reply; });
  assert.equal(fill.ok, true, fill.error);
  assert.equal(fill.result.dispatched, true);
  assert.equal(fixture.note.value, 'Acceptance note');
  assert.deepEqual(fixture.note.dispatched, ['input', 'change']);
});

test('content observation returns the newly rendered status after a click', () => {
  const fixture = loadContent();
  let before;
  fixture.listener({ type: 'thozha.observe', query: 'Toggle fixture State' }, {}, reply => { before = reply.result; });
  const toggle = before.elements.find(e => e.label === 'Toggle fixture');
  fixture.listener({ type: 'thozha.act', payload: {
    action: 'click', targetId: toggle.id, documentToken: before.documentToken
  } }, {}, () => {});
  let after;
  fixture.listener({ type: 'thozha.observe', query: 'Toggle fixture State' }, {}, reply => { after = reply.result; });
  assert.match(after.text, /State: advanced/);
  assert.ok(after.elements.some(e => e.role === 'status' && e.label === 'State: advanced'));
});
