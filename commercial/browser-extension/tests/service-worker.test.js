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
        getManifest(){ return { version:'0.1.7' } },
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
    result: { confirmed: true, tabId: 17 }, clientID: '1'.repeat(32), extensionVersion:'0.1.7'
  });
  assert.deepEqual(result.completions[1], {
    taskId: 'task-1', commandId: 'cmd-2', ok: true,
    result: { dispatched:true, confirmed:true, url:'https://example.test/next', tabId:17 }, clientID:'1'.repeat(32), extensionVersion:'0.1.7'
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
      runtime:{getManifest(){return{version:'0.1.7'}},connectNative(){return makePort(++connections)},onStartup:event(),onInstalled:event(),onMessage:event(),sendMessage(){return Promise.resolve()},lastError:null}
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

test('mocked browser APIs gate page observation and correlate a scoped action', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  async function run(allowSite) {
    const commands = [
      { taskId:'fixture-task', commandId:'observe-1', method:'observe', payload:{query:'Toggle fixture',sensitiveFixtureOrigin:'http://127.0.0.1:18766'} },
      ...(allowSite ? [{ taskId:'fixture-task', commandId:'act-1', method:'act', payload:{tabId:17,documentToken:'doc-fixture',observationToken:'obs-fixture',sensitiveFixtureOrigin:'http://127.0.0.1:18766',action:{action:'click',targetId:'d0',targetRole:'button',targetLabel:'Toggle fixture'}} }] : [])
    ];
    const script = `
      const { parentPort, workerData } = require('node:worker_threads');
      const event=()=>{const listeners=[];return{addListener(fn){listeners.push(fn)},emit(v){for(const fn of listeners)fn(v)}}};
      const commands=workerData.commands, completions=[], injected=[], messages=[];
      const port={onMessage:event(),onDisconnect:event(),postMessage(request){
        let result={};
        if(request.method==='poll') result=commands.length?{command:commands.shift()}:{idle:true};
        if(request.method==='complete'){
          completions.push(request.payload);
          if(completions.length===workerData.expected) parentPort.postMessage({completions,injected,messages});
        }
        setTimeout(()=>port.onMessage.emit({version:1,id:request.id,ok:true,result}),0);
      }};
      globalThis.chrome={
        storage:{local:{async get(){return{clientID:'3'.repeat(32)}},async set(){}}},
        runtime:{getManifest(){return{version:'0.1.7'}},connectNative(){return port},onStartup:event(),onInstalled:event(),onMessage:event(),sendMessage(){return Promise.resolve()},lastError:null},
        permissions:{async contains(){return true}},
        tabs:{async query(){return[{id:17,active:true,url:'http://127.0.0.1:18766/'}]},async sendMessage(id,message){
          messages.push({id,message});
          return message.type==='thozha.observe.v2'
            ? {ok:true,result:{documentToken:'doc-fixture',observationToken:'obs-fixture',title:'Thozha Disposable Browser Fixture',url:'http://127.0.0.1:18766/',text:'State: ready\\nToggle fixture',elements:[{id:'d0',role:'button',label:'Toggle fixture'}]}}
            : {ok:true,result:{stateChanged:true}};
        }},
        scripting:{async executeScript(details){
          injected.push(details);
          if(!workerData.allowSite) throw new Error('Cannot access contents of url "http://127.0.0.1:18766/private?secret=redact"');
          return [{}];
        }}
      };
      import(workerData.workerURL).catch(error=>parentPort.postMessage({fatal:String(error)}));
    `;
    const worker=new Worker(script,{eval:true,workerData:{workerURL,commands,allowSite,expected:commands.length}});
    const result=await new Promise((resolve,reject)=>{
      const timeout=setTimeout(()=>reject(new Error('browser API simulation timed out')),3000);
      worker.once('message',message=>{clearTimeout(timeout);resolve(message)}); worker.once('error',reject);
    });
    await worker.terminate();
    return result;
  }

  const denied=await run(false);
  assert.equal(denied.completions[0].ok,false);
  assert.equal(denied.completions[0].error.code,'permission_unavailable');
  assert.doesNotMatch(denied.completions[0].error.message,/127\.0\.0\.1|secret|private/);
  assert.equal(denied.messages.length,0);

  const allowed=await run(true);
  assert.equal(allowed.completions[0].ok,true);
  assert.equal(allowed.completions[0].result.documentToken,'doc-fixture');
  assert.equal(allowed.completions[1].ok,true);
  assert.deepEqual(allowed.completions[1].result,{stateChanged:true});
  assert.deepEqual(allowed.injected,[{target:{tabId:17},files:['src/content.js']}]);
  assert.deepEqual(allowed.messages.map(row=>row.message.type),['thozha.observe.v2','thozha.act.v2']);
});

test('sensitive and user-excluded sites are blocked before page injection or DOM collection', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  async function run(url, title, excludedDomains = []) {
    const command = { taskId:'privacy-task', commandId:'observe-private', method:'observe', payload:{query:'summarize page', ...(excludedDomains.length ? {excludedDomains} : {})} };
    const script = `
      const { parentPort, workerData } = require('node:worker_threads');
      const event=()=>{const listeners=[];return{addListener(fn){listeners.push(fn)},emit(v){for(const fn of listeners)fn(v)}}};
      let commands=[workerData.command], injections=0, messages=0, completion;
      const port={onMessage:event(),onDisconnect:event(),postMessage(request){
        let result={}; if(request.method==='poll') result=commands.length?{command:commands.shift()}:{idle:true};
        if(request.method==='complete'){completion=request.payload; parentPort.postMessage({completion,injections,messages}); result={accepted:true};}
        setTimeout(()=>port.onMessage.emit({version:1,id:request.id,ok:true,result}),0);
      }};
      globalThis.chrome={
        storage:{local:{async get(){return{clientID:'7'.repeat(32)}},async set(){}}},
        runtime:{getManifest(){return{version:'0.1.7'}},connectNative(){return port},onStartup:event(),onInstalled:event(),onMessage:event(),sendMessage(){return Promise.resolve()},lastError:null},
        permissions:{async contains(){return true}},
        tabs:{async query(){return[{id:41,active:true,url:workerData.url,title:workerData.title}]},async sendMessage(){messages++;return{ok:true,result:{text:'PRIVATE DATA'}}}},
        scripting:{async executeScript(){injections++;return[{}]}}
      };
      import(workerData.workerURL).catch(error=>parentPort.postMessage({fatal:String(error)}));
    `;
    const worker = new Worker(script,{eval:true,workerData:{workerURL,command,url,title}});
    const result = await new Promise((resolve,reject)=>{
      const timeout=setTimeout(()=>reject(new Error('privacy simulation timed out')),3000);
      worker.once('message',message=>{clearTimeout(timeout);resolve(message)}); worker.once('error',reject);
    });
    await worker.terminate();
    return result;
  }

  for (const sample of [
    await run('https://cliq.zoho.com/client/', 'Chats'),
    await run('https://example.test/account/', 'Workspace', ['example.test'])
  ]) {
    assert.equal(sample.fatal, undefined);
    assert.equal(sample.completion.ok, false);
    assert.equal(sample.completion.error.code, 'sensitive_site');
    assert.doesNotMatch(sample.completion.error.message, /zoho|example\.test|client|account/);
    assert.equal(sample.injections, 0);
    assert.equal(sample.messages, 0);
  }
});

