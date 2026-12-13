import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

test('disposable browser fixture has deterministic state and no external dependencies', () => {
  const fixture = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../fixtures/index.html'), 'utf8');
  assert.match(fixture, /<title>Thozha Disposable Browser Fixture<\/title>/);
  assert.match(fixture, /id="toggle"/);
  assert.match(fixture, /State: advanced/);
  assert.match(fixture, /autocomplete="one-time-code"/);
  assert.doesNotMatch(fixture, /https?:\/\//);
});
