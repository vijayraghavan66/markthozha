// Complex-website fixture: SPA route changes, nested same-origin frames, shadow DOM web components,
// custom ARIA combobox/slider/switch, editor that cancels execCommand, modal overlay covering targets,
// lazy-loaded content and stale targets. Runs the REAL page-side runtime extracted from BrowserObserver.swift
// in a throwaway headless profile. No desktop input, no screen capture, no network.
let chromium;
try { ({ chromium } = require('playwright')); }
catch (e) { try { ({ chromium } = require('/opt/homebrew/lib/node_modules/playwright')); } catch (e2) { console.log('SKIP: playwright not installed'); process.exit(process.env.REQUIRE_RUNTIME ? 1 : 0); } }
const { execFileSync } = require('child_process');
const path = require('path');
const script = execFileSync('python3', [path.join(__dirname, 'extract.py')]).toString();

const inner = `<button id=deep onclick='top.deepHit=(top.deepHit||0)+1'>Deep frame action</button>`;
const mid = `<p>mid</p><iframe id=f2 srcdoc="${inner.replace(/"/g, '&quot;')}" style="width:200px;height:40px"></iframe>`;
const html = `<!doctype html><body style="margin:0">
<nav><a href="#/home" id=nh>Home</a> <a href="#/settings" id=ns>Settings</a></nav>
<main id=app></main>
<div role=combobox id=cbx aria-expanded=false aria-controls=lb tabindex=0 style="width:120px;border:1px solid">Pick colour</div>
<ul role=listbox id=lb hidden><li role=option>Red</li><li role=option>Blue</li><li role=option>Blue Green</li><li role=option aria-disabled=true>Gold</li></ul>
<div role=slider id=sl tabindex=0 aria-valuemin=0 aria-valuemax=50 aria-valuenow=10 aria-label=Volume style="width:100px;height:12px;background:#ddd"></div>
<button role=switch id=sw aria-checked=false onclick="this.setAttribute('aria-checked', this.getAttribute('aria-checked')==='true'?'false':'true')">Dark</button>
<div id=ed contenteditable=true aria-label="Custom editor" style="min-height:30px;border:1px solid"></div>
<button id=under style="position:relative;z-index:1" onclick="window.underHit=1">Under modal</button>
<div id=modal role=dialog aria-modal=true aria-label="Cookie consent" style="display:none;position:fixed;inset:0;background:rgba(0,0,0,.4);z-index:50"><button id=acc onclick="document.getElementById('modal').style.display='none'">Accept</button></div>
<div id=lazy></div>
<iframe id=f1 srcdoc="${mid.replace(/"/g, '&quot;')}" style="width:260px;height:80px"></iframe>
<x-card id=xc></x-card>
<script>
 customElements.define('x-card', class extends HTMLElement { constructor(){ super(); const r=this.attachShadow({mode:'open'});
   r.innerHTML='<x-inner></x-inner>'; } });
 customElements.define('x-inner', class extends HTMLElement { constructor(){ super(); const r=this.attachShadow({mode:'open'});
   r.innerHTML='<button onclick="window.nested=(window.nested||0)+1">Nested shadow</button>'; } });
 const cbx=document.getElementById('cbx'), lb=document.getElementById('lb');
 cbx.addEventListener('click',()=>{ lb.hidden=false; cbx.setAttribute('aria-expanded','true'); });
 lb.addEventListener('click',e=>{ const o=e.target.closest('[role=option]'); if(!o||o.getAttribute('aria-disabled')==='true')return;
   [...lb.children].forEach(c=>c.setAttribute('aria-selected','false')); o.setAttribute('aria-selected','true'); cbx.textContent=o.textContent; lb.hidden=true; cbx.setAttribute('aria-expanded','false'); });
 const sl=document.getElementById('sl'); sl.addEventListener('keydown',e=>{ let v=+sl.getAttribute('aria-valuenow');
   if(e.key==='ArrowRight')v=Math.min(50,v+5); if(e.key==='ArrowLeft')v=Math.max(0,v-5); sl.setAttribute('aria-valuenow',v); });
 // Editor with its own model: cancels execCommand-driven input, applies beforeinput itself.
 const ed=document.getElementById('ed'); ed.addEventListener('beforeinput',e=>{ e.preventDefault(); if(e.inputType==='insertText'){ ed.textContent+=e.data; window.edModel=(window.edModel||'')+e.data; } });
 function route(){ const r=location.hash||'#/home'; document.getElementById('app').innerHTML = r==='#/settings'
   ? '<h1>Settings</h1><button onclick="window.saved=1">Save settings</button>' : '<h1>Home</h1><button onclick="window.homeHit=1">Start</button>'; }
 addEventListener('hashchange',route); route();
 setTimeout(()=>{ document.getElementById('lazy').innerHTML='<button onclick="window.lazyHit=1">Load more</button>'; }, 900);
</script></body>`;