test('named-tab objectives query metadata only and never observe the unrelated active page', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  const script = `
    const { parentPort, workerData } = require('node:worker_threads');
    const event=()=>{const listeners=[];return{addListener(fn){listeners.push(fn)},emit(v){for(const fn of listeners)fn(v)}}};
    const queries=[], injections=[], messages=[], commands=[{taskId:'tabs-task',commandId:'observe',method:'observe',payload:{tabId:1,query:'Switch to the Invoice tab',includeTabs:true,sensitiveFixtureOrigin:'http://127.0.0.1:18766'}}], completions=[];
    const active={id:1,active:true,index:2,title:'Current fixture page',url:'http://127.0.0.1:18766/'};
    const target={id:3,active:false,index:4,title:'Invoice dashboard',url:'http://127.0.0.1:18766/invoices?customer=private'};
    const port={onMessage:event(),onDisconnect:event(),postMessage(request){
      let result={}; if(request.method==='poll') result=commands.length?{command:commands.shift()}:{idle:true};
      if(request.method==='complete'){ completions.push(request.payload); parentPort.postMessage({queries,injections,messages,completions}); result={accepted:true}; }
      setTimeout(()=>port.onMessage.emit({version:1,id:request.id,ok:true,result}),0);
    }};
    globalThis.chrome={
      storage:{local:{async get(){return{clientID:'6'.repeat(32)}},async set(){}}},
      runtime:{getManifest(){return{version:'0.1.7'}},connectNative(){return port},onStartup:event(),onInstalled:event(),onMessage:event(),sendMessage(){return Promise.resolve()},lastError:null},
      permissions:{async contains(){return true}},
      tabs:{async query(options){queries.push(options); if(options.active)return[active]; if(options.title==='*invoice*')return[target]; if(options.currentWindow&&!options.title)return[{...active,title:'Current fixture page'},{...target,title:'Invoice dashboard'}, {id:9,title:'Unrelated work tab',url:'https://private.example/'}]; return[];},async sendMessage(_id,message){messages.push(message.type);return message.type==='thozha.observe.v2'?{ok:true,result:{documentToken:'doc',observationToken:'obs',title:active.title,url:active.url,text:'Visible page',elements:[]}}:{ok:true,result:{}}}},
      scripting:{async executeScript(){injections.push(true);return[{}]}}
    };
    import(workerData).catch(error=>parentPort.postMessage({fatal:String(error)}));
  `;
  const worker = new Worker(script, { eval: true, workerData: workerURL });
  const result = await new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('tab scope simulation timed out')), 3000);
    worker.once('message', message => { clearTimeout(timeout); resolve(message); }); worker.once('error', reject);
  });
  await worker.terminate();
  assert.equal(result.fatal, undefined);
  assert.deepEqual(result.queries.filter(q => q.title), [{currentWindow:true,title:'*invoice*'}]);
  assert.equal(result.queries.some(q => q.active), false);
  const tabs = result.completions[0].result.tabs;
  assert.deepEqual(tabs.map(tab => tab.title), ['Invoice dashboard']);
  assert.equal(JSON.stringify(tabs).includes('private.example'), false);
  assert.equal(JSON.stringify(tabs).includes('customer=private'), false);
  assert.equal(result.injections.length, 0);
  assert.equal(result.messages.length, 0);
  assert.equal('title' in result.completions[0].result, false);
  assert.equal('text' in result.completions[0].result, false);
});

