import test from 'node:test';
import assert from 'node:assert/strict';
import { Worker } from 'node:worker_threads';
import { fileURLToPath, pathToFileURL } from 'node:url';

test('native poll creates a permission-scoped new tab and completes the correlated command', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  const script = `
    const { parentPort, workerData } = require('node:worker_threads');
    const event = () => { const listeners=[]; return { addListener(fn){listeners.push(fn)}, emit(v){for(const fn of listeners) fn(v)} }; };
    let firstPoll = true, completion = null, created = null;
    const port = { onMessage:event(), onDisconnect:event(), postMessage(request) {
      let result;
      if (request.method === 'poll') {
        if (firstPoll) {
          firstPoll = false;
          result = { command: { taskId:'task-1', commandId:'cmd-1', method:'openTab', payload:{url:'https://example.test/new'} } };
        } else result = { idle:true };
      } else if (request.method === 'complete') {
        completion = request.payload;
        parentPort.postMessage({ created, completion });
        result = { accepted:true };
      } else result = {};
      setTimeout(() => port.onMessage.emit({version:1,id:request.id,ok:true,result}), 0);
    }};
    globalThis.chrome = {
      storage: { local: { async get(){ return {clientID:'1'.repeat(32)} }, async set(){} } },
      runtime: {
        connectNative(){ return port },
        onStartup:event(), onInstalled:event(), onMessage:event(),
        sendMessage(){ return Promise.resolve() }, lastError:null
      },
      tabs: { async create(properties){ created=properties; return {id:17,active:true}; } },
      permissions: { async contains(){ return false; } }
    };
    import(workerData).catch(error => parentPort.postMessage({ fatal:String(error) }));
  `;
  const worker = new Worker(script, { eval: true, workerData: workerURL });
  const result = await new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('service worker simulation timed out')), 3000);
    worker.once('message', message => { clearTimeout(timeout); resolve(message); });
    worker.once('error', reject);
  });
  await worker.terminate();
  assert.equal(result.fatal, undefined);
  assert.deepEqual(result.created, { url: 'https://example.test/new', active: true });
  assert.deepEqual(result.completion, {
    taskId: 'task-1', commandId: 'cmd-1', ok: true,
    result: { confirmed: true, tabId: 17 }, clientID: '1'.repeat(32)
  });
});
