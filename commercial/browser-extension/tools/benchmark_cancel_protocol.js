#!/usr/bin/env node
// Isolated protocol benchmark: runs the production service worker in a mocked Chrome Worker.
// The only delayed operations are synthetic API promises; no browser or network is opened.
import { Worker } from 'node:worker_threads';
import { pathToFileURL } from 'node:url';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const workerURL = pathToFileURL(path.resolve(process.argv[2] || path.join(here, '../src/service-worker.js'))).href;
const controlPriority = (process.argv[3] || 'current') === 'current';
const N = Number(process.env.THozha_CANCEL_SAMPLES || 20);
const DELAY_MS = 350;

const workerSource = `
const { parentPort, workerData } = require('node:worker_threads');
const { performance } = require('node:perf_hooks');
const ev = () => { const ls=[]; return { addListener(f){ls.push(f)}, emit(v){for(const f of ls)f(v)} }; };
const commands=[{taskId:'bench-task',commandId:'nav-1',method:'navigate',payload:{tabId:7,url:'https://fixture.invalid/next'}},
  ...(workerData.duplicate?[{taskId:'bench-task',commandId:'nav-dup',method:'navigate',payload:{tabId:7,url:'https://fixture.invalid/next'}}]:[])];
const completions=[], pollNs=[], updates=[]; let cancelAt=null, activeAt=null, cancelAckAt=null, active=false;
const port={onMessage:ev(),onDisconnect:ev(),postMessage(req){
  let result={};
  if(req.method==='poll'){
    pollNs.push(process.hrtime.bigint().toString());
    let index=0;
    if(active&&workerData.controlPriority) index=commands.findIndex(c=>c.method==='cancel');
    else if(active) index=-1;
    if(index>=0&&commands.length) result={command:commands.splice(index,1)[0]};
    else result=active?{idle:true,busy:true}:{idle:true};
  }else if(req.method==='complete'){
    completions.push(req.payload);
    if(req.payload.commandId==='cancel-1') cancelAckAt=process.hrtime.bigint().toString();
    if(['nav-1','nav-dup'].includes(req.payload.commandId)) active=false;
    const allDone=completions.some(x=>x.commandId==='nav-1')&&completions.some(x=>x.commandId==='cancel-1')&&
      (!workerData.duplicate||completions.some(x=>x.commandId==='nav-dup'));
    if(allDone){
      const elapsed=performance.eventLoopUtilization(workerData.eluStart);
      parentPort.postMessage({done:true,completions,pollNs,updates,cancelAt:cancelAt?.toString(),cancelAckAt,
        activeAt:activeAt?.toString(),workerELU:elapsed.utilization});
    }
    result={accepted:true};
  }
  setTimeout(()=>port.onMessage.emit({version:1,id:req.id,ok:true,result}),0);
}};
globalThis.chrome={
 storage:{local:{async get(){return{clientID:'1'.repeat(32)}},async set(){}}},
 runtime:{getManifest(){return{version:'0.1.7'}},connectNative(){return port},onStartup:ev(),onInstalled:ev(),onMessage:ev(),sendMessage(){return Promise.resolve()},lastError:null},
 tabs:{
  async query(){
    if(workerData.phase==='pre_commit'){
      active=true; activeAt=process.hrtime.bigint(); parentPort.postMessage({event:'active-window',at:activeAt.toString()});
      await new Promise(resolve=>setTimeout(resolve,workerData.delay));
    }
    return[{id:7,active:true,url:'https://fixture.invalid/',title:'Fixture'}];
  },
  async update(id,properties){
    updates.push({id,properties});
    if(workerData.phase==='post_commit'){
      active=true; activeAt=process.hrtime.bigint(); parentPort.postMessage({event:'active-window',at:activeAt.toString()});
      await new Promise(resolve=>setTimeout(resolve,workerData.delay));
    }
    return{id,active:true,url:properties.url};
  }
 }, permissions:{async contains(){return true}}
};
parentPort.on('message',m=>{if(m?.type==='cancel'){
  cancelAt=BigInt(m.at);
  const cancel={taskId:'bench-task',commandId:'cancel-1',method:'cancel',payload:{}};
  if(workerData.controlPriority) commands.unshift(cancel); else commands.push(cancel);
}});
workerData.eluStart=performance.eventLoopUtilization();
import(workerData.workerURL).catch(error=>parentPort.postMessage({fatal:String(error)}));
`;

