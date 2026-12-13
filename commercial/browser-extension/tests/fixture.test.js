import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

test('disposable browser fixture has deterministic state and no external dependencies', () => {
  const fixture = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '../fixtures/index.html'), 'utf8');
  assert.match(fixture, /<title>Thozha Disposable Browser Fixture<\/title>/);
  assert.match(fixture, /id="toggle"/);
  assert.match(fixture, /fetch\('\/api\/toggle'/);
  assert.match(fixture, /fetch\('\/api\/note'/);
  assert.match(fixture, /autocomplete="one-time-code"/);
  assert.doesNotMatch(fixture, /https?:\/\//);
});

test('extension package and manifest release versions agree', () => {
  const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
  const manifest = JSON.parse(fs.readFileSync(path.join(root, 'manifest.json'), 'utf8'));
  const packageInfo = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));
  assert.equal(manifest.version, packageInfo.version);
});
