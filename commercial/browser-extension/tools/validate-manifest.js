import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const manifestSource = fs.readFileSync(path.join(root, 'manifest.json'), 'utf8');
if ([...manifestSource.matchAll(/"optional_host_permissions"\s*:/g)].length !== 1) {
  throw new Error('Manifest must declare optional_host_permissions exactly once');
}
const manifest = JSON.parse(manifestSource);
const required = ['activeTab', 'scripting', 'nativeMessaging', 'storage'];
const forbidden = ['<all_urls>', 'cookies', 'history', 'webRequest', 'debugger'];
if (manifest.manifest_version !== 3) throw new Error('Manifest V3 is required');
for (const permission of required) if (!manifest.permissions.includes(permission)) throw new Error(`Missing permission: ${permission}`);
for (const permission of forbidden) if (manifest.permissions.includes(permission) || (manifest.host_permissions || []).includes(permission)) throw new Error(`Overbroad permission: ${permission}`);
for (const file of [manifest.background.service_worker, manifest.action.default_popup, 'src/content.js']) {
  if (!fs.existsSync(path.join(root, file))) throw new Error(`Missing extension file: ${file}`);
}
if (manifest.host_permissions?.length) throw new Error('Host permissions must remain absent until individually granted');
for (const permission of manifest.optional_permissions || []) if (permission !== 'tabs') throw new Error(`Unexpected optional permission: ${permission}`);
const optionalHosts = manifest.optional_host_permissions || [];
if (!optionalHosts.every(host => ['http://*/*', 'https://*/*'].includes(host))) throw new Error('Optional host permissions must be scoped to HTTP(S) origins requested by the user');
if (optionalHosts.length && optionalHosts.length !== 2) throw new Error('Expected only optional HTTP and HTTPS host access');
console.log('Manifest V3 is structurally valid; required access is activeTab/scripting/nativeMessaging/extension storage, with user-granted tabs and per-origin optional hosts.');
