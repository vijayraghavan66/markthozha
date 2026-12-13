import test from 'node:test';
import assert from 'node:assert/strict';
import { makeRequest, parseResponse, cleanText } from '../src/protocol.js';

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
