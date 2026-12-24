import Foundation

/// Cầu nối giữa web client GFN (chạy ngầm trong WKWebView) và lớp giao diện native.
///
/// Cầu nối KHÔNG gọi API riêng của NVIDIA. Nó chỉ:
///  - nghe các phản hồi JSON mà chính web client GFN đã tải (danh sách game, trạng thái hàng đợi),
///  - quét giao diện (ảnh + tên game) làm phương án dự phòng,
///  - điều khiển giao diện web để bấm "Chơi" thay người dùng.
/// Cấu trúc JSON của GFN không công bố nên bộ đọc dưới đây là suy đoán có dung sai; dùng
/// `__hkDiag()` (nút "Sao chép nhật ký" trong Cài đặt) để xem dữ liệu thật mà cầu nối đã thấy.
enum BridgeScripts {

    /// Chế độ Mobile: báo cho `injectedJS` đừng giả lập "không cảm ứng".
    static let mobileFlagJS = "window.__hkMobile = true;"

    static let bridgeJS = #"""
    (function () {
      'use strict';
      if (window.top !== window || window.__hkBridge) return;
      window.__hkBridge = true;

      var HITS = [];            // phản hồi có chứa game/hàng đợi (để chẩn đoán)
      var SEEN = [];            // URL JSON khác đã thấy
      var sent = {};            // khóa game đã gửi
      var buf = [];
      var flushT = 0;
      var totalSent = 0;
      var watchingQueue = false;

      function post(m) { try { window.webkit.messageHandlers.hkBridge.postMessage(m); } catch (e) {} }
      function now() { return Date.now(); }
      function str(v) { return typeof v === 'string' ? v : ''; }
      function nkey(s) { return String(s || '').toLowerCase().replace(/[^a-z0-9]+/g, ''); }
      function keep(arr, v, max) { arr.push(v); if (arr.length > max) arr.shift(); }

      // ---------- Lọc "không phải game": thể loại, cửa hàng, khuyến mãi, thông báo ----------
      var GENRE_KEYS = ('action adventure arcade casual family fightinggame fighting freetoplay indie rpg roleplaying shooter fps ' +
        'strategy simulation sports racing puzzle horror survival openworld platformer sandbox stealth moba mmo rhythm ' +
        'demo ingameevent').split(' ');
      var STORE_KEYS = 'epicgamesstore steam ubisoftconnect eaapp ea battlenet gog xbox microsoftstore uplay origin'.split(' ');
      var MISC_KEYS = 'allgames new popular recentlyadded recommended favorites favourites mylibrary library stores genres all featured trending'.split(' ');
      var CAT = {}, JUNK = {};
      GENRE_KEYS.forEach(function (k) { CAT[k] = 1; JUNK[k] = 1; });
      STORE_KEYS.concat(MISC_KEYS).forEach(function (k) { JUNK[k] = 1; });
      function isJunk(t) {
        var k = nkey(t);
        if (!k || k.length < 2 || JUNK[k]) return true;
        var x = String(t).trim();
        return /^-?\s*\d+\s*%$/.test(x) || /accounts?\s+connected/i.test(x) || /^\d+\s+of\s+\d+/i.test(x);
      }
      var catFound = {};

      // ---------- Duyệt xuyên Shadow DOM ----------
      function deepAll(sel) {
        var out = [];
        (function walk(root, d) {
          if (d > 12) return;
          try { Array.prototype.push.apply(out, root.querySelectorAll(sel)); } catch (e) {}
          var all;
          try { all = root.querySelectorAll('*'); } catch (e) { return; }
          for (var i = 0; i < all.length; i++) {
            if (all[i].shadowRoot) walk(all[i].shadowRoot, d + 1);
          }
        })(document, 0);
        return out;
      }
      function visible(el) {
        try { var r = el.getBoundingClientRect(); return r.width > 2 && r.height > 2; } catch (e) { return false; }
      }
      function textOf(el) { return String(el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim(); }

      // ---------- Đọc game từ JSON ----------
      var IMG_URL = /^https?:\/\/\S+$/i;
      var IMG_EXT = /\.(png|jpe?g|webp|avif)(\?|#|$)/i;
      var IMG_HOST = /nvidiagrid|nvidia\.com|cloudfront|akamai|steamstatic|cdn|image|img/i;
      var IMG_KEY = /(box|poster|cover|tile|hero|image|img|thumb|art|key)/i;
      var TITLE_KEYS = ['title', 'name', 'displayName', 'sortName', 'gameName'];
      var ID_KEYS = ['cmsId', 'id', 'appId', 'gameId', 'uuid', 'launchId'];

      function okImg(v) { return typeof v === 'string' && IMG_URL.test(v) && (IMG_EXT.test(v) || IMG_HOST.test(v)); }

      function pickImage(o) {
        var fallback = '';
        var ks = Object.keys(o);
        for (var i = 0; i < ks.length; i++) {
          var k = ks[i], v = o[k];
          if (!IMG_KEY.test(k)) continue;
          if (okImg(v)) return v;
          if (v && typeof v === 'object' && !Array.isArray(v) && okImg(v.url)) fallback = fallback || v.url;
          if (Array.isArray(v) && v.length) {
            var f = v[0];
            if (okImg(f)) fallback = fallback || f;
            else if (f && okImg(f.url)) fallback = fallback || f.url;
          }
        }
        return fallback;
      }

      function asGame(o) {
        var title = '';
        for (var i = 0; i < TITLE_KEYS.length; i++) {
          var t = o[TITLE_KEYS[i]];
          if (typeof t === 'string' && t.trim()) { title = t.trim(); break; }
        }
        if (!title || title.length > 90) return null;
        var img = pickImage(o);
        if (!img) return null;
        var id = '';
        for (var j = 0; j < ID_KEYS.length; j++) {
          var v = o[ID_KEYS[j]];
          if ((typeof v === 'string' || typeof v === 'number') && String(v)) { id = String(v); break; }
        }
        return { id: id, title: title, image: img, store: str(o.appStore) || str(o.store), genres: genresOf(o) };
      }
      function genresOf(o) {
        var out = [];
        ['genres', 'genre'].forEach(function (k) {
          var v = o[k];
          if (typeof v === 'string') v = [v];
          if (!Array.isArray(v)) return;
          v.forEach(function (x) {
            var n = typeof x === 'string' ? x : (x && (x.name || x.title || x.label));
            if (typeof n === 'string' && n.length < 30 && out.length < 6) out.push(n);
          });
        });
        return out;
      }

      function walkGames(node, depth, st, out) {
        if (!node || typeof node !== 'object' || depth > 14 || st.n > 40000) return;
        st.n++;
        if (Array.isArray(node)) {
          for (var i = 0; i < node.length; i++) walkGames(node[i], depth + 1, st, out);
          return;
        }
        var g = asGame(node);
        if (g) out.push(g);
        var ks = Object.keys(node);
        for (var j = 0; j < ks.length; j++) {
          var v = node[ks[j]];
          if (v && typeof v === 'object') walkGames(v, depth + 1, st, out);
        }
      }

      function findQueue(node, depth, st) {
        if (!node || typeof node !== 'object' || depth > 10 || st.n > 20000) return null;
        st.n++;
        if (typeof node.queuePosition === 'number') {
          return {
            position: node.queuePosition,
            eta: typeof node.seatSetupEta === 'number' ? node.seatSetupEta : null,
            step: node.seatSetupStep !== undefined ? node.seatSetupStep : null
          };
        }
        var ks = Object.keys(node);
        for (var i = 0; i < ks.length; i++) {
          var v = node[ks[i]];
          if (v && typeof v === 'object') {
            var r = findQueue(v, depth + 1, st);
            if (r) return r;
          }
        }
        return null;
      }

      function flushNow() {
        if (flushT) { clearTimeout(flushT); flushT = 0; }
        var items = buf.splice(0, buf.length);
        if (items.length) post({ kind: 'games', items: items });
      }
      var SYNCLOG = [];
      function slog(m) { SYNCLOG.push(String(m).slice(0, 140)); if (SYNCLOG.length > 30) SYNCLOG.shift(); }
      window.__hkSyncLog = SYNCLOG;

      function addGames(list) {
        for (var i = 0; i < list.length; i++) {
          var g = list[i], k = nkey(g.title);
          if (!k || isJunk(g.title)) continue;
          var hasGen = !!(g.genres && g.genres.length);
          var prev = sent[k];
          if (prev && (prev.img || !g.image) && (prev.gen || !hasGen)) continue;
          sent[k] = { img: !!g.image || (prev && prev.img), gen: hasGen || (prev && prev.gen) };
          buf.push(g);
          totalSent++;
        }
        if (buf.length && !flushT) {
          flushT = setTimeout(function () {
            flushT = 0;
            var items = buf.splice(0, buf.length);
            if (items.length) post({ kind: 'games', items: items });
          }, 350);
        }
      }

      var SKIP_URL = /google|doubleclick|gstatic|analytics|datadog|sentry|segment|adobe|newrelic|nr-data|hotjar|clarity/i;

      function handleJSON(url, json) {
        var u = String(url || '');
        if (SKIP_URL.test(u)) return;
        var entry = { url: u.slice(0, 160), games: 0, queue: false };
        try {
          var out = [];
          walkGames(json, 0, { n: 0 }, out);
          if (out.length) { entry.games = out.length; if (window.__hkSyncing) addGames(out); }
          var q = findQueue(json, 0, { n: 0 });
          if (q) {
            entry.queue = true;
            post({ kind: 'queue', position: q.position, eta: q.eta, step: q.step, source: 'api' });
          }
        } catch (e) { entry.err = String(e).slice(0, 80); }
        if (entry.games || entry.queue) keep(HITS, entry, 20);
        else if (SEEN.indexOf(entry.url) < 0) keep(SEEN, entry.url, 30);
      }

      // ---------- Nghe phản hồi fetch / XHR của chính trang ----------
      try {
        var origFetch = window.fetch;
        if (origFetch) {
          window.fetch = function () {
            var args = arguments, url = '';
            try { url = typeof args[0] === 'string' ? args[0] : ((args[0] && args[0].url) || ''); } catch (e) {}
            var p = origFetch.apply(this, args);
            try {
              p.then(function (r) {
                try {
                  var ct = (r.headers && r.headers.get('content-type')) || '';
                  if (!/json/i.test(ct)) return;
                  r.clone().text().then(function (t) {
                    if (!t || t.length > 6000000) return;
                    try { handleJSON(url, JSON.parse(t)); } catch (e) {}
                  }).catch(function () {});
                } catch (e) {}
              }).catch(function () {});
            } catch (e) {}
            return p;
          };
        }
      } catch (e) {}
      try {
        var XO = XMLHttpRequest.prototype.open, XS = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (m, u) { this.__hkU = u; return XO.apply(this, arguments); };
        XMLHttpRequest.prototype.send = function () {
          var x = this;
          try {
            x.addEventListener('load', function () {
              try {
                var ct = x.getResponseHeader('content-type') || '';
                if (!/json/i.test(ct)) return;
                var j = null;
                if (x.responseType === 'json') j = x.response;
                else if (x.responseType === '' || x.responseType === 'text') j = JSON.parse(x.responseText);
                if (j) handleJSON(x.__hkU, j);
              } catch (e) {}
            });
          } catch (e) {}
          return XS.apply(this, arguments);
        };
      } catch (e) {}

      // ---------- Quét giao diện (dự phòng) ----------
      function scanDOM(sink) {
        var items = [];
        try {
          var imgs = deepAll('img');
          for (var i = 0; i < imgs.length; i++) {
            var im = imgs[i], src = im.currentSrc || im.src || '';
            if (!/^https?:/i.test(src)) continue;
            var w = 0;
            try { w = im.getBoundingClientRect().width; } catch (e) {}
            if (w < 90) continue;
            var t = (im.getAttribute('alt') || '').trim();
            if (!t) {
              var p = im.parentElement, g = 0;
              while (p && g++ < 4 && !t) {
                var line = String(p.innerText || '').trim().split('\n')[0];
                if (line && line.length <= 70) t = line;
                p = p.parentElement;
              }
            }
            if (!t || t.length > 80 || /logo|avatar|banner|icon|profile/i.test(t)) continue;
            if (isJunk(t)) { var ck = nkey(t); if (CAT[ck]) catFound[ck] = t; continue; }
            items.push({ id: '', title: t, image: src, store: '' });
            if (sink) sink.push(t);
          }
        } catch (e) {}
        if (items.length) addGames(items);
        return items.length;
      }

      function pickScroller() {
        var best = document.scrollingElement || document.documentElement, bestH = best.scrollHeight - best.clientHeight;
        try {
          var els = deepAll('div,main,section');
          var limit = Math.min(els.length, 4000);
          for (var i = 0; i < limit; i++) {
            var el = els[i], d = el.scrollHeight - el.clientHeight;
            if (d <= 200 || d <= bestH) continue;
            var oy = getComputedStyle(el).overflowY;
            if (oy === 'auto' || oy === 'scroll') { best = el; bestH = d; }
          }
        } catch (e) {}
        return best;
      }

      // ---------- Đồng bộ ĐẦY ĐỦ ----------
      // 1) Cuộn trang chủ.  2) Vào "All Games", "Favorites", "Library" và từng ô thể loại (Action, Adventure...),
      // cuộn hết từng trang để GFN nạp mọi game, gắn nhãn theo trang đang xem.
      // Tiến trình lưu trong sessionStorage nên trang có tải lại giữa chừng vẫn chạy tiếp.
      var JOBKEY = '__hkJob';
      function saveJob(j) { try { sessionStorage.setItem(JOBKEY, JSON.stringify(j)); } catch (e) {} }
      function loadJob() { try { return JSON.parse(sessionStorage.getItem(JOBKEY) || 'null'); } catch (e) { return null; } }
      function clearJob() { try { sessionStorage.removeItem(JOBKEY); } catch (e) {} }
      function homeKey() { return location.pathname + location.hash; }
      function finishAll(full) {
        clearJob();
        window.__hkSyncing = false;
        post({ kind: 'syncDone', count: totalSent, full: !!full });
      }

      // Cuộn hết một trang, gom tên game thấy được. Dừng khi không còn game mới.
      function scanPage(maxSteps, titles, cb) {
        var step = 0, stable = 0, last = -1, sc = null;
        (function tick() {
          var sink = [];
          scanDOM(sink);
          sink.forEach(function (t) { titles[nkey(t)] = t; });
          var n = Object.keys(titles).length;
          stable = (n === last) ? stable + 1 : 0;
          last = n;
          if (!sc || step === 1) sc = pickScroller();
          var before = sc.scrollTop;
          try { sc.scrollBy(0, Math.max(300, sc.clientHeight * 0.9)); } catch (e) { sc.scrollTop += 600; }
          step++;
          var atEnd = Math.abs(sc.scrollTop - before) < 4;
          if ((atEnd && stable >= 3) || stable >= 7 || step >= maxSteps) { cb(); return; }
          setTimeout(tick, 420);
        })();
      }

      function matchTarget(el, t) {
        var s = el.getAttribute('alt') || el.getAttribute('aria-label') || el.getAttribute('title') || '';
        if (!s && el.childElementCount <= 2) s = textOf(el);
        if (!s || s.length > 60) return false;
        s = s.trim();
        return t.rx ? new RegExp(t.rx, 'i').test(s) : nkey(s) === t.want;
      }
      function findTarget(t) {
        var c = deepAll('img[alt],[aria-label],[title],a,button,[role=button],[role=tab],[role=menuitem],li,span,h1,h2,h3,h4,p,div');
        for (var i = 0; i < c.length && i < 8000; i++) {
          var el = c[i];
          if (el.tagName === 'INPUT') continue;
          if (matchTarget(el, t) && visible(el)) return el;
        }
        return null;
      }
      function locate(t, cb) {
        var sc = pickScroller(), steps = 0;
        try { sc.scrollTo(0, 0); } catch (e) {}
        setTimeout(function look() {
          var el = findTarget(t);
          if (el) { cb(el); return; }
          var before = sc.scrollTop;
          try { sc.scrollBy(0, Math.max(300, sc.clientHeight * 0.85)); } catch (e) { sc.scrollTop += 600; }
          steps++;
          if (Math.abs(sc.scrollTop - before) < 4 || steps > 40) { cb(null); return; }
          setTimeout(look, 350);
        }, 400);
      }
      function goBack(j, cb) {
        try { history.back(); } catch (e) {}
        waitFor(function () { return findSearch() && homeKey() === j.home; }, 7000, function (ok) {
          if (ok) { setTimeout(cb, 900); return; }
          j.nav = (j.nav || 0) + 1; saveJob(j);
          location.assign(location.origin + j.home);      // tải lại, resumeJob sẽ chạy tiếp
        });
      }

      // Tiêu đề hàng ("My Library") không bấm được: vào trang đầy đủ qua nút "SEE ALL" cùng hàng
      function seeAllFor(el) {
        var p = el, g = 0;
        while (p && g++ < 5) {
          p = p.parentElement || (p.getRootNode && p.getRootNode().host) || null;
          if (!p || !p.querySelectorAll) break;
          var c = p.querySelectorAll('a,button,[role=button],span,div');
          for (var i = 0; i < c.length; i++) {
            if (c[i].childElementCount > 0 || !visible(c[i])) continue;
            if (/^(see all|xem tất cả)$/i.test(textOf(c[i]))) return c[i];
          }
        }
        return null;
      }

      // ---------- Đọc thẳng các hàng trên trang chủ: "My Library" (đã sở hữu), "GFN Thursday" ----------
      function titlesIn(root) {
        var out = {};
        try {
          var imgs = root.querySelectorAll('img');
          for (var i = 0; i < imgs.length; i++) {
            var im = imgs[i], src = im.currentSrc || im.src || '';
            if (!/^https?:/i.test(src)) continue;
            var w = 0;
            try { w = im.getBoundingClientRect().width; } catch (e) {}
            if (w < 90) continue;
            var t = (im.getAttribute('alt') || '').trim();
            if (!t) {
              var p = im.parentElement, g = 0;
              while (p && g++ < 4 && !t) {
                var line = String(p.innerText || '').trim().split('\n')[0];
                if (line && line.length <= 70) t = line;
                p = p.parentElement;
              }
            }
            if (!t || t.length > 80 || /logo|avatar|banner|icon|profile/i.test(t)) continue;
            if (isJunk(t)) continue;
            out[nkey(t)] = { title: t, image: src };
          }
        } catch (e) {}
        return out;
      }
      function rowContainer(h) {
        var p = h, g = 0;
        while (p && g++ < 7) {
          p = p.parentElement || (p.getRootNode && p.getRootNode().host) || null;
          if (!p || !p.querySelectorAll) break;
          var n = p.querySelectorAll('img').length;
          if (n >= 3 && n <= 80) return p;
        }
        return null;
      }
      function hScroller(root) {
        var els = root.querySelectorAll('div,ul,section');
        for (var i = 0; i < els.length; i++) {
          var e = els[i];
          if (e.scrollWidth - e.clientWidth > 80) {
            var ox = getComputedStyle(e).overflowX;
            if (ox === 'auto' || ox === 'scroll' || ox === 'hidden') return e;
          }
        }
        return null;
      }
      // Cuộn ngang hàng để nạp hết thẻ, gom tên + ảnh, rồi gửi về app kèm nhãn
      function scanRow(root, tag, label, cb) {
        var all = {}, sc = hScroller(root), step = 0;
        function collect() {
          var f = titlesIn(root);
          Object.keys(f).forEach(function (k) { all[k] = f[k]; });
        }
        (function tick() {
          collect();
          var before = sc ? sc.scrollLeft : 0;
          if (sc) { try { sc.scrollBy(sc.clientWidth * 0.85, 0); } catch (e) { sc.scrollLeft += 500; } }
          step++;
          var atEnd = !sc || Math.abs(sc.scrollLeft - before) < 4;
          if (atEnd || step >= 30) {
            collect();
            try { if (sc) sc.scrollLeft = 0; } catch (e) {}
            var items = Object.keys(all).map(function (k) { return all[k]; });
            items.forEach(function (it) { it.id = ''; it.store = ''; });
            if (items.length) addGames(items);
            flushNow();
            var titles = items.map(function (it) { return it.title; });
            slog('hàng "' + label + '": ' + titles.length + ' game');
            if (titles.length) post({ kind: 'tag', tag: tag, titles: titles, replace: false, label: label });
            cb();
            return;
          }
          setTimeout(tick, 380);
        })();
      }
      function scanHomeRows(cb) {
        var rows = [
          { label: 'Game đã sở hữu', rx: '^my library$', tag: 'own' },
          { label: 'GFN Thursday', rx: 'gfn\\s*thursday', tag: 'thu' }
        ], i = 0;
        (function next() {
          if (i >= rows.length) { cb(); return; }
          var r = rows[i++];
          locate({ rx: r.rx }, function (el) {
            if (!el) { slog('không thấy hàng "' + r.label + '" trên trang chủ'); next(); return; }
            var box = rowContainer(el);
            if (!box) { slog('thấy tiêu đề "' + r.label + '" nhưng không thấy hàng thẻ'); next(); return; }
            try { box.scrollIntoView({ block: 'center' }); } catch (e) {}
            setTimeout(function () { scanRow(box, r.tag, r.label, next); }, 500);
          });
        })();
      }

      function runJob() {
        var j = loadJob();
        if (!j || now() - j.t0 > 25 * 60 * 1000 || (j.nav || 0) > 40 || j.i >= j.targets.length) { finishAll(true); return; }
        var t = j.targets[j.i];
        post({ kind: 'syncProgress', label: t.label, done: j.i, total: j.targets.length });
        waitFor(function () { return findSearch() && homeKey() === j.home; }, 15000, function (ok) {
          if (!ok) {
            j.nav = (j.nav || 0) + 1; saveJob(j);
            location.assign(location.origin + j.home);
            return;
          }
          locate(t, function (el) {
            if (!el) { slog('KHÔNG thấy mục "' + t.label + '" trên trang. Nút đang có: ' + diagButtons()); j.i++; saveJob(j); setTimeout(runJob, 200); return; }
            var tgtEl = el;
            if (t.tag === 'own' || t.tag === 'fav') { var sa = seeAllFor(el); if (sa) tgtEl = sa; }
            clickEl(tgtEl);
            waitFor(function () { return homeKey() !== j.home || !findTarget(t); }, 3500, function (moved) {
              if (!moved) { slog('Bấm "' + (textOf(el) || el.getAttribute('aria-label') || '?') + '" nhưng trang không đổi'); j.i++; saveJob(j); setTimeout(runJob, 200); return; }
              setTimeout(function () {
                var titles = {};
                scanPage(t.max || 80, titles, function () {
                  var list = Object.keys(titles).map(function (k) { return titles[k]; });
                  slog('trang "' + t.label + '": thấy ' + list.length + ' game, url=' + location.href.slice(0, 90));
                  flushNow();     // game phải vào kho TRƯỚC khi gắn nhãn, nếu không nhãn không có chỗ bám
                  if (t.tag) post({ kind: 'tag', tag: t.tag, titles: list, replace: !!t.replace, label: t.label });
                  j.i++; saveJob(j);
                  goBack(j, runJob);
                });
              }, 1500);
            });
          });
        });
      }

      window.__hkSyncCancel = function () { clearJob(); window.__hkSyncing = false; };

      // full = true: đồng bộ đầy đủ theo trang; false: chỉ cuộn trang chủ
      window.__hkSync = function (full) {
        if (window.__hkSyncing || loadJob()) return;
        window.__hkSyncing = true;
        var step = 0, max = 45, sc = null;
        // Quét ĐẦY ĐỦ: cuộn trang chủ, rồi vào All Games / Yêu thích / Thư viện (own) / từng thể loại.
        function after() {
          try { if (sc && sc.scrollTo) sc.scrollTo(0, 0); } catch (e) {}
          setTimeout(function () {
            scanDOM();
            if (!full) { finishAll(false); return; }
            post({ kind: 'syncProgress', label: 'Hàng My Library / GFN Thursday', done: 0, total: 3 });
            scanHomeRows(function () {
              // Sau đó vào trang đầy đủ để lấy hết game sở hữu và toàn bộ catalog
              var targets = [
                { label: 'Game đã sở hữu', rx: '^(my library|library|your library|thư viện( của tôi)?)$', tag: 'own', replace: false, max: 250 },
                { label: 'Tất cả game', rx: '^all games$', tag: '', max: 600 }
              ];
              saveJob({ t0: now(), home: homeKey(), i: 0, nav: 0, targets: targets });
              runJob();
            });
          }, 700);
        }
        function tick() {
          scanDOM();
          if (!sc) sc = pickScroller();
          var before = sc.scrollTop;
          try { sc.scrollBy(0, Math.max(300, sc.clientHeight * 0.85)); } catch (e) { sc.scrollTop += 600; }
          step++;
          var stuck = Math.abs(sc.scrollTop - before) < 4;
          if (stuck && step === 1) { sc = pickScroller(); }
          if ((stuck && step > 1) || step >= max) { after(); return; }
          setTimeout(tick, 450);
        }
        setTimeout(tick, 800);
      };

      // Trang vừa tải lại giữa lúc đang đồng bộ -> chạy tiếp
      setTimeout(function () {
        var j = loadJob();
        if (!j || window.__hkSyncing) return;
        window.__hkSyncing = true;
        runJob();
      }, 1500);

      // ---------- Bấm "Chơi" thay người dùng ----------
      function waitFor(fn, timeout, cb) {
        var t0 = now(), done = false;
        (function poll() {
          if (done) return;
          var r = null;
          try { r = fn(); } catch (e) {}
          if (r) { done = true; cb(r); return; }
          if (now() - t0 > timeout) { done = true; cb(null); return; }
          setTimeout(poll, 250);
        })();
      }

      function clickEl(el) {
        try { el.scrollIntoView({ block: 'center' }); } catch (e) {}
        var r = el.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
        ['pointerover', 'pointerenter', 'mouseover', 'mouseenter', 'pointermove', 'mousemove',
         'pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'].forEach(function (t) {
          var C = (/^pointer/.test(t) && window.PointerEvent) ? PointerEvent : MouseEvent;
          try {
            el.dispatchEvent(new C(t, {
              bubbles: true, cancelable: true, composed: true, view: window,
              clientX: x, clientY: y, button: 0, buttons: /down$/.test(t) ? 1 : 0,
              pointerType: 'mouse', isPrimary: true
            }));
          } catch (e) {}
        });
      }

      function findSearch() {
        var fast = document.querySelector('input[placeholder*="earch" i],input[type=search]');
        if (fast && visible(fast)) return fast;
        var ins = deepAll('input');
        for (var i = 0; i < ins.length; i++) {
          var h = ins[i].placeholder || ins[i].getAttribute('aria-label') || '';
          if (/search|tìm\s*kiếm/i.test(h) && visible(ins[i])) return ins[i];
        }
        return null;
      }

      function setValue(el, v) {
        try { el.focus(); } catch (e) {}
        var d = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
        if (d && d.set) d.set.call(el, v); else el.value = v;
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
      }
      function pressEnter(el) {
        ['keydown', 'keypress', 'keyup'].forEach(function (t) {
          try {
            el.dispatchEvent(new KeyboardEvent(t, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true }));
          } catch (e) {}
        });
      }

      function findTile(want) {
        var cands = deepAll('img[alt],[aria-label],[title]');
        for (var i = 0; i < cands.length; i++) {
          var el = cands[i];
          if (el.tagName === 'INPUT') continue;
          var t = el.getAttribute('alt') || el.getAttribute('aria-label') || el.getAttribute('title') || '';
          if (nkey(t) === want && visible(el)) return el;
        }
        var all = deepAll('a,button,[role=button],h1,h2,h3,h4,span,p,div');
        for (var j = 0; j < all.length; j++) {
          var e2 = all[j];
          if (e2.childElementCount > 0) continue;
          var tx = textOf(e2);
          if (tx && tx.length < 90 && nkey(tx) === want && visible(e2)) return e2;
        }
        return null;
      }

      var PLAY_RE = /^(play|play now|play game|play free|play for free|start playing|chơi|chơi ngay|bắt đầu chơi|jugar|jouer|spielen)$/i;
      var PLAY_LOOSE = /^(play|chơi)(\s+\S+){0,3}$/i;          // "Play on GeForce NOW", "Play Genshin Impact"
      var PLAY_BAD = /\b(store|trailer|demo|install|video|preview)\b/i;
      var RESUME_RE = /^(resume|resume game|resume playing|tiếp tục|chơi tiếp|tiếp tục chơi)$/i;
      var CLICKABLE = 'button,[role=button],a,[role=link],[tabindex],[class*="button" i],[class*="btn" i]';
      function labelOf(el) {
        var t = textOf(el);
        if (t) return t;
        return String(el.getAttribute('aria-label') || el.getAttribute('title') || '').replace(/\s+/g, ' ').trim();
      }
      // Phần tử tìm được có thể là khối bao ngoài (vd div.evidence-panel-button-group chứa cả PLAY và VIEW DETAILS):
      // đi xuống tìm phần tử con có chữ Play/Resume rồi ưu tiên thẻ button/a bao nó.
      function refinePlay(el) {
        try {
          var best = null, all = el.querySelectorAll('*');
          for (var i = 0; i < all.length; i++) {
            var d = all[i];
            if (!visible(d)) continue;
            var t = textOf(d);
            if (!t || t.length > 24) continue;
            if (!(PLAY_RE.test(t) || RESUME_RE.test(t) || (PLAY_LOOSE.test(t) && !PLAY_BAD.test(t)))) continue;
            if (!best || d.childElementCount <= best.childElementCount) best = d;
          }
          if (!best) return el;
          var b = best.closest ? best.closest('button,[role=button],a,[tabindex]') : null;
          return (b && el.contains(b)) ? b : best;
        } catch (e) { return el; }
      }
      var STRICT = false;
      function inEvidence(el) {
        try { return !!(el.closest && el.closest('[class*="evidence-panel" i]')); } catch (e) { return false; }
      }
      // Chỉ nhận nút PLAY ở khung chi tiết / trang game, bỏ qua PLAY trong khung xem nhanh (hover) mà bấm giả lập không ăn
      function findPlayStrict() {
        STRICT = true;
        try { return findPlay(); } finally { STRICT = false; }
      }
      function findPlay() {
        var raw = findPlayRaw();
        return raw ? refinePlay(raw) : null;
      }
      function findPlayRaw() {
        var bs = deepAll(CLICKABLE), loose = null;
        for (var i = 0; i < bs.length; i++) {
          if (!visible(bs[i])) continue;
          if (STRICT && inEvidence(bs[i])) continue;
          var t = labelOf(bs[i]);
          if (!t || t.length > 40) continue;
          if (PLAY_RE.test(t) || RESUME_RE.test(t)) return bs[i];
          if (!loose && PLAY_LOOSE.test(t) && !PLAY_BAD.test(t)) loose = bs[i];
        }
        return loose || findPlayByText();
      }
      // Dự phòng: nút PLAY của GFN (vd bản Genshin có biểu ngữ "New Update") có thể là thẻ tuỳ biến / div
      // không có role, tabindex hay class "button" -> quét MỌI phần tử, lấy phần tử có chữ đúng là Play/Resume.
      function findPlayByText() {
        var all = deepAll('*'), best = null, bestTop = 1e9;
        for (var i = 0; i < all.length; i++) {
          var el = all[i];
          if (el.childElementCount > 3 || !visible(el)) continue;
          if (STRICT && inEvidence(el)) continue;
          var t = textOf(el);
          if (!t || t.length > 24) continue;
          if (!(PLAY_RE.test(t) || RESUME_RE.test(t))) continue;
          var r = el.getBoundingClientRect();
          if (r.width > 420 || r.height > 120) continue;              // bỏ khung to chỉ tình cờ chứa chữ Play
          if (r.top < bestTop) { best = el; bestTop = r.top; }        // nút nằm cao nhất = nút ở khung chi tiết
        }
        return best;
      }
      function diagPlayish() {
        var out = [];
        deepAll('*').forEach(function (el) {
          if (out.length >= 6 || el.childElementCount > 3 || !visible(el)) return;
          var t = textOf(el);
          if (t && t.length <= 24 && /play|chơi|resume/i.test(t)) {
            out.push(el.tagName.toLowerCase() + '.' + String(el.className && el.className.baseVal !== undefined ? el.className.baseVal : el.className).slice(0, 40) + '="' + t + '"');
          }
        });
        return out.join(' ; ');
      }
      // Liệt kê nút đang hiện trên trang (để báo lỗi có thông tin, không đoán mò)
      function diagButtons() {
        var out = [], seen = {};
        deepAll(CLICKABLE).forEach(function (el) {
          if (out.length >= 14 || !visible(el)) return;
          var t = labelOf(el);
          if (!t || t.length > 26) return;
          var k = t.toLowerCase();
          if (seen[k]) return;
          seen[k] = 1; out.push(t);
        });
        return out.join(' | ');
      }
      function cardOf(el) {
        var p = el, g = 0;
        while (p && g++ < 7) {
          p = p.parentElement || (p.getRootNode && p.getRootNode().host) || null;
          if (p && p.matches && p.matches('a,[role=button],[role=link],[tabindex],[class*="card" i],[class*="tile" i]')) return p;
        }
        return null;
      }
      // Nút Resume đang hiện trên trang (kèm tên game gần nhất nếu đọc được)
      function findResume() {
        var bs = deepAll('button,[role=button],a');
        for (var i = 0; i < bs.length; i++) {
          if (RESUME_RE.test(textOf(bs[i])) && visible(bs[i])) return bs[i];
        }
        return null;
      }
      function titleNear(el) {
        var p = el, g = 0;
        while (p && g++ < 8) {
          p = p.parentElement || (p.getRootNode && p.getRootNode().host) || null;
          if (!p) break;
          var h = p.querySelector && p.querySelector('h1,h2,h3,[class*=title i]');
          var t = h ? textOf(h) : '';
          if (t && t.length <= 90 && !RESUME_RE.test(t)) return t;
        }
        return '';
      }

      var Q1 = /(?:position\s*in\s*queue|queue\s*position|your\s*position|in\s*queue|hàng\s*đợi)[^0-9\n]{0,60}#?(\d{1,6})/i;
      var Q2 = /#?(\d{1,6})\s*(?:th|st|nd|rd)?\s*(?:in\s*(?:the\s*)?(?:queue|line)|trong\s*hàng\s*đợi)/i;
      var Q3 = /(\d{1,6})\s*(?:users?|players?|people|gamers?|others?|người(?:\s*chơi)?)\s*(?:ahead|in\s*front|waiting|đang\s*chờ|phía\s*trước)/i;
      var Q4 = /(?:ahead\s*of\s*you|in\s*front\s*of\s*you|trước\s*bạn)[^0-9\n]{0,30}(\d{1,6})/i;
      function queueFromDOM() {
        var t = '';
        try { t = (document.body && document.body.innerText) || ''; } catch (e) {}
        if (t.length > 20000) t = t.slice(0, 20000);
        var m = Q1.exec(t) || Q2.exec(t);
        if (m) return parseInt(m[1], 10);
        // "12 users/players ahead of you", "12 people in front of you" -> người đứng trước (vị trí = n + 1)
        var m3 = Q3.exec(t) || Q4.exec(t);
        return m3 ? parseInt(m3[1], 10) + 1 : null;
      }

      // ---------- Sau khi bấm PLAY: đọc màn hình GFN, tự bấm hộp thoại xác nhận, báo chữ thật về app ----------
      var CONFIRM_RE = /^(continue|confirm|ok|okay|got it|play anyway|play|start|start playing|launch|proceed|yes|accept|agree|next|try now|tiếp tục|xác nhận|đồng ý|chơi)$/i;
      var CONFIRM_BAD = /(upgrade|subscribe|buy|purchase|sign up|join|membership|nâng cấp|mua|đăng ký)/i;
      var STATUS_RE = /(wait|queue|seat|server|prepar|setting up|starting|estimated|ahead|position|rig|session|hàng đợi|đang chờ|chuẩn bị|ước tính)/i;
      function modalRoot() {
        var c = deepAll('[role=dialog],[role=alertdialog],[aria-modal=true],[class*="modal" i],[class*="dialog" i],[class*="popup" i],[class*="overlay" i]');
        for (var i = 0; i < c.length; i++) {
          if (!visible(c[i])) continue;
          var r = c[i].getBoundingClientRect();
          if (r.width > 120 && r.height > 60 && r.width < window.innerWidth * 0.98 + 1) return c[i];
        }
        return null;
      }
      function screenText() {
        var m = modalRoot(), t = '';
        try { t = m ? String(m.innerText || '') : ''; } catch (e) {}
        if (!t) {
          try { t = (document.body && document.body.innerText) || ''; } catch (e) {}
          t = t.split('\n').filter(function (l) { l = l.trim(); return l && l.length < 120 && STATUS_RE.test(l); }).join(' · ');
        }
        return t.replace(/\s+/g, ' ').trim().slice(0, 220);
      }
      var postPlayT = 0;
      function descr(el) {
        try {
          var c = el.className && el.className.baseVal !== undefined ? el.className.baseVal : el.className;
          return el.tagName.toLowerCase() + (c ? '.' + String(c).split(/\s+/)[0].slice(0, 28) : '') + '="' + labelOf(el).slice(0, 20) + '"';
        } catch (e) { return '?'; }
      }
      function nativeClick(el) {
        try { el.click(); } catch (e) {}
      }
      function pointClick(el) {
        // Bấm vào đúng phần tử đang nằm ở giữa nút (có thể là lớp phủ / phần tử con nhận sự kiện)
        try {
          var r = el.getBoundingClientRect();
          var top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
          var tries = 0;
          while (top && tries++ < 4) { clickEl(top); nativeClick(top); top = top.parentElement; }
        } catch (e) {}
      }
      function postPlayMonitor(playBtn) {
        if (postPlayT) clearInterval(postPlayT);
        var n = 0, lastText = '', clicked = {};
        if (playBtn) post({ kind: 'launch', step: 'screen', text: 'Đã bấm: ' + descr(playBtn) });
        postPlayT = setInterval(function () {
          n++;
          if (window.__gfnStreamActive || n > 60) { clearInterval(postPlayT); postPlayT = 0; return; }
          var moving = queueFromDOM() !== null || !!modalRoot();
          if (playBtn && !moving && (n === 4 || n === 8 || n === 14)) {
            // Chưa thấy phản ứng sau khi bấm: thử cách bấm khác
            if (!visible(playBtn)) { post({ kind: 'launch', step: 'screen', text: 'Nút PLAY đã biến mất, đang chờ GFN…' }); }
            else if (n === 4) { nativeClick(playBtn); post({ kind: 'launch', step: 'screen', text: 'Bấm lại (click gốc): ' + descr(playBtn) }); }
            else if (n === 8) { pointClick(playBtn); post({ kind: 'launch', step: 'screen', text: 'Bấm lại tại toạ độ nút: ' + descr(playBtn) }); }
            else {
              var again = findPlay();
              if (again) { clickEl(again); nativeClick(again); post({ kind: 'launch', step: 'screen', text: 'Tìm lại nút Play: ' + descr(again) }); }
            }
          }
          try {
            var m = modalRoot();
            if (m) {
              var bs = Array.prototype.slice.call(m.querySelectorAll(CLICKABLE));
              for (var i = 0; i < bs.length; i++) {
                var el = bs[i];
                if (!visible(el)) continue;
                var lb = labelOf(el);
                if (lb && lb.length <= 30 && CONFIRM_RE.test(lb) && !CONFIRM_BAD.test(lb) && !clicked[lb + n % 6]) {
                  clicked[lb + n % 6] = 1;
                  post({ kind: 'launch', step: 'screen', text: 'Đang xác nhận: ' + lb });
                  clickEl(el);
                  return;
                }
              }
            }
            var t = screenText();
            if (t && t !== lastText) { lastText = t; post({ kind: 'launch', step: 'screen', text: t }); }
            if (n === 25 || n === 55) {
              post({ kind: 'launch', step: 'screen', text: 'Trang GFN hiện: ' + (diagButtons() || '(không có nút)') });
            }
          } catch (e) {}
        }, 1500);
      }

      window.__hkLaunch = function (id, title, mode) {
        var want = nkey(title);
        function fail(reason) { watchingQueue = false; post({ kind: 'launch', step: 'failed', reason: reason }); }
        post({ kind: 'launch', step: 'search' });
        waitFor(findSearch, 8000, function (input) {
          if (!input) return fail('Không thấy ô tìm kiếm của GFN (chưa đăng nhập hoặc trang chưa tải xong).');
          setValue(input, title);
          pressEnter(input);
          post({ kind: 'launch', step: 'results' });
          waitFor(function () { return findTile(want); }, 12000, function (tile) {
            if (!tile) return fail('Không thấy game "' + title + '" trong kết quả tìm kiếm.');
            if (mode === 'browse') {          // chỉ mở trang game trên web GFN, không bấm Chơi
              clickEl(tile);
              post({ kind: 'launch', step: 'browse' });
              return;
            }
            clickEl(tile);
            post({ kind: 'launch', step: 'detail' });
            function go(btn) {
              var isResume = RESUME_RE.test(textOf(btn));
              if (isResume && mode !== 'resume') {
                // Game đang chạy sẵn trên máy chủ: không tự vào, để app hiện "ĐANG CHƠI"
                post({ kind: 'launch', step: 'resumable' });
                return;
              }
              if (!isResume && mode === 'resume') post({ kind: 'launch', step: 'notRunning' });
              clickEl(btn);
              watchingQueue = true;
              post({ kind: 'launch', step: isResume ? 'resume' : 'play' });
              setTimeout(function () { watchingQueue = false; }, 15 * 60 * 1000);
              if (!isResume) postPlayMonitor(btn);
            }
            waitFor(findPlayStrict, 4000, function (btn) {
              if (btn) return go(btn);
              // Chưa thấy PLAY: GFN có thể mới hiện khung xem nhanh với nút "VIEW DETAILS" -> bấm để mở trang chi tiết
              var DETAILS_RE = /^(view details|details|see details|xem chi tiết|chi tiết)$/i;
              var det = findByText(DETAILS_RE, CLICKABLE);
              if (det) { clickEl(det); }
              else { var card = cardOf(tile); if (card) clickEl(card); }
              waitFor(findPlayStrict, 8000, function (btn2) {
                if (!btn2 && det) {                 // vẫn chưa có: thử bấm thẻ bao quanh
                  var c2 = cardOf(tile);
                  if (c2) clickEl(c2);
                  return waitFor(findPlayStrict, 6000, finish);
                }
                finish(btn2);
              });
              function finish(btn2) {
                if (!btn2) btn2 = findPlay();          // cuối cùng mới dùng PLAY của khung xem nhanh
                if (btn2) return go(btn2);
                if (window.__gfnStreamActive || queueFromDOM() !== null) {   // game đã tự vào hàng chờ / stream
                  watchingQueue = true;
                  post({ kind: 'launch', step: 'play' });
                  return;
                }
                var d = diagButtons() + ' || ' + diagPlayish();
                window.__hkLaunchDiag = d;
                fail('Không thấy nút PLAY của game.' + (d ? ' Trên trang đang có: ' + d : ' Trang chưa hiện nút nào.'));
              }
            });
          });
        });
      };

      // ---------- Mở Settings > Connections (đăng nhập thêm tài khoản game) ----------
      function findByText(rx, sel) {
        var els = deepAll(sel);
        for (var i = 0; i < els.length; i++) {
          if (!visible(els[i])) continue;
          var t = labelOf(els[i]);
          if (t && t.length < 30 && rx.test(t)) return els[i];
        }
        return null;
      }
      function findUserMenu() {
        var USER_RE = /free|performance|ultimate|priority|founders?|premium|member/i;
        var w = window.innerWidth, best = null;
        deepAll('button,[role=button],a,[tabindex],[aria-haspopup]').forEach(function (el) {
          if (best || !visible(el)) return;
          var r = el.getBoundingClientRect();
          if (r.top > 120 || r.left < w * 0.55 || r.width < 40) return;
          var t = labelOf(el);
          if (USER_RE.test(t) || el.hasAttribute('aria-haspopup')) best = el;
        });
        return best;
      }
      window.__hkOpenConnections = function () {
        var SET = /^(settings|cài đặt)$/i, CON = /^(connections|kết nối)$/i, SEL = CLICKABLE + ',li,span,div';
        function toConnections() {
          waitFor(function () { return findByText(CON, SEL); }, 6000, function (c) {
            if (!c) return post({ kind: 'launch', step: 'failed', reason: 'Không thấy mục Connections. Bạn tự bấm tên tài khoản › Settings › Connections nhé.' });
            clickEl(c);
            post({ kind: 'launch', step: 'browse' });
          });
        }
        if (findByText(CON, SEL)) { toConnections(); return; }              // đang ở trang Settings sẵn
        waitFor(findUserMenu, 8000, function (menu) {
          if (!menu) return post({ kind: 'launch', step: 'failed', reason: 'Không thấy menu tài khoản của GFN. Bạn tự bấm tên tài khoản › Settings › Connections nhé.' });
          clickEl(menu);
          waitFor(function () { return findByText(SET, SEL); }, 5000, function (st) {
            if (!st) return post({ kind: 'launch', step: 'failed', reason: 'Không thấy mục Settings. Bạn tự mở Settings › Connections nhé.' });
            clickEl(st);
            toConnections();
          });
        });
      };

      // ---------- Nhịp trạng thái ----------
      setInterval(function () {
        var m = { kind: 'state', host: location.host, path: location.pathname, loggedIn: !!findSearch(), streaming: !!window.__gfnStreamActive };
        if (!window.__gfnStreamActive) {
          var rb = findResume();
          if (rb) { m.resume = true; m.resumeTitle = titleNear(rb); }
        }
        if (watchingQueue && !window.__gfnStreamActive) {
          var q = queueFromDOM();
          if (q !== null) m.queue = q;
        }
        post(m);
      }, 2000);

      // ---------- Chẩn đoán ----------
      window.__hkDiag = function () {
        return JSON.stringify({
          url: location.href, totalSent: totalSent, watchingQueue: watchingQueue,
          hits: HITS, seenJson: SEEN, launchDiag: window.__hkLaunchDiag || '', syncLog: SYNCLOG
        }, null, 1);
      };
    })();
    """#
}
