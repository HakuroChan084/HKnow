import Foundation

/// Các script chèn thêm vào trang GeForce NOW (ngoài `injectedJS` và `BrowseMode.desktopJS`).
enum GFNScripts {

    /// Phát hiện luồng game WebRTC đang chạy (`<video>` có MediaStream và đang phát).
    /// Báo về Swift qua `gfnStream` (true/false) và đặt `window.__gfnStreamActive`.
    /// Ngoài luồng game (sảnh, hồ sơ, cài đặt) app KHÔNG can thiệp cảm ứng nào.
    static let streamDetectJS = #"""
    (function () {
      'use strict';
      if (window.parent !== window) return;
      var last = null;
      function isLive(v) {
        try {
          var s = v.srcObject;
          var hasStream = !!(s && (typeof MediaStream === 'undefined' || s instanceof MediaStream));
          return hasStream && !v.paused && !v.ended && v.readyState >= 2;
        } catch (e) { return false; }
      }
      function check() {
        var active = false;
        try {
          var vs = document.getElementsByTagName('video');
          for (var i = 0; i < vs.length; i++) { if (isLive(vs[i])) { active = true; break; } }
        } catch (e) {}
        window.__gfnStreamActive = active;
        if (active === last) return;
        last = active;
        try { window.webkit.messageHandlers.gfnStream.postMessage(active); } catch (e) {}
      }
      ['playing', 'play', 'pause', 'ended', 'emptied', 'loadeddata', 'abort'].forEach(function (t) {
        document.addEventListener(t, function (e) {
          if (e.target && e.target.tagName === 'VIDEO') setTimeout(check, 0);
        }, true);
      });
      try {
        new MutationObserver(function () { setTimeout(check, 0); })
          .observe(document, { childList: true, subtree: true });
      } catch (e) {}
      window.__gfnCheckStream = check;
      setInterval(check, 1000);   // phòng khi srcObject đổi mà không có sự kiện nào
      check();
    })();
    """#

    /// Ép mở các dropdown GFN bị "kẹt" trên WebKit iOS/iPadOS 27.3 (chỉ hiện hover/active, menu không mở).
    /// Chỉ chạy ở trang KHÔNG stream; không bao giờ gọi preventDefault() trên touch/click.
    /// Cách làm: để sự kiện native chạy trước, sau ~90ms nếu menu vẫn chưa mở thì mới bắn chuỗi
    /// PointerEvent/MouseEvent + KeyboardEvent (nhờ vậy không bị mở rồi đóng ngay).
    static let dropdownFixJS = #"""
    (function () {
      'use strict';
      if (window.parent !== window) return;
      if (window.__gfnDropdownFix) return;
      window.__gfnDropdownFix = true;

      var TRIGGER = '[role="combobox"],[aria-haspopup="listbox"],[aria-haspopup="menu"],' +
                    '.mat-select-trigger,.mat-mdc-select-trigger,mat-select,select,' +
                    'button[aria-expanded],[aria-haspopup="true"]';
      var PANEL = '[role="listbox"],[role="menu"],.cdk-overlay-pane,.mat-select-panel,.mat-mdc-select-panel';
      var busy = false;

      function streaming() {
        return !!window.__gfnStreamActive || !!document.querySelector('video');
      }
      // Duyệt xuyên Shadow DOM (chỉ các shadowRoot "open")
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
      // elementFromPoint xuyên shadow root
      function deepFromPoint(x, y) {
        var el = document.elementFromPoint(x, y), guard = 0;
        while (el && el.shadowRoot && guard++ < 12) {
          var inner = el.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === el) break;
          el = inner;
        }
        return el;
      }
      function matchUp(start) {
        // đi lên qua cả ranh giới shadow (parentNode -> host)
        var n = start, guard = 0;
        while (n && guard++ < 40) {
          if (n.nodeType === 1) {
            try { if (n.matches && n.matches(TRIGGER)) return n; } catch (e) {}
          }
          n = n.parentNode || n.host || null;
        }
        return null;
      }
      function findTrigger(e) {
        try {
          var path = e.composedPath ? e.composedPath() : [];
          for (var i = 0; i < path.length; i++) {
            var n = path[i];
            if (n && n.nodeType === 1 && n.matches && n.matches(TRIGGER)) return n;
          }
          var t = matchUp(e.target);
          if (t) return t;
          var pt = (e.changedTouches && e.changedTouches[0]) || e;
          if (pt && typeof pt.clientX === 'number') return matchUp(deepFromPoint(pt.clientX, pt.clientY));
        } catch (x) {}
        return null;
      }
      function panelCount() {
        try { return deepAll(PANEL).length; } catch (e) { return 0; }
      }
      function isOpen(el, before) {
        if (el.getAttribute && el.getAttribute('aria-expanded') === 'true') return true;
        var n = el, g = 0;
        while (n && g++ < 40) {
          if (n.nodeType === 1 && n.getAttribute && n.getAttribute('aria-expanded') === 'true') return true;
          n = n.parentNode || n.host || null;
        }
        return panelCount() > before;
      }
      function rect(el) {
        var r = el.getBoundingClientRect();
        return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
      }
      function mouseInit(el, extra) {
        var p = rect(el);
        var o = { bubbles: true, cancelable: true, composed: true, view: window,
                  clientX: p.x, clientY: p.y, screenX: p.x, screenY: p.y,
                  button: 0, buttons: 0, detail: 1 };
        for (var k in extra) o[k] = extra[k];
        return o;
      }
      function firePointer(el, type, buttons) {
        if (!window.PointerEvent) return;
        var o = mouseInit(el, { buttons: buttons, pointerType: 'mouse', pointerId: 1, isPrimary: true });
        el.dispatchEvent(new PointerEvent(type, o));
      }
      function fireMouse(el, type, buttons) {
        el.dispatchEvent(new MouseEvent(type, mouseInit(el, { buttons: buttons })));
      }
      function fireKey(el, type, key, code, keyCode) {
        var ev = new KeyboardEvent(type, { key: key, code: code, bubbles: true, cancelable: true, composed: true, view: window });
        try {
          Object.defineProperty(ev, 'keyCode', { value: keyCode });
          Object.defineProperty(ev, 'which', { value: keyCode });
        } catch (e) {}
        el.dispatchEvent(ev);
      }

      function forceOpen(el) {
        if (streaming() || !el.isConnected) return;
        var tag = (el.tagName || '').toLowerCase();
        try { el.focus({ preventScroll: true }); } catch (e) { try { el.focus(); } catch (e2) {} }
        // <select> gốc: để iOS tự hiện bộ chọn, chỉ cần focus (blur xử lý ở sự kiện change)
        if (tag === 'select') return;

        var before = panelCount();
        busy = true;
        try {
          firePointer(el, 'pointerdown', 1);
          fireMouse(el, 'mousedown', 1);
          firePointer(el, 'pointerup', 0);
          fireMouse(el, 'mouseup', 0);
          fireMouse(el, 'click', 0);
        } finally { busy = false; }

        setTimeout(function () {
          if (streaming() || isOpen(el, before)) return;
          busy = true;
          try {
            fireKey(el, 'keydown', 'Enter', 'Enter', 13); fireKey(el, 'keyup', 'Enter', 'Enter', 13);
          } finally { busy = false; }
          setTimeout(function () {
            if (streaming() || isOpen(el, before)) return;
            busy = true;
            try {
              fireKey(el, 'keydown', ' ', 'Space', 32); fireKey(el, 'keyup', ' ', 'Space', 32);
            } finally { busy = false; }
          }, 90);
        }, 90);
      }

      // Nhớ trạng thái trước khi native xử lý, rồi kiểm tra lại sau ~90ms
      function handle(e) {
        if (busy || !e.isTrusted || streaming()) return;
        var el = findTrigger(e);
        if (!el) return;
        var before = panelCount();
        setTimeout(function () {
          if (streaming() || !el.isConnected) return;
          if ((el.tagName || '').toLowerCase() === 'select') {
            try { el.focus({ preventScroll: true }); } catch (x) {}
            return;
          }
          if (isOpen(el, before)) return;      // native đã mở rồi -> không làm gì thêm
          forceOpen(el);
        }, 90);
      }

      // Lắng nghe thụ động (passive), TUYỆT ĐỐI không preventDefault
      document.addEventListener('touchend', handle, { capture: true, passive: true });
      document.addEventListener('click', handle, { capture: true, passive: true });

      // Chống kẹt focus của WebKit 27.3: tự blur <select> sau khi chọn
      document.addEventListener('change', function (e) {
        var t = e.target;
        if (t && t.tagName === 'SELECT') {
          setTimeout(function () { try { t.blur(); } catch (x) {} }, 0);
        }
      }, true);
    })();
    """#

    /// Bộ chọn vùng Server. `zone` rỗng = Auto.
    /// - `window.__hkSetServer(zone)`: lưu vùng, sửa mọi khóa localStorage/sessionStorage liên quan
    ///   đến server/zone/region mà GFN dùng, rồi tải lại trang.
    /// - Chặn fetch/XHR: khi GFN TẠO phiên stream (POST .../v2/session) thì đổi host cloudmatch
    ///   sang zone đã chọn và sửa trường zone trong body JSON.
    /// - `window.__hkDump()`: chuỗi JSON các khóa lưu trữ (đã che token) để xem GFN lưu server ở đâu.
    static func serverSwitcherJS(zone: String) -> String {
        let safe = zone.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return "(function(){var __INIT_ZONE__ = '\(safe)';\n" + serverSwitcherBody
    }

    private static let serverSwitcherBody = #"""
      'use strict';
      if (window.__hkServerInstalled) return;
      window.__hkServerInstalled = true;
      window.__hkZone = __INIT_ZONE__;

      var ZONE_RE = /^NP-[A-Z0-9]{2,5}-\d{1,3}$/i;
      var KEY_RE = /server|zone|region|location|datacenter|cloudmatch|gfn/i;
      var SECRET_RE = /token|auth|jwt|secret|pass|bearer|cred|cookie/i;
      var BACKUP = '__hkBackup';

      function zone() { return window.__hkZone || ''; }
      function isZoneVal(v) { return typeof v === 'string' && (ZONE_RE.test(v) || /^auto$/i.test(v)); }

      // ---------- Ghi cấu hình vào web storage ----------
      function deepReplace(o, z, depth) {
        var n = 0;
        if (!o || typeof o !== 'object' || depth > 8) return 0;
        Object.keys(o).forEach(function (k) {
          var v = o[k];
          if (typeof v === 'string') {
            if (KEY_RE.test(k) && isZoneVal(v)) { o[k] = z; n++; }
          } else if (v && typeof v === 'object') {
            n += deepReplace(v, z, depth + 1);
          }
        });
        return n;
      }
      function loadBackup(store) {
        try { return JSON.parse(store.getItem(BACKUP) || '{}'); } catch (e) { return {}; }
      }
      function patchStore(store, z) {
        var changed = 0, bk = loadBackup(store);
        var keys = [];
        try { for (var i = 0; i < store.length; i++) keys.push(store.key(i)); } catch (e) { return 0; }
        keys.forEach(function (k) {
          if (!k || k.indexOf('__hk') === 0 || SECRET_RE.test(k)) return;
          var raw = store.getItem(k);
          if (!raw) return;
          var out = null;
          if (z === '') {                       // về Auto: khôi phục bản gốc nếu có
            if (bk[k] != null) { out = bk[k]; delete bk[k]; }
          } else {
            var parsed = null;
            try { parsed = JSON.parse(raw); } catch (e) {}
            if (parsed && typeof parsed === 'object') {
              if (deepReplace(parsed, z, 0) > 0) out = JSON.stringify(parsed);
            } else if (KEY_RE.test(k) && isZoneVal(raw.replace(/^"|"$/g, ''))) {
              out = (raw.charAt(0) === '"') ? JSON.stringify(z) : z;
            } else if (parsed !== null && typeof parsed === 'string' && KEY_RE.test(k) && isZoneVal(parsed)) {
              out = JSON.stringify(z);
            }
            if (out !== null && bk[k] == null) bk[k] = raw;
          }
          if (out !== null && out !== raw) { try { store.setItem(k, out); changed++; } catch (e) {} }
        });
        try { store.setItem(BACKUP, JSON.stringify(bk)); } catch (e) {}
        return changed;
      }

      // ---------- Đổi vùng khi GFN tạo phiên stream ----------
      var HOST_RE = /^(https?:\/\/)([a-z0-9-]+)(\.cloudmatch(?:beta)?\.nvidiagrid\.net)/i;
      var SESSION_RE = /\/v2\/session(?:\?|$)/i;
      function rewriteUrl(u, method) {
        var z = zone();
        if (!z || typeof u !== 'string') return u;
        if ((method || 'GET').toUpperCase() !== 'POST' || !SESSION_RE.test(u)) return u;
        var m = u.match(HOST_RE);
        if (!m) return u;
        return m[1] + z.toLowerCase() + m[3] + u.slice(m[0].length);
      }
      function rewriteBody(b) {
        var z = zone();
        if (!z || typeof b !== 'string' || b.charAt(0) !== '{') return b;
        try {
          var o = JSON.parse(b), n = 0;
          (function walk(x, d) {
            if (!x || typeof x !== 'object' || d > 8) return;
            Object.keys(x).forEach(function (k) {
              if (typeof x[k] === 'string') {
                var exact = /^(zone|zoneid|zone_id|requestedzone|preferredzone)$/i.test(k);
                if (/zone/i.test(k) && (isZoneVal(x[k]) || (exact && x[k] === ''))) { x[k] = z; n++; }
              } else if (x[k] === null) {
                if (/^(zone|zoneid|zone_id|requestedzone|preferredzone)$/i.test(k)) { x[k] = z; n++; }
              } else walk(x[k], d + 1);
            });
          })(o, 0);
          return n ? JSON.stringify(o) : b;
        } catch (e) { return b; }
      }

      try {
        var _fetch = window.fetch;
        if (_fetch) {
          window.fetch = function (input, init) {
            try {
              var isReq = typeof Request !== 'undefined' && input instanceof Request;
              var url = isReq ? input.url : String(input);
              var method = (init && init.method) || (isReq ? input.method : 'GET');
              var nu = rewriteUrl(url, method);
              var changedUrl = nu !== url;
              if (init && typeof init.body === 'string') {
                var nb = rewriteBody(init.body);
                if (nb !== init.body) { init = Object.assign({}, init, { body: nb }); }
              }
              if (changedUrl) input = isReq ? new Request(nu, input) : nu;
            } catch (e) {}
            return _fetch.call(this, input, init);
          };
        }
        var _open = XMLHttpRequest.prototype.open, _send = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          var a = Array.prototype.slice.call(arguments);
          try { this.__hkSession = (String(method).toUpperCase() === 'POST') && SESSION_RE.test(String(url)); a[1] = rewriteUrl(String(url), method); } catch (e) {}
          return _open.apply(this, a);
        };
        XMLHttpRequest.prototype.send = function (body) {
          try { if (this.__hkSession) body = rewriteBody(body); } catch (e) {}
          return _send.call(this, body);
        };
      } catch (e) {}

      // ---------- API cho Swift ----------
      // Đổi vùng KHÔNG tải lại trang (dùng cho bảng chọn native). Trả về số khóa đã sửa, -1 nếu mã sai.
      window.__hkSetZone = function (z) {
        z = (z || '').toString().trim().toUpperCase();
        if (z === 'AUTO') z = '';
        if (z !== '' && !ZONE_RE.test(z)) return -1;
        window.__hkZone = z;
        var n = 0;
        try { n += patchStore(window.localStorage, z); } catch (e) {}
        try { n += patchStore(window.sessionStorage, z); } catch (e) {}
        return n;
      };
      window.__hkSetServer = function (z) {
        var n = window.__hkSetZone(z);
        if (n < 0) return 'invalid';
        setTimeout(function () { try { location.reload(); } catch (e) {} }, 60);
        return 'ok:' + n;
      };

      var idbNames = [];
      try {
        if (indexedDB && indexedDB.databases) {
          indexedDB.databases().then(function (l) { idbNames = (l || []).map(function (d) { return d.name; }); });
        }
      } catch (e) {}

      window.__hkDump = function () {
        function snap(store) {
          var o = {};
          try {
            for (var i = 0; i < store.length; i++) {
              var k = store.key(i), v = store.getItem(k);
              if (k.indexOf('__hk') === 0) continue;
              if (SECRET_RE.test(k) || /eyJ[A-Za-z0-9_-]{10,}/.test(v || '')) v = '<redacted>';
              else if (v && v.length > 400) v = v.slice(0, 400) + '…(' + v.length + ')';
              o[k] = v;
            }
          } catch (e) { o.__error = String(e); }
          return o;
        }
        var cookieNames = [];
        try { cookieNames = document.cookie.split(';').map(function (c) { return c.split('=')[0].trim(); }).filter(Boolean); } catch (e) {}
        return JSON.stringify({
          url: location.href.split('?')[0],
          zoneChosen: window.__hkZone || 'Auto',
          localStorage: snap(window.localStorage),
          sessionStorage: snap(window.sessionStorage),
          cookieNames: cookieNames,
          indexedDB: idbNames
        }, null, 1);
      };
    })();
    """#
}

// MARK: - Chạm vào hàng "Server location" -> bảng chọn native
extension GFNScripts {

    /// Chạy ở mọi khung, atDocumentStart. Không cần dropdown của GFN mở được.
    /// - Bắt chạm bằng pointer/touch/click (capture, trên `window`) nên vẫn đúng sau khi SPA đổi trang,
    ///   mở Settings, Account, tìm kiếm... (không bám vào phần tử cố định nào).
    /// - Xác định hàng "Server location" bằng chữ (xuyên Shadow DOM) + hộp chạm (bounding box).
    /// - Gửi `hkOpenServerPicker` về Swift kèm danh sách quét DOM + bắt từ network (có thể rỗng).
    /// - `window.__hkApplyServer(zoneId, name)`: ghi storage, đổi vùng cho phiên stream kế tiếp,
    ///   bấm option thật của GFN nếu có và cập nhật chữ trên nút Server location.
    static let serverPickerJS = #"""
    (function () {
      'use strict';
      if (window.__hkSP) return;
      window.__hkSP = true;

      var ROW_RE = /server\s*location|vị\s*trí\s*máy\s*chủ|server\s*region/i;
      var LABEL_EXACT = /^(server\s*location|vị\s*trí\s*máy\s*chủ|server\s*region)\s*:?$/i;
      var ZONE_RE = /^NP-[A-Z0-9]{2,5}-\d{1,3}$/i;
      var ZONE_IN_RE = /NP-[A-Z0-9]{2,5}-\d{1,3}/i;
      var WORDS = 'auto|automatic|india|japan|tokyo|taiwan|korea|seoul|singapore|hong kong|thailand|philippines|vietnam|indonesia|malaysia|australia|new zealand|us|usa|united states|canada|mexico|brazil|chile|argentina|uk|united kingdom|london|ireland|france|paris|germany|frankfurt|netherlands|amsterdam|spain|italy|poland|sweden|norway|finland|switzerland|turkey|europe|eu|middle east|bahrain|saudi arabia|uae|israel|africa|west|east|central|north|south|dallas|ashburn|san jose|los angeles|chicago|seattle|miami';
      var REGION_TAP_RE = new RegExp('^(' + WORDS + ')(\\s*[-–—,]\\s*[\\w .]+)?$', 'i');
      var REGION_LI_RE = new RegExp('(^|[^a-z])(' + WORDS + ')([^a-z]|$)', 'i');
      var STATIC_RE = /\.(js|css|png|jpe?g|gif|webp|svg|woff2?|ttf|mp4|webm|ico)(\?|$)/i;

      var armed = null, firedAt = 0, lastRow = null, netServers = [], labelCache = { t: 0, el: null };

      function post(h, m) { try { window.webkit.messageHandlers[h].postMessage(m); } catch (e) {} }
      function clean(s) { return String(s || '').replace(/\s+/g, ' ').trim(); }
      function up(n) { return n.parentNode || n.host || null; }
      function streaming() { return !!window.__gfnStreamActive; }

      // ---------- Duyệt xuyên Shadow DOM ----------
      function deepText(n, d) {
        if (!n || d > 12) return '';
        if (n.nodeType === 3) return n.nodeValue;
        if (n.nodeType !== 1 && n.nodeType !== 11) return '';
        var t = '';
        if (n.nodeType === 1) {
          var tag = n.tagName;
          if (tag === 'STYLE' || tag === 'SCRIPT' || tag === 'NOSCRIPT') return '';
          if (n.shadowRoot) t += ' ' + deepText(n.shadowRoot, d + 1);
        }
        var c = n.childNodes;
        for (var i = 0; i < c.length && t.length < 600; i++) t += ' ' + deepText(c[i], d + 1);
        return t;
      }
      function deepAll(sel) {
        var out = [];
        (function walk(root, d) {
          if (d > 12) return;
          try { Array.prototype.push.apply(out, root.querySelectorAll(sel)); } catch (e) {}
          var all;
          try { all = root.querySelectorAll('*'); } catch (e) { return; }
          for (var i = 0; i < all.length; i++) if (all[i].shadowRoot) walk(all[i].shadowRoot, d + 1);
        })(document, 0);
        return out;
      }
      function deepFromPoint(x, y) {
        var el = document.elementFromPoint(x, y), g = 0;
        while (el && el.shadowRoot && g++ < 12) {
          var inner = el.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === el) break;
          el = inner;
        }
        return el;
      }

      // ---------- Tìm hàng Server location ----------
      function findLabelEl(force) {
        var now = Date.now();
        if (!force && labelCache.el && labelCache.el.isConnected && now - labelCache.t < 1000) return labelCache.el;
        if (!force && now - labelCache.t < 400) return labelCache.el && labelCache.el.isConnected ? labelCache.el : null;
        var hit = null;
        var cands = deepAll('mat-label,label,span,div,p,h2,h3,h4,dt,button');
        for (var i = 0; i < cands.length; i++) {
          var c = cands[i];
          if (c.children.length > 2) continue;
          var tx = clean(deepText(c, 0));
          if (tx.length <= 40 && LABEL_EXACT.test(tx)) { hit = c; break; }
        }
        labelCache = { t: now, el: hit };
        return hit;
      }
      // Hàng = tổ tiên NHỎ NHẤT của nhãn có thêm chữ (giá trị đang chọn như "Auto - India")
      function rowOf(label) {
        var base = clean(deepText(label, 0)).length, n = label, g = 0, best = label;
        while (n && g++ < 6) {
          if (n.nodeType === 1) {
            var len = clean(deepText(n, 0)).length;
            if (len > 220) break;
            best = n;
            if (len > base + 2) break;
          }
          n = up(n);
        }
        return best;
      }
      function within(node, row) {
        var n = node, g = 0;
        while (n && g++ < 30) { if (n === row) return true; n = up(n); }
        return false;
      }
      function labelPresent() { return !!findLabelEl(false); }

      function rowAt(x, y, e) {
        var start = null;
        try { start = e && e.composedPath ? e.composedPath()[0] : null; } catch (x1) {}
        if (!start || start.nodeType !== 1) start = deepFromPoint(x, y) || (e && e.target);
        if (!start) return null;
        var lab = findLabelEl(false);
        if (lab) {
          var row = rowOf(lab), r = row.getBoundingClientRect();
          var inBox = r.width > 0 && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
          if (within(start, row) || inBox) return { el: row, text: clean(deepText(row, 0)) };
          return null;
        }
        // Không tìm được nhãn (hiếm): đi lên từ chỗ chạm, chỉ nhận khối nhỏ có chữ "Server location"
        var n = start, g = 0;
        while (n && g++ < 10) {
          if (n.nodeType === 1) {
            var tx = clean(deepText(n, 0));
            if (tx.length > 120) break;
            if (ROW_RE.test(tx)) return { el: n, text: tx };
          }
          n = up(n);
        }
        return null;
      }

      // ---------- Quét option đang có trong DOM ----------
      function zoneOf(el, text) {
        var a = el.attributes;
        for (var i = 0; a && i < a.length; i++) { var v = String(a[i].value || '').trim(); if (ZONE_RE.test(v)) return v.toUpperCase(); }
        var m = String(text || '').match(ZONE_IN_RE);
        return m ? m[0].toUpperCase() : '';
      }
      function scanOptions() {
        var out = [], seen = {};
        deepAll('[role="option"],mat-option,.mat-mdc-option,.mat-option,option,li').forEach(function (el) {
          var raw = clean(deepText(el, 0));
          if (!raw || raw.length > 60) return;
          var tag = el.tagName;
          if (tag === 'LI' && !(REGION_LI_RE.test(raw) || ZONE_IN_RE.test(raw))) return;
          var ping = raw.match(/\d+\s*ms/i);
          var name = clean(raw.replace(/\d+\s*ms/i, '').replace(ZONE_IN_RE, ''));
          if (!name) return;
          var key = name.toLowerCase();
          if (seen[key]) return;
          seen[key] = 1;
          out.push({
            name: name, zoneId: zoneOf(el, raw), detail: ping ? ping[0] : '',
            selected: el.getAttribute('aria-selected') === 'true' || /selected/i.test(String(el.className || ''))
          });
        });
        return out;
      }

      // ---------- Mở dropdown thật của GFN ở chế độ ẨN để đọc danh sách ----------
      var scanning = false;
      function hideOn() {
        if (!document.getElementById('hk-hide')) {
          var st = document.createElement('style');
          st.id = 'hk-hide';
          st.textContent = 'html.hk-scan .cdk-overlay-container,html.hk-scan .cdk-overlay-pane,html.hk-scan [role="listbox"],html.hk-scan [role="menu"],html.hk-scan .mat-select-panel,html.hk-scan .mat-mdc-select-panel{opacity:0!important;pointer-events:none!important}';
          (document.head || document.documentElement).appendChild(st);
        }
        document.documentElement.classList.add('hk-scan');
      }
      function hideOff() { document.documentElement.classList.remove('hk-scan'); }
      function center(el) { var r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; }
      function fire(el, type) {
        var p = center(el);
        var o = { bubbles: true, cancelable: true, composed: true, view: window, button: 0, buttons: type.indexOf('down') >= 0 ? 1 : 0,
                  clientX: p.x, clientY: p.y, pointerType: 'mouse', pointerId: 1, isPrimary: true, detail: 1 };
        var C = (type.indexOf('pointer') === 0 && window.PointerEvent) ? PointerEvent : MouseEvent;
        el.dispatchEvent(new C(type, o));
      }
      function clickEl(el) { ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'].forEach(function (t) { fire(el, t); }); }
      function key(el, k, code, kc) {
        ['keydown', 'keyup'].forEach(function (t) {
          var ev = new KeyboardEvent(t, { key: k, code: code, bubbles: true, cancelable: true, composed: true, view: window });
          try { Object.defineProperty(ev, 'keyCode', { value: kc }); Object.defineProperty(ev, 'which', { value: kc }); } catch (e) {}
          el.dispatchEvent(ev);
        });
      }
      function deepWithin(root, sel) {
        var out = [];
        (function walk(n, d) {
          if (!n || d > 10) return;
          try { Array.prototype.push.apply(out, n.querySelectorAll(sel)); } catch (e) {}
          var all; try { all = n.querySelectorAll('*'); } catch (e) { return; }
          for (var i = 0; i < all.length; i++) if (all[i].shadowRoot) walk(all[i].shadowRoot, d + 1);
          if (n.shadowRoot) walk(n.shadowRoot, d + 1);
        })(root, 0);
        return out;
      }
      function triggerIn(row) {
        var pref = deepWithin(row, 'mat-select,select,[role="combobox"],[aria-haspopup],[aria-expanded]');
        for (var i = 0; i < pref.length; i++) { var r = pref[i].getBoundingClientRect(); if (r.width > 0 && r.height > 0) return pref[i]; }
        var gen = deepWithin(row, 'button,[role="button"],[tabindex]');
        for (var j = 0; j < gen.length; j++) { var q = gen[j].getBoundingClientRect(); if (q.width > 0 && q.height > 0) return gen[j]; }
        return row;
      }
      function closeDrop(trig) {
        [document.activeElement, trig, document].forEach(function (t) { if (t) { try { key(t, 'Escape', 'Escape', 27); } catch (e) {} } });
        var bd = deepAll('.cdk-overlay-backdrop');
        if (bd.length) clickEl(bd[bd.length - 1]);
      }
      // Mở popup (ẩn), chờ option xuất hiện (thử chuột -> Enter -> Space -> mũi tên xuống), rồi gọi cb(options)
      function openAndRead(trig, cb) {
        hideOn();
        var t0 = Date.now(), step = 0;
        try { trig.focus({ preventScroll: true }); } catch (e) {}
        clickEl(trig);
        (function poll() {
          var o = scanOptions(), el = Date.now() - t0;
          if (o.length >= 2) return cb(o);
          if (el > 700 && step === 0) { step = 1; key(trig, 'Enter', 'Enter', 13); }
          if (el > 1300 && step === 1) { step = 2; key(trig, ' ', 'Space', 32); }
          if (el > 1900 && step === 2) { step = 3; key(trig, 'ArrowDown', 'ArrowDown', 40); }
          if (el > 2800) return cb(o);
          setTimeout(poll, 120);
        })();
      }
      function finishClose(trig, then) {
        closeDrop(trig);
        setTimeout(function () {
          if (scanOptions().length >= 2) { closeDrop(trig); try { clickEl(document.body); } catch (e) {} }
          setTimeout(function () { hideOff(); then(); }, 250);
        }, 250);
      }

      // ---------- Gửi sang Swift ----------
      function openNative(row, why) {
        if (scanning) return;
        lastRow = row || lastRow;
        var cur = row ? clean(row.text.replace(ROW_RE, '')) : '';
        scanning = true;
        post('hkOpenServerPicker', { phase: 'start' });
        function done(dom, opened) {
          scanning = false;
          post('hkOpenServerPicker', { phase: 'result', scanned: dom, network: netServers, current: cur, opened: opened, onRow: !!lastRow });
        }
        var dom = scanOptions();
        if (dom.length >= 2 || !lastRow || !lastRow.el.isConnected) return done(dom, false);
        var trig = triggerIn(lastRow.el);
        openAndRead(trig, function (o) { finishClose(trig, function () { done(o, true); }); });
      }
      window.__hkOpenNativePicker = function () {
        var lab = findLabelEl(true);
        var row = lab ? { el: rowOf(lab), text: clean(deepText(rowOf(lab), 0)) } : null;
        openNative(row, 'menu');
        return row ? 'row' : 'norow';
      };

      // ---------- Bắt chạm ----------
      function eligible(e) { return e.isTrusted && !streaming(); }
      function onStart(e, x, y) {
        if (!eligible(e)) return;
        var row = rowAt(x, y, e);
        if (!row) { armed = null; return; }
        armed = { x: x, y: y, t: Date.now(), row: row };
        e.stopImmediatePropagation();      // không cho GFN mở popup hỏng; KHÔNG preventDefault để vẫn cuộn được
      }
      function onEnd(e, x, y) {
        var a = armed;
        if (!a) return;
        armed = null;
        if (!e.isTrusted) return;
        var moved = Math.abs(x - a.x) + Math.abs(y - a.y);
        if (moved > 14 || Date.now() - a.t > 900) return;   // vuốt/cuộn, không phải chạm
        e.stopImmediatePropagation();
        if (e.cancelable) e.preventDefault();
        if (Date.now() - firedAt < 400) return;
        firedAt = Date.now();
        openNative(a.row, 'tap');
      }
      function swallow(e) {
        if (!e.isTrusted || Date.now() - firedAt > 800) return;
        e.stopImmediatePropagation();
        if (e.cancelable) e.preventDefault();
      }
      var CAP = { capture: true, passive: false };
      window.addEventListener('pointerdown', function (e) { onStart(e, e.clientX, e.clientY); }, CAP);
      window.addEventListener('pointerup', function (e) { onEnd(e, e.clientX, e.clientY); }, CAP);
      window.addEventListener('pointercancel', function () { armed = null; }, CAP);
      window.addEventListener('touchstart', function (e) {
        var t = e.changedTouches && e.changedTouches[0];
        if (t && !armed) onStart(e, t.clientX, t.clientY);
      }, CAP);
      window.addEventListener('touchend', function (e) {
        var t = e.changedTouches && e.changedTouches[0];
        if (t) onEnd(e, t.clientX, t.clientY);
      }, CAP);
      window.addEventListener('touchcancel', function () { armed = null; }, CAP);
      ['click', 'mousedown', 'mouseup', 'dblclick'].forEach(function (t) { window.addEventListener(t, swallow, CAP); });
      // Chuột thật/Mac-like: click không kèm pointer (hiếm) -> vẫn xử lý
      window.addEventListener('click', function (e) {
        if (!eligible(e) || Date.now() - firedAt < 800 || e.clientX === 0 && e.clientY === 0) return;
        var row = rowAt(e.clientX, e.clientY, e);
        if (!row) return;
        e.stopImmediatePropagation(); e.preventDefault();
        firedAt = Date.now();
        openNative(row, 'click');
      }, CAP);

      // ---------- Bắt danh sách server từ network ----------
      function harvest(url, text) {
        if (!text || text.length > 3000000 || !ZONE_IN_RE.test(text)) return;   // chỉ xử lý phản hồi có mã zone NP-XXX-NN
        var j;
        try { j = JSON.parse(text); } catch (e) { return; }
        var found = [];
        function add(name, zid, ping) {
          zid = zid ? String(zid).toUpperCase() : '';
          if (!ZONE_RE.test(zid)) zid = '';
          name = clean(name);
          if (!zid && !name) return;
          found.push({ name: name || zid, zoneId: zid, detail: ping ? (ping + ' ms') : '' });
        }
        (function walk(v, d) {
          if (d > 8 || !v || typeof v !== 'object') return;
          if (Array.isArray(v)) {
            v.forEach(function (x) { if (typeof x === 'string' && ZONE_RE.test(x)) add('', x, 0); else walk(x, d + 1); });
            return;
          }
          Object.keys(v).forEach(function (k) {
            if (ZONE_RE.test(k)) {
              var o = v[k];
              add((o && typeof o === 'object' && (o.displayName || o.name || o.regionName)) || '', k, o && (o.ping || o.latency));
            }
          });
          var name = v.displayName || v.regionName || v.zoneName || v.label || v.name || v.title;
          var zid = v.zoneId || v.zone_id || v.zone || v.regionId || v.id || v.code;
          if (typeof zid === 'string' && ZONE_RE.test(zid)) add(typeof name === 'string' ? name : '', zid, v.ping || v.latency || v.pingMs);
          Object.keys(v).forEach(function (k) { walk(v[k], d + 1); });
        })(j, 0);
        if (!found.length) return;
        var seen = {};
        netServers = found.filter(function (s) { var k = s.zoneId + '|' + s.name; if (seen[k]) return false; seen[k] = 1; return true; });
        post('hkServerList', { source: 'network', servers: netServers });
      }
      try {
        var _fetch = window.fetch;
        if (_fetch) {
          window.fetch = function () {
            var a = arguments, p = _fetch.apply(this, a);
            try {
              var u = typeof a[0] === 'string' ? a[0] : ((a[0] && a[0].url) || '');
              if (!STATIC_RE.test(u)) p.then(function (r) {
                try {
                  var ct = (r.headers && r.headers.get('content-type')) || '';
                  if (ct && !/json|text/i.test(ct)) return;
                  r.clone().text().then(function (t) { harvest(u, t); });
                } catch (e) {}
              });
            } catch (e) {}
            return p;
          };
        }
        var _open = XMLHttpRequest.prototype.open, _send = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (m, u) { this.__hkSPUrl = String(u); return _open.apply(this, arguments); };
        XMLHttpRequest.prototype.send = function () {
          var x = this;
          x.addEventListener('load', function () {
            try {
              if (STATIC_RE.test(x.__hkSPUrl || '')) return;
              var t = (x.responseType === '' || x.responseType === 'text') ? x.responseText
                    : (x.responseType === 'json' ? JSON.stringify(x.response) : '');
              if (t) harvest(x.__hkSPUrl, t);
            } catch (e) {}
          });
          return _send.apply(this, arguments);
        };
      } catch (e) {}

      // ---------- Áp dụng vùng đã chọn ----------
      function sameZoneOrName(o, zoneId, name) {
        if (zoneId && o.zoneId && o.zoneId === zoneId) return true;
        var a = clean(o.name).toLowerCase(), b = clean(name).toLowerCase();
        return !!b && (a === b || a.indexOf(b) === 0 || b.indexOf(a) === 0);
      }
      function findOptionEl(zoneId, name) {
        var els = deepAll('[role="option"],mat-option,.mat-mdc-option,.mat-option,option,li');
        for (var i = 0; i < els.length; i++) {
          var raw = clean(deepText(els[i], 0));
          if (!raw || raw.length > 60) continue;
          var nm = clean(raw.replace(/\d+\s*ms/i, '').replace(ZONE_IN_RE, ''));
          if (sameZoneOrName({ name: nm, zoneId: zoneOf(els[i], raw) }, zoneId, name)) return els[i];
        }
        return null;
      }
      function setLabel(name) {
        var row = lastRow && lastRow.el && lastRow.el.isConnected ? lastRow.el : null;
        if (!row) { var lab = findLabelEl(true); if (lab) row = rowOf(lab); }
        if (!row) return false;
        var nodes = [];
        (function walk(n, d) {
          if (!n || d > 12) return;
          if (n.nodeType === 3) { if (clean(n.nodeValue)) nodes.push(n); return; }
          if (n.nodeType !== 1 && n.nodeType !== 11) return;
          if (n.nodeType === 1) { if (n.tagName === 'STYLE' || n.tagName === 'SCRIPT') return; if (n.shadowRoot) walk(n.shadowRoot, d + 1); }
          for (var i = 0; i < n.childNodes.length; i++) walk(n.childNodes[i], d + 1);
        })(row, 0);
        var target = null;
        nodes.forEach(function (t) {
          var v = clean(t.nodeValue);
          if (ROW_RE.test(v)) return;
          if (REGION_TAP_RE.test(v)) target = t;
          else if (!target) target = t;
        });
        if (!target) return false;
        target.nodeValue = name;
        return true;
      }

      window.__hkApplyServer = function (zoneId, name) {
        var z = zoneId == null ? null : String(zoneId).toUpperCase();
        var res = { store: 0, dom: false, label: false };
        try { if (z !== null && window.__hkSetZone) res.store = window.__hkSetZone(z); } catch (e) {}
        function finish() {
          post('hkOpenServerPicker', { phase: 'applied', ok: !!(res.dom || z !== null), name: name, dom: res.dom, label: res.label });
        }
        var opt = findOptionEl(z, name);
        if (opt) {                                   // popup đang có sẵn: bấm option thật của GFN
          try { clickEl(opt); res.dom = true; } catch (e) {}
          setTimeout(finish, 300);
          return 'dom';
        }
        if (lastRow && lastRow.el && lastRow.el.isConnected) {   // mở ẩn rồi bấm option thật
          var trig = triggerIn(lastRow.el);
          openAndRead(trig, function () {
            var o = findOptionEl(z, name);
            if (o) { try { clickEl(o); res.dom = true; } catch (e) {} }
            finishClose(trig, function () {
              if (!res.dom) res.label = setLabel(name);
              finish();
            });
          });
          return 'hidden-open';
        }
        res.label = setLabel(name);
        finish();
        return 'store';
      };
    })();
    """#
}
