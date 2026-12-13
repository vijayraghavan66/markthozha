import { makeRequest, parseResponse, cleanText } from './protocol.js';

const HOST = 'com.vijayraghavan.thozha';
const ACTIONS = new Set(['click', 'fill', 'select', 'scroll']);

async function nativeCall(method, payload = {}) {
  const request = makeRequest(method, payload);
  let response;
  try { response = await chrome.runtime.sendNativeMessage(HOST, request); }
  catch (error) { throw Object.assign(new Error('Thozha native companion is unavailable'), { code: 'disconnected' }); }
  return parseResponse(response, request.id);
}

async function activeTab() {
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!tab?.id) throw Object.assign(new Error('No active browser tab'), { code: 'no_active_tab' });
  return tab;
}

async function injectAndObserve(tabId, query) {
  await chrome.scripting.executeScript({ target: { tabId }, files: ['src/content.js'] });
  const reply = await chrome.tabs.sendMessage(tabId, { type: 'thozha.observe', query: cleanText(query, 80) });
  if (!reply?.ok) throw Object.assign(new Error(reply?.error || 'Page observation failed'), { code: 'observe_failed' });
  return { ...reply.result, tabId };
}

async function executeTabMethod(method, payload) {
  const tab = await activeTab(); // activeTab grant is tied to the user's popup gesture
  if (method === 'observe') {
    if (payload.query !== undefined && typeof payload.query !== 'string') throw new Error('Invalid observation query');
    return injectAndObserve(tab.id, payload.query);
  }
  if (method === 'act') {
    if (!Number.isInteger(payload.tabId) || payload.tabId !== tab.id ||
        typeof payload.documentToken !== 'string' || payload.documentToken.length > 80 ||
        !payload.action || typeof payload.action !== 'object' || Array.isArray(payload.action) ||
        !ACTIONS.has(payload.action.action) || typeof payload.action.targetId !== 'string' ||
        !/^d\d{1,5}$/.test(payload.action.targetId) ||
        (payload.action.value !== undefined && (typeof payload.action.value !== 'string' || payload.action.value.length > 2000))) {
      throw Object.assign(new Error('Invalid browser action request'), { code: 'invalid_request' });
    }
    const reply = await chrome.tabs.sendMessage(tab.id, { type: 'thozha.act', payload: { ...payload.action, documentToken: payload.documentToken } });
    if (!reply?.ok) throw Object.assign(new Error(reply?.error || 'Browser action failed'), { code: 'action_failed' });
    return reply.result;
  }
  throw Object.assign(new Error('Unsupported request'), { code: 'unsupported' });
}

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type !== 'thozha.rpc') return;
  (async () => {
    try {
      const { method, payload = {} } = message;
      let result;
      if (method === 'observe' || method === 'act') result = await executeTabMethod(method, payload);
      else result = await nativeCall(method, payload);
      sendResponse({ ok: true, result });
    } catch (error) {
      sendResponse({ ok: false, error: cleanText(error.message, 240), code: error.code || 'failed' });
    }
  })();
  return true;
});

chrome.runtime.onInstalled.addListener(() => {
  chrome.storage.local.set({ protocolVersion: 1 });
});
