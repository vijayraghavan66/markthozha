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
    $('#connection').textContent = status?.paired ? `Paired · ${status.browser || 'Chrome'}` : 'Not paired';
  } catch (error) {
    $('#connection').textContent = 'Native Thozha companion unavailable'; showError(error);
  }
}

let activeTaskId = null;
chrome.runtime.onMessage.addListener(message => {
  if (message?.type !== 'thozha.task') return;
  if (typeof message.taskId === 'string') activeTaskId = message.taskId;
  const detail = typeof message.message === 'string' ? ` · ${message.message.slice(0, 160)}` : '';
  $('#task-status').textContent = `${message.state || 'Working'}${message.method ? ` · ${message.method}` : ''}${detail}`;
  $('#cancel-task').disabled = !activeTaskId || ['completed','failed','cancelled'].includes(message.state);
});

$('#cancel-task').addEventListener('click', async () => {
  if (!activeTaskId) return;
  try {
    await rpc('taskControl', { taskId: activeTaskId, action: 'cancel' });
    $('#task-status').textContent = 'Cancellation requested';
  } catch (error) { showError(error); }
});

$('#refresh').addEventListener('click', refreshStatus);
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
