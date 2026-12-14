import { sitePermissionPattern } from '../src/protocol.js';

const $ = selector => document.querySelector(selector);
const errorBox = $('#error');
let currentSitePattern = null;
let currentSiteHost = null;

async function rpc(method, payload = {}) {
  const response = await chrome.runtime.sendMessage({ type: 'thozha.rpc', method, payload });
  if (!response?.ok) throw Object.assign(new Error(response?.error || 'Request failed'), { code: response?.code });
  return response.result;
}
function showError(error) { errorBox.textContent = `${error.message}${error.code ? ` (${error.code})` : ''}`; errorBox.hidden = false; }
function clearError() { errorBox.hidden = true; errorBox.textContent = ''; }

async function refreshStatus() {
  clearError();
  const localVersion = chrome.runtime.getManifest().version;
  $('#extension-version').textContent = `v${localVersion}`;
  try {
    const status = await rpc('status');
    const confirmedVersion = typeof status?.extensionVersion === 'string' ? ` · Native confirmed v${status.extensionVersion}` : '';
    $('#connection').textContent = status?.paired ? `Paired · ${status.browser || 'Browser'}${confirmedVersion}` : `Not paired${confirmedVersion}`;
  } catch (error) {
    $('#connection').textContent = 'Native Thozha companion unavailable'; showError(error);
  }
}

let activeTaskId = null;
let activeTaskState = null;
chrome.runtime.onMessage.addListener(message => {
  if (message?.type !== 'thozha.task') return;
  if (typeof message.taskId === 'string') activeTaskId = message.taskId;
  if (typeof message.state === 'string') activeTaskState = message.state;
  const detail = typeof message.message === 'string' ? ` · ${message.message.slice(0, 160)}` : '';
  $('#task-status').textContent = `${message.state || 'Working'}${message.method ? ` · ${message.method}` : ''}${detail}`;
  $('#cancel-task').disabled = !activeTaskId || ['done','unverified','completed','failed','cancelled','interrupted'].includes(message.state);
  $('#pause-task').disabled = !activeTaskId || activeTaskState !== 'running';
  $('#resume-task').disabled = !activeTaskId || activeTaskState !== 'paused';
});

async function controlTask(action) {
  if (!activeTaskId) return;
  try { await rpc('taskControl', { taskId: activeTaskId, action }); $('#task-status').textContent = `${action} requested`; }
  catch (error) { showError(error); }
}
$('#pause-task').addEventListener('click', () => controlTask('pause'));
$('#resume-task').addEventListener('click', () => controlTask('resume'));

$('#cancel-task').addEventListener('click', async () => {
  if (!activeTaskId) return;
  try {
    await rpc('taskControl', { taskId: activeTaskId, action: 'cancel' });
    $('#task-status').textContent = 'Cancellation requested';
  } catch (error) { showError(error); }
});

