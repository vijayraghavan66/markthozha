import test from 'node:test';
import assert from 'node:assert/strict';
import { Worker } from 'node:worker_threads';
import { fileURLToPath, pathToFileURL } from 'node:url';

test('native poll opens, navigates and refuses a non-active tab through the worker API', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  const script = `
    const { parentPort, workerData } = require('node:worker_threads');
    const event = () => { const listeners=[]; return { addListener(fn){listeners.push(fn)}, emit(v){for(const fn of listeners) fn(v)} }; };
    const commands = [
      { taskId:'task-1', commandId:'cmd-1', method:'openTab', payload:{url:'https://example.test/new'} },
      { taskId:'task-1', commandId:'cmd-2', method:'navigate', payload:{tabId:17,url:'https://example.test/next?secret=hidden'} },
      { taskId:'task-1', commandId:'cmd-3', method:'navigate', payload:{tabId:99,url:'https://other.test/'} }
    ];
    const completions = [], updates = [];
    let created = null, activeTabId = 1, currentURL = 'https://home.test/';
    const port = { onMessage:event(), onDisconnect:event(), postMessage(request) {
      let result;
      if (request.method === 'poll') {
        result = commands.length ? { command: commands.shift() } : { idle:true };
      } else if (request.method === 'complete') {
        completions.push(request.payload);
        if (completions.length === 3) parentPort.postMessage({ created, completions, updates });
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
      tabs: {
        async create(properties){ created=properties; activeTabId=17; currentURL=properties.url; return {id:17,active:true}; },
        async query(){ return [{id:activeTabId,active:true}]; },
        async update(id, properties){ updates.push({id,properties}); currentURL=properties.url; return {id,active:true,url:currentURL}; }
      },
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
  assert.deepEqual(result.updates, [{id:17,properties:{url:'https://example.test/next?secret=hidden'}}]);
  assert.deepEqual(result.completions[0], {
    taskId: 'task-1', commandId: 'cmd-1', ok: true,
    result: { confirmed: true, tabId: 17 }, clientID: '1'.repeat(32)
  });
  assert.deepEqual(result.completions[1], {
    taskId: 'task-1', commandId: 'cmd-2', ok: true,
    result: { dispatched:true, confirmed:true, url:'https://example.test/next', tabId:17 }, clientID:'1'.repeat(32)
  });
  assert.equal(result.completions[2].taskId, 'task-1');
  assert.equal(result.completions[2].commandId, 'cmd-3');
  assert.equal(result.completions[2].ok, false);
  assert.equal(result.completions[2].error.code, 'tab_not_authorized');
});

test('service worker reconnects its native port after disconnect', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  const script = `
    const { parentPort, workerData } = require('node:worker_threads');
    const event = () => { const listeners=[]; return { addListener(fn){listeners.push(fn)}, emit(v){for(const fn of listeners) fn(v)} }; };
    let connections=0, polls=0;
    const makePort = number => {
      const port={onMessage:event(),onDisconnect:event(),postMessage(request){
        if(request.method==='poll') {
          polls++;
          if(number===2 && polls>=2) parentPort.postMessage({connections,polls});
          setTimeout(()=>port.onMessage.emit({version:1,id:request.id,ok:true,result:{idle:true}}),0);
        }
      }};
      if(number===1) setTimeout(()=>port.onDisconnect.emit(),20);
      return port;
    };
    globalThis.chrome={
      storage:{local:{async get(){return {clientID:'2'.repeat(32)}},async set(){}}},
      runtime:{connectNative(){return makePort(++connections)},onStartup:event(),onInstalled:event(),onMessage:event(),sendMessage(){return Promise.resolve()},lastError:null}
    };
    import(workerData).catch(error=>parentPort.postMessage({fatal:String(error)}));
  `;
  const worker = new Worker(script, { eval: true, workerData: workerURL });
  const result = await new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('reconnect simulation timed out')), 3000);
    worker.once('message', message => { clearTimeout(timeout); resolve(message); });
    worker.once('error', reject);
  });
  await worker.terminate();
  assert.equal(result.fatal, undefined);
  assert.ok(result.connections >= 2, `connections=${result.connections}`);
  assert.ok(result.polls >= 2, `polls=${result.polls}`);
});