function percentile(values,p){const x=[...values].sort((a,b)=>a-b);return x.length?x[Math.min(x.length-1,Math.ceil(x.length*p)-1)]:0;}

async function one(phase,duplicate=false){
  const worker=new Worker(workerSource,{eval:true,workerData:{workerURL,phase,delay:DELAY_MS,duplicate,controlPriority}});
  return new Promise((resolve,reject)=>{
    let sent=false;
    const timeout=setTimeout(()=>{worker.terminate();reject(new Error(`${phase} cancellation simulation timed out`));},3000);
    worker.on('message',message=>{
      if(message.event==='active-window'&&!sent){sent=true;worker.postMessage({type:'cancel',at:process.hrtime.bigint().toString()});return;}
      if(message.fatal){clearTimeout(timeout);worker.terminate();reject(new Error(message.fatal));return;}
      if(message.done){
        clearTimeout(timeout); worker.terminate();
        const ack=message.completions.find(x=>x.commandId==='cancel-1');
        const action=message.completions.find(x=>x.commandId==='nav-1');
        const duplicateAction=message.completions.find(x=>x.commandId==='nav-dup');
        const deltaMS=Number(BigInt(message.cancelAckAt)-BigInt(message.cancelAt))/1e6;
        const activeStart=BigInt(message.activeAt);
        const end=BigInt(message.cancelAckAt);
        const polls=message.pollNs.map(BigInt).filter(t=>t>=activeStart&&t<=end);
        const intervals=[]; for(let i=1;i<polls.length;i++)intervals.push(Number(polls[i]-polls[i-1])/1e6);
        resolve({ack_ms:deltaMS,phase:ack?.result?.phase||null,action_ok:action?.ok===true,
          action_error:action?.error?.code||null,nav_update_count:message.updates.length,
          duplicate_error:duplicateAction?.error?.code||null,duplicate_ok:duplicateAction?.ok===true,
          polls_during_active_window:polls.length,active_poll_interval_ms:intervals,worker_event_loop_utilization:message.workerELU});
      }
    });
    worker.on('error',error=>{clearTimeout(timeout);reject(error);});
  });
}

const out={worker:workerURL,iterations:N,synthetic_commit_wait_ms:DELAY_MS,phases:{}};
for(const phase of ['pre_commit','post_commit']){
  const samples=[];
  for(let i=0;i<N;i++) samples.push(await one(phase));
  const acks=samples.map(s=>s.ack_ms);
  out.phases[phase]={ack_ms:{p50:percentile(acks,.5),p95:percentile(acks,.95),p99:percentile(acks,.99),max:Math.max(...acks)},
    prevented:samples.filter(s=>s.nav_update_count===0).length,committed:samples.filter(s=>s.nav_update_count>0).length,
    precommit_ack:samples.filter(s=>s.phase==='pre_commit').length,committed_ack:samples.filter(s=>s.phase==='committed').length,
    action_cancelled:samples.filter(s=>s.action_error==='cancelled').length,action_succeeded:samples.filter(s=>s.action_ok).length,
    mean_polls_during_active_window:samples.reduce((a,s)=>a+s.polls_during_active_window,0)/samples.length,
    observed_active_poll_intervals_ms:samples.flatMap(s=>s.active_poll_interval_ms).slice(0,100),
    mean_worker_event_loop_utilization:samples.reduce((a,s)=>a+s.worker_event_loop_utilization,0)/samples.length,
    failure_rate:0,raw:samples};
}
{
  const samples=[];
  for(let i=0;i<N;i++) samples.push(await one('pre_commit',true));
  const acks=samples.map(s=>s.ack_ms);
  out.phases.pre_commit_with_duplicate_queued={ack_ms:{p50:percentile(acks,.5),p95:percentile(acks,.95),p99:percentile(acks,.99),max:Math.max(...acks)},
    prevented:samples.filter(s=>s.nav_update_count===0).length,
    queued_duplicate_cancelled:samples.filter(s=>s.duplicate_error==='cancelled').length,
    queued_duplicate_executed:samples.filter(s=>s.duplicate_ok).length,
    failure_rate:0,raw:samples};
}
out.note='Production service-worker.js with mocked Chrome APIs; synthetic delays only. No browser/network access.';
console.log(JSON.stringify(out,null,2));