(async () => {
  const b = await chromium.launch({ headless: true });
  const page = await (await b.newContext()).newPage();
  await page.addInitScript(() => { window.webkit = { messageHandlers: { thozhaObserver: { postMessage: m => (window.__msgs = window.__msgs || []).push(m) } } }; });
  await page.setContent(html);
  for (const f of page.frames()) { await f.evaluate(() => { window.webkit = { messageHandlers: { thozhaObserver: { postMessage: m => (window.top.__msgs = window.top.__msgs || []).push(m) } } }; }); }
  for (const f of page.frames()) await f.evaluate(script);
  await page.waitForTimeout(1500);
  const do_ = async (o) => JSON.parse(await page.evaluate(o => window.__thozhaDo(o), o));
  const els = async () => page.evaluate(() => { const m = {}; (window.__msgs || []).forEach(x => (x.els || x.add || x.ch || []).forEach(e => { m[e.id] = e; })); return Object.values(m); });
  const byLabel = async (l) => (await els()).filter(e => e.label === l).pop()?.id;
  let fail = 0; const ok = (n, c, x) => { if (!c) { fail++; console.log('FAIL', n, x || ''); } else console.log('ok  ', n); };
  const g = (expr) => page.evaluate(expr);

  // Nested shadow DOM (web component inside web component)
  let id = await byLabel('Nested shadow'); ok('nested shadow control observed', !!id);
  let r = await do_({ k: 'click', id }); ok('nested shadow click', r.r === 'ok' && await g(() => window.nested) === 1, JSON.stringify(r));

  // Nested same-origin frames (frame inside frame), delegated by frame prefix
  id = await byLabel('Deep frame action'); ok('doubly nested frame control observed', !!id && /^f[a-z0-9]+\./.test(id), id);
  r = await do_({ k: 'click', id }); ok('doubly nested frame click', r.r === 'ok' && await g(() => window.deepHit) === 1, JSON.stringify(r));

  // Custom ARIA combobox
  id = await byLabel('Pick colour');
  r = await do_({ k: 'select_option', id, v: 'blue' }); ok('custom combobox exact option', r.r === 'ok' && r.rb === true && (await page.textContent('#cbx')) === 'Blue', JSON.stringify(r));
  r = await do_({ k: 'select_option', id, v: 'gold' }); ok('disabled custom option not chosen', r.r === 'no_option' && (await page.textContent('#cbx')) === 'Blue', JSON.stringify(r));
  r = await do_({ k: 'select_option', id, v: 'purple' }); ok('missing custom option lists choices and closes', r.r === 'no_option' && r.opts.includes('Red'), JSON.stringify(r));

  // ARIA slider driven by keyboard with readback
  id = await byLabel('Volume');
  r = await do_({ k: 'slider', id, n: 35 }); ok('aria slider reaches value', r.r === 'ok' && r.rb === true && await g(() => document.getElementById('sl').getAttribute('aria-valuenow')) === '35', JSON.stringify(r));
  r = await do_({ k: 'slider', id, n: 33 }); ok('aria slider off-step reports unverified, no overshoot', r.r === 'ok' && r.rb === false && +(await g(() => document.getElementById('sl').getAttribute('aria-valuenow'))) <= 35, JSON.stringify(r));
  r = await do_({ k: 'slider', id, n: 999 }); ok('aria slider clamps to max', await g(() => document.getElementById('sl').getAttribute('aria-valuenow')) === '50');

  // ARIA switch
  id = await byLabel('Dark');
  r = await do_({ k: 'set_checked', id, b: true }); ok('aria switch on', r.r === 'ok' && await g(() => document.getElementById('sw').getAttribute('aria-checked')) === 'true', JSON.stringify(r));
  r = await do_({ k: 'set_checked', id, b: true }); ok('aria switch idempotent', await g(() => document.getElementById('sw').getAttribute('aria-checked')) === 'true');

  // Editor that cancels execCommand: falls back to beforeinput exactly once
  id = await byLabel('Custom editor');
  r = await do_({ k: 'rich_text', id, v: 'Hi' }); ok('model-driven editor receives text once', r.r === 'ok' && r.rb === true && (await page.textContent('#ed')) === 'Hi', JSON.stringify(r) + ' ' + await page.textContent('#ed'));

  // Modal overlay covering a target: refused with the covering overlay named, then works after dismissing
  await g(() => { document.getElementById('modal').style.display = 'block'; });
  id = await byLabel('Under modal');
  r = await do_({ k: 'info', id, f: 'click' }); ok('covered target reports the overlay', r.r === 'occluded' && r.by === 'Cookie consent', JSON.stringify(r));
  r = await do_({ k: 'click', id }); ok('covered click refused, no effect', r.r === 'occluded' && !(await g(() => window.underHit)));
  await page.waitForTimeout(400);
  const accId = await byLabel('Accept'); r = await do_({ k: 'click', id: accId }); ok('dismiss overlay', r.r === 'ok');
  r = await do_({ k: 'click', id }); ok('target works after overlay closed', r.r === 'ok' && await g(() => window.underHit) === 1, JSON.stringify(r));

  // SPA route change: old route's control becomes stale (missing), new one is observed incrementally
  const startId = await byLabel('Start');
  await do_({ k: 'click', id: await byLabel('Settings') }); await page.waitForTimeout(800);
  r = await do_({ k: 'click', id: startId }); ok('previous-route control is missing, never retargeted', r.r === 'missing', JSON.stringify(r));
  const saveId = await byLabel('Save settings'); ok('new-route control observed incrementally', !!saveId);
  r = await do_({ k: 'click', id: saveId }); ok('new-route click', r.r === 'ok' && await g(() => window.saved) === 1);

  // Lazy-loaded control appears via delta
  const lazy = await byLabel('Load more'); ok('lazy control observed', !!lazy);
  if (lazy) { r = await do_({ k: 'click', id: lazy }); ok('lazy click', await g(() => window.lazyHit) === 1); }

  // Content-free signature changes after an effect and carries no page text
  const s1 = await do_({ k: 'sig' }); await g(() => { document.getElementById('app').innerHTML += '<p>more</p>'; }); const s2 = await do_({ k: 'sig' });
  ok('signature detects change', s1.s !== s2.s); ok('signature has no text content', !/Settings|more/.test(s2.s));

  console.log(fail ? `\n${fail} FAILED` : '\nALL PASSED');
  await b.close(); process.exit(fail ? 1 : 0);
})().catch(e => { console.error(e); process.exit(2); });