test('sensitive tab metadata is filtered before the native boundary', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  const script = `
    const { parentPort, workerData } = require('node:worker_threads');
    const event=()=>{const listeners=[];return{addListener(fn){listeners.push(fn)},emit(v){for(const fn of listeners)fn(v)}}};
    const commands=[{taskId:'tabs-private',commandId:'observe-private',method:'observe',payload:{query:'Show all tabs',includeTabs:true,excludedDomains:['private.example']}}], completions=[];
    const active={id:1,active:true,index:0,title:'Current page',url:'https://example.test/'};
    const port={onMessage:event(),onDisconnect:event(),postMessage(request){
      let result={}; if(request.method==='poll') result=commands.length?{command:commands.shift()}:{idle:true};
      if(request.method==='complete'){completions.push(request.payload);parentPort.postMessage({completions});result={accepted:true};}
      setTimeout(()=>port.onMessage.emit({version:1,id:request.id,ok:true,result}),0);
    }};
    globalThis.chrome={storage:{local:{async get(){return{clientID:'7'.repeat(32)}},async set(){}}},
      runtime:{getManifest(){return{version:'0.1.7'}},connectNative(){return port},onStartup:event(),onInstalled:event(),onMessage:event(),sendMessage(){return Promise.resolve()},lastError:null},
      permissions:{async contains(){return true}},
      tabs:{async query(options){if(options.active)return[active];if(options.currentWindow)return[active,{id:2,index:1,title:'Zoho Cliq conversations',url:'https://cliq.zoho.com/client/'},{id:3,index:2,title:'Personal mail',url:'https://mail.google.com/mail/u/0/'},{id:4,index:3,title:'Private case',url:'https://private.example/cases/1'}];return[];},
        async sendMessage(_id,message){return message.type==='thozha.observe.v2'?{ok:true,result:{documentToken:'doc',observationToken:'obs',title:active.title,url:active.url,text:'Visible',elements:[]}}:{ok:true,result:{}}}},
      scripting:{async executeScript(){return[{}]}}
    };
    import(workerData).catch(error=>parentPort.postMessage({fatal:String(error)}));
  `;
  const worker = new Worker(script, { eval: true, workerData: workerURL });
  const result = await new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('sensitive tab filtering timed out')), 3000);
    worker.once('message', message => { clearTimeout(timeout); resolve(message); }); worker.once('error', reject);
  });
  await worker.terminate();
  assert.equal(result.fatal, undefined);
  const tabs = result.completions[0].result.tabs;
  assert.deepEqual(tabs.map(tab => tab.title), ['Current page']);
  assert.equal(JSON.stringify(tabs).includes('Zoho'), false);
  assert.equal(JSON.stringify(tabs).includes('mail.google'), false);
  assert.equal(JSON.stringify(tabs).includes('private.example'), false);
});

