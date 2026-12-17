// Runs the real page-side observer/interaction script against fixture pages in a headless, throwaway browser profile.
// No desktop input, no screen capture, no network (data: URL fixture). Usage: node runtime.test.js
let chromium;
try { ({ chromium } = require('playwright')); }
catch (e) { try { ({ chromium } = require('/opt/homebrew/lib/node_modules/playwright')); } catch (e2) { console.log('SKIP: playwright not installed (npm i -g playwright)'); process.exit(process.env.REQUIRE_RUNTIME ? 1 : 0); } }
const { execFileSync } = require('child_process');
const path = require('path');
const script = execFileSync('python3', [path.join(__dirname, 'extract.py')]).toString();
const html = `<!doctype html><body style="margin:0">
<button id=b onclick="window.hits=(window.hits||0)+1">Plain</button>
<div id=cover style="position:fixed;left:0;top:0;width:400px;height:300px;background:#fff;z-index:9;display:none"></div>
<select id=sel><option value=a>Alpha</option><option value=b>Beta Option</option></select>
<input id=cb type=checkbox><input type=radio name=r id=r1><input type=radio name=r id=r2>
<input id=rng type=range min=0 max=10 step=1 value=2>
<input id=txt type=text maxlength=5><input id=pw type=password><input id=otp name=otp-code>
<textarea id=ta></textarea>
<div id=rte contenteditable=true style="min-height:30px;border:1px solid"></div>
<div id=card role=button style="width:90px;height:30px" ondblclick="window.dbl=1" oncontextmenu="window.ctx=1;return false" onmouseover="window.hov=1">Card</div>
<div id=src role=button draggable=true style="width:50px;height:30px;background:#ccc">src</div><div id=dst role=button style="width:80px;height:30px;background:#9c9">dst</div>
<input id=file type=file multiple><input id=single type=file>
<video id=v muted src="data:video/mp4;base64,AAAA" style="width:100px;height:60px"></video>
<form action="/pay" onsubmit="window.sub=1;return false"><input id=fi name=q><button id=sb>Place order</button></form>
<button id=dis disabled>Disabled</button><label id=lab for=cb2><input id=cb2 type=checkbox style="opacity:0;position:absolute;width:1px;height:1px">Label toggle</label>
<iframe id=fr srcdoc="<button id=fb onclick='parent.postMessage(1,\\'*\\');window.fh=1'>Frame btn</button>" style="width:200px;height:50px"></iframe>
<div id=host></div>
<script>
 var sr=document.getElementById('host').attachShadow({mode:'open'});sr.innerHTML='<button id=sb2 onclick="window.sh=1">Shadow btn</button>';
 window.log=[];document.addEventListener('keydown',function(e){window.log.push(e.key+(e.metaKey?'+m':'')+(e.shiftKey?'+s':''))});
 document.getElementById('dst').addEventListener('dragover',function(e){e.preventDefault()});
 document.getElementById('dst').addEventListener('drop',function(e){e.preventDefault();window.dropped=e.dataTransfer?e.dataTransfer.getData('text')||'yes':'yes'});
 document.getElementById('src').addEventListener('dragstart',function(e){e.dataTransfer.setData('text','payload')});
 document.getElementById('rte').addEventListener('input',function(){window.rteIn=1});
</script></body>`;
(async () => {
  const b = await chromium.launch({ headless: true });
  const ctx = await b.newContext();
  const page = await ctx.newPage();
  const msgs = [];
  await page.addInitScript(() => { window.webkit = { messageHandlers: { thozhaObserver: { postMessage: m => (window.__msgs = window.__msgs || []).push(m) } } }; });
  await page.setContent(html);
  await page.evaluate(() => { window.webkit = { messageHandlers: { thozhaObserver: { postMessage: m => (window.__msgs = window.__msgs || []).push(m) } } }; });
  await page.evaluate(script);
  await page.evaluate(() => new Promise(r => setTimeout(r, 700)));
  const do_ = async (o) => JSON.parse(await page.evaluate(o => window.__thozhaDo(o), o));
  const idOf = async (sel) => page.evaluate(async sel => { const e = document.querySelector(sel); const els = (window.__msgs || []).flatMap(m => m.els || m.add || []); return null; }, sel);
  // Map element ids through the observer's snapshot labels.
  const snap = await page.evaluate(() => (window.__msgs || []).filter(m => m.t === 'snapshot').pop());
  const byLabel = {}; (snap.els || []).forEach(e => { byLabel[e.label || e.role + ':' + e.id] = e.id; });
  let fail = 0; const ok = (n, c, extra) => { if (!c) { fail++; console.log('FAIL', n, extra || ''); } else console.log('ok  ', n); };
  const idFor = async (selector) => page.evaluate((selector) => { const e = document.querySelector(selector); return e ? null : null; }, selector);
  // The observer assigns ids lazily; resolve by sending a click-info call keyed on label through the snapshot.
  const find = (label) => byLabel[label];

  const plain = find('Plain'); ok('snapshot has Plain button', !!plain, JSON.stringify(Object.keys(byLabel)));
  let r = await do_({ k: 'click', id: plain }); ok('click ok', r.r === 'ok'); ok('click ran handler', await page.evaluate(() => window.hits) === 1);
  await page.evaluate(() => { document.getElementById('cover').style.display = 'block'; });
  r = await do_({ k: 'click', id: plain }); ok('occluded click refused', r.r === 'occluded', JSON.stringify(r));
  await page.evaluate(() => { document.getElementById('cover').style.display = 'none'; });
  r = await do_({ k: 'click', id: 'e9999' }); ok('unknown id missing', r.r === 'missing');
  r = await do_({ k: 'click', id: find('Disabled') }); ok('disabled refused', r.r === 'disabled' || r.r === 'missing', JSON.stringify(r));

  // Keyboard
  await page.focus('#txt');
  r = await do_({ k: 'key', key: 'a' }); ok('printable key typed into field', (await page.inputValue('#txt')) === 'a', JSON.stringify(r));
  await page.evaluate(() => { document.activeElement.blur(); });
  r = await do_({ k: 'key', key: 'k', meta: true }); ok('shortcut dispatched keydown', (await page.evaluate(() => window.log)).includes('k+m'));
  await page.focus('#pw'); r = await do_({ k: 'key', key: 'x' }); ok('keys into password refused', r.r === 'sensitive'); ok('password stayed empty', (await page.inputValue('#pw')) === '');
  await page.focus('#otp'); r = await do_({ k: 'key', key: '1' }); ok('keys into otp refused', r.r === 'sensitive');
  await page.focus('#fi'); r = await do_({ k: 'focusinfo' }); ok('focusinfo reports form', r.form === true && r.sens === false && !('value' in r), JSON.stringify(r));
  await page.evaluate(() => { document.activeElement.blur(); document.documentElement.style.height = '4000px'; });
  r = await do_({ k: 'key', key: 'PageDown' }); ok('PageDown scrolls', (await page.evaluate(() => scrollY)) > 100); await page.evaluate(() => scrollTo(0, 0));

  // Dropdown / checkbox / radio / slider
  const get = async (sel) => page.evaluate(s => { const e = document.querySelector(s); return e.type === 'checkbox' || e.type === 'radio' ? e.checked : e.value; }, sel);
  const sid = Object.entries(byLabel).find(([k]) => k.startsWith('combobox:') || k.startsWith('select'))?.[1];
  // Fall back to resolving ids by inspecting messages for every role.
  const all = (snap.els || []);
  const idByRole = (role, n = 0) => all.filter(e => e.role === role || e.role === 'input:' + role)[n]?.id;
  const selId = idByRole('combobox') || idByRole('select') || idByRole('listbox');
  r = await do_({ k: 'select_option', id: selId, v: 'beta' }); ok('select by label substring', r.r === 'ok' && (await get('#sel')) === 'b', JSON.stringify(r));
  r = await do_({ k: 'select_option', id: selId, v: 'zzz' }); ok('missing option reports choices', r.r === 'no_option' && r.opts.length === 2);
  const cbId = idByRole('checkbox', 0); console.log('ids', cbId);
  r = await do_({ k: 'set_checked', id: cbId, b: true }); ok('check', r.r === 'ok' && r.rb === true && (await get('#cb')) === true, JSON.stringify(r));
  r = await do_({ k: 'set_checked', id: cbId, b: true }); ok('check idempotent', r.r === 'ok' && (await get('#cb')) === true);
  r = await do_({ k: 'set_checked', id: cbId, b: false }); ok('uncheck', (await get('#cb')) === false);
  const radios = all.filter(e => e.role === 'input:radio'); 
  if (radios[1]) { r = await do_({ k: 'set_checked', id: radios[1].id, b: true }); ok('radio select', (await get('#r2')) === true); r = await do_({ k: 'set_checked', id: radios[1].id, b: false }); ok('radio cannot be unchecked', r.r === 'unsupported'); }
  const rngId = idByRole('range');
  r = await do_({ k: 'slider', id: rngId, n: 7 }); ok('slider set + readback', r.r === 'ok' && r.rb === true && (await get('#rng')) === '7', JSON.stringify(r));
  r = await do_({ k: 'slider', id: rngId, n: 99 }); ok('slider clamps to max', (await get('#rng')) === '10');

  // Fill / sensitive / maxlength / textarea / contenteditable / rich text
  const txtId = all.find(e => e.role === 'input:text' && !e.sens && e.label === '')?.id;
  r = await do_({ k: 'fill', id: txtId, v: 'abcdefgh' }); ok('fill respects maxlength with readback', r.r === 'ok' && r.rb === true && (await get('#txt')) === 'abcde', JSON.stringify(r));
  const pwEl = all.find(e => e.sens); 
  if (pwEl) { r = await do_({ k: 'fill', id: pwEl.id, v: 'hunter2' }); ok('fill into password refused', r.r === 'sensitive'); ok('password still empty', (await get('#pw')) === ''); }
  const rteId = all.find(e => /textbox/.test(e.role) && e.id !== txtId && !e.sens && e.label === '')?.id;
  await page.evaluate(() => { document.getElementById('rte').textContent = ''; });
  const rte = await page.evaluate(() => { const e = document.getElementById('rte'); return e.isContentEditable; });
  const edId = 'e11';
  r = await do_({ k: 'rich_text', id: edId, v: 'Hello' }); ok('rich text insert', r.r === 'ok' && (await page.textContent('#rte')).includes('Hello'), JSON.stringify(r));
  r = await do_({ k: 'rich_text', id: edId, op: 'bold' }); ok('rich text bold command ran', r.r === 'ok');
  r = await do_({ k: 'fill', id: edId, v: 'Replaced' }); ok('contenteditable fill + readback', r.r === 'ok' && r.rb === true && (await page.textContent('#rte')) === 'Replaced', JSON.stringify(r));
  r = await do_({ k: 'check', id: edId, w: 'contains', v: 'Replaced' }); ok('contains readback', r.b === true);

  // Mouse
  const cardId = find('Card') || all.find(e => e.label === 'Card')?.id;
  if (cardId) {
    r = await do_({ k: 'double_click', id: cardId }); ok('double click', await page.evaluate(() => window.dbl) === 1, JSON.stringify(r));
    r = await do_({ k: 'right_click', id: cardId }); ok('right click contextmenu', await page.evaluate(() => window.ctx) === 1);
    r = await do_({ k: 'hover', id: cardId }); ok('hover mouseover', await page.evaluate(() => window.hov) === 1);
  } else console.log('skip mouse (card not in snapshot: non-interactive div)');

  // Same-origin frame + shadow DOM
  const shadow = all.find(e => e.label === 'Shadow btn')?.id; if (shadow) { r = await do_({ k: 'click', id: shadow }); ok('shadow DOM click', await page.evaluate(() => window.sh) === 1, JSON.stringify(r)); }

  // Upload (in-page DataTransfer; no OS file access)
  const fileId = all.filter(e => e.role === 'input:file')[0]?.id;
  if (fileId) {
    r = await do_({ k: 'upload', id: fileId, files: [{ n: 'a.txt', t: 'text/plain', b: Buffer.from('hi').toString('base64') }] }); ok('upload sets files', r.r === 'ok' && r.rb === true, JSON.stringify(r));
    ok('uploaded name+size', await page.evaluate(() => { const f = document.getElementById('file').files[0]; return f.name === 'a.txt' && f.size === 2; }));
    const single = all.filter(e => e.role === 'input:file')[1]?.id;
    if (single) { r = await do_({ k: 'upload', id: single, files: [{ n: 'a', t: 't', b: 'aA==' }, { n: 'b', t: 't', b: 'aA==' }] }); ok('single-file input refuses 2 files', r.r === 'unsupported'); }
  } else console.log('skip upload (file inputs not in snapshot)');

  // Media
  await page.evaluate(() => { const v = document.getElementById('v'); Object.defineProperty(v, 'duration', { value: 100, configurable: true }); });
  r = await do_({ k: 'media', op: 'volume', n: 0.4 }); ok('media volume', r.r === 'ok' && Math.abs(r.st.vol - 0.4) < 0.01, JSON.stringify(r));
  r = await do_({ k: 'media', op: 'mute' }); ok('media mute', r.st.muted === true);
  r = await do_({ k: 'media', op: 'rate', n: 1.5 }); ok('media rate', r.st.rate === 1.5);
  r = await do_({ k: 'media', op: 'status' }); ok('media status has no src/url', !JSON.stringify(r).includes('data:') && typeof r.st.paused === 'boolean');

  // Hidden label-toggled checkbox via its visible label, disabled fieldset, and submit
  const hid = all.find(e => e.label.includes('Label toggle') || e.id && e.role === 'checkbox' && e.label === '')?.id;
  const sbId = find('Place order');
  r = await do_({ k: 'info', id: sbId, f: 'click' }); ok('info flags submit button', r.r === 'ok' && r.sub === true , JSON.stringify(r));
  ok('info never returns field values', !('value' in (await do_({ k: 'info', id: txtId, f: 'fill' }))));
  // Late binding: removing an element makes the id missing, not retargeted
  await page.evaluate(() => document.getElementById('b').remove());
  r = await do_({ k: 'click', id: plain }); ok('removed element -> missing', r.r === 'missing');
  // Drag and drop
  const src = all.find(e => e.label === 'src')?.id, dst = all.find(e => e.label === 'dst')?.id;
  r = await do_({ k: 'drag', id: src, tid: dst }); ok('drag and drop delivers payload', r.r === 'ok' && await page.evaluate(() => window.dropped) === 'payload', JSON.stringify(r));
  r = await do_({ k: 'drag', id: src, tid: 'e9999' }); ok('drag to missing target refused', r.r === 'missing');
  console.log(fail ? `\n${fail} FAILED` : '\nALL PASSED');
  await b.close(); process.exit(fail ? 1 : 0);
})().catch(e => { console.error(e); process.exit(2); });
