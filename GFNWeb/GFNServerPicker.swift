import UIKit
import WebKit

// Dropdown native kiểu Apple cho GeForce NOW.
// Luồng: chạm dropdown trên web (Server location, Profile, mọi dropdown...) -> JS chặn popup web hỏng,
// mở popup ở chế độ ẨN, quét danh sách lựa chọn thật của GFN -> Swift hiện action sheet native ->
// chọn xong JS bấm đúng option trong GFN (GFN tự lưu + gửi lên máy chủ).
extension WebViewController {

    // MARK: - Đăng ký (gọi từ viewDidLoad)

    func registerServerPicker(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: WebViewController.serverPickerJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        controller.add(self, name: "hkPicker")
        controller.add(self, name: "hkServerList")
    }

    // MARK: - Nhận tin nhắn từ JS

    func handleHKMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }

        // Danh sách server (quét DOM hoặc bắt từ network). Có sẵn để dùng/chẩn đoán.
        if message.name == "hkServerList" {
            #if DEBUG
            let n = (body["servers"] as? [Any])?.count ?? 0
            print("[HK] server list (\(body["source"] as? String ?? "?")): \(n)")
            #endif
            return
        }

        switch body["kind"] as? String ?? "list" {
        case "notfound":
            let alert = UIAlertController(
                title: "Chưa thấy danh sách server",
                message: "Mở Settings > Gameplay trong GFN rồi thử lại.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            if presentedViewController == nil { present(alert, animated: true) }

        case "applied":
            let name = body["name"] as? String ?? ""
            let ok = (body["ok"] as? NSNumber)?.boolValue ?? false
            let deferred = (body["deferred"] as? NSNumber)?.boolValue ?? false
            let isServer = (body["isServer"] as? NSNumber)?.boolValue ?? false
            if !ok {
                showHUD("Không áp dụng được: \(name)")
            } else if deferred {
                showHUD("Đã lưu vùng: \(name) (áp dụng ở phiên sau)")
            } else if isServer {
                showHUD("Đã chuyển vùng sang: \(name)")
            } else {
                showHUD("Đã chọn: \(name)")
            }

        default:
            let id = (body["id"] as? NSNumber)?.intValue ?? 0
            let title = body["title"] as? String ?? ""
            let raw = body["options"] as? [[String: Any]] ?? []
            let options = raw.map { o in
                HKPickerOption(
                    name: o["name"] as? String ?? "",
                    detail: o["detail"] as? String ?? "",
                    selected: (o["selected"] as? NSNumber)?.boolValue ?? false,
                    disabled: (o["disabled"] as? NSNumber)?.boolValue ?? false
                )
            }
            presentNativePicker(id: id, title: title, options: options)
        }
    }

    // MARK: - Picker native

    struct HKPickerOption {
        let name: String
        let detail: String
        let selected: Bool
        let disabled: Bool
    }

    private func presentNativePicker(id: Int, title: String, options: [HKPickerOption]) {
        guard presentedViewController == nil else {
            callJS("window.__hkCancel&&window.__hkCancel(\(id))")
            return
        }
        let sheet = UIAlertController(
            title: title.isEmpty ? "Chọn" : title, message: nil, preferredStyle: .actionSheet
        )
        for (i, o) in options.enumerated() {
            var text = o.name
            if !o.detail.isEmpty { text += "  ·  \(o.detail)" }
            if o.selected { text = "✓ " + text }
            let action = UIAlertAction(title: text, style: .default) { [weak self] _ in
                self?.callJS("window.__hkPick&&window.__hkPick(\(id),\(i),\(Self.jsString(o.name)))")
            }
            action.isEnabled = !o.disabled
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel) { [weak self] _ in
            self?.callJS("window.__hkCancel&&window.__hkCancel(\(id))")
        })
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        present(sheet, animated: true)
    }

    private func callJS(_ js: String) {
        webView.evaluateJavaScript(js)
    }

    private static func jsString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed]),
              let out = String(data: data, encoding: .utf8) else { return "\"\"" }
        return out
    }

    // MARK: - HUD toast

    func showHUD(_ text: String) {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.layer.cornerRadius = 16
        blur.clipsToBounds = true
        blur.alpha = 0

        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.numberOfLines = 2
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(label)

        view.addSubview(blur)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -16),
            blur.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            blur.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            blur.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.9),
        ])
        UIView.animate(withDuration: 0.2, animations: { blur.alpha = 1 }) { _ in
            UIView.animate(withDuration: 0.3, delay: 1.8, options: [], animations: { blur.alpha = 0 }) { _ in
                blur.removeFromSuperview()
            }
        }
    }

    // MARK: - JavaScript

    static let serverPickerJS = #"""
    (function () {
      'use strict';
      if (window.parent !== window || window.__hkPickerInstalled) return;
      window.__hkPickerInstalled = true;

      var TRIG_SEL = 'mat-select,select,[role="combobox"],[aria-haspopup="listbox"],[aria-haspopup="menu"],.mat-select,.mat-mdc-select';
      var OPT_SEL = 'mat-option,.mat-mdc-option,.mat-option,[role="option"],[role="menuitem"],.mat-mdc-menu-item,.mat-menu-item';
      var SERVER_RE = /server location|vị trí máy chủ|server region/i;

      var seq = 0, busy = false, bypass = false;
      var sessions = {};
      var netServers = [];

      function post(h, m) { try { window.webkit.messageHandlers[h].postMessage(m); } catch (e) {} }
      function clean(s) { return String(s || '').replace(/\s+/g, ' ').trim(); }

      function deepAll(sel, root) {
        var out = [];
        (function walk(n) {
          try { n.querySelectorAll(sel).forEach(function (e) { out.push(e); }); } catch (e) {}
          var all;
          try { all = n.querySelectorAll('*'); } catch (e) { return; }
          for (var i = 0; i < all.length; i++) if (all[i].shadowRoot) walk(all[i].shadowRoot);
        })(root || document);
        return out;
      }

      function isTrig(el) {
        if (!el || el.nodeType !== 1) return false;
        var t = el.tagName;
        if (t === 'SELECT' || t === 'MAT-SELECT') return true;
        if (t === 'INPUT' || t === 'TEXTAREA') return false;
        if (el.getAttribute('role') === 'combobox') return true;
        var hp = el.getAttribute('aria-haspopup');
        if (hp === 'listbox' || hp === 'menu') return true;
        var c = el.classList;
        return !!(c && (c.contains('mat-select') || c.contains('mat-mdc-select')));
      }

      // ----- Ẩn popup web trong lúc quét / áp dụng -----
      function hideOn() {
        if (!document.getElementById('hk-hide')) {
          var st = document.createElement('style');
          st.id = 'hk-hide';
          st.textContent = 'html.hk-scan .cdk-overlay-container{opacity:0!important;pointer-events:none!important}';
          (document.head || document.documentElement).appendChild(st);
        }
        document.documentElement.classList.add('hk-scan');
      }
      function hideOff() { document.documentElement.classList.remove('hk-scan'); }

      // ----- Sự kiện tổng hợp -----
      function synth(el, type) {
        var Ctor = (type.indexOf('pointer') === 0 && window.PointerEvent) ? PointerEvent : MouseEvent;
        el.dispatchEvent(new Ctor(type, { bubbles: true, cancelable: true, composed: true, view: window, button: 0, pointerType: 'mouse' }));
      }
      function synthClick(el) {
        bypass = true;
        try { ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'].forEach(function (t) { synth(el, t); }); }
        finally { bypass = false; }
      }
      function closeDrop() {
        var targets = [document.activeElement, document, document.body];
        targets.forEach(function (t) {
          if (!t) return;
          try {
            t.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', keyCode: 27, which: 27, bubbles: true, composed: true }));
          } catch (e) {}
        });
        var bd = deepAll('.cdk-overlay-backdrop');
        if (bd.length) synthClick(bd[bd.length - 1]);
      }

      // ----- Đọc option -----
      function readOpts(trig) {
        var nodes = null;
        var cid = trig.getAttribute && (trig.getAttribute('aria-controls') || trig.getAttribute('aria-owns'));
        if (cid) { var c = document.getElementById(cid); if (c) nodes = deepAll(OPT_SEL, c); }
        if (!nodes || !nodes.length) {
          nodes = [];
          deepAll('.cdk-overlay-container').forEach(function (o) { nodes = nodes.concat(deepAll(OPT_SEL, o)); });
        }
        if (!nodes.length) nodes = deepAll(OPT_SEL);
        return nodes.map(function (el) {
          var raw = clean(el.textContent);
          var m = raw.match(/\d+\s*ms/i);
          var name = clean(raw.replace(/\d+\s*ms/i, ''));
          var zone = el.getAttribute('data-zone-id') || el.getAttribute('data-zone') ||
                     el.getAttribute('data-value') || el.getAttribute('data-id') || el.getAttribute('value') || '';
          var sel = el.getAttribute('aria-selected') === 'true' || /selected/i.test(String(el.className || ''));
          return {
            name: name || raw, zoneId: zone, detail: m ? m[0] : '',
            selected: sel, disabled: el.getAttribute('aria-disabled') === 'true', _el: el
          };
        });
      }
      function readSelect(sel) {
        var out = [];
        for (var i = 0; i < sel.options.length; i++) {
          var o = sel.options[i];
          out.push({ name: clean(o.text), zoneId: o.value, detail: '', selected: o.selected, disabled: o.disabled, _el: o });
        }
        return out;
      }
      function strip(opts) {
        return opts.map(function (o) { return { name: o.name, zoneId: o.zoneId, detail: o.detail, selected: o.selected, disabled: o.disabled }; });
      }

      // ----- Mở ẩn + quét -----
      function openHidden(trig, cb) {
        hideOn();
        synthClick(trig);
        var n = 0;
        (function wait() {
          var o = readOpts(trig);
          if (o.length || ++n > 25) cb(o); else setTimeout(wait, 100);
        })();
      }
      function runScan(trig, cb) {
        if (trig.tagName === 'SELECT') return cb(strip(readSelect(trig)));
        openHidden(trig, function (opts) {
          var clean_ = strip(opts);
          closeDrop();
          setTimeout(function () { hideOff(); cb(clean_); }, 250);
        });
      }

      // ----- Tiêu đề / nhận diện server -----
      function titleOf(trig) {
        var t = trig.getAttribute('aria-label');
        if (t) return clean(t);
        var lb = trig.getAttribute('aria-labelledby');
        if (lb) { var e = document.getElementById(lb.split(' ')[0]); if (e) return clean(e.textContent); }
        var p = trig;
        for (var i = 0; i < 5 && p; i++) {
          p = p.parentElement || (p.getRootNode && p.getRootNode().host);
          if (!p) break;
          var l = p.querySelector && p.querySelector('mat-label,label');
          if (l && clean(l.textContent)) return clean(l.textContent);
        }
        return clean(trig.getAttribute('placeholder'));
      }

      function findServerTrigger() {
        var labels = deepAll('mat-label,label,span,div,p,h3,h4,dt').filter(function (el) {
          return el.children.length === 0 && SERVER_RE.test(clean(el.textContent));
        });
        for (var i = 0; i < labels.length; i++) {
          var a = labels[i];
          for (var d = 0; d < 6 && a; d++) {
            a = a.parentElement || (a.getRootNode && a.getRootNode().host);
            if (!a) break;
            var f = deepAll(TRIG_SEL, a).filter(isTrig);
            if (f.length) return f[0];
          }
          // Hộp tùy biến không phải mat-select: lấy phần tử bấm được gần nhất
          var b = labels[i];
          for (var k = 0; k < 4 && b; k++) {
            b = b.parentElement || (b.getRootNode && b.getRootNode().host);
            if (b && (b.tagName === 'BUTTON' || b.getAttribute('role') === 'button' || b.getAttribute('tabindex') === '0')) return b;
          }
        }
        return null;
      }

      // ----- Mở picker native -----
      function openPicker(trig) {
        if (busy) return;
        busy = true;
        var id = ++seq;
        var isServer = (trig === findServerTrigger()) || SERVER_RE.test(titleOf(trig));
        runScan(trig, function (opts) {
          busy = false;
          if (!opts.length) { synthClick(trig); return; }   // không quét được -> để web tự xử lý
          sessions[id] = { trig: trig, isServer: isServer };
          post('hkPicker', { id: id, title: titleOf(trig) || (isServer ? 'Server location' : ''), isServer: isServer, options: opts });
          if (isServer) post('hkServerList', { source: 'dom', servers: opts });
        });
      }

      // ----- Áp dụng lựa chọn -----
      function applyTo(trig, pick, done) {
        if (trig.tagName === 'SELECT') {
          var os = readSelect(trig), i = pick(os);
          if (i < 0) return done(false, '');
          trig.selectedIndex = i;
          trig.dispatchEvent(new Event('input', { bubbles: true }));
          trig.dispatchEvent(new Event('change', { bubbles: true }));
          return done(true, os[i].name);
        }
        openHidden(trig, function (opts) {
          var i = pick(opts);
          if (i < 0) { closeDrop(); setTimeout(function () { hideOff(); done(false, ''); }, 250); return; }
          synthClick(opts[i]._el);
          setTimeout(function () { hideOff(); done(true, opts[i].name); }, 400);
        });
      }

      window.__hkPick = function (id, index, name) {
        var s = sessions[id];
        if (!s) return;
        delete sessions[id];
        var pick = function (opts) {
          if (opts[index] && opts[index].name === name) return index;
          for (var i = 0; i < opts.length; i++) if (opts[i].name === name) return i;
          return -1;
        };
        if (s.net) return window.__hkSelectServer(s.zones[index] || '', name);
        applyTo(s.trig, pick, function (ok, n) {
          post('hkPicker', { kind: 'applied', ok: ok, name: n || name, isServer: s.isServer });
        });
      };
      window.__hkCancel = function (id) { delete sessions[id]; };

      // ----- API chính -----
      window.__hkScanServers = function () {
        var t = findServerTrigger();
        if (t) runScan(t, function (opts) { post('hkServerList', { source: 'dom', servers: opts }); });
        else post('hkServerList', { source: 'network', servers: netServers });
      };

      window.__hkSelectServer = function (zoneId, name) {
        var t = findServerTrigger();
        var finish = function (ok, n, deferred) {
          post('hkPicker', { kind: 'applied', ok: ok, name: n || name, isServer: true, deferred: !!deferred });
        };
        if (t) {
          applyTo(t, function (opts) {
            for (var i = 0; i < opts.length; i++) if (zoneId && opts[i].zoneId === zoneId) return i;
            for (var j = 0; j < opts.length; j++) if (opts[j].name === name) return j;
            return -1;
          }, function (ok, n) { finish(ok, n, false); });
          return;
        }
        // Không có UI: ghi vào localStorage (best-effort, áp dụng ở phiên sau)
        var hit = false;
        try {
          for (var i = 0; i < localStorage.length; i++) {
            var k = localStorage.key(i);
            if (!/zone|region|server/i.test(k)) continue;
            var v = localStorage.getItem(k);
            try {
              var o = JSON.parse(v);
              if (o && typeof o === 'object') {
                var ch = false;
                ['zoneId', 'zone', 'zone_id', 'regionId'].forEach(function (f) { if (f in o) { o[f] = zoneId; ch = true; } });
                if (ch) { localStorage.setItem(k, JSON.stringify(o)); hit = true; }
                continue;
              }
            } catch (e) {}
            if (netServers.some(function (s) { return s.zoneId === v || s.name === v; })) {
              localStorage.setItem(k, zoneId || name); hit = true;
            }
          }
        } catch (e) {}
        finish(hit, name, true);
      };

      window.__hkOpenServerPicker = function () {
        var t = findServerTrigger();
        if (t) { openPicker(t); return 'dom'; }
        if (netServers.length) {
          var id = ++seq;
          sessions[id] = { net: true, isServer: true, zones: netServers.map(function (s) { return s.zoneId; }) };
          post('hkPicker', {
            id: id, title: 'Server location', isServer: true,
            options: netServers.map(function (s) { return { name: s.name, detail: s.detail || '', selected: false, disabled: false }; })
          });
          return 'net';
        }
        post('hkPicker', { kind: 'notfound' });
        return 'none';
      };

      // ----- Chặn chạm vào dropdown (chỉ chạm thật, không phải sự kiện tổng hợp của tay cầm ảo) -----
      function trigFromEvent(e) {
        var p = e.composedPath ? e.composedPath() : [];
        for (var i = 0; i < p.length && i < 12; i++) {
          var el = p[i];
          if (!el || el.nodeType !== 1) continue;
          if (el.tagName === 'BODY') break;
          if (el.matches && el.matches(OPT_SEL)) return null;   // đang bấm vào option của chính popup web
          if (isTrig(el)) return el;
        }
        // Hộp "Server location" tùy biến
        for (var j = 0; j < p.length && j < 8; j++) {
          var q = p[j];
          if (!q || q.nodeType !== 1) continue;
          var tx = clean(q.textContent);
          if (tx.length < 80 && SERVER_RE.test(tx)) {
            var r = q;
            for (var k = 0; k < 4 && r; k++) {
              if (r.tagName === 'BUTTON' || r.getAttribute('role') === 'button' || r.getAttribute('tabindex') === '0') return r;
              r = r.parentElement;
            }
            return q;
          }
        }
        return null;
      }
      function onTap(e) {
        if (bypass || !e.isTrusted) return;
        var trig = trigFromEvent(e);
        if (!trig) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        openPicker(trig);
      }
      window.addEventListener('click', onTap, true);

      // ----- Bắt danh sách server từ network -----
      var NET_RE = /serverinfo|server-info|serverlist|zones?\b|regions?\b|cloudmatch|datacenter/i;
      function harvest(url, text) {
        var j;
        try { j = JSON.parse(text); } catch (e) { return; }
        var found = [];
        (function walk(v, d) {
          if (d > 8 || !v || typeof v !== 'object') return;
          if (Array.isArray(v)) { v.forEach(function (x) { walk(x, d + 1); }); return; }
          var name = v.displayName || v.name || v.label || v.regionName || v.zoneName || v.title;
          var zid = v.zoneId || v.zone_id || v.zone || v.regionId || v.id || v.code;
          if (typeof name === 'string' && (typeof zid === 'string' || typeof zid === 'number')) {
            var ping = v.ping || v.latency || v.pingMs;
            found.push({ name: name, zoneId: String(zid), detail: ping ? (ping + ' ms') : '' });
          }
          Object.keys(v).forEach(function (k) { walk(v[k], d + 1); });
        })(j, 0);
        if (!found.length) return;
        var seen = {};
        netServers = found.filter(function (s) { var k = s.zoneId + '|' + s.name; if (seen[k]) return false; seen[k] = 1; return true; });
        post('hkServerList', { source: 'network', url: String(url).split('?')[0], servers: netServers });
      }
      try {
        var _fetch = window.fetch;
        window.fetch = function () {
          var a = arguments, p = _fetch.apply(this, a);
          try {
            var u = typeof a[0] === 'string' ? a[0] : ((a[0] && a[0].url) || '');
            if (NET_RE.test(u)) p.then(function (r) { try { r.clone().text().then(function (t) { harvest(u, t); }); } catch (e) {} });
          } catch (e) {}
          return p;
        };
        var _open = XMLHttpRequest.prototype.open, _send = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (m, u) { this.__hkUrl = String(u); return _open.apply(this, arguments); };
        XMLHttpRequest.prototype.send = function () {
          var x = this;
          x.addEventListener('load', function () {
            try {
              if (!NET_RE.test(x.__hkUrl || '')) return;
              var t = (x.responseType === '' || x.responseType === 'text') ? x.responseText
                    : (x.responseType === 'json' ? JSON.stringify(x.response) : '');
              if (t) harvest(x.__hkUrl, t);
            } catch (e) {}
          });
          return _send.apply(this, arguments);
        };
      } catch (e) {}
    })();
    """#
}