test('cancellation blocks queued work and separate task IDs keep independent results', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  const script = `
    const { parentPort, workerData } = require('node:worker_threads');
    const event=()=>{const listeners=[];return{addListener(fn){listeners.push(fn)},emit(v){for(const fn of listeners)fn(v)}}};
    const commands=[
      {taskId:'cancelled-task',commandId:'cancel-1',method:'cancel',payload:{}},
      {taskId:'cancelled-task',commandId:'observe-after-cancel',method:'observe',payload:{}},
      {taskId:'task-a',commandId:'open-a',method:'openTab',payload:{url:'http://127.0.0.1:18766/'}},
      {taskId:'task-b',commandId:'open-b',method:'openTab',payload:{url:'http://127.0.0.1:18766/'}}
    ], completions=[], created=[];
    const port={onMessage:event(),onDisconnect:event(),postMessage(request){
      let result={};
      if(request.method==='poll') result=commands.length?{command:commands.shift()}:{idle:true};
      if(request.method==='complete'){
        completions.push(request.payload);
        if(completions.length===4) parentPort.postMessage({completions,created});
      }
      setTimeout(()=>port.onMessage.emit({version:1,id:request.id,ok:true,result}),0);
    }};
    globalThis.chrome={
      storage:{local:{async get(){return{clientID:'4'.repeat(32)}},async set(){}}},
      runtime:{getManifest(){return{version:'0.1.7'}},connectNative(){return port},onStartup:event(),onInstalled:event(),onMessage:event(),sendMessage(){return Promise.resolve()},lastError:null},
      tabs:{async create(options){created.push(options);return{id:30+created.length,active:true}}}
    };
    import(workerData).catch(error=>parentPort.postMessage({fatal:String(error)}));
  `;
  const worker=new Worker(script,{eval:true,workerData:workerURL});
  const result=await new Promise((resolve,reject)=>{
    const timeout=setTimeout(()=>reject(new Error('cancellation simulation timed out')),3000);
    worker.once('message',message=>{clearTimeout(timeout);resolve(message)}); worker.once('error',reject);
  });
  await worker.terminate();
  assert.equal(result.fatal,undefined);
  assert.deepEqual(result.completions.map(row=>[row.taskId,row.commandId,row.ok]),[
    ['cancelled-task','cancel-1',true],['cancelled-task','observe-after-cancel',false],['task-a','open-a',true],['task-b','open-b',true]
  ]);
  assert.equal(result.completions[0].result.cancelled,true);
  // Protocol v2: work for a cancelled task is reported as cancelled-before-execution, never silently dropped.
  assert.equal(result.completions[1].error.code,'cancelled');
  assert.equal(result.created.length,2);
});

test('native task progress is forwarded without exposing objective or page text', async () => {
  const workerURL = pathToFileURL(fileURLToPath(new URL('../src/service-worker.js', import.meta.url))).href;
  const script = `
    const { parentPort, workerData } = require('node:worker_threads');
    const event=()=>{const listeners=[];return{addListener(fn){listeners.push(fn)},emit(value){for(const fn of listeners)fn(value)}}};
    const port={onMessage:event(),onDisconnect:event(),postMessage(request){
      const result=request.method==='poll'?{progress:{taskId:'task-progress',state:'running',message:'Working in the authorized tab',objective:'private objective',pageText:'private page'}}:{};
      setTimeout(()=>port.onMessage.emit({version:1,id:request.id,ok:true,result}),0);
    }};
    globalThis.chrome={
      storage:{local:{async get(){return{clientID:'5'.repeat(32)}},async set(){}}},
      runtime:{getManifest(){return{version:'0.1.7'}},connectNative(){return port},onStartup:event(),onInstalled:event(),onMessage:event(),sendMessage(message){
        if(message?.type==='thozha.task') parentPort.postMessage(message);
        return Promise.resolve();
      },lastError:null}
    };
    import(workerData).catch(error=>parentPort.postMessage({fatal:String(error)}));
  `;
  const worker=new Worker(script,{eval:true,workerData:workerURL});
  const progress=await new Promise((resolve,reject)=>{
    const timeout=setTimeout(()=>reject(new Error('progress relay simulation timed out')),2000);
    worker.once('message',message=>{clearTimeout(timeout);resolve(message)}); worker.once('error',reject);
  });
  await worker.terminate();
  assert.deepEqual(progress,{type:'thozha.task',taskId:'task-progress',state:'running',message:'Working in the authorized tab'});
});