$('#refresh').addEventListener('click', refreshStatus);
async function loadCurrentSiteAccess() {
  const status = $('#site-access-status'), button = $('#allow-current-site');
  try {
    // The action popup is user-invoked; read only the current tab's URL under
    // activeTab, without requesting the optional tabs permission.
    const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
    currentSitePattern = sitePermissionPattern(tab?.url || '');
    if (!currentSitePattern) { status.textContent = 'Open an HTTP(S) page to grant per-site access.'; button.disabled = true; return; }
    currentSiteHost = new URL(tab.url).host;
    const allowed = await chrome.permissions.contains({ origins: [currentSitePattern] });
    status.textContent = allowed ? `Site access is allowed for ${currentSiteHost}.` : `Thozha can read only ${currentSiteHost} after you choose Allow.`;
    button.textContent = allowed ? 'Site allowed' : 'Allow current site';
    button.disabled = allowed;
  } catch {
    currentSitePattern = null; currentSiteHost = null;
    status.textContent = 'Current site permission status is unavailable.'; button.disabled = true;
  }
}
$('#allow-current-site').addEventListener('click', async () => {
  clearError();
  if (!currentSitePattern || !currentSiteHost) { showError(new Error('Open the local fixture page first.')); return; }
  try {
    // Request directly in the click handler to preserve the user-gesture grant.
    const granted = await chrome.permissions.request({ origins: [currentSitePattern] });
    const status = $('#site-access-status'), button = $('#allow-current-site');
    status.textContent = granted ? `Site access is allowed for ${currentSiteHost}.` : `No access was granted for ${currentSiteHost}.`;
    button.textContent = granted ? 'Site allowed' : 'Allow current site';
    button.disabled = Boolean(granted);
  } catch (error) { showError(error); }
});
void loadCurrentSiteAccess();
$('#list-tabs').addEventListener('click', async () => {
  clearError(); $('#tabs').replaceChildren();
  try {
    const permission = await chrome.permissions.request({ permissions: ['tabs'] });
    if (!permission) { showError(Object.assign(new Error('Tab listing permission was not granted'), { code: 'permission_unavailable' })); return; }
    const result = await rpc('listTabs');
    for (const tab of result?.tabs || []) {
      const row = document.createElement('li');
      const label = document.createElement('span');
      label.textContent = `${tab.active ? 'Active · ' : ''}${tab.title} ${tab.url || ''}`;
      row.append(label);
      const activate = document.createElement('button'); activate.className = 'secondary'; activate.textContent = 'Switch';
      activate.disabled = !Number.isInteger(tab.tabId) || Boolean(tab.active);
      activate.addEventListener('click', async () => {
        try { await rpc('activateTab', { tabId: tab.tabId }); activate.textContent = 'Switched'; activate.disabled = true; }
        catch (error) { showError(error); }
      });
      row.append(activate);
      try {
        const url = new URL(tab.url);
        if (['http:', 'https:'].includes(url.protocol)) {
          const originPermission = `${url.origin}/*`;
          const allowed = await chrome.permissions.contains({ origins: [originPermission] });
          const siteButton = document.createElement('button'); siteButton.className = 'secondary';
          siteButton.textContent = allowed ? 'Revoke site access' : 'Allow this site';
          siteButton.addEventListener('click', async () => {
            try {
              const changed = allowed
                ? await chrome.permissions.remove({ origins: [originPermission] })
                : await chrome.permissions.request({ origins: [originPermission] });
              siteButton.textContent = changed ? (allowed ? 'Access revoked' : 'Site allowed') : 'No change';
              siteButton.disabled = true;
            } catch (error) { showError(error); }
          });
          row.append(siteButton);
        }
      } catch {}
      $('#tabs').append(row);
    }
  } catch (error) { showError(error); }
});
$('#pair-form').addEventListener('submit', async event => {
  event.preventDefault(); clearError();
  try {
    const code = $('#pair-code').value.trim();
    const result = await rpc('pair', { code });
    $('#pair-code').value = '';
    $('#connection').textContent = result?.paired ? 'Paired with Thozha' : 'Pairing request sent';
  } catch (error) { showError(error); }
});

$('#observe').addEventListener('click', async () => {
  clearError(); $('#elements').replaceChildren(); $('#page-text').textContent = '';
  try {
    const page = await rpc('inspectActiveTab', {});
    $('#page-title').textContent = page.title || 'Untitled page';
    $('#page-url').textContent = page.url || '';
    $('#page-text').textContent = page.text || '';
    for (const element of page.elements || []) {
      const item = document.createElement('li');
      const label = document.createElement('span'); label.textContent = element.label;
      const role = document.createElement('small'); role.textContent = element.role;
      item.append(label, role);
      if (element.disabled) { const state = document.createElement('small'); state.textContent = 'Disabled'; item.append(state); }
      if (!element.disabled && ['button','link','menuitem','option','checkbox','radio'].includes(element.role)) {
        const button = document.createElement('button'); button.className = 'secondary'; button.textContent = 'Click';
        button.addEventListener('click', async () => {
          try {
            // Explicit user click authorizes this single action. The native app
            // remains the authority for model-driven objectives and approval.
            const result = await rpc('clickActiveElement', {
              tabId: page.tabId, documentToken: page.documentToken, observationToken: page.observationToken,
              action: { action: 'click', targetId: element.id, targetRole: element.role, targetLabel: element.label }
            });
            button.textContent = result?.stateChanged ? 'State changed' : 'Dispatched; unverified';
            button.disabled = true;
          } catch (error) { showError(error); }
        });
        item.append(button);
      }
      $('#elements').append(item);
    }
  } catch (error) { showError(error); }
});

refreshStatus();
