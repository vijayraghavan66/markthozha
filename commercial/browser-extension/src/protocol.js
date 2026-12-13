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
