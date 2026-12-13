export const PROTOCOL_VERSION = 1;
export const MAX_TEXT = 160;
export const MAX_RESULTS = 80;
export const MAX_VISIBLE_TEXT = 12000;

export function makeRequest(method, payload = {}, id = crypto.randomUUID()) {
  if (typeof method !== 'string' || !/^[a-zA-Z][a-zA-Z0-9]{0,31}$/.test(method)) {
    throw new TypeError('Invalid method');
  }
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    throw new TypeError('Payload must be an object');
  }
  return { version: PROTOCOL_VERSION, id, method, payload };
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

export function validateBrowserCommand(command) {
  if (!command || typeof command !== 'object' || Array.isArray(command) ||
      typeof command.taskId !== 'string' || !/^[a-zA-Z0-9_-]{1,96}$/.test(command.taskId) ||
      typeof command.commandId !== 'string' || !/^[a-zA-Z0-9_-]{1,96}$/.test(command.commandId) ||
      !['observe', 'act', 'navigate', 'cancel'].includes(command.method) ||
      !command.payload || typeof command.payload !== 'object' || Array.isArray(command.payload)) return false;
  if (command.method === 'observe') return Object.keys(command.payload).every(k => ['tabId', 'query'].includes(k)) &&
    (command.payload.tabId === undefined || Number.isInteger(command.payload.tabId)) &&
    (command.payload.query === undefined || typeof command.payload.query === 'string');
  if (command.method === 'act') return Object.keys(command.payload).every(k => ['tabId', 'documentToken', 'action'].includes(k)) &&
    Number.isInteger(command.payload.tabId) && typeof command.payload.documentToken === 'string' &&
    command.payload.documentToken.length <= 80 && command.payload.action && typeof command.payload.action === 'object' &&
    !Array.isArray(command.payload.action) && Object.keys(command.payload.action).every(k => ['action', 'targetId', 'value'].includes(k)) &&
    ['click', 'fill', 'select', 'scroll'].includes(command.payload.action.action) &&
    typeof command.payload.action.targetId === 'string' &&
    (command.payload.action.action === 'scroll' && command.payload.action.targetId === '__page__' || /^d\d{1,5}$/.test(command.payload.action.targetId)) &&
    (command.payload.action.value === undefined || typeof command.payload.action.value === 'string' && command.payload.action.value.length <= 2000);
  if (command.method === 'navigate') {
    if (!Object.keys(command.payload).every(k => ['tabId', 'url'].includes(k)) ||
        !Number.isInteger(command.payload.tabId) || typeof command.payload.url !== 'string' || command.payload.url.length > 2048) return false;
    try { const url = new URL(command.payload.url); return ['http:', 'https:'].includes(url.protocol) && !url.username && !url.password; }
    catch { return false; }
  }
  return Object.keys(command.payload).every(k => k === 'tabId') &&
    (command.payload.tabId === undefined || Number.isInteger(command.payload.tabId));
}
