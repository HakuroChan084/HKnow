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
                    '.mat-select-trigger,.mat-mdc-select-trigger,mat-select,select';
      var PANEL = '[role="listbox"],[role="menu"],.cdk-overlay-pane,.mat-select-panel,.mat-mdc-select-panel';
      var busy = false;

      function streaming() {
        return !!window.__gfnStreamActive || !!document.querySelector('video');
      }
      function findTrigger(t) {
        try { return t && t.closest ? t.closest(TRIGGER) : null; } catch (e) { return null; }
      }
      function panelCount() {
        try { return document.querySelectorAll(PANEL).length; } catch (e) { return 0; }
      }
      function isOpen(el, before) {
        if (el.getAttribute && el.getAttribute('aria-expanded') === 'true') return true;
        var host = el.closest ? el.closest('[aria-expanded]') : null;
        if (host && host.getAttribute('aria-expanded') === 'true') return true;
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
        var el = findTrigger(e.target);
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
}
