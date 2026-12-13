const $ = selector => document.querySelector(selector);
const errorBox = $('#error');

async function rpc(method, payload = {}) {
  const response = await chrome.runtime.sendMessage({ type: 'thozha.rpc', method, payload });
  if (!response?.ok) throw Object.assign(new Error(response?.error || 'Request failed'), { code: response?.code });
  return response.result;
}
function showError(error) { errorBox.textContent = `${error.message}${error.code ? ` (${error.code})` : ''}`; errorBox.hidden = false; }
function clearError() { errorBox.hidden = true; errorBox.textContent = ''; }

async function refreshStatus() {
  clearError();
  try {
    const status = await rpc('status');
    $('#connection').textContent = status?.paired ? `Paired · ${status.browser || 'Browser'}` : 'Not paired';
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
            const result = await rpc('clickActiveElement', { tabId: page.tabId, documentToken: page.documentToken,
              action: { action: 'click', targetId: element.id } });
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
