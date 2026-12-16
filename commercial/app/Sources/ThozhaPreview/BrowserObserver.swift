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
      var SEL = 'a[href],button,input,select,textarea,summary,dialog,[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[role=textbox],[role=searchbox],[role=combobox],[role=dialog],[role=alertdialog],[role=menu],[role=listbox],[role=alert],[contenteditable=true],[contenteditable=""]';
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
          else if (!label && isEditable(e)) label = e.getAttribute('placeholder') || (e.labels && e.labels[0] && e.labels[0].innerText) || e.name || '';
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
        attributeFilter: ['disabled', 'aria-expanded', 'aria-checked', 'aria-label', 'aria-disabled', 'aria-hidden', 'aria-modal', 'aria-busy', 'hidden', 'role', 'open', 'href'] };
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
          if (visSig.get(e) === sig) continue; visSig.set(e, sig);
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
      function noteAct(ev){ var p = ev.composedPath && ev.composedPath(), t = (p && p[0]) || ev.target; if (t && t.nodeType === 1) { act = (t.closest && t.closest(SEL)) || t; actAt = Date.now(); } }
      ['click', 'pointerdown', 'keydown', 'change', 'submit'].forEach(function(ev){ document.addEventListener(ev, noteAct, true); });
      MO = new MutationObserver(function(muts){
        var now = Date.now(); rate = rate * Math.max(0, 1 - (now - rateAt) / 5000) + muts.length; rateAt = now;
        var budget = 300;
        for (var i = 0; i < muts.length && budget > 0; i++, budget--) {
          var m = muts[i], rel = related(m.target);
          if (m.type === 'childList') {
            m.addedNodes.forEach(function(x){ var tmp = new Set(); collect(x, tmp); tmp.forEach(function(e){ pendingAdd.add(e); if (rel || related(x)) relSet.add(e); }); });
            m.removedNodes.forEach(function(x){ if (x.nodeType !== 1) return; var l = []; if (relevant(x)) l.push(x); if (x.querySelectorAll) [].push.apply(l, [].slice.call(x.querySelectorAll(SEL), 0, 100));
              l.forEach(function(e){ var i2 = ids.get(e); if (i2 && !e.isConnected) pendingRm.push({ id: i2, e: e, rel: rel || related(x) }); }); });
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
