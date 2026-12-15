export const PROTOCOL_VERSION = 1;
export const MAX_TEXT = 160;
export const MAX_RESULTS = 80;
export const MAX_VISIBLE_TEXT = 12000;
export const AUTHORIZED_FIXTURE_ORIGIN = 'http://127.0.0.1:18766';
const SENSITIVE_HOST_PREFIXES = [
  'bank', 'paypal', 'stripe', '1password', 'bitwarden', 'lastpass', 'okta', 'onelogin', 'login',
  'signin', 'auth', 'sso', 'vault', 'zoho', 'slack', 'atlassian', 'jira', 'confluence', 'gitlab',
  'sharepoint', 'workday', 'health', 'patient', 'intranet'
];
const SENSITIVE_HOST_SEQUENCES = ['accounts.google.com', 'mail.google.com', 'outlook.office.com', 'outlook.office365.com'];
const SENSITIVE_HOST_SUFFIXES = ['internal', 'corp', 'local'];
const SENSITIVE_TITLE = /\b(?:password|sign\s+in|log\s+in|bank)\b/i;

function normalizedDomainPattern(value) {
  if (typeof value !== 'string') return '';
  let candidate = value.trim().toLowerCase().replace(/^\*\./, '').replace(/^\./, '');
  if (!candidate) return '';
  try {
    if (/^https?:\/\//i.test(candidate)) return new URL(candidate).hostname.toLowerCase().replace(/\.$/, '');
    candidate = candidate.split(/[/?#]/, 1)[0];
    return new URL(`http://${candidate}`).hostname.toLowerCase().replace(/\.$/, '');
  } catch { return ''; }
}

function matchesDomainOrSubdomain(host, domain) {
  return !!domain && (host === domain || host.endsWith(`.${domain}`));
}

export function isSensitiveBrowserPage(url, title = '', allowAuthorizedFixture = false) {
  let parsed;
  try { parsed = new URL(url); } catch { return true; }
  if (allowAuthorizedFixture && parsed.origin === AUTHORIZED_FIXTURE_ORIGIN) return false;
  if (!['http:', 'https:'].includes(parsed.protocol)) return true;
  const host = parsed.hostname.toLowerCase().replace(/\.$/, '');
  const labels = host.split('.');
  if (labels.some(label => SENSITIVE_HOST_PREFIXES.some(prefix => label.startsWith(prefix)))) return true;
  if (SENSITIVE_HOST_SEQUENCES.some(domain => matchesDomainOrSubdomain(host, domain))) return true;
  if (SENSITIVE_HOST_SUFFIXES.some(suffix => host === suffix || host.endsWith(`.${suffix}`))) return true;
  if (host === 'localhost' || host.endsWith('.localhost') || host === '127.0.0.1') return true;
  const path = parsed.pathname.toLowerCase();
  if (host === 'github.com' && (path === '/orgs' || path.startsWith('/orgs/'))) return true;
  if (SENSITIVE_TITLE.test(String(title || ''))) return true;
  return false;
}

export function isSensitivePageWithUserExclusions(url, title = '', excludedDomains = [], allowAuthorizedFixture = false) {
  if (allowAuthorizedFixture) {
    try { if (new URL(url).origin === AUTHORIZED_FIXTURE_ORIGIN) return false; } catch { return true; }
  }
  if (isSensitiveBrowserPage(url, title, allowAuthorizedFixture)) return true;
  let host = '';
  try { host = new URL(url).hostname.toLowerCase().replace(/\.$/, ''); } catch { return true; }
  return Array.isArray(excludedDomains) && excludedDomains.slice(0, 64).some(domain =>
    typeof domain === 'string' && domain.length <= 120 && matchesDomainOrSubdomain(host, normalizedDomainPattern(domain)));
}

export function makeRequest(method, payload = {}, id = crypto.randomUUID()) {
  if (typeof method !== 'string' || !/^[a-zA-Z][a-zA-Z0-9]{0,31}$/.test(method)) {
    throw new TypeError('Invalid method');
  }
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    throw new TypeError('Payload must be an object');
  }
  return { version: PROTOCOL_VERSION, id, method, payload };
}

export function enrichNativeRequest(request, clientID, extensionVersion) {
  if (!request || !request.payload || typeof request.payload !== 'object' || Array.isArray(request.payload) ||
      typeof clientID !== 'string' || !/^[0-9a-f]{32}$/.test(clientID)) throw new TypeError('Invalid native client identity');
  const payload = { ...request.payload, clientID };
  if (extensionVersion !== undefined) {
    if (typeof extensionVersion !== 'string' || !/^\d+\.\d+\.\d+$/.test(extensionVersion)) throw new TypeError('Invalid extension version');
    payload.extensionVersion = extensionVersion;
  }
  return { ...request, payload };
}

/// Minimize multi-tab metadata before requesting it from Chrome. Full enumeration
/// is reserved for an explicit list-all request; named and relative requests are narrower.
export function tabQueryScope(query = '') {
  const text = cleanText(query, 512).toLocaleLowerCase();
  if (!text) return { kind: 'all' }; // popup's explicit List tabs button
  if (/\b(?:list|show)\s+(?:all\s+)?(?:open\s+)?tabs?\b|\b(?:all|every)\s+(?:open\s+)?tabs?\b|\bwhich\s+tabs?\s+(?:are|do)\b/.test(text)) {
    return { kind: 'all' };
  }
  if (/\b(?:previous|prior)\s+tab\b/.test(text)) return { kind: 'relative', offset: -1 };
  if (/\bnext\s+tab\b/.test(text)) return { kind: 'relative', offset: 1 };
  if (/\bfirst\s+tab\b/.test(text)) return { kind: 'index', index: 0 };
  if (/\blast\s+tab\b/.test(text)) return { kind: 'last' };
  if (/\b(?:other|another)\s+tab\b/.test(text)) return { kind: 'relative', offset: 1 };

  const candidates = [
    text.match(/\b(?:switch|select|choose|activate|find|open|close|go)\s+(?:to\s+)?(?:the\s+|my\s+)?(.+?)\s+tab\b/)?.[1],
    text.match(/\btab\s+(?:named|called|titled)\s+(.+)$/)?.[1],
    text.match(/\bwhich\s+tab\b.*?\b(?:has|contains|for|named|called|titled)\s+(.+)$/)?.[1]
  ].filter(Boolean);
  const ignored = new Set(['the','my','a','an','to','tab','tabs','switch','select','choose','activate','find','open','close','go','please','me','which','has','contains','for','named','called','titled','and','then']);
  const target = candidates.map(value => cleanText(value, 80).replace(/[*?]/g, ' ').trim())
    .map(value => value.split(/\s+/).filter(word => word.length > 1 && !ignored.has(word)).join(' '))
    .find(Boolean);
  if (!target) return { kind: 'active' };
  return { kind: 'title', pattern: `*${target}*` };
}

export function extensionClientId(randomBytes = crypto.getRandomValues(new Uint8Array(16))) {
  if (!(randomBytes instanceof Uint8Array) || randomBytes.length !== 16) throw new TypeError('Client ID seed must be 16 random bytes');
  return [...randomBytes].map(byte => byte.toString(16).padStart(2, '0')).join('');
}

export async function readOrCreateClientID(read, write, generate = extensionClientId) {
  const existing = await read();
  if (typeof existing === 'string' && /^[0-9a-f]{32}$/.test(existing)) return existing;
  const created = generate();
  if (!/^[0-9a-f]{32}$/.test(created)) throw new TypeError('Generated client ID is invalid');
  await write(created);
  const persisted = await read();
  return typeof persisted === 'string' && /^[0-9a-f]{32}$/.test(persisted) ? persisted : created;
}

export function contentActionPayload(action, documentToken, observationToken, allowSensitiveFixture = false, excludedDomains = []) {
  if (!action || typeof action !== 'object' || Array.isArray(action) || typeof documentToken !== 'string' ||
      typeof observationToken !== 'string' || !observationToken) {
    throw new TypeError('Invalid content action');
  }
  // Explicit field copy is the privacy boundary: native client identity and
  // other broker metadata never enter the webpage content-script channel.
  return { action: action.action, targetId: action.targetId, targetRole: action.targetRole,
    targetLabel: action.targetLabel, value: action.value, documentToken, observationToken,
    allowSensitiveFixture: Boolean(allowSensitiveFixture),
    excludedDomains: Array.isArray(excludedDomains) ? excludedDomains.slice(0, 64).map(value => cleanText(value, 120)) : [] };
}

export function parseResponse(message, expectedId) {
  if (!message || message.version !== PROTOCOL_VERSION || message.id !== expectedId ||
      typeof message.ok !== 'boolean') throw new Error('Invalid native response');
  if (!message.ok) {
    const code = typeof message.error?.code === 'string' ? message.error.code : 'native_error';
    const detail = typeof message.error?.message === 'string' ? message.error.message.slice(0, 240) : 'Native request failed';
    throw Object.assign(new Error(detail), { code });
  }
  return message.result;
}

export function cleanText(value, max = MAX_TEXT) {
  return String(value ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max);
}

const TASK_STATES = new Set(['queued', 'running', 'awaitingApproval', 'verifying', 'done', 'unverified', 'failed', 'cancelled', 'interrupted', 'paused']);
const BROWSER_METHODS = new Set(['observe', 'act', 'navigate', 'openTab', 'listTabs', 'activateTab', 'cancel']);

/// Progress is diagnostic UI data, not a page or objective transport.
/// Explicitly copy its display fields so an unexpected native payload cannot
/// leak objectives, DOM text, or other broker metadata to the extension UI.
export function sanitizeTaskProgress(progress) {
  if (!progress || typeof progress !== 'object' || Array.isArray(progress) ||
      typeof progress.taskId !== 'string' || !/^[a-zA-Z0-9_-]{1,96}$/.test(progress.taskId) ||
      typeof progress.state !== 'string' || !TASK_STATES.has(progress.state)) return null;
  return {
    taskId: progress.taskId,
    state: progress.state,
    ...(typeof progress.message === 'string' ? { message: cleanText(progress.message, 160) } : {}),
    ...(typeof progress.method === 'string' && BROWSER_METHODS.has(progress.method) ? { method: progress.method } : {})
  };
}

/// Exact per-origin optional host permission for a user-approved current page.
/// Never accepts files, extension URLs, credentials, or opaque origins.
export function sitePermissionPattern(rawURL) {
  try {
    const url = new URL(rawURL);
    if (!['http:', 'https:'].includes(url.protocol) || !url.hostname || url.username || url.password || url.origin === 'null') return null;
    return `${url.origin}/*`;
  } catch { return null; }
}

/// Redacted failure classification for content-script injection. Browser
/// exceptions may contain the full active-page URL, so never forward them.
export function classifyInjectionError(error) {
  const detail = String(error?.message ?? error ?? '').toLowerCase();
  const denied = /permission|not allowed|cannot access|host permission|access denied|restricted url/.test(detail);
  return denied
    ? { code: 'permission_unavailable', message: 'The browser denied access to the active site. Grant this exact origin in Thozha’s extension controls.' }
    : { code: 'injection_failed', message: 'The browser could not inject Thozha’s page observer into the active site.' };
}

// Chrome may omit URL fields from a newly created Tab until the user grants
// matching host access or `tabs`. A successful create response still proves an
// active tab was created; when URL is readable, require it to match exactly.
export function confirmCreatedTab(created, requestedURL) {
  if (!created || !Number.isInteger(created.id) || created.active !== true) return false;
  const readableURL = created.pendingUrl || created.url;
  if (typeof readableURL !== 'string' || !readableURL) return true;
  try {
    const requested = new URL(requestedURL), opened = new URL(readableURL);
    return opened.origin === requested.origin && opened.pathname === requested.pathname &&
      opened.search === requested.search && opened.hash === requested.hash;
  } catch { return false; }
}

export function validateBrowserCommand(command) {
  if (!command || typeof command !== 'object' || Array.isArray(command) ||
      typeof command.taskId !== 'string' || !/^[a-zA-Z0-9_-]{1,96}$/.test(command.taskId) ||
      typeof command.commandId !== 'string' || !/^[a-zA-Z0-9_-]{1,96}$/.test(command.commandId) ||
      !['observe', 'act', 'navigate', 'openTab', 'listTabs', 'activateTab', 'cancel'].includes(command.method) ||
      !command.payload || typeof command.payload !== 'object' || Array.isArray(command.payload)) return false;
  const fixturePermissionValid = command.payload.sensitiveFixtureOrigin === undefined ||
    command.payload.sensitiveFixtureOrigin === AUTHORIZED_FIXTURE_ORIGIN;
  const exclusionsValid = command.payload.excludedDomains === undefined ||
    Array.isArray(command.payload.excludedDomains) && command.payload.excludedDomains.length <= 64 &&
    command.payload.excludedDomains.every(value => typeof value === 'string' && value.length <= 120);
  if (command.method === 'observe') return fixturePermissionValid && exclusionsValid && Object.keys(command.payload).every(k => ['tabId', 'query', 'includeTabs', 'sensitiveFixtureOrigin', 'excludedDomains'].includes(k)) &&
    (command.payload.tabId === undefined || Number.isInteger(command.payload.tabId)) &&
    (command.payload.query === undefined || typeof command.payload.query === 'string') &&
    (command.payload.includeTabs === undefined || typeof command.payload.includeTabs === 'boolean');
  if (command.method === 'act') return fixturePermissionValid && exclusionsValid && Object.keys(command.payload).every(k => ['tabId', 'documentToken', 'observationToken', 'action', 'sensitiveFixtureOrigin', 'excludedDomains'].includes(k)) &&
    Number.isInteger(command.payload.tabId) && typeof command.payload.documentToken === 'string' &&
    command.payload.documentToken.length > 0 && command.payload.documentToken.length <= 80 &&
    typeof command.payload.observationToken === 'string' && command.payload.observationToken.length > 0 && command.payload.observationToken.length <= 80 &&
    command.payload.action && typeof command.payload.action === 'object' &&
    !Array.isArray(command.payload.action) && Object.keys(command.payload.action).every(k => ['action', 'targetId', 'targetRole', 'targetLabel', 'value'].includes(k)) &&
    ['click', 'fill', 'select', 'scroll', 'key'].includes(command.payload.action.action) &&
    typeof command.payload.action.targetId === 'string' &&
    (command.payload.action.action === 'scroll' && command.payload.action.targetId === '__page__' || command.payload.action.action === 'key' && command.payload.action.targetId === '__active__' || command.payload.action.action !== 'key' && /^d\d{1,5}$/.test(command.payload.action.targetId)) &&
    typeof command.payload.action.targetRole === 'string' && command.payload.action.targetRole.length > 0 && command.payload.action.targetRole.length <= 40 &&
    typeof command.payload.action.targetLabel === 'string' && command.payload.action.targetLabel.length <= 180 &&
    ((command.payload.action.targetId === '__page__' || command.payload.action.targetId === '__active__') ? command.payload.action.targetRole === 'document' && command.payload.action.targetLabel === '' : command.payload.action.targetLabel.length > 0) &&
    (command.payload.action.value === undefined || typeof command.payload.action.value === 'string' && command.payload.action.value.length <= 2000);
  if (command.method === 'navigate') {
    if (!Object.keys(command.payload).every(k => ['tabId', 'url'].includes(k)) ||
        !Number.isInteger(command.payload.tabId) || typeof command.payload.url !== 'string' || command.payload.url.length > 2048) return false;
    try { const url = new URL(command.payload.url); return ['http:', 'https:'].includes(url.protocol) && !url.username && !url.password; }
    catch { return false; }
  }
  if (command.method === 'openTab') {
    if (Object.keys(command.payload).length !== 1 || typeof command.payload.url !== 'string' || command.payload.url.length > 2048) return false;
    try { const u = new URL(command.payload.url); return ['http:', 'https:'].includes(u.protocol) && !u.username && !u.password; }
    catch { return false; }
  }
  if (command.method === 'listTabs') return fixturePermissionValid && exclusionsValid &&
    Object.keys(command.payload).every(k => ['query', 'excludedDomains', 'sensitiveFixtureOrigin'].includes(k)) &&
    (command.payload.query === undefined || typeof command.payload.query === 'string' && command.payload.query.length <= 512);
  if (command.method === 'activateTab') return Object.keys(command.payload).length === 1 && Number.isInteger(command.payload.tabId);
  return Object.keys(command.payload).every(k => k === 'tabId') &&
    (command.payload.tabId === undefined || Number.isInteger(command.payload.tabId));
}
