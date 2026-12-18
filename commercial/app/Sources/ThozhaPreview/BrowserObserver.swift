import WebKit
import ThozhaCore

/// Page-side observer. Runs in an isolated content world, so page scripts cannot read or spoof it
/// (they cannot reach its message handler or its globals); DOM events and mutations are still visible to it.
///
/// Cost control: passive listeners; mutation batches coalesced to one idle callback per 400 ms (backing off to
/// 2 s on mutation storms); scroll/selection throttled to 250 ms; visibility/occlusion re-measured only after
/// scrolling settles and sends only elements whose state changed; everything paused while the tab is hidden.
/// Privacy: never reads `.value`/text of inputs or editable regions; password/card/OTP-like fields are flagged and
/// carry no label; hidden elements are counted but never described. Cross-origin frames are never observed.
/// Every message carries a per-document epoch so the native side can drop deltas from a previous document.
enum BrowserObserverScript {
    static let world = WKContentWorld.world(name: "thozha-observer")
    static let handlerName = "thozhaObserver"

    static let source = #"""
    (function(){
      if (window.__thozhaObs) return; window.__thozhaObs = true;
      var isTop = (window === window.top), FP = '';
      if (!isTop) { try { void window.top.location.href; } catch (e) { return; }   // cross-origin frame: never observed
        FP = 'f' + (Math.random().toString(36) + 'aaaaaa').slice(2, 8) + '.'; }
      var EP = (Math.random().toString(36) + 'aaaaaaaaaa').slice(2, 12);
      var H = window.webkit.messageHandlers.thozhaObserver;
      var ids = new WeakMap(), byId = new Map(), n = 0, sent = new WeakSet(), known = [];
      var pendingAdd = new Set(), pendingCh = new Set(), pendingRm = [], relSet = new WeakSet(), timer = 0, lastOv = '';
      var SEL = 'a[href],button,input,select,textarea,summary,dialog,[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[role=switch],[role=radio],[role=slider],[role=spinbutton],[role=option],[role=textbox],[role=searchbox],[role=combobox],[role=dialog],[role=alertdialog],[role=menu],[role=listbox],[role=alert],[contenteditable=true],[contenteditable=""]';
      var SENS = /pass|card|cc-|cvv|cvc|ssn|otp|one-time|passcode|secret|token|iban|routing|account.?num|\bpin\b|security.?code/i;
      var CONTAINER = /^(dialog|alertdialog|menu|listbox|alert)$/;
      function send(m){ m.ep = EP; if (FP) m.fr = FP; try { H.postMessage(m); } catch (e) {} }
      function idOf(e){ var i = ids.get(e); if (!i) { i = FP + 'e' + (++n); ids.set(e, i); byId.set(i, new WeakRef(e)); } return i; }
      function isEditable(e){ var t = e.tagName, r = e.getAttribute && e.getAttribute('role');
        return t === 'INPUT' || t === 'TEXTAREA' || t === 'SELECT' || e.isContentEditable || r === 'textbox' || r === 'searchbox' || r === 'combobox'; }
      function sensitive(e){
        if (!isEditable(e)) return false;
        if (e.type === 'password' || e.type === 'hidden') return true;
        return SENS.test((e.getAttribute('autocomplete') || '') + ' ' + (e.name || '') + ' ' + (e.id || '') + ' ' + (e.getAttribute('aria-label') || '') + ' ' + (e.getAttribute('placeholder') || ''));
      }
      function deepContains(a, b){ while (b) { if (b === a) return true; b = b.parentNode || b.host; } return false; }
      function vstate(e, r){
        r = r || e.getBoundingClientRect();
        if (r.width < 1 || r.height < 1) return 'h';
        var cs = getComputedStyle(e);
        if (cs.visibility === 'hidden' || cs.display === 'none' || parseFloat(cs.opacity) === 0) return 'h';
        if (e.closest && e.closest('[aria-hidden=true],[hidden],[inert]')) return 'h';
        if (r.bottom <= 0 || r.top >= innerHeight || r.right <= 0 || r.left >= innerWidth) return 'o';
        return 'v';
      }
      function occluded(e, r){
        var x = Math.min(Math.max(r.left + r.width / 2, 1), innerWidth - 1), y = Math.min(Math.max(r.top + r.height / 2, 1), innerHeight - 1);
        var root = e.getRootNode && e.getRootNode(); var t = (root && root.elementFromPoint ? root : document).elementFromPoint(x, y);
        if (!t || t === e || deepContains(e, t) || deepContains(t, e)) return false;
        if (e.labels) { for (var i = 0; i < e.labels.length; i++) if (deepContains(e.labels[i], t)) return false; }
        return true;
      }
      function enabled(e){ return !(e.disabled || e.getAttribute('aria-disabled') === 'true' || (e.closest && e.closest('fieldset[disabled]'))); }
      function related(node, depth){
        if (!act || Date.now() - actAt > 2000 || !node) return false;
        if (node.nodeType !== 1) node = node.parentElement; if (!node) return false;
        if (node === act || act.contains(node)) return true;
        if (node.contains(act) && node !== document.body && node !== document.documentElement) return true;
        var a = act; for (var i = 0; i < (depth || 2) && a.parentElement && a.parentElement !== document.body; i++) { a = a.parentElement; if (a.contains(node)) return true; }
        var refs = ((act.getAttribute('aria-controls') || '') + ' ' + (act.getAttribute('aria-owns') || '')).split(' ');
        for (var j = 0; j < refs.length; j++) { if (!refs[j]) continue; var t = document.getElementById(refs[j]); if (t && (t === node || t.contains(node) || node.contains(t))) return true; }
        return false;
      }
      function listInfo(e){
        var li = e.closest && e.closest('li,[role=listitem],article,[role=article],tr,[role=row]');
        if (!li || !li.parentElement) return null;
        var p = li.parentElement, k = 0, pos = 0, tag = li.tagName;
        for (var c = p.firstElementChild; c; c = c.nextElementSibling) { if (c.tagName === tag) { k++; if (c === li) pos = k; } if (k > 200) break; }
        return (k >= 2 && pos > 0) ? { g: idOf(p), o: pos } : null;
      }
      function describe(e){
        var s = sensitive(e), tag = e.tagName.toLowerCase(), role = e.getAttribute('role') || (tag === 'input' ? ('input:' + (e.type || 'text')) : tag);
        var r = e.getBoundingClientRect(), st = vstate(e, r), label = '';
        if (!s && st !== 'h') {
          label = e.getAttribute('aria-label') || e.getAttribute('title') || '';
          if (!label && CONTAINER.test(role)) { var h = e.querySelector && e.querySelector('h1,h2,h3,[role=heading]'); label = h ? h.innerText : ''; }
          else if (!label && isEditable(e)) label = e.getAttribute('placeholder') || (e.labels && e.labels[0] && e.labels[0].innerText) || e.name ||
            (!/^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName) && !e.isContentEditable && role === 'combobox' ? (e.innerText || '') : '');
          else if (!label && tag === 'input') label = e.getAttribute('value') && /^(submit|button|reset)$/.test(e.type) ? e.getAttribute('value') : (e.name || '');
          else if (!label && !(e.querySelector && e.querySelector('input,textarea,select,[contenteditable]'))) label = e.innerText || '';
        }
        var d = { id: idOf(e), role: role, label: String(label).slice(0, 80), href: (!s && tag === 'a' && st !== 'h') ? e.href : '', sens: s, st: st,
                  r: [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)],
                  oc: st === 'v' ? occluded(e, r) : false, en: enabled(e), og: (e.getRootNode && e.getRootNode() !== document) ? 'shadow' : 'page' };
        var li = listInfo(e); if (li) { d.grp = li.g; d.ord = li.o; }
        return d;
      }
      var seenRoots = new WeakSet(), MO;
      var OPTS = { childList: true, subtree: true, attributes: true, characterData: true,
        attributeFilter: ['disabled', 'aria-expanded', 'aria-checked', 'aria-label', 'aria-disabled', 'aria-hidden', 'aria-modal', 'aria-busy', 'hidden', 'role', 'open', 'href', 'style', 'class'] };
      var MEDIA_EV = ['play', 'pause', 'ended', 'waiting', 'playing', 'ratechange', 'volumechange', 'seeked', 'loadedmetadata', 'durationchange'];
      function observeRoot(root){ if (seenRoots.has(root)) return; seenRoots.add(root); MO.observe(root, OPTS); MEDIA_EV.forEach(function(ev){ root.addEventListener(ev, onMedia, true); }); }
      function deep(root, out, depth){
        var l = root.querySelectorAll(SEL); for (var i = 0; i < l.length && out.length < 900; i++) out.push(l[i]);
        if (depth > 4) return;
        var all = root.querySelectorAll('*'); for (var j = 0; j < all.length && j < 5000; j++) { var sr = all[j].shadowRoot; if (sr) { observeRoot(sr); deep(sr, out, depth + 1); } }
      }
      function relevant(e){ return e.nodeType === 1 && e.matches && e.matches(SEL); }
      function collect(node, into){
        if (node.nodeType !== 1) return;
        if (relevant(node)) into.add(node);
        if (node.shadowRoot) { observeRoot(node.shadowRoot); var o = []; deep(node.shadowRoot, o, 1); o.forEach(function(x){ into.add(x); }); }
        if (node.querySelectorAll) { var l = node.querySelectorAll(SEL); for (var i = 0; i < l.length && i < 100; i++) into.add(l[i]);
          var all = node.querySelectorAll('*'); for (var j = 0; j < all.length && j < 200; j++) if (all[j].shadowRoot) { observeRoot(all[j].shadowRoot); var o2 = []; deep(all[j].shadowRoot, o2, 1); o2.forEach(function(x){ into.add(x); }); } }
      }
      function compact(){ known = known.filter(function(w){ var e = w.deref(); return e && e.isConnected; }); if (known.length > 700) known = known.slice(-500); }
      function track(e){ known.push(new WeakRef(e)); sent.add(e); }

