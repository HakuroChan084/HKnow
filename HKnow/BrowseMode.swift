import UIKit

/// Hai chế độ trình duyệt của app.
///  - game:    chế độ gốc của app (giả Safari trên Mac, không cảm ứng, có tay cầm ảo + chuột).
///  - desktop: giả PC đầy đủ hơn. Ngoài phần của chế độ game, còn ép bố cục rộng như màn hình
///             máy tính, giả kích thước màn hình, bỏ cảm biến xoay/nghiêng và đổi con trỏ cảm ứng
///             thành "chuột", để các game/web cảm ứng tưởng đang chạy trên máy tính.
///
/// Muốn đổi tên hiển thị thì sửa `title` bên dưới, không chỗ nào khác phụ thuộc vào tên.
enum BrowseMode: Int, CaseIterable {
    case game = 0
    case desktop = 1
    case mobile = 2

    var title: String {
        switch self {
        case .game: return "Game (gốc)"
        case .desktop: return "Desktop (giả PC)"
        case .mobile: return "Mobile (cảm ứng)"
        }
    }

    var detail: String {
        switch self {
        case .game: return "Chế độ gốc của app: giao diện desktop của GFN, tay cầm ảo và chuột."
        case .desktop: return "Giả như đang dùng máy tính: bố cục rộng, màn hình 1920×1080, không cảm ứng."
        case .mobile: return "Giữ cảm ứng gốc của thiết bị, không giả PC. Game cảm ứng hiện nút của nó."
        }
    }

    /// Game và Desktop dùng Safari trên Mac để GFN luôn hiện giao diện desktop.
    /// Mobile dùng User-Agent mặc định của thiết bị (nil).
    var userAgent: String? { self == .mobile ? nil : BrowseMode.safariMacUA }

    static let safariMacUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Script chỉ chèn thêm ở chế độ Desktop (chạy trước script chính của app).
    static let desktopJS = #"""
    (function () {
      'use strict';

      var isTop = (window.parent === window);

      // Đo màn hình THẬT trước khi giả, để biết máy đang rộng bao nhiêu
      var realMax = 0;
      try { realMax = Math.max(screen.width, screen.height); } catch (e) {}

      // Bề rộng bố cục (px) mà trang sẽ thấy. Không nhỏ hơn 1280 để luôn ra bố cục desktop.
      // Muốn nhỏ/to hơn thì đổi số 1280 này.
      var LAYOUT_W = (window.__hkLayoutW > 0) ? window.__hkLayoutW : Math.max(1280, realMax);

      function def(obj, prop, getter) {
        try { Object.defineProperty(obj, prop, { get: getter, configurable: true }); } catch (e) {}
      }
      function remove(name) {
        try { delete window[name]; } catch (e) {}
        try { if (name in window) window[name] = undefined; } catch (e) {}
      }

      // ===== 1. Màn hình: giả màn hình PC nằm ngang 1920x1080 =====
      try {
        var SCR = { width: 1920, height: 1080, availWidth: 1920, availHeight: 1055, colorDepth: 24, pixelDepth: 24 };
        Object.keys(SCR).forEach(function (k) {
          def(Screen.prototype, k, function () { return SCR[k]; });
        });
      } catch (e) {}

      // ===== 2. Không có xoay màn hình / cảm biến nghiêng (đặc trưng của điện thoại) =====
      try {
        if (window.screen && screen.orientation) {
          var so = Object.getPrototypeOf(screen.orientation);
          def(so, 'type', function () { return 'landscape-primary'; });
          def(so, 'angle', function () { return 0; });
        }
      } catch (e) {}
      try { delete window.orientation; } catch (e) {}
      try { delete Window.prototype.orientation; } catch (e) {}
      def(window, 'orientation', function () { return undefined; });
      ['onorientationchange', 'ondevicemotion', 'ondeviceorientation',
       'DeviceMotionEvent', 'DeviceOrientationEvent'].forEach(remove);

      // ===== 3. Chạm màn hình được báo như chuột =====
      // CHỈ khi đang stream game (window.__gfnStreamActive). Ngoài stream (sảnh, hồ sơ, cài đặt)
      // trả về giá trị gốc của WebKit để dropdown/menu của GFN nhận cử chỉ cảm ứng thật.
      try {
        if (window.PointerEvent) {
          var pp = PointerEvent.prototype;
          function wrap(prop, fake) {
            var orig = Object.getOwnPropertyDescriptor(pp, prop);
            def(pp, prop, function () {
              if (window.__gfnStreamActive) return fake.call(this);
              return orig && orig.get ? orig.get.call(this) : undefined;
            });
          }
          wrap('pointerType', function () { return 'mouse'; });
          wrap('pressure', function () { return this.buttons ? 0.5 : 0; });
          wrap('width', function () { return 1; });
          wrap('height', function () { return 1; });
        }
      } catch (e) {}

      // ===== 4. Ép bố cục rộng như máy tính (chỉ khung chính, iframe không cần) =====
      if (!isTop) return;

      var VP = 'width=' + LAYOUT_W;
      function fixViewport() {
        var head = document.head || document.documentElement;
        if (!head) return;
        var m = document.querySelector('meta[name=viewport]');
        if (!m) {
          m = document.createElement('meta');
          m.setAttribute('name', 'viewport');
          head.appendChild(m);
        }
        if (m.getAttribute('content') !== VP) m.setAttribute('content', VP);
      }
      try {
        // Chạy ở atDocumentStart nên <head> chưa có: theo dõi tới khi trang dựng xong,
        // và sửa lại nếu trang tự đổi meta viewport về sau.
        new MutationObserver(fixViewport).observe(document, {
          childList: true, subtree: true, attributes: true, attributeFilter: ['content', 'name']
        });
        fixViewport();
      } catch (e) {}
    })();
    """#
}

// MARK: - Cài đặt chuột thật

/// Cài đặt của chuột thật. Lưu riêng với `PadSettings` để không làm mất bố cục nút cũ của người dùng.
struct MouseSettings: Codable {
    /// Độ nhạy chuột. Tăng nếu camera xoay chậm, giảm nếu xoay quá nhanh.
    var sensitivity: CGFloat = 1.0
    /// Đảo hướng nhìn lên/xuống của chuột (bật nếu thấy nhìn lên/xuống bị ngược).
    var invertLook = false

    private static let defaultsKey = "gfnweb.mouseSettings.v1"

    static func load() -> MouseSettings {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode(MouseSettings.self, from: data)
        else { return MouseSettings() }
        return saved
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: MouseSettings.defaultsKey)
        }
    }
}


// MARK: - Cỡ giao diện (bố cục như màn hình PC lớn)

/// Bề rộng bố cục (px CSS) mà web GFN thấy. Càng lớn, giao diện càng nhỏ lại và thấy nhiều game hơn, như màn PC lớn.
enum LayoutStore {
    static let options: [(width: Int, title: String)] = [
        (0, "Tự động (mặc định, ổn định)"),
        (1920, "Full HD · 1920 (thử nghiệm, có thể treo PLAY)"),
        (2560, "Màn 27 inch · 2560"),
    ]
    private static let key = "hknow.layoutWidth.v2"
    static var width: Int {
        get { UserDefaults.standard.object(forKey: key) == nil ? 0 : UserDefaults.standard.integer(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}