      // ---- overlays, loading indicators, error states
      function lab(e){
        var a = e.getAttribute('aria-label'); if (a) return a;
        var lb = e.getAttribute('aria-labelledby'); if (lb) { var t = document.getElementById(lb.split(' ')[0]); if (t) return t.innerText || ''; }
        var h = e.querySelector && e.querySelector('h1,h2,h3,[role=heading]'); return h ? (h.innerText || '') : '';
      }
      function overlays(){
        var out = [], seen = {};
        function add(k, l, m){ var key = k + '|' + l; if (out.length < 6 && !seen[key]) { seen[key] = 1; out.push({ k: k, l: String(l).slice(0, 80), m: !!m }); } }
        document.querySelectorAll('dialog[open],[role=dialog],[role=alertdialog],[aria-modal=true]').forEach(function(e){
          if (vstate(e) === 'h') return; var modal = e.getAttribute('aria-modal') === 'true'; try { modal = modal || (e.tagName === 'DIALOG' && e.matches(':modal')); } catch (x) {}
          add('dialog', lab(e), modal); });
        var c = document.body ? [].slice.call(document.body.children, 0, 120) : [], q = [];
        c.forEach(function(e){ q.push(e); if (e.firstElementChild) q.push(e.firstElementChild); });
        q.forEach(function(e){ var cs = getComputedStyle(e); if (cs.position !== 'fixed' && cs.position !== 'sticky') return;
          var r = e.getBoundingClientRect(), cover = (Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0)) * Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0))) / (innerWidth * innerHeight || 1);
          if (cover >= 0.5 && cs.visibility !== 'hidden' && cs.display !== 'none' && parseFloat(cs.opacity) > 0.05 && !e.matches('[role=dialog],[role=alertdialog],dialog,[aria-modal=true]')) add('overlay', lab(e), cover >= 0.9); });
        var bz = document.querySelector('[aria-busy=true],[role=progressbar]'); if (bz && vstate(bz) !== 'h') add('loading', lab(bz), false);
        document.querySelectorAll('[role=alert]').forEach(function(e){ if (vstate(e) !== 'h' && (e.innerText || '').trim()) add('error', (e.innerText || '').trim(), false); });
        return out;
      }
      function counts(){
        var cv = 0, im = 0, hid = 0, i, l;
        l = document.querySelectorAll('canvas'); for (i = 0; i < l.length && i < 50; i++) { var r = l[i].getBoundingClientRect(); if (r.width > 64 && r.height > 64 && r.bottom > 0 && r.top < innerHeight) cv++; }
        l = document.querySelectorAll('img'); for (i = 0; i < l.length && i < 300; i++) { var m = l[i], b = m.getBoundingClientRect();
          if (b.width > 64 && b.height > 64 && b.bottom > 0 && b.top < innerHeight && !(m.alt || '').trim() && !m.getAttribute('aria-label') && m.getAttribute('role') !== 'presentation') im++; }
        return { cv: cv, im: im };
      }

      // ---- media
      var CTL = [[/pause/i, 'pause'], [/\bplay/i, 'play'], [/mute/i, 'mute'], [/volume/i, 'volume'], [/full.?screen/i, 'fullscreen'], [/caption|subtitle|\bcc\b/i, 'captions'], [/\bnext\b/i, 'next'], [/prev/i, 'previous'], [/speed|rate/i, 'speed'], [/seek|progress|scrub/i, 'seek']];
      function mediaControls(m){
        var c = {}; if (m.controls) { c.native_controls = 1; c.play = 1; c.pause = 1; c.seek = 1; c.volume = 1; if (m.tagName === 'VIDEO') c.fullscreen = 1; }
        var p = m.parentElement; for (var d = 0; d < 3 && p; d++, p = p.parentElement) {
          var bs = p.querySelectorAll('button,[role=button],[role=slider]'); for (var i = 0; i < bs.length && i < 40; i++) {
            var t = (bs[i].getAttribute('aria-label') || bs[i].getAttribute('title') || '') + ' ' + (bs[i].getAttribute('role') === 'slider' ? 'seek' : '');
            for (var k = 0; k < CTL.length; k++) if (CTL[k][0].test(t)) c[CTL[k][1]] = 1; } }
        return Object.keys(c);
      }
      function mediaInfo(m, single){
        var st = m.ended ? 'ended' : m.paused ? 'paused' : (m.readyState < 3 ? 'buffering' : 'playing');
        return { id: idOf(m), kind: m.tagName === 'AUDIO' ? 'audio' : 'video', state: st, pos: m.currentTime || 0, dur: isFinite(m.duration) ? m.duration : 0,
                 rate: m.playbackRate || 1, muted: !!(m.muted || m.volume === 0), ctl: mediaControls(m), rel: related(m, 3),
                 title: m.getAttribute('aria-label') || m.getAttribute('title') || m.getAttribute('data-title') || (single && isTop ? document.title : '') };
      }
      function onMedia(e){ var m = e.target; if (m && m.tagName && /^(VIDEO|AUDIO)$/.test(m.tagName)) {
        var o = mediaInfo(m, document.querySelectorAll('video,audio').length === 1); o.t = 'media'; send(o); } }

      // ---- snapshot / delta / visibility
      function snapshot(){
        known = []; byId.forEach(function(w, k){ if (!w.deref()) byId.delete(k); });
        var all = [], els = [], hid = 0; deep(document, all, 0);
        var seen = new Set(); all = all.filter(function(e){ if (seen.has(e)) return false; seen.add(e); return true; });
        var descs = []; for (var i = 0; i < all.length; i++) { var d = describe(all[i]); if (d.st === 'h') { hid++; continue; } descs.push({ d: d, e: all[i], i: i }); }
        descs.sort(function(a, b){ var ra = a.d.st === 'v' ? (a.d.oc ? 1 : 0) : 2, rb = b.d.st === 'v' ? (b.d.oc ? 1 : 0) : 2; return ra - rb || a.i - b.i; });
        descs.slice(0, 400).forEach(function(x){ els.push(x.d); track(x.e); });
        var out = { t: 'snapshot', els: els, hid: hid };
        if (isTop) {
          var cnt = counts(); out.cv = cnt.cv; out.im = cnt.im; out.title = document.title; out.ov = overlays(); lastOv = JSON.stringify(out.ov);
          out.headings = [].slice.call(document.querySelectorAll('h1,h2')).filter(function(h){ return vstate(h) !== 'h'; }).slice(0, 6).map(function(h){ return h.innerText; });
        }
        var ms = [].slice.call(document.querySelectorAll('video,audio')).slice(0, 20); out.media = ms.map(function(m){ return mediaInfo(m, ms.length === 1); });
        send(out);
      }
      function visRefresh(){
        compact(); var v = [];
        for (var i = 0; i < known.length && v.length < 200; i++) {
          var e = known[i].deref(); if (!e) continue;
          var r = e.getBoundingClientRect(), st = vstate(e, r), oc = st === 'v' ? occluded(e, r) : false, en = enabled(e);
          var sig = st + oc + en + (st === 'v' ? Math.round(r.left / 4) + ',' + Math.round(r.top / 4) + ',' + Math.round(r.width / 4) : '');
          var was = visSig.get(e); if (was === sig) continue; visSig.set(e, sig);
          // Revealed (was hidden): labels were withheld while hidden, so send a full re-description.
          if (st !== 'h' && (was === undefined ? false : was.charAt(0) === 'h')) { pendingCh.add(e); schedule(); continue; }
          v.push({ id: idOf(e), st: st, oc: oc, en: en, r: [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)] });
        }
        if (v.length) send({ t: 'vis', v: v });
      }
      var visSig = new WeakMap(), visTimer = 0;
      function visSoon(ms){ if (visTimer) clearTimeout(visTimer); visTimer = setTimeout(function(){ visTimer = 0; if (!document.hidden) (window.requestIdleCallback || function(f){ f(); })(visRefresh, { timeout: 800 }); }, ms || 300); }

      function flush(){
        timer = 0; if (document.hidden) return;
        var add = [], ch = [], rm = [], rmr = [], dropIds = {};
        pendingRm.splice(0, 300).forEach(function(x){ if (!x.e.isConnected) { rm.push(x.id); if (x.rel) rmr.push(x.id); sent.delete(x.e); } });
        pendingAdd.forEach(function(e){ if (!e.isConnected) return; var d = describe(e); if (d.st === 'h') return; if (relSet.has(e)) d.rel = true; add.push(d); track(e); });
        pendingCh.forEach(function(e){ if (!e.isConnected || pendingAdd.has(e)) return; var d = describe(e);
          if (relSet.has(e)) d.rel = true;
          if (sent.has(e)) { ch.push(d); } else if (d.st !== 'h') { add.push(d); track(e); } });
        pendingAdd.clear(); pendingCh.clear(); relSet = new WeakSet();
        var out = { t: 'delta', add: add.slice(0, 150), ch: ch.slice(0, 150), rm: rm, rmr: rmr, title: isTop ? document.title : '' };
        var ov = null; if (isTop) { ov = JSON.stringify(overlays()); if (ov !== lastOv) { lastOv = ov; out.ov = JSON.parse(ov); } }
        if (out.add.length || out.ch.length || rm.length || out.ov) { send(out); visSoon(250); }
      }
      var rate = 0, rateAt = Date.now();
      function schedule(){ if (timer) return; var load = rate > 1500 ? 2000 : rate > 500 ? 800 : 400;
        timer = setTimeout(function(){ (window.requestIdleCallback || function(f){ f(); })(flush, { timeout: 600 }); }, load); }
      var act = null, actAt = 0;
      function noteAct(ev){ var p = ev.composedPath && ev.composedPath(), t = (p && p[0]) || ev.target; if (t && t.nodeType === 1) { act = (t.closest && t.closest(SEL)) || t; actAt = Date.now(); }
        // Trusted user gestures only (never synthetic/assistant events); ids and kinds, never values or typed keys.
        if (ev && ev.isTrusted && ev.type !== 'pointerdown' && act) {
          if (ev.type === 'keydown' && !(ev.metaKey || ev.ctrlKey)) return;
          if (ev.type === 'change' && sensitive(act)) return;
          send({ t: 'uact', k: ev.type === 'keydown' ? 'key' : ev.type, id: ids.get(act) || '' }); } }
      ['click', 'pointerdown', 'keydown', 'change', 'submit'].forEach(function(ev){ document.addEventListener(ev, noteAct, true); });
      if (isTop) { var errN = 0;
        addEventListener('error', function(e){ if (errN++ > 50) return; var m = e && e.message ? String(e.message) : (e && e.target && e.target.tagName ? 'Failed to load ' + e.target.tagName.toLowerCase() : '');
          if (m) send({ t: 'err', m: m.slice(0, 200) }); }, true);
        addEventListener('unhandledrejection', function(e){ if (errN++ > 50) return; var r = e && e.reason; send({ t: 'err', m: ('Unhandled promise rejection: ' + (r && r.message ? r.message : String(r))).slice(0, 200) }); }); }
      MO = new MutationObserver(function(muts){
        var now = Date.now(); rate = rate * Math.max(0, 1 - (now - rateAt) / 5000) + muts.length; rateAt = now;
        var budget = 300;
        for (var i = 0; i < muts.length && budget > 0; i++, budget--) {
          var m = muts[i], rel = related(m.target);
          if (m.type === 'childList') {
            m.addedNodes.forEach(function(x){ var tmp = new Set(); collect(x, tmp); tmp.forEach(function(e){ pendingAdd.add(e); if (rel || related(x)) relSet.add(e); }); });
            m.removedNodes.forEach(function(x){ if (x.nodeType !== 1) return; var l = []; if (relevant(x)) l.push(x); if (x.querySelectorAll) [].push.apply(l, [].slice.call(x.querySelectorAll(SEL), 0, 100));
              l.forEach(function(e){ var i2 = ids.get(e); if (i2 && !e.isConnected) pendingRm.push({ id: i2, e: e, rel: rel || related(x) }); }); });
          } else if (m.type === 'attributes' && (m.attributeName === 'style' || m.attributeName === 'class')) {
            visSoon(150);   // show/hide via CSS: geometry/visibility refresh (cheap, coalesced)
            // Controls revealed by a CSS change were withheld while hidden; describe the never-sent ones (bounded).
            if (m.target.nodeType === 1 && m.target.querySelectorAll) {
              var rv = [].slice.call(m.target.querySelectorAll(SEL), 0, 60); if (relevant(m.target)) rv.push(m.target);
              rv.forEach(function(e){ if (!sent.has(e)) pendingCh.add(e); }); }
          } else if (m.type === 'attributes' && m.target.nodeType === 1) {
            var el = m.target.closest ? m.target.closest(SEL) : null;
            if (el) { pendingCh.add(el); if (rel) relSet.add(el); }
            if (/^(hidden|aria-hidden|open|aria-modal)$/.test(m.attributeName) && m.target.querySelectorAll) {
              [].slice.call(m.target.querySelectorAll(SEL), 0, 60).forEach(function(e){ pendingCh.add(e); if (rel) relSet.add(e); }); }
          } else if (m.type === 'characterData' && m.target.parentElement) {
            var p = m.target.parentElement.closest(SEL); if (p) { pendingCh.add(p); if (rel) relSet.add(p); }
          }
        }
        schedule();
      });
      observeRoot(document);

      var vt = 0;
      function deepActive(){ var f = document.activeElement; while (f && f.shadowRoot && f.shadowRoot.activeElement) f = f.shadowRoot.activeElement; return f; }
      function view(){
        vt = 0; var s = window.getSelection(), f = deepActive();
        var fid = (f && f !== document.body && ids.get(f)) || '';
        send({ t: 'view', y: window.scrollY, max: Math.max(0, document.documentElement.scrollHeight - innerHeight), sel: (s ? String(s).length : 0), focus: fid });
      }
      function viewSoon(){ if (!vt) vt = setTimeout(view, 250); }
      addEventListener('scroll', function(){ viewSoon(); visSoon(300); }, { passive: true });
      addEventListener('resize', function(){ visSoon(300); }, { passive: true });
      if (isTop) {
        document.addEventListener('selectionchange', viewSoon, { passive: true });
        document.addEventListener('focusin', viewSoon, true); document.addEventListener('focusout', viewSoon, true);
      }
      // SPA navigation: native KVO reports the URL and requests a rescan; these cover same-document route events seen from this world.
      addEventListener('popstate', function(){ setTimeout(snapshot, 150); });
      addEventListener('hashchange', function(){ setTimeout(snapshot, 100); });
      document.addEventListener('visibilitychange', function(){ if (!document.hidden) snapshot(); });
      addEventListener('pagehide', function(){ if (FP) send({ t: 'bye' }); });
      if (document.readyState === 'complete') snapshot(); else addEventListener('load', function(){ setTimeout(snapshot, 200); });
      window.__thozhaResync = snapshot;
      // Acts on an element by stable id, but only if it is still the same live, visible, uncovered, enabled element.
      window.__thozhaClick = function(id){
        var w = byId.get(String(id)), e = w && w.deref(); if (!e || !e.isConnected) return 'missing';
        var r = e.getBoundingClientRect(), st = vstate(e, r); if (st === 'h') return 'hidden';
        if (!enabled(e)) return 'disabled'; if (sensitive(e)) return 'sensitive';
        e.scrollIntoView({ block: 'center' }); r = e.getBoundingClientRect(); if (vstate(e, r) !== 'v') return 'hidden'; if (occluded(e, r)) return 'occluded';
        noteAct({ target: e }); e.click(); return 'ok';
      };

      // ---- Comprehensive interaction (structured DOM method). Re-validates the target at action time; never returns field values. ----
      var POINTER = /^(click|double_click|right_click|hover|drag|set_checked)$/;
      function R(r, x){ x = x || {}; x.r = r; return x; }
      function find(s){
        if (s.id) { var w = byId.get(String(s.id)), e = w && w.deref(); return e && e.isConnected ? e : null; }
        if (s.idx != null) return document.querySelector('[data-thozha-i="' + (s.idx | 0) + '"]');
        return null;
      }
      function deepActive(){ var a = document.activeElement; while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; return a; }
      function lab(e){
        var t = e.getAttribute('aria-label') || '';
        if (!t && e.tagName === 'INPUT' && /^(submit|button|reset)$/.test(e.type)) t = e.value || '';
        if (!t && !isEditable(e)) t = e.innerText || e.textContent || '';
        return String(t || e.title || '').replace(/\s+/g, ' ').trim().slice(0, 80);
      }
      function ctl(e){ return (e.tagName === 'LABEL' && e.control) ? e.control : e; }
      function setVal(e, v){
        var proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        var d = Object.getOwnPropertyDescriptor(proto, 'value'); if (d && d.set) d.set.call(e, v); else e.value = v;
      }
      function evs(e){ e.dispatchEvent(new Event('input', { bubbles: true, composed: true })); e.dispatchEvent(new Event('change', { bubbles: true })); }
      function gate(e, kind){
        var r = e.getBoundingClientRect(), vs = vstate(e, r);
        if (vs === 'h' && !((kind === 'set_checked' && e.labels && e.labels.length) || kind === 'upload')) return 'hidden';
        if (kind !== 'hover' && kind !== 'scroll_to' && kind !== 'rect') { if (!enabled(e)) return 'disabled'; if (sensitive(e)) return 'sensitive'; }
        if (POINTER.test(kind) && vs !== 'h') {
          e.scrollIntoView({ block: 'center', inline: 'center' }); r = e.getBoundingClientRect();
          if (vstate(e, r) !== 'v') return 'hidden'; if (occluded(e, r)) return 'occluded';
        }
        return null;
      }
      function minit(r, btn, detail){ return { bubbles: true, cancelable: true, composed: true, view: window, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2, button: btn, buttons: btn === 2 ? 2 : (btn === 0 ? 1 : 0), detail: detail || 1 }; }
      function fire(e, type, init){
        var C = (/^pointer/.test(type) && window.PointerEvent) ? PointerEvent : (type.indexOf('drag') === 0 || type === 'drop') ? DragEvent : MouseEvent;
        try { return e.dispatchEvent(new C(type, init)); } catch (x) { return e.dispatchEvent(new MouseEvent(type, init)); }
      }
      function mediaEl(e){
        if (e && /^(VIDEO|AUDIO)$/.test(e.tagName)) return e;
        if (e && e.querySelector) { var q = e.querySelector('video,audio'); if (q) return q; }
        var all = [].slice.call(document.querySelectorAll('video,audio')), best = null, bs = -1;
        all.forEach(function(m){ var r = m.getBoundingClientRect(), sc = (m.paused ? 0 : 1e9) + r.width * r.height; if (sc > bs) { bs = sc; best = m; } });
        return best;
      }
      function mstat(m){
        return { paused: !!m.paused, ended: !!m.ended, t: Math.round(m.currentTime * 10) / 10, d: isFinite(m.duration) ? Math.round(m.duration * 10) / 10 : 0,
          vol: Math.round(m.volume * 100) / 100, muted: !!m.muted, rate: m.playbackRate, loop: !!m.loop,
          fs: !!(document.fullscreenElement || document.webkitFullscreenElement), x: (function(){ var r = m.getBoundingClientRect(), o = frameOffset(); return r.width > 1 && r.bottom > 0 && r.top < innerHeight ? Math.round(r.left + r.width / 2 + o[0]) : -1; })(), y: (function(){ var r = m.getBoundingClientRect(), o = frameOffset(); return Math.round(r.top + r.height / 2 + o[1]); })() };
      }
      function frameOffset(){ var x = 0, y = 0, w = window; try { while (w !== w.top && w.frameElement) { var r = w.frameElement.getBoundingClientRect(); x += r.left; y += r.top; w = w.parent; } } catch (e) {} return [x, y]; }
      var RT = { bold: 'bold', italic: 'italic', underline: 'underline', strikethrough: 'strikeThrough', insertunorderedlist: 'insertUnorderedList', insertorderedlist: 'insertOrderedList', undo: 'undo', redo: 'redo', selectall: 'selectAll', removeformat: 'removeFormat' };
      function norm(t){ return String(t || '').replace(/\s+/g, ' ').trim(); }
      function checkedNow(e){ if (e.tagName === 'INPUT' && /checkbox|radio/.test(e.type)) return e.checked; var a = e.getAttribute('aria-checked'); return a === null ? null : a === 'true'; }
      // What is covering an element (label of the topmost overlay container), so the caller can close the right thing.
      function coverLabel(e){
        var r = e.getBoundingClientRect(), x = Math.min(Math.max(r.left + r.width / 2, 1), innerWidth - 1), y = Math.min(Math.max(r.top + r.height / 2, 1), innerHeight - 1);
        var t = document.elementFromPoint(x, y); if (!t) return '';
        var box = (t.closest && t.closest('dialog,[role=dialog],[role=alertdialog],[aria-modal=true]')) || t;
        return norm(box.getAttribute('aria-label') || lab(box)).slice(0, 60);
      }
      // Deep query across open shadow roots (closed roots are unreachable by design).
      function deepAll(sel, root, out, d){ out = out || []; root = root || document; d = d || 0;
        var l = root.querySelectorAll(sel); for (var i = 0; i < l.length && out.length < 300; i++) out.push(l[i]);
        if (d < 4) { var a = root.querySelectorAll('*'); for (var j = 0; j < a.length && j < 3000; j++) if (a[j].shadowRoot) deepAll(sel, a[j].shadowRoot, out, d + 1); }
        return out; }
      function keyOn(e, key){ var ki = { key: key, code: key, bubbles: true, cancelable: true, composed: true }; e.dispatchEvent(new KeyboardEvent('keydown', ki)); e.dispatchEvent(new KeyboardEvent('keyup', ki)); }
      function ariaNum(e, a, d){ var v = parseFloat(e.getAttribute(a)); return isNaN(v) ? d : v; }
      window.__thozhaDo = function(s){ var o; try { o = run(s); } catch (err) { o = R('error', { m: String(err && err.message || err).slice(0, 100) }); } return JSON.stringify(o); };
      function run(s){
        var k = s.k, e = null, i;
        if (s.id) {
          var mm = /^(f[a-z0-9]+\.)/.exec(String(s.id));
          if (mm && mm[1] !== FP) {   // element lives in a same-origin frame: delegate down
            for (i = 0; i < window.frames.length; i++) { try { var f = window.frames[i]; if (f.__thozhaDo) { var o2 = JSON.parse(f.__thozhaDo(s)); if (o2.r !== 'missing') return o2; } } catch (x) {} }
            return R('missing');
          }
        }
        if (k === 'probe') {
          var pt = document.elementFromPoint(s.x, s.y); if (!pt) return R('missing');
          var pc = (pt.closest && pt.closest(SEL)) || pt;
          if (sensitive(pc)) return R('sensitive');
          return R('ok', { lab: lab(pc), href: pc.href ? String(pc.href).slice(0, 200) : '', sub: !!(pc.form && (pc.type === 'submit' || (pc.tagName === 'BUTTON' && pc.type !== 'button'))) });
        }
        if (k === 'sig') {   // content-free page signature for independent before/after verification (lengths and counts only)
          var bt = document.body ? (document.body.innerText || '').length : 0, fs = 0;
          [].forEach.call(document.querySelectorAll('input,textarea,select'), function(x){ if (!sensitive(x)) fs += String(x.value || '').length + (x.checked ? 1 : 0) + (x.selectedIndex || 0); });
          return R('ok', { s: location.pathname.length + ':' + location.href.length + ':' + bt + ':' + document.querySelectorAll('*').length + ':' + fs, u: location.href.slice(0, 200) });
        }
        if (k === 'focusinfo') {
          var fa = deepActive(); if (!fa || fa === document.body) return R('ok', { none: true });
          return R('ok', { sens: sensitive(fa), lab: lab(fa), edit: isEditable(fa), form: !!fa.form, act: fa.form ? String(fa.form.action || '').slice(0, 200) : '', tag: fa.tagName.toLowerCase() });
        }
        if (k === 'key') {
          var a = deepActive() || document.body; if (sensitive(a)) return R('sensitive');
          var ki = { key: s.key, code: s.code || '', bubbles: true, cancelable: true, composed: true, ctrlKey: !!s.ctrl, metaKey: !!s.meta, altKey: !!s.alt, shiftKey: !!s.shift };
          noteAct({ target: a });
          var dn = a.dispatchEvent(new KeyboardEvent('keydown', ki)), rb = null;
          var printable = s.key.length === 1 && !s.ctrl && !s.meta;
          if (dn && printable && isEditable(a) && a.tagName !== 'SELECT') { var b0 = (a.isContentEditable ? a.textContent : a.value || '').length; document.execCommand('insertText', false, s.key); rb = (a.isContentEditable ? a.textContent : a.value || '').length !== b0; }
          else if (dn && (s.key === 'Enter' || s.key === ' ') && (/^(BUTTON|A|SUMMARY)$/.test(a.tagName) || /^(button|link|tab|menuitem|checkbox)$/.test(a.getAttribute('role') || ''))) a.click();
          else if (dn && s.key === 'Enter' && a.tagName === 'INPUT' && a.form && a.form.requestSubmit) { try { a.form.requestSubmit(); } catch (x) {} }
          else if (dn && !isEditable(a) && !/^(BUTTON|A|SELECT)$/.test(a.tagName)) {
            var amt = { ArrowDown: 60, ArrowUp: -60, PageDown: innerHeight * 0.9, PageUp: -innerHeight * 0.9, ' ': (s.shift ? -1 : 1) * innerHeight * 0.9, Home: -1e9, End: 1e9 }[s.key];
            if (amt) { var y0 = scrollY; scrollBy(0, amt); rb = scrollY !== y0; }
          }
          a.dispatchEvent(new KeyboardEvent('keyup', ki));
          return R('ok', { rb: rb });
        }
        if (k === 'media') {
          var me = s.id ? find(s) : null; if (s.id && !me) return R('missing');
          var m = mediaEl(me); if (!m) return R('missing', { m: 'no media element' });
          var op = s.op, n = s.n, P;
          if (op === 'play') { P = m.play(); if (P && P.catch) P.catch(function(){}); }
          else if (op === 'pause') m.pause();
          else if (op === 'toggle') { if (m.paused) { P = m.play(); if (P && P.catch) P.catch(function(){}); } else m.pause(); }
          else if (op === 'seek') m.currentTime = Math.max(0, isFinite(m.duration) ? Math.min(m.duration, n) : n);
          else if (op === 'seek_by') m.currentTime = Math.max(0, isFinite(m.duration) ? Math.min(m.duration, m.currentTime + n) : m.currentTime + n);
          else if (op === 'volume') { m.volume = Math.min(1, Math.max(0, n)); if (n > 0) m.muted = false; }
          else if (op === 'mute') m.muted = true;
          else if (op === 'unmute') m.muted = false;
          else if (op === 'rate') m.playbackRate = n;
          else if (op === 'loop') m.loop = !m.loop;
          else if (op === 'fullscreen') { P = m.requestFullscreen ? m.requestFullscreen() : (m.webkitRequestFullscreen && m.webkitRequestFullscreen()); if (P && P.catch) P.catch(function(){}); }
          else if (op === 'exit_fullscreen') { P = document.exitFullscreen ? document.exitFullscreen() : (document.webkitExitFullscreen && document.webkitExitFullscreen()); if (P && P.catch) P.catch(function(){}); }
          return R('ok', { st: mstat(m) });
        }
        e = find(s); if (!e) return R('missing');
        if (k === 'rect') {
          var g0 = gate(e, 'rect'); if (g0) return R(g0);
          e.scrollIntoView({ block: 'center', inline: 'center' }); var rr = e.getBoundingClientRect(), fo = frameOffset();
          if (vstate(e, rr) !== 'v') return R('hidden'); if (occluded(e, rr)) return R('occluded');
          return R('ok', { x: rr.left + rr.width / 2 + fo[0], y: rr.top + rr.height / 2 + fo[1] });
        }
        if (k === 'info') {
          var kf = s.f || 'click', g1 = gate(e, kf); if (g1) return R(g1, g1 === 'occluded' ? { by: coverLabel(e) } : {});
          return R('ok', { lab: lab(e), href: e.href ? String(e.href).slice(0, 200) : '', act: e.form ? String(e.form.action || '').slice(0, 200) : '',
            sub: !!(e.form && (e.tagName === 'BUTTON' || e.tagName === 'INPUT') && (e.type === 'submit' || (e.tagName === 'BUTTON' && e.type !== 'button' && e.type !== 'reset'))), tag: e.tagName.toLowerCase(), ty: e.type || '' });
        }
        if (k === 'check') {
          var c0 = ctl(e), w2 = s.w;
          if (w2 === 'hover') return R('ok', { b: !!(e.matches && e.matches(':hover')) });
          if (w2 === 'checked') return R('ok', { b: checkedNow(c0) === (s.b !== false) });
          if (w2 === 'focus') { var da = deepActive(); return R('ok', { b: da === e || e.contains(da) }); }
          if (w2 === 'files') { var fi = c0.tagName === 'INPUT' ? c0 : (c0.querySelector && c0.querySelector('input[type=file]')); return R('ok', { b: !!fi && fi.files.length === s.n }); }
          if (w2 === 'value') { var cv = c0.isContentEditable ? norm(c0.textContent) : String(c0.value || ''); var want = c0.isContentEditable ? norm(s.v) : String(s.v); if (c0.maxLength > 0 && !c0.isContentEditable) want = want.slice(0, c0.maxLength); return R('ok', { b: cv === want }); }
          if (w2 === 'contains') { var ce = e.isContentEditable ? e : (e.closest && e.closest('[contenteditable]')); return R('ok', { b: !!ce && norm(ce.textContent).indexOf(norm(s.v)) >= 0 }); }
          if (w2 === 'slider') { var mn = parseFloat(c0.min !== undefined && c0.min !== '' ? c0.min : (c0.getAttribute('aria-valuemin') || 0)), mx = parseFloat(c0.max !== undefined && c0.max !== '' ? c0.max : (c0.getAttribute('aria-valuemax') || 100)), nw = parseFloat(c0.tagName === 'INPUT' ? c0.value : c0.getAttribute('aria-valuenow')), stp = parseFloat(c0.step) || 1; return R('ok', { min: mn, max: mx, now: nw, step: stp }); }
          return R('error');
        }
        var g = gate(e, k); if (g) return R(g);
        var r0 = e.getBoundingClientRect();
        if (k === 'click') { noteAct({ target: e }); e.click(); return R('ok'); }
        if (k === 'double_click') {
          noteAct({ target: e }); ['pointerdown', 'mousedown', 'pointerup', 'mouseup'].forEach(function(t){ fire(e, t, minit(r0, 0, 1)); }); fire(e, 'click', minit(r0, 0, 1));
          ['pointerdown', 'mousedown', 'pointerup', 'mouseup'].forEach(function(t){ fire(e, t, minit(r0, 0, 2)); }); fire(e, 'click', minit(r0, 0, 2)); fire(e, 'dblclick', minit(r0, 0, 2));
          return R('ok');
        }
        if (k === 'right_click') { noteAct({ target: e }); fire(e, 'pointerdown', minit(r0, 2)); fire(e, 'mousedown', minit(r0, 2)); fire(e, 'pointerup', minit(r0, 2)); fire(e, 'mouseup', minit(r0, 2)); fire(e, 'contextmenu', minit(r0, 2)); return R('ok'); }
        if (k === 'hover') {
          noteAct({ target: e }); ['pointerover', 'pointerenter', 'mouseover', 'mouseenter', 'pointermove', 'mousemove'].forEach(function(t){ var ii = minit(r0, 0); ii.buttons = 0; ii.bubbles = !/enter$/.test(t); fire(e, t, ii); });
          return R('ok');
        }
        if (k === 'drag') {
          var t2 = find({ id: s.tid }); if (!t2) return R('missing');
          var g2 = gate(t2, 'hover'); if (g2) return R(g2);
          t2.scrollIntoView({ block: 'center', inline: 'center' }); var r2 = t2.getBoundingClientRect(); r0 = e.getBoundingClientRect();
          var dt = null; try { dt = new DataTransfer(); } catch (x) {}
          function di(r, ty){ var ii = minit(r, 0); ii.buttons = ty === 'up' ? 0 : 1; if (dt) ii.dataTransfer = dt; return ii; }
          noteAct({ target: e });
          fire(e, 'pointerdown', di(r0)); fire(e, 'mousedown', di(r0)); fire(e, 'dragstart', di(r0)); fire(e, 'pointermove', di(r0)); fire(e, 'mousemove', di(r0));
          fire(t2, 'pointermove', di(r2)); fire(t2, 'mousemove', di(r2)); fire(t2, 'dragenter', di(r2)); fire(t2, 'dragover', di(r2)); fire(t2, 'drop', di(r2));
          fire(e, 'dragend', di(r2, 'up')); fire(t2, 'pointerup', di(r2, 'up')); fire(t2, 'mouseup', di(r2, 'up'));
          return R('ok');
        }
        if (k === 'select_option') {
          var sel = e.tagName === 'SELECT' ? e : (e.querySelector && e.querySelector('select'));
          var wv = norm(s.v).toLowerCase(), ix = -1, o3;
          if (!sel) {
            // Custom combobox/listbox: open it, then pick the matching role=option (exact label first, then substring).
            noteAct({ target: e });
            if (e.getAttribute('aria-expanded') !== 'true' && e.getAttribute('role') !== 'listbox') e.click();
            var own = e.getAttribute('aria-controls') || e.getAttribute('aria-owns'), scope = own ? document.getElementById(own.split(' ')[0]) : null;
            var opts = deepAll('[role=option]', scope || document).filter(function(x){ return vstate(x) !== 'h' && x.getAttribute('aria-disabled') !== 'true'; });
            var pick = opts.filter(function(x){ return norm(x.textContent).toLowerCase() === wv; });
            if (pick.length !== 1) pick = opts.filter(function(x){ return norm(x.textContent).toLowerCase().indexOf(wv) >= 0; });
            if (!opts.length) return R('unsupported', { m: 'no options appeared; click the control, then click the option' });
            if (pick.length !== 1) { if (e.getAttribute('aria-expanded') === 'true') keyOn(e, 'Escape'); return R('no_option', { opts: opts.slice(0, 20).map(function(o){ return norm(o.textContent).slice(0, 40); }) }); }
            if (sensitive(pick[0])) return R('sensitive');
            var pl = norm(pick[0].textContent); pick[0].click();
            var rb2 = pick[0].getAttribute('aria-selected') === 'true' || norm(e.value !== undefined && e.value !== null ? e.value : '') === pl || norm(e.textContent).indexOf(pl) >= 0;
            return R('ok', { rb: rb2 });
          }
          for (i = 0; i < sel.options.length; i++) { o3 = sel.options[i]; if (!o3.disabled && (o3.value.toLowerCase() === wv || norm(o3.text).toLowerCase() === wv)) { ix = i; break; } }
          if (ix < 0) for (i = 0; i < sel.options.length; i++) { o3 = sel.options[i]; if (!o3.disabled && norm(o3.text).toLowerCase().indexOf(wv) >= 0) { ix = i; break; } }
          if (ix < 0) return R('no_option', { opts: [].slice.call(sel.options, 0, 20).map(function(o){ return norm(o.text).slice(0, 40); }) });
          noteAct({ target: sel }); if (sel.multiple) sel.options[ix].selected = true; else sel.selectedIndex = ix; evs(sel);
          return R('ok', { rb: sel.options[ix].selected });
        }
        if (k === 'set_checked') {
          var want2 = s.b !== false, cur = checkedNow(e);
          if (cur === null) return R('unsupported', { m: 'not a checkbox, radio or aria-checked control' });
          if (!want2 && e.type === 'radio') return R('unsupported', { m: 'a radio button cannot be unchecked; pick another option' });
          var tgt = (e.getBoundingClientRect().width < 1 && e.labels && e.labels.length) ? e.labels[0] : e;
          if (cur !== want2) { noteAct({ target: e }); tgt.click(); }
          return R('ok', { rb: e.tagName === 'INPUT' ? checkedNow(e) === want2 : null });
        }
        if (k === 'slider') {
          if (!(e.tagName === 'INPUT' && e.type === 'range')) {
            if (!/^(slider|spinbutton)$/.test(e.getAttribute('role') || '')) return R('unsupported', { m: 'not a slider' });
            // ARIA slider: drive it the way a keyboard user does, bounded, and read aria-valuenow back.
            var amn = ariaNum(e, 'aria-valuemin', 0), amx = ariaNum(e, 'aria-valuemax', 100), tv = Math.min(amx, Math.max(amn, s.n));
            noteAct({ target: e }); e.focus();
            var prev = null;
            for (i = 0; i < 400; i++) { var cv2 = ariaNum(e, 'aria-valuenow', NaN); if (isNaN(cv2) || cv2 === tv || cv2 === prev) break;
              prev = cv2; var dir = cv2 < tv ? 'ArrowRight' : 'ArrowLeft'; keyOn(e, dir);
              var nv = ariaNum(e, 'aria-valuenow', NaN); if ((dir === 'ArrowRight' && nv > tv) || (dir === 'ArrowLeft' && nv < tv)) { keyOn(e, dir === 'ArrowRight' ? 'ArrowLeft' : 'ArrowRight'); break; } }
            var fin = ariaNum(e, 'aria-valuenow', NaN);
            return R('ok', { rb: !isNaN(fin) && Math.abs(fin - tv) < 1e-9, now: fin, min: amn, max: amx });
          }
          var smn = parseFloat(e.min || 0), smx = parseFloat(e.max || 100), sv = Math.min(smx, Math.max(smn, s.n)), st2 = parseFloat(e.step) || 1;
          noteAct({ target: e }); setVal(e, String(sv)); evs(e);
          return R('ok', { rb: Math.abs(parseFloat(e.value) - sv) <= st2 / 2 + 1e-9, min: smn, max: smx });
        }
        if (k === 'fill') {
          var c = ctl(e); noteAct({ target: c });
          if (c.isContentEditable) {
            c.focus(); var sl = getSelection(), rg = document.createRange(); rg.selectNodeContents(c); sl.removeAllRanges(); sl.addRange(rg);
            if (s.v === '') document.execCommand('delete'); else document.execCommand('insertText', false, s.v);
            return R('ok', { rb: norm(c.textContent) === norm(s.v) });
          }
          if ((c.tagName !== 'INPUT' && c.tagName !== 'TEXTAREA') || /^(file|checkbox|radio|range|button|submit|reset|image|color|hidden)$/.test(c.type || '')) return R('unsupported', { m: 'not a text field' });
          var wantv = c.maxLength > 0 ? String(s.v).slice(0, c.maxLength) : String(s.v);
          c.focus(); setVal(c, wantv); evs(c);
          return R('ok', { rb: c.value === wantv });
        }
        if (k === 'rich_text') {
          var ce2 = e.isContentEditable ? e : (e.closest && e.closest('[contenteditable]')); if (!ce2 || sensitive(ce2)) return R(ce2 ? 'sensitive' : 'unsupported', { m: 'not an editable rich-text region' });
          ce2.focus(); noteAct({ target: ce2 });
          if (s.op && RT[s.op]) return R('ok', { rb: null, did: document.execCommand(RT[s.op], false, null) });
          var sl2 = getSelection(); if (!sl2.rangeCount || !ce2.contains(sl2.anchorNode)) { var rg2 = document.createRange(); rg2.selectNodeContents(ce2); rg2.collapse(false); sl2.removeAllRanges(); sl2.addRange(rg2); }
          var l0 = (ce2.textContent || '').length; document.execCommand('insertText', false, s.v);
          if ((ce2.textContent || '').length === l0) {
            // Editors that cancel execCommand (custom models) still listen for beforeinput; offer it once, never both.
            ce2.dispatchEvent(new InputEvent('beforeinput', { inputType: 'insertText', data: s.v, bubbles: true, cancelable: true, composed: true }));
          }
          return R('ok', { rb: norm(ce2.textContent).indexOf(norm(s.v)) >= 0 && (ce2.textContent || '').length !== l0 });
        }
        if (k === 'focus') { e.focus(); var da2 = deepActive(); return R('ok', { rb: da2 === e || e.contains(da2) }); }
        if (k === 'scroll_to') { e.scrollIntoView({ block: 'center', inline: 'nearest' }); return R('ok', { rb: vstate(e) === 'v' }); }
        if (k === 'submit') {
          var fm = e.tagName === 'FORM' ? e : (e.form || (e.closest && e.closest('form'))); if (!fm) return R('unsupported', { m: 'no form' });
          noteAct({ target: e }); if (fm.requestSubmit) fm.requestSubmit(); else fm.submit(); return R('ok');
        }
        if (k === 'upload') {
          var inp = (e.tagName === 'INPUT' && e.type === 'file') ? e : (e.control && e.control.type === 'file' ? e.control : (e.querySelector && e.querySelector('input[type=file]')));
          if (!inp) return R('unsupported', { m: 'no file input here' });
          if (!inp.multiple && s.files.length > 1) return R('unsupported', { m: 'this field accepts one file' });
          var dt2 = new DataTransfer();
          s.files.forEach(function(f2){ var bin = atob(f2.b), u8 = new Uint8Array(bin.length); for (var j = 0; j < bin.length; j++) u8[j] = bin.charCodeAt(j); dt2.items.add(new File([u8], f2.n, { type: f2.t })); });
          noteAct({ target: inp }); inp.files = dt2.files; evs(inp);
          return R('ok', { rb: inp.files.length === s.files.length });
        }
        return R('error', { m: 'unknown kind' });
      }
    })();
    """#

    static func install(on controller: WKUserContentController, handler: WKScriptMessageHandler) {
        // Frames are included; the script itself exits in cross-origin frames and the bridge re-checks the frame origin.
        let script = WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: world)
        controller.addUserScript(script)
        controller.add(handler, contentWorld: world, name: handlerName)
    }
}

/// Weak bridge so the WKUserContentController does not retain the tab.
/// Accepts main-frame messages, and sub-frame messages only from the same origin as the top document.
final class BrowserObserverBridge: NSObject, WKScriptMessageHandler {
    private let onMessage: ([String: Any]) -> Void
    init(_ f: @escaping ([String: Any]) -> Void) { onMessage = f }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard var d = m.body as? [String: Any] else { return }
        if m.frameInfo.isMainFrame {
            d["fr"] = nil
        } else {
            guard let top = m.webView?.url, let sc = top.scheme, let host = top.host else { return }
            let o = m.frameInfo.securityOrigin
            let port = top.port ?? (sc == "https" ? 443 : 80)
            let oport = o.port != 0 ? o.port : (o.protocol == "https" ? 443 : 80)
            guard o.protocol == sc, o.host.lowercased() == host.lowercased(), oport == port, d["fr"] is String else { return }
        }
        onMessage(d)
    }
}
