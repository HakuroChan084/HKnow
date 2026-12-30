import UIKit
import WebKit
import CoreMotion
import GameController

/// Cách gửi input (nút ảo, joystick, vuốt, gyro, chuột thật) vào trang GeForce NOW.
///  - gamepad:       giả lập tay cầm Xbox qua `navigator.getGamepads()` (GFN đọc polling, không kiểm tra isTrusted)
///  - keyboardMouse: bắn KeyboardEvent / MouseEvent tổng hợp (cách cũ)
///  - both:          gửi song song cả hai
enum InputMode: Int, CaseIterable {
    case gamepad = 0
    case keyboardMouse = 1
    case both = 2

    var usesPad: Bool { self != .keyboardMouse }
    var usesKBM: Bool { self != .gamepad }

    var title: String {
        switch self {
        case .gamepad: return L("Tay cầm ảo (khuyên dùng)")
        case .keyboardMouse: return L("Chuột + Phím")
        case .both: return L("Cả hai (song song)")
        }
    }

    /// Nhãn ngắn cho ô chọn trong bảng cài đặt
    var shortTitle: String {
        switch self {
        case .gamepad: return L("Tay cầm")
        case .keyboardMouse: return L("Chuột + Phím")
        case .both: return L("Cả hai")
        }
    }
}

/// App chỉ gồm 1 WebView toàn màn hình mở trang GeForce NOW, kèm:
///  1. Giả lập Safari trên Mac (không cảm ứng) để GFN luôn hiện giao diện desktop.
///  2. Tay cầm Xbox ảo (Gamepad API) + chuột/phím tổng hợp -> điều khiển nhân vật trong game.
///  3. Bộ điều khiển ảo tùy chỉnh (joystick đi, vuốt để nhìn, nút bắn/ngắm/phím...) + gyro.
final class WebViewController: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {

    // MARK: - Cấu hình (có thể chỉnh)

    private let startURL = URL(string: "https://play.geforcenow.com")!

    /// Số pixel chuột tương ứng 1 radian xoay khi dùng gyro (ở độ nhạy 1.0)
    private let gyroPixelsPerRadian: Double = 700

    // --- Chỉ dùng cho chế độ tay cầm: đổi vuốt/gyro/chuột (pixel) thành cần gạt phải ---

    /// Tốc độ (pixel/giây) tương ứng gạt cần phải hết cỡ. GIẢM nếu camera quay chậm / muốn vẩy nhanh quay gắt hơn,
    /// TĂNG nếu quay quá nhanh.
    private let stickFullSpeed: Double = 1600

    /// Bù vùng chết của game: chuyển động rất nhỏ vẫn gạt cần ít nhất ngần này (0...0.3).
    private let stickDeadzoneBoost: Double = 0.08

    /// Hằng số làm mượt (giây). Nhỏ = nhạy / bám tay hơn, lớn = mượt nhưng trễ hơn. 0.012 – 0.015 ≈ như chuột thật.
    private let stickSmoothing: Double = 0.014

    /// Đường cong phản hồi: hệ số ở tốc độ vuốt rất chậm (0...1). Nhỏ = vuốt chậm càng "ghìm", ngắm tỉa càng chính xác;
    /// 1 = tuyến tính. Tốc độ càng tăng hệ số càng tiến về 1 (vẩy nhanh = gạt hết cỡ).
    private let lookPrecision: Double = 0.55

    /// Khi nhấc ngón tay: giữ lại bao nhiêu phần vận tốc cần gạt (0 = dừng ngay, 1 = trượt quán tính như cũ)
    private let lookLiftCarry: Double = 0.3

    private let desktopUA =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    // MARK: - Trạng thái

    var webView: WKWebView!
    let overlay = ControllerOverlayView()
    /// Thanh nhỏ sát mép trên màn hình: nút Setting + công tắc nhanh Chiến đấu / Chuột (tự mờ khi không chạm)
    let topBar = TopBarView()
    /// Nút bàn phím ảo ở góc phải (chỉ hiện ở chế độ Chuột / Launcher) để gõ mail / mật khẩu
    let keyboardButton = UIButton(type: .system)
    var gearButton: UIButton { topBar.settingsButton }
    /// Bảng cài đặt kiểu gaming (đang mở thì khác nil)
    var settingsPanel: GamingPanelView?
    /// Bảng chọn hành động cho nút ảo (nằm trong app, không dùng sheet kéo được)
    var actionChooserDim: UIView?
    var actionChooserNav: UINavigationController?

    // Lớp giao diện native (SwiftUI, liquid glass) bọc ngoài, xem WebViewController+Shell.swift
    var shell: ShellModel?
    var shellHost: UIViewController?
    var loginDoneButton: UIView?
    var webBackButton: UIView?
    /// Nút nổi đổi vùng server (kéo đi khắp màn hình)
    var regionBlob: RegionBlobView?
    /// Bảng hai cột mở từ cục tròn (và lớp nền mờ bắt chạm để đóng)
    var blobPanelHost: UIViewController?
    var blobPanelDim: UIView?
    /// Gắn/gỡ script chèn vào trang khi đổi chế độ Desktop / Mobile
    let userContent = WKUserContentController()
    /// Vị trí cục cài đặt nổi (kéo đi khắp nơi): độ dời so với chỗ mặc định
    var topBarOffset = CGPoint.zero
    var topBarDragStart = CGPoint.zero

    /// Chế độ trình duyệt: Desktop (giả PC, mặc định) hoặc Mobile (giữ cảm ứng gốc). Đổi sẽ tải lại trang.
    var browseMode: BrowseMode = {
        let d = UserDefaults.standard
        guard d.object(forKey: "gfnweb.browseMode.v1") != nil,
              let m = BrowseMode(rawValue: d.integer(forKey: "gfnweb.browseMode.v1")), m != .game
        else { return .desktop }
        return m
    }() {
        didSet {
            guard oldValue != browseMode else { return }
            UserDefaults.standard.set(browseMode.rawValue, forKey: "gfnweb.browseMode.v1")
            applyBrowseMode()
            DataVault.shared.scheduleExport()
        }
    }

    /// true khi luồng game WebRTC (<video>) đang phát. Ngoài stream (sảnh, hồ sơ, cài đặt) lớp nút ảo ẩn hẳn.
    /// Nhật ký chẩn đoán từ trang GFN (popup, fullscreen, lỗi mạng, lỗi JS) + sự kiện của app.
    var diagLog: [String] = []
    /// Cửa sổ popup GFN mở ra, hiện phủ trên WebView.
    var popupView: PopupContainerView?

    var isStreaming = false {
        didSet {
            guard oldValue != isStreaming else { return }
            (view.interactions + webView.interactions).compactMap { $0 as? UIPointerInteraction }.forEach { $0.invalidate() }
            applyPadState()
            shell?.engineStreamingChanged(isStreaming)
            updateShellVisibility()
            updateChrome()
            if !isStreaming { resetTouchState() }      // hết stream: nhả khoá con trỏ / nút kẹt
        }
    }

    private var displayLink: CADisplayLink?
    let hardware = HardwareInput()
    private var pendingDX: CGFloat = 0
    private var pendingDY: CGFloat = 0

    // Làm mượt cần gạt phải (chế độ tay cầm)
    private var lastFlushTime: CFTimeInterval = 0
    private var stickVX: Double = 0
    private var stickVY: Double = 0
    private var stickWasActive = false

    // Cần gạt trái (joystick đi) lần gửi gần nhất, để khỏi gửi trùng
    private var lastLeftX: CGFloat = 0
    private var lastLeftY: CGFloat = 0

    private let motion = CMMotionManager()
    private var lastMotionTimestamp: TimeInterval = 0

    // Con trỏ chuột kiểu Windows: vẽ đè lên con trỏ hệ thống (đã bị ẩn) khi chuột đang rê trong app.
    // Click / chuột phải / cuộn / hover vẫn là sự kiện chuột GỐC của iPadOS gửi thẳng vào trang web.
    private let cursorView = CursorView()
    /// Điểm chạm gần nhất (kiểu "Chạm gốc") — nơi nút Chuột trái / phải của HUD sẽ click
    private var clickTapInstalled = false
    private var lastNativeTap: CGPoint?
    private var cursorPos = CGPoint.zero
    private var pointerInside = false

    /// Chống "tự bấm chuột": thời điểm bắt đầu khóa chuột + các nút đã thật sự được nhấn trong lúc khóa

    /// Chế độ gửi input, lưu lại giữa các lần mở app. Mặc định: tay cầm ảo.
    /// Chỉ còn 2 chế độ: Tay cầm / Chuột + Phím, mỗi chế độ có bố cục riêng (chế độ "Cả hai" cũ quy về Tay cầm).
    var inputMode: InputMode = {
        let m = InputMode(rawValue: UserDefaults.standard.integer(forKey: "gfnweb.inputMode.v1")) ?? .gamepad
        return m == .both ? .gamepad : m
    }() {
        didSet {
            guard oldValue != inputMode else { return }
            UserDefaults.standard.set(inputMode.rawValue, forKey: "gfnweb.inputMode.v1")
            overlay.reset(notify: true)         // nhả mọi nút đang giữ của bố cục cũ
            releaseWASD()
            PadSettings.kbmActive = (inputMode == .keyboardMouse)
            overlay.reload()                    // dựng lại nút / joystick theo bố cục của chế độ mới
            resetStick()
            applyPadState()
        }
    }

    /// Các phím W A S D đang được joystick giữ (chế độ Chuột + Phím)
    private var wasdDown: Set<String> = []
    /// Lần cuối app tự xin khóa chuột cho game (chế độ Chuột + Phím)
    private var lastEngage: CFTimeInterval = 0

    /// Chế độ chạm hiện tại: Chiến đấu (HUD) hoặc Chuột / Launcher. Không lưu: mỗi lần mở app luôn vào Chiến đấu.
    /// Đổi bằng setControlMode(_:) để nhả sạch nút / phím đang giữ trước khi chuyển.
    private(set) var controlMode: ControlMode = .hud {
        didSet {
            guard oldValue != controlMode else { return }
            if controlMode == .mouse {
                if touchCursorPos == .zero {
                    touchCursorPos = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
                }
                overlay.setCursor(touchCursorPos)       // con trỏ ảo và lớp cảm ứng bắt đầu từ cùng một điểm
            }
            overlay.relativeCursor = isMouseCaptured
            if oldValue == .mouse {
                // Rời chế độ Chuột: nhả nút chuột ảo đang giữ (nếu có) và dọn trạng thái hover trên trang
                webView?.evaluateJavaScript("window.__gfnMouse&&window.__gfnMouse.ptrReset&&window.__gfnMouse.ptrReset()")
            }
            setNeedsUpdateOfPrefersPointerLocked()
            updateCursorVisibility()
            applyPadState()
        }
    }

    /// Vị trí con trỏ ảo (chế độ Chuột / Launcher, kiểu "Con trỏ ảo")
    private var touchCursorPos = CGPoint.zero
    private var touchCursorOn: Bool {
        controlMode == .mouse && PadStore.shared.settings.mouseStyle == .virtualCursor
    }

    /// true khi trang web (game) đang xin khóa chuột
    private var isMouseCaptured = false {
        didSet {
            guard oldValue != isMouseCaptured else { return }
            pendingDX = 0; pendingDY = 0
            resetStick()
            // Chế độ Chuột / Launcher: KHÔNG reset lớp cảm ứng, vì chính cú bấm tổng hợp của ta có thể làm GFN xin / nhả
            // khóa chuột ngay giữa lúc đang chạm (reset sẽ làm mất ngón tay đang đặt và bộ nhớ double-tap).
            if controlMode == .hud { overlay.reset(notify: false) }
            // Trang đang khóa chuột = nhận độ dời tương đối -> con trỏ chạy kiểu trackpad; chưa khóa -> bám ngón tay
            overlay.relativeCursor = isMouseCaptured
            setNeedsUpdateOfPrefersPointerLocked()
            updateCursorVisibility()
            applyPadState()
        }
    }

    /// Bộ điều khiển ảo đang bật và dùng tay cầm: nút/joystick/vuốt/gyro chạy NGAY, không cần đợi game khóa chuột
    private var padLive: Bool {
        PadStore.shared.settings.enabled && inputMode.usesPad && !padEditing && !overlay.hudHidden
    }

    /// Có được gửi input vào trang không: đã khóa chuột (game đang bắt chuột) HOẶC tay cầm ảo đang hoạt động.
    /// Chế độ Chuột / Launcher: luôn tắt (nút ảo, vuốt xoay camera và gyro đều ngừng).
    private var inputLive: Bool { controlMode == .hud && (isMouseCaptured || padLive) }

    /// Bàn phím ảo iOS: UITextField ẩn làm firstResponder, mọi ký tự gõ được chuyển vào trang
    let keyField = KeyCatcherField()

    /// Đang ở chế độ chỉnh sửa bố cục nút
    var padEditing = false {
        didSet {
            overlay.editing = padEditing
            applyPadState()
        }
    }

    // MARK: - Giao diện toàn màn hình + khóa con trỏ hệ thống

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    /// Chỉ khóa con trỏ hệ thống khi vào game (xoay camera) ở chế độ Chiến đấu. Ngoài game / chế độ Chuột để chuột chạy tự nhiên.
    override var prefersPointerLocked: Bool { isMouseCaptured && controlMode == .hud }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }

    // MARK: - Vòng đời

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = false
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.preferences.isElementFullscreenEnabled = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        config.userContentController = userContent
        userContent.add(self, name: "gfnLock")
        userContent.add(self, name: "gfnStream")
        userContent.add(self, name: "hkBridge")
        userContent.add(self, name: "hkLog")
        userContent.add(self, name: "hkOpenServerPicker")
        userContent.add(self, name: "hkServerList")
        installUserScripts()

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.customUserAgent = (browseMode == .mobile) ? nil : desktopUA
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .black
        if #available(iOS 16.4, *) { webView.isInspectable = true }

        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        // Lớp điều khiển ảo (nằm trên WebView)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.isHidden = true
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        overlay.onLook = { [weak self] dx, dy in self?.addLook(dx, dy) }
        overlay.onLookEnd = { [weak self] in self?.brakeStick() }
        overlay.onPointer = { [weak self] event in self?.handlePointer(event) }
        overlay.onAction = { [weak self] action, down in self?.perform(action, down: down) }
        overlay.onJoystick = { [weak self] x, y in self?.sendLeft(x, y) }
        overlay.onEditButton = { [weak self] id, source in self?.presentButtonEditor(id, from: source) }
        overlay.onEditJoystick = { [weak self] source in self?.presentJoystickEditor(from: source) }
        overlay.onLongPressEmpty = { [weak self] point in self?.presentAddButtonAt(point) }
        setupClickButtons()
        PadSettings.kbmActive = (inputMode == .keyboardMouse)   // chọn đúng bố cục trước khi dựng nút
        overlay.reload()
        setupKeyField()

        setupGearButton()
        view.addSubview(cursorView)     // luôn nằm trên cùng
        setupPointer()
        // Sảnh native (installShell) đã tắt: hiển thị thẳng web GFN, giữ nút nổi đổi vùng + thanh cài đặt
        setupRegionBlob()
        updateChrome()
        DataVault.shared.attach(host: self)
        DataVault.shared.startSessionSync()

        // Chuột thật / touchpad PS / chuột-cần-gạt -> cùng đường đi với vuốt & gyro
        hardware.onMove = { [weak self] dx, dy in
            guard let self = self, self.controlMode == .hud, self.isMouseCaptured else { return }
            self.pendingDX += dx; self.pendingDY += dy
        }
        hardware.onButton = { [weak self] b, down in
            guard let self = self, self.controlMode == .hud else { return }
            let swapped = (PadStore.shared.settings.swapMouse && b != 1) ? 2 - b : b
            if !self.isMouseCaptured {
                if self.absoluteMouseLive {
                    self.sendAbsolute(down ? "ptrDown" : "ptrUp", self.cursorPos, extra: "\(swapped)")
                }
                return
            }
            self.sendButton(swapped, down)
        }
        hardware.onScroll = { [weak self] dy in
            guard let self = self, self.controlMode == .hud else { return }
            if !self.isMouseCaptured {
                if self.absoluteMouseLive { self.sendAbsolute("ptrWheel", self.cursorPos, extra: String(format: "%.1f", Double(dy))) }
                return
            }
            self.webView.evaluateJavaScript("window.__gfnMouse&&window.__gfnMouse.wheel&&window.__gfnMouse.wheel(\(dy))")
        }
        hardware.onToggle = { [weak self] on in
            self?.showToast(on ? "Chuột bằng cần gạt: BẬT" : "Chuột bằng cần gạt: TẮT")
        }
        hardware.start()

        // Gửi chuyển động chuột/gyro/vuốt vào trang theo nhịp màn hình (tối đa 120Hz)
        let link = CADisplayLink(target: self, selector: #selector(flushMouse(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link

        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillResign),
            name: UIApplication.willResignActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )

        applyPadState()
        webView.load(URLRequest(url: startURL))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        regionBlob?.place()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        DataVault.shared.offerSetupIfNeeded(host: self)
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    @objc private func appWillResign() {
        webView.evaluateJavaScript("document.exitPointerLock && document.exitPointerLock()")
        isMouseCaptured = false
        releaseStuckInput()
    }

    /// Quay lại app (từ app switcher, kéo cửa sổ, Control Center...): nhả mọi thứ đang kẹt và dựng lại đường cảm ứng
    @objc private func appDidBecomeActive() {
        releaseStuckInput()
        resetTouchPipeline()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.resetTouchPipeline() }
    }

    /// Nhả nút ảo / cần gạt đang giữ và báo cho trang web hủy mọi thao tác chạm đang dở.
    private func releaseStuckInput() {
        overlay.reset(notify: true)
        sendLeft(0, 0)
        pendingDX = 0; pendingDY = 0
        resetStick()
        webView.evaluateJavaScript(Self.releaseInputJS)
    }

    /// Đặt lại mọi bộ nhận cử chỉ của WebView: sau khi hệ thống cướp cảm ứng (vuốt lên, kéo cửa sổ) chúng có thể
    /// kẹt ở trạng thái dở dang làm app không còn nhận chạm cho tới khi tắt mở lại.
    private func resetTouchPipeline() {
        guard isViewLoaded, let wv = webView else { return }
        func reset(_ v: UIView) {
            for g in v.gestureRecognizers ?? [] where g.isEnabled {
                g.isEnabled = false
                g.isEnabled = true
            }
            v.subviews.forEach(reset)
        }
        reset(wv)
        wv.isUserInteractionEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak wv] in wv?.isUserInteractionEnabled = true }
    }

    static let releaseInputJS = """
    (function(){
      try{ if(document.exitPointerLock) document.exitPointerLock(); }catch(e){}
      try{ for(var i=1;i<=10;i++){ document.dispatchEvent(new PointerEvent('pointercancel',{pointerId:i,bubbles:true,composed:true})); } }catch(e){}
      try{ window.dispatchEvent(new Event('blur')); setTimeout(function(){ window.dispatchEvent(new Event('focus')); },50); }catch(e){}
    })();
    """

    // MARK: - Trạng thái bộ điều khiển ảo

    func applyPadState() {
        guard isViewLoaded else { return }
        let s = PadStore.shared.settings
        // TẮT: overlay ẩn hẳn (hitTest trả nil) => mọi chạm/vuốt đi thẳng xuống WKWebView.
        // BẬT: hiện nút ngay; overlay nuốt toàn bộ cảm ứng: nút/joystick chỉ nhận trong hình tròn,
        //      phần còn lại chỉ để vuốt xoay camera (cần gạt phải), không bao giờ thành click chuột.
        // CHUỘT / LAUNCHER: nút ảo ẩn tạm. Kiểu "Con trỏ ảo": overlay nhận chạm để rê / bấm chuột trong trang;
        //      kiểu "Chạm gốc": overlay ẩn hẳn, chạm đi thẳng xuống WKWebView.
        let show = (isStreaming || padEditing) && ((controlMode == .hud) ? s.enabled : touchCursorOn)
        if !show {
            overlay.reset(notify: true)     // nhả mọi nút/phím đang giữ, đưa cần gạt về 0
            sendLeft(0, 0)
            pendingDX = 0; pendingDY = 0
            resetStick()
        }
        overlay.relativeCursor = isMouseCaptured
        overlay.mode = controlMode
        overlay.isHidden = !show
        overlay.isUserInteractionEnabled = show
        overlay.alpha = (padEditing || controlMode == .mouse) ? 1 : s.opacity
        updateCursorVisibility()
        updateGyro()
        refreshMenu()
        pushInputConfig()
    }

    /// Báo cho JS biết đang dùng tay cầm ảo và/hoặc chuột-phím tổng hợp.
    private func pushInputConfig() {
        guard let wv = webView else { return }
        let m = inputMode
        // Chế độ Chuột / Launcher: tay cầm Xbox ảo LUÔN cắm (không rút), và JS ngừng chặn chạm / chuột thật
        let launcher = (controlMode == .mouse)
        // Chuột + Phím: cắm thêm tay cầm ảo CHỈ để mang RT / LT (bắn / ngắm) khi bấm Chuột trái / phải,
        // vì game có thể không nhận click chuột tổng hợp nhưng luôn nhận tay cầm (trigOnly).
        let fireMode = PadStore.shared.settings.kbmFire      // 0 = cả hai, 1 = chỉ click chuột, 2 = chỉ RT / LT
        let trigOnly = (m == .keyboardMouse) && !launcher && fireMode != 1
        let clicks = fireMode != 2
        wv.evaluateJavaScript(
            "window.__gfnMouse&&window.__gfnMouse.config({pad:\(m.usesPad || launcher || trigOnly),kbm:\(m.usesKBM && !launcher),launcher:\(launcher),trigOnly:\(trigOnly),clicks:\(clicks),keyAlias:\(PadStore.shared.settings.mouseKeyAlias)})"
        )
    }

    private func resetStick() {
        releaseWASD()
        stickVX = 0; stickVY = 0
        stickWasActive = false
        lastLeftX = 0; lastLeftY = 0
    }

    private func addLook(_ dx: CGFloat, _ dy: CGFloat) {
        engageIfNeeded()
        guard inputLive else { return }
        let k = PadStore.shared.settings.lookSensitivity
        pendingDX += dx * k
        pendingDY += dy * k
    }

    /// Nhấc ngón tay vuốt camera: phanh cần gạt phải ngay (không trượt quán tính như cần gạt thật)
    private func brakeStick() {
        stickVX *= lookLiftCarry
        stickVY *= lookLiftCarry
    }

    // MARK: - Đổi chế độ Chiến đấu / Chuột (công tắc nhanh)

    func setControlMode(_ newMode: ControlMode) {
        guard newMode != controlMode else { return }
        if padEditing {
            padEditing = false
            PadStore.shared.save()
        }
        // Nhả sạch nút / phím / cần gạt đang giữ TRƯỚC khi đổi chế độ để không kẹt phím trong game
        overlay.reset(notify: true)
        sendLeft(0, 0)
        pendingDX = 0; pendingDY = 0
        resetStick()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        controlMode = newMode
    }

    // MARK: - Chuột / Launcher: chạm -> con trỏ ảo -> sự kiện chuột tại toạ độ con trỏ trong trang

    private func handlePointer(_ event: PointerEvent) {
        guard controlMode == .mouse, touchCursorOn else { return }
        let w = max(view.bounds.width, 1), h = max(view.bounds.height, 1)
        // Toạ độ và độ dời chuẩn hóa theo kích thước WebView: JS tự nhân với kích thước khung nhìn của trang
        // nên không phụ thuộc mức zoom. String(format:) không theo locale nên luôn dùng dấu chấm thập phân.
        func nrm(_ p: CGPoint) -> String {
            String(format: "%.5f,%.5f", Double(p.x / w), Double(p.y / h))
        }
        let call: String
        switch event {
        case .move(let p, let d):
            touchCursorPos = p
            call = "ptrMove(\(nrm(p)),\(nrm(d)))"
        case .down(let p, let b):
            touchCursorPos = p
            call = "ptrDown(\(nrm(p)),\(b))"
        case .up(let p, let b):
            touchCursorPos = p
            call = "ptrUp(\(nrm(p)),\(b))"
        case .click(let p, let b, let n):
            touchCursorPos = p
            call = "ptrClick(\(nrm(p)),\(b),\(n))"
        case .wheel(let p, let dy):
            // Ngón tay kéo lên = nội dung cuộn xuống (deltaY dương)
            let delta = String(format: "%.1f", Double(-dy) * 1.5)
            call = "ptrWheel(\(nrm(p)),\(delta))"
        }
        updateCursorVisibility()
        webView.evaluateJavaScript("window.__gfnMouse&&window.__gfnMouse.\(call)")
    }

    func perform(_ action: PadAction, down: Bool) {
        switch action {
        case .mouse(let button):
            // Tùy chọn "Đảo chuột trái / phải" (chỉ đảo trái <-> phải, giữ nguyên chuột giữa)
            let swapped = (PadStore.shared.settings.swapMouse && button != 1) ? 2 - button : button
            sendButton(swapped, down)
            // Chế độ Tay cầm (không có chuột tổng hợp): ngoài RT / LT còn bấm CLICK THẬT tại điểm con trỏ lần cuối
            // (nơi bạn rê tới ở chế độ Chuột), để bấm được nút / menu trong game & launcher. Khi game đang khóa chuột
            // (đang bắn / ngắm) thì thôi, chỉ gửi RT / LT như cũ.
            if down, !inputMode.usesKBM, !isMouseCaptured, inputLive {
                sendRealClick(button)
            }
        case .fireAim:
            // Bắn + Ngắm cùng lúc: chuột trái + chuột phải (chế độ Chuột + Phím: kèm phím P + 0; chế độ Tay cầm: RT + LT)
            sendButton(0, down)
            sendButton(2, down)
        case .key(let spec):
            sendKey(spec, down)
        case .releaseLock:
            if down { webView.evaluateJavaScript("document.exitPointerLock&&document.exitPointerLock()") }
        case .pad(let index):
            sendPad(index, down)
        case .toggleKeyboard:
            if down { toggleKeyboard() }
        case .toggleHUD:
            // Hoãn sang vòng lặp kế: toggle làm overlay reset() trong lúc đang xử lý chạm
            if down {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.overlay.hudHidden.toggle()
                    self.sendLeft(0, 0)
                    self.pendingDX = 0; self.pendingDY = 0
                    self.resetStick()
                    self.applyPadState()
                }
            }
        }
    }

    // MARK: - Gyro

    func updateGyro() {
        let s = PadStore.shared.settings
        let wanted = s.enabled && s.gyroMode != .off && inputLive && !padEditing && motion.isDeviceMotionAvailable
        if wanted, !motion.isDeviceMotionActive {
            lastMotionTimestamp = 0
            motion.deviceMotionUpdateInterval = 1.0 / 120.0
            motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
                if let data { self?.handleMotion(data) }
            }
        } else if !wanted, motion.isDeviceMotionActive {
            motion.stopDeviceMotionUpdates()
        }
    }

    /// Gyro -> pendingDX/DY (pixel). Ở chế độ tay cầm, flushMouse sẽ đổi tiếp thành cần gạt phải (axes[2], axes[3]).
    private func handleMotion(_ m: CMDeviceMotion) {
        let s = PadStore.shared.settings
        var dt = lastMotionTimestamp == 0 ? 1.0 / 120.0 : m.timestamp - lastMotionTimestamp
        lastMotionTimestamp = m.timestamp
        dt = min(max(dt, 0), 0.05)

        if s.gyroMode == .whileAiming && !overlay.aimHeld { return }
        guard inputLive else { return }

        let rr = m.rotationRate
        let g = m.gravity

        // Quay ngang (yaw): thành phần của tốc độ quay theo phương trọng lực
        let yawRate = rr.x * g.x + rr.y * g.y + rr.z * g.z

        // Nghiêng lên/xuống (pitch): quay quanh trục ngang của màn hình, phụ thuộc hướng xoay máy
        let pitchRate: Double
        switch view.window?.windowScene?.interfaceOrientation ?? .landscapeRight {
        case .landscapeRight: pitchRate = -rr.y
        case .landscapeLeft: pitchRate = rr.y
        case .portraitUpsideDown: pitchRate = -rr.x
        default: pitchRate = rr.x
        }

        let k = gyroPixelsPerRadian * Double(s.gyroSensitivity) * dt
        pendingDX += CGFloat(yawRate * k * (s.gyroInvertX ? -1 : 1))
        pendingDY += CGFloat(pitchRate * k * (s.gyroInvertY ? -1 : 1))
    }

    // MARK: - Con trỏ chuột kiểu Windows (ngoài game)

    private func setupPointer() {
        // Theo dõi vị trí con trỏ chuột để vẽ mũi tên Windows
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        view.addGestureRecognizer(hover)

        // Ẩn con trỏ tròn mặc định của iPadOS (đặt trên cả view lẫn webView)
        view.addInteraction(UIPointerInteraction(delegate: self))
        webView.addInteraction(UIPointerInteraction(delegate: self))
    }

    /// Đang xem stream nhưng game CHƯA khóa chuột (menu, màn hình chờ, chọn nhân vật...): game dùng toạ độ tuyệt đối.
    /// WebKit không chuyển chuột thật vào video của GFN, nên app tự gửi con trỏ + nút + bánh xe vào trang.
    private var absoluteMouseLive: Bool {
        isStreaming && controlMode == .hud && !isMouseCaptured && !padEditing
    }

    private func sendAbsolute(_ fn: String, _ p: CGPoint, delta: CGPoint? = nil, extra: String = "") {
        let w = max(view.bounds.width, 1), h = max(view.bounds.height, 1)
        var args = String(format: "%.5f,%.5f", Double(p.x / w), Double(p.y / h))
        if let d = delta { args += String(format: ",%.5f,%.5f", Double(d.x / w), Double(d.y / h)) }
        if !extra.isEmpty { args += "," + extra }
        webView.evaluateJavaScript("window.__gfnMouse&&window.__gfnMouse.\(fn)(\(args))")
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            pointerInside = true
            let prev = cursorPos
            cursorPos = g.location(in: view)
            if absoluteMouseLive { sendAbsolute("ptrMove", cursorPos, delta: CGPoint(x: cursorPos.x - prev.x, y: cursorPos.y - prev.y)) }
        default:
            pointerInside = false
        }
        updateCursorVisibility()
    }

    private func updateCursorVisibility() {
        // Chế độ Chuột / Launcher (con trỏ ảo): luôn hiện mũi tên tại điểm chạm gần nhất
        if touchCursorOn {
            cursorView.isHidden = false
            cursorView.place(at: touchCursorPos)
            return
        }
        let show = false      // không vẽ mũi tên của app cho chuột thật nữa
        cursorView.isHidden = !show
        if show { cursorView.place(at: cursorPos) }
    }

    // MARK: - Gửi input vào trang (theo nhịp màn hình)

    @objc private func flushMouse(_ link: CADisplayLink) {
        let t = link.timestamp
        let dt = min(max(lastFlushTime == 0 ? 1.0 / 120.0 : t - lastFlushTime, 1.0 / 240.0), 0.05)
        lastFlushTime = t

        guard inputLive else { return }
        let dx = pendingDX, dy = pendingDY
        pendingDX = 0; pendingDY = 0
        let mode = inputMode

        var calls: [String] = []
        // Kênh chuột tổng hợp: gửi độ dời thô (vuốt / gyro) theo từng khung hình
        if mode.usesKBM, dx != 0 || dy != 0 {
            calls.append(String(format: "m.move(%.2f,%.2f)", dx, dy))
        }
        // Kênh tay cầm: đổi độ dời thành cần gạt phải (đã làm mượt)
        if mode.usesPad, let call = stickCall(dx: dx, dy: dy, dt: dt) {
            calls.append(call)
        }
        guard !calls.isEmpty else { return }
        // Bọc trong hàm để KHÔNG tạo biến toàn cục nào trên trang GFN
        webView.evaluateJavaScript("(function(m){if(m){" + calls.joined(separator: ";") + "}})(window.__gfnMouse)")
    }

    /// Đổi độ dời (pixel/khung hình) thành cần gạt phải [-1, 1], cố gắng cho cảm giác như rê chuột thật.
    /// Cần gạt là VẬN TỐC, còn vuốt/gyro/chuột là VỊ TRÍ, nên dùng trung bình trượt theo vận tốc:
    /// tổng góc quay vẫn tỉ lệ với quãng vuốt, và cần tự về 0 khi dừng vuốt.
    ///  1. Làm mượt rất ngắn (stickSmoothing ≈ 14ms) -> bám tay, không khựng.
    ///  2. Đường cong phản hồi: vuốt chậm hệ số thấp (lookPrecision) để ghìm tâm / ngắm tỉa chính xác,
    ///     vẩy nhanh hệ số tiến dần về 1 và chạm trần cần gạt (quay gắt nhất mà game cho phép).
    ///  3. Nhấc tay: onLookEnd -> brakeStick() phanh gần như ngay, không trượt quán tính.
    private func stickCall(dx: CGFloat, dy: CGFloat, dt: Double) -> String? {
        let a = 1 - exp(-dt / stickSmoothing)
        stickVX += (Double(dx) / dt - stickVX) * a
        stickVY += (Double(dy) / dt - stickVY) * a

        let nx = stickVX / stickFullSpeed
        let ny = stickVY / stickFullSpeed
        let mag = hypot(nx, ny)

        if mag < 0.004 {
            stickVX = 0; stickVY = 0
            guard stickWasActive else { return nil }
            stickWasActive = false
            return "m.stick(0,0)"
        }
        stickWasActive = true

        // Đường cong: hệ số từ lookPrecision (rất chậm) tăng dần tới 1 (khi gạt đầy)
        let gain = lookPrecision + (1 - lookPrecision) * min(mag, 1)
        let curved = mag * gain

        // Bù vùng chết theo hướng (giữ nguyên hướng gạt), giới hạn trong vòng tròn đơn vị
        let out = min(1, stickDeadzoneBoost + (1 - stickDeadzoneBoost) * curved)
        let k = out / mag
        return String(format: "m.stick(%.4f,%.4f)", nx * k, ny * k)
    }

    /// Joystick đi (analog) -> cần gạt trái (axes[0], axes[1]). x, y trong [-1, 1], y dương = xuống.
    private func sendLeft(_ x: CGFloat, _ y: CGFloat) {
        guard inputMode.usesPad else { sendWASD(x, y); return }
        var lx = x, ly = y
        if !inputLive { lx = 0; ly = 0 }
        let mag = hypot(lx, ly)
        if mag < 0.05 {
            lx = 0; ly = 0
        } else if mag > 1 {
            lx /= mag; ly /= mag
        }
        lx = (lx * 1000).rounded() / 1000
        ly = (ly * 1000).rounded() / 1000
        guard lx != lastLeftX || ly != lastLeftY else { return }
        lastLeftX = lx; lastLeftY = ly
        webView.evaluateJavaScript(
            String(format: "window.__gfnMouse&&window.__gfnMouse.left(%.3f,%.3f)", lx, ly)
        )
    }

    /// Chế độ Chuột + Phím: joystick đi -> giữ / nhả W A S D (cho phép đi chéo)
    private func sendWASD(_ x: CGFloat, _ y: CGFloat) {
        var lx = x, ly = y
        if !inputLive { lx = 0; ly = 0 }
        let t: CGFloat = 0.38
        let want: [(KeySpec, Bool)] = [(.w, ly < -t), (.s, ly > t), (.a, lx < -t), (.d, lx > t)]
        for (k, on) in want {
            let has = wasdDown.contains(k.code)
            if on && !has { wasdDown.insert(k.code); sendKey(k, true) }
            else if !on && has { wasdDown.remove(k.code); sendKey(k, false) }
        }
    }

    private func releaseWASD() {
        guard !wasdDown.isEmpty else { return }
        let all: [KeySpec] = [.w, .a, .s, .d]
        for k in all where wasdDown.contains(k.code) { sendKey(k, false) }
        wasdDown.removeAll()
    }

    /// Chế độ Chuột + Phím chơi 100% cảm ứng: chưa có khóa chuột (không ai bấm vào video) thì tự xin khóa cho game
    /// ngay khi ngón tay chạm vào bộ điều khiển. Chỉ làm khi đang ở Chiến đấu, HUD bật, trang chưa khóa.
    private func engageIfNeeded() {
        guard inputMode == .keyboardMouse, controlMode == .hud, !isMouseCaptured,
              PadStore.shared.settings.enabled, !padEditing, !overlay.hudHidden else { return }
        let now = CACurrentMediaTime()
        guard now - lastEngage > 1.0 else { return }
        lastEngage = now
        webView.evaluateJavaScript("window.__gfnMouse&&window.__gfnMouse.engage&&window.__gfnMouse.engage()")
    }

    // Lệnh NHẢ luôn được gửi (không chặn bởi inputLive) để không bao giờ kẹt nút khi tắt / ẩn HUD
    private func sendButton(_ button: Int, _ pressed: Bool) {
        if pressed { engageIfNeeded() }
        guard inputLive || !pressed else { return }
        webView.evaluateJavaScript(
            "window.__gfnMouse&&window.__gfnMouse.button(\(button),\(pressed ? "true" : "false"))"
        )
    }

    private func sendPad(_ index: Int, _ down: Bool) {
        guard inputLive || !down else { return }
        webView.evaluateJavaScript(
            "window.__gfnMouse&&window.__gfnMouse.pad(\(index),\(down ? "true" : "false"))"
        )
    }

    private func sendKey(_ spec: KeySpec, _ down: Bool) {
        if down { engageIfNeeded() }
        guard inputLive || !down else { return }
        let js = "window.__gfnMouse&&window.__gfnMouse.key(\"\(spec.key)\",\"\(spec.code)\",\(spec.keyCode),\(down ? "true" : "false"))"
        webView.evaluateJavaScript(js)
    }

    // MARK: - Bàn phím ảo iOS -> trang web

    private func setupKeyField() {
        keyField.frame = CGRect(x: -100, y: -100, width: 10, height: 10)
        keyField.alpha = 0.01
        keyField.autocorrectionType = .no
        keyField.autocapitalizationType = .none
        keyField.spellCheckingType = .no
        keyField.smartQuotesType = .no
        keyField.smartDashesType = .no
        keyField.smartInsertDeleteType = .no
        keyField.returnKeyType = .send
        keyField.text = ""
        keyField.onText = { [weak self] text in self?.sendTyped(text) }
        keyField.onBackspace = { [weak self] in self?.callTyping("backspace()") }
        keyField.onReturn = { [weak self] in self?.callTyping("enter()") }
        view.addSubview(keyField)
    }

    func toggleKeyboard() {
        if keyField.isFirstResponder { keyField.resignFirstResponder() } else { keyField.becomeFirstResponder() }
    }

    private func sendTyped(_ text: String) {
        guard !text.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: [text], options: []),
              let arr = String(data: data, encoding: .utf8) else { return }
        callTyping("type(\(arr)[0])")
    }

    private func callTyping(_ call: String) {
        webView.evaluateJavaScript("window.__gfnMouse&&window.__gfnMouse.\(call)")
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "hkBridge" {
            shell?.handleBridge(message.body)
            return
        }
        if message.name == "hkOpenServerPicker" || message.name == "hkServerList" {
            handleServerPickerMessage(message)
            return
        }
        if message.name == "hkLog", let line = message.body as? String {
            diagLog.append(line)
            if diagLog.count > 300 { diagLog.removeFirst(diagLog.count - 300) }
            return
        }
        if message.name == "gfnStream", let active = (message.body as? NSNumber)?.boolValue {
            isStreaming = active
            return
        }
        if message.name == "gfnLock", let locked = (message.body as? NSNumber)?.boolValue {
            isMouseCaptured = locked
        }
    }

    // MARK: - Chế độ trình duyệt (Desktop / Mobile) và script chèn vào trang

    /// Gắn lại toàn bộ script chèn vào trang theo chế độ hiện tại. Có hiệu lực từ lần tải trang kế tiếp.
    func installUserScripts() {
        userContent.removeAllUserScripts()
        var sources: [String] = []
        if browseMode == .desktop { sources.append("window.__hkLayoutW=\(LayoutStore.width);\n" + BrowseMode.desktopJS) }
        // forMainFrameOnly: false -> phần giả lập chạy cả trong iframe.
        // Phần Pointer Lock + tay cầm ảo chỉ hoạt động ở khung chính (xem injectedJS).
        sources.append(
            "window.__hkTouch=\(WebViewController.touchSpoofEnabled);window.__hkMobile=\(browseMode == .mobile);\n"
            + WebViewController.injectedJS
        )
        for source in sources {
            userContent.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        userContent.addUserScript(WKUserScript(source: GFNScripts.streamDetectJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        userContent.addUserScript(
            WKUserScript(source: GFNScripts.serverSwitcherJS(zone: ServerStore.current), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        userContent.addUserScript(WKUserScript(source: GFNScripts.serverPickerJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        userContent.addUserScript(WKUserScript(source: GFNScripts.dropdownFixJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    private func applyBrowseMode() {
        guard isViewLoaded, let wv = webView else { return }
        wv.customUserAgent = (browseMode == .mobile) ? nil : desktopUA
        installUserScripts()
        isStreaming = false
        isMouseCaptured = false
        wv.reload()
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isStreaming = false
        isMouseCaptured = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        // Trang mới = ngữ cảnh JS mới: gửi lại cấu hình => tay cầm ảo được cắm ngay (không đợi Pointer Lock)
        pushInputConfig()
    }

    // MARK: - WKUIDelegate

    /// Popup (`window.open`): tạo WebView con dùng chung cấu hình/phiên đăng nhập và hiện phủ trên màn hình, để
    /// trang GFN nhận được cửa sổ thật (`window.open` không trả về null) và xác nhận xong có thể đóng lại.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let url = navigationAction.request.url?.absoluteString ?? "(trống)"
        diagLog.append("app: popup yêu cầu \(url.prefix(100))")
        popupView?.removeFromSuperview()
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.customUserAgent = self.webView.customUserAgent
        child.uiDelegate = self
        child.navigationDelegate = self
        if #available(iOS 16.4, *) { child.isInspectable = true }
        let box = PopupContainerView(web: child) { [weak self] in self?.closePopup() }
        box.frame = view.bounds
        box.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(box)
        if let p = settingsPanel { view.bringSubviewToFront(p) }
        view.bringSubviewToFront(topBar)
        popupView = box
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popupView?.web { closePopup() }
    }

    func closePopup() {
        popupView?.removeFromSuperview()
        popupView = nil
    }

    @available(iOS 15.0, *)
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.grant)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    // MARK: - JavaScript chèn vào trang

    /// Giả lập laptop Windows CÓ màn hình cảm ứng (cho chế độ Launcher chạm gốc). Mặc định BẬT (người dùng xác nhận
    /// Launcher / xoay / di chuyển chạy tốt). Tắt để thử nếu bắn / ngắm vẫn hỏng. Đổi xong phải đóng hẳn app rồi mở lại.
    static var touchSpoofEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "gfnweb.touchSpoof.v1") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "gfnweb.touchSpoof.v1") }
    }

    private static let injectedJS = #"""
    (function () {
      'use strict';

      var isTop = (window.parent === window);

      // ===== 1. Giả làm laptop Windows (Chrome/Edge). Cảm ứng: chỉ khi người dùng bật (window.__hkTouch) =====
      var TOUCH = (window.__hkTouch === true);
      // Chế độ Mobile: giữ nguyên cảm ứng / giao diện gốc của thiết bị, không giả PC
      var MOBILE = (window.__hkMobile === true);
      if (!MOBILE) try {
        Object.defineProperty(Navigator.prototype, 'maxTouchPoints', { get: function () { return TOUCH ? 5 : 0; }, configurable: true });
        Object.defineProperty(Navigator.prototype, 'platform', { get: function () { return 'Win32'; }, configurable: true });
      } catch (e) {}
      if (!TOUCH && !MOBILE) {
        // Không cảm ứng => GFN hiện giao diện desktop và nhận chuột / phím / tay cầm như máy tính thường
        try {
          ['ontouchstart', 'ontouchend', 'ontouchmove', 'ontouchcancel'].forEach(function (p) {
            [window, Window.prototype, Document.prototype, HTMLElement.prototype, Element.prototype].forEach(function (o) {
              try { delete o[p]; } catch (e) {}
            });
          });
          ['TouchEvent', 'Touch', 'TouchList'].forEach(function (n) {
            try { delete window[n]; } catch (e) {}
            try { if (n in window) window[n] = undefined; } catch (e) {}
          });
        } catch (e) {}
      }
      try {
        var _mm = window.matchMedia.bind(window);
        window.matchMedia = function (q) {
          var s = String(q).replace(/\s+/g, '');
          if (MOBILE) {
            // giữ nguyên câu trả lời gốc của thiết bị
          } else if (TOUCH) {
            // Laptop cảm ứng: con trỏ chính là chuột/trackpad (fine), có thêm cảm ứng (any-pointer: coarse)
            if (/^\(pointer:fine\)$/.test(s)) return _mm('all');
            if (/^\(pointer:(coarse|none)\)$/.test(s)) return _mm('not all');
            if (/^\(any-pointer:(fine|coarse)\)$/.test(s)) return _mm('all');
            if (/^\(any-pointer:none\)$/.test(s)) return _mm('not all');
            if (/^\((any-)?hover:hover\)$/.test(s)) return _mm('all');
            if (/^\((any-)?hover:none\)$/.test(s)) return _mm('not all');
          } else {
            if (/^\((any-)?(pointer:coarse|pointer:none|hover:none)\)$/.test(s)) return _mm('not all');
            if (/^\((any-)?(pointer:fine|hover:hover)\)$/.test(s)) return _mm('all');
          }
          // Giả làm web app đã "Thêm vào Màn hình chính" (chế độ standalone)
          if (/^\(display-mode:(standalone|fullscreen)\)$/.test(s)) return _mm('all');
          if (/^\(display-mode:browser\)$/.test(s)) return _mm('not all');
          return _mm(String(q));
        };
      } catch (e) {}
      try {
        Object.defineProperty(Navigator.prototype, 'standalone', { get: function () { return true; }, configurable: true });
      } catch (e) {}

      // Khung con (iframe) chỉ cần phần giả lập ở trên. Trình phát GFN chạy ở khung chính
      // (bằng chứng: yêu cầu khóa chuột đã bị hook khi script chỉ chạy ở khung chính).
      if (!isTop) return;

      // Click chuột tổng hợp dùng pointerId giả: setPointerCapture() của GFN sẽ NÉM LỖI và bỏ dở xử lý (game không nhận click).
      // Bọc lại để lỗi đó không làm hỏng sự kiện; chuột thật / cảm ứng thật không bị ảnh hưởng.
      try {
        ['setPointerCapture', 'releasePointerCapture'].forEach(function (n) {
          var orig = Element.prototype[n];
          if (!orig) return;
          Element.prototype[n] = function (id) { try { return orig.call(this, id); } catch (e) {} };
        });
        var origHas = Element.prototype.hasPointerCapture;
        if (origHas) Element.prototype.hasPointerCapture = function (id) { try { return origHas.call(this, id); } catch (e) { return false; } };
      } catch (e) {}

      // ===== 1b. Nhật ký chẩn đoán + chống treo khi bấm PLAY (fullscreen / popup) =====
      var HKLOG = [];
      function hklog(m) {
        try {
          var line = new Date().toISOString().slice(11, 23) + ' ' + String(m).slice(0, 240);
          HKLOG.push(line); if (HKLOG.length > 120) HKLOG.shift();
          try { window.webkit.messageHandlers.hkLog.postMessage(line); } catch (e2) {}
        } catch (e) {}
      }
      window.__hkLogDump = function () { return HKLOG.join('\n'); };

      // Sổ đăng ký listener chuột / con trỏ / chạm: cho biết GFN lắng nghe sự kiện nào, trên phần tử nào
      var LST = {};
      try {
        var _ael = EventTarget.prototype.addEventListener;
        var WATCH = /^(mouse(down|up|move)|pointer(down|up|move|lockchange|lockerror)|click|auxclick|wheel|contextmenu|touch(start|end))$/;
        EventTarget.prototype.addEventListener = function (type, fn, opts) {
          try {
            if (WATCH.test(type)) {
              var tn = this === window ? 'window' : this === document ? 'document' : ((this.tagName || '?').toLowerCase());
              var cap = (opts === true) || !!(opts && opts.capture);
              var k = type + ' @' + tn + (cap ? ' (capture)' : '');
              LST[k] = (LST[k] || 0) + 1;
            }
          } catch (e) {}
          return _ael.apply(this, arguments);
        };
      } catch (e) {}
      window.__hkListeners = function () { return Object.keys(LST).sort().map(function (k) { return k + ' x' + LST[k]; }).join('\n'); };
      try {
        window.addEventListener('error', function (e) { hklog('JS lỗi: ' + (e.message || '?') + ' @' + String(e.filename || '').split('/').pop() + ':' + e.lineno); });
        window.addEventListener('unhandledrejection', function (e) {
          var r = e.reason; hklog('Promise bị từ chối: ' + ((r && (r.message || r.name)) || r));
        });
        ['error', 'warn'].forEach(function (lv) {
          var o = console[lv];
          console[lv] = function () {
            try { hklog('console.' + lv + ': ' + Array.prototype.slice.call(arguments).map(function (a) { return (a && a.message) || String(a); }).join(' ')); } catch (e) {}
            return o.apply(console, arguments);
          };
        });
      } catch (e) {}

      // Theo dõi request tới NVIDIA (fetch + XHR): ghi lúc gửi, lúc xong (mã + thời gian), và liệt kê cái ĐANG KẸT. KHÔNG đổi dữ liệu.
      var PEND = {}, PEND_N = 0;
      var NV = /^(https?:)?\/\//i;      // MỌI host (quảng cáo / SDK bên thứ ba cũng có thể làm GFN đứng chờ)
      function short(u) { try { u = String(u).split('?')[0]; return u.replace(/^https?:\/\//, '').slice(0, 90); } catch (e) { return '?'; } }
      function trackStart(kind, m, url) {
        if (!NV.test(url)) return 0;
        var id = ++PEND_N; PEND[id] = { k: kind, m: m, u: short(url), t: Date.now() };
        hklog(kind + ' ' + m + ' ' + short(url));
        return id;
      }
      function trackEnd(id, status) {
        var r = PEND[id]; if (!r) return; delete PEND[id];
        var ms = Date.now() - r.t;
        if (status >= 400 || status === 0 || ms > 2500 || /session|queue|launch/i.test(r.u)) hklog('  <- ' + r.k + ' ' + r.m + ' ' + r.u + ' ' + (status || 'LỖI') + ' ' + ms + 'ms');
      }
      window.__hkPending = function () {
        var now = Date.now(), out = [];
        Object.keys(PEND).forEach(function (k) { var r = PEND[k]; out.push('ĐANG CHỜ ' + Math.round((now - r.t) / 1000) + 's: ' + r.k + ' ' + r.m + ' ' + r.u); });
        return out.join('\n');
      };
      try {
        var _f = window.fetch;
        if (_f) {
          window.fetch = function (input, init) {
            var url = '';
            try { url = (typeof input === 'string') ? input : ((input && input.url) || ''); } catch (e) {}
            var m = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();
            var id = trackStart('fetch', m, url);
            var p = _f.apply(this, arguments);
            if (id) p.then(function (r) { trackEnd(id, r.status); }, function (e) { trackEnd(id, 0); hklog('  mạng lỗi: ' + (e && e.message)); });
            return p;
          };
        }
        var _xo = XMLHttpRequest.prototype.open, _xs = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          try { this.__hkM = String(method).toUpperCase(); this.__hkU = String(url); } catch (e) {}
          return _xo.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function () {
          try {
            var self = this, id = trackStart('xhr', self.__hkM, self.__hkU);
            if (id) self.addEventListener('loadend', function () { trackEnd(id, self.status); });
          } catch (e) {}
          return _xs.apply(this, arguments);
        };
      } catch (e) {}


      // Video / quảng cáo / WebSocket / beacon: GFN gói Free có thể chiếu quảng cáo trước hàng chờ — nếu video không phát được thì GFN đứng chờ
      try {
        var _play = HTMLMediaElement.prototype.play;
        HTMLMediaElement.prototype.play = function () {
          var el = this, src = short(el.currentSrc || el.src || '(không src)');
          hklog('media.play() ' + el.tagName.toLowerCase() + ' ' + src + ' muted=' + el.muted);
          var p = _play.apply(this, arguments);
          if (p && p.then) {
            var t0 = Date.now(), tm = setTimeout(function () { hklog('  media.play() CHƯA XONG sau 4s: ' + src + ' readyState=' + el.readyState + ' paused=' + el.paused); }, 4000);
            p.then(function () { clearTimeout(tm); hklog('  media.play() ok ' + (Date.now() - t0) + 'ms'); },
                   function (e) { clearTimeout(tm); hklog('  media.play() BỊ TỪ CHỐI: ' + (e && (e.name + ' ' + e.message))); });
          }
          return p;
        };
        ['error', 'stalled', 'abort', 'emptied'].forEach(function (ev) {
          document.addEventListener(ev, function (e) {
            var t = e.target;
            if (t && t.tagName && /VIDEO|AUDIO/.test(t.tagName)) hklog('media ' + ev + ' ' + short(t.currentSrc || t.src || '') + (t.error ? ' code=' + t.error.code : ''));
          }, true);
        });
        var _WS = window.WebSocket;
        if (_WS) {
          window.WebSocket = function (u, p) {
            hklog('WebSocket ' + short(u));
            var w = p === undefined ? new _WS(u) : new _WS(u, p);
            w.addEventListener('error', function () { hklog('  WebSocket LỖI ' + short(u)); });
            w.addEventListener('close', function (e) { hklog('  WebSocket đóng ' + short(u) + ' code=' + e.code); });
            return w;
          };
          window.WebSocket.prototype = _WS.prototype;
          ['CONNECTING', 'OPEN', 'CLOSING', 'CLOSED'].forEach(function (k) { window.WebSocket[k] = _WS[k]; });
        }
        var _sb = navigator.sendBeacon;
        if (_sb) navigator.sendBeacon = function (u) { hklog('beacon ' + short(u)); return _sb.apply(navigator, arguments); };
      } catch (e) {}

      // Fullscreen: chạm thật vào PLAY làm GFN gọi requestFullscreen(); trên iPadOS lời hứa này có thể KHÔNG BAO GIỜ
      // trả về => GFN đứng chờ mãi, không hiện màn hình hàng chờ. App đã toàn màn hình sẵn nên chờ tối đa 1,2 giây
      // rồi coi như xong (vẫn giữ nguyên fullscreen thật nếu nó chạy được).
      try {
        ['requestFullscreen', 'webkitRequestFullscreen'].forEach(function (n) {
          var orig = Element.prototype[n];
          if (!orig) return;
          Element.prototype[n] = function () {
            var self = this, args = arguments, t0 = Date.now();
            hklog(n + '() trên <' + (self.tagName || '?').toLowerCase() + '>');
            return new Promise(function (resolve) {
              var done = false;
              function ok() { if (!done) { done = true; resolve(); } }
              var timer = setTimeout(function () {
                if (done) return;
                hklog(n + ' treo >1,2s -> bỏ qua chờ');
                ok();
                try { document.dispatchEvent(new Event('fullscreenchange')); } catch (e) {}
              }, 1200);
              try {
                var r = orig.apply(self, args);
                if (r && r.then) {
                  r.then(function () { clearTimeout(timer); hklog(n + ' xong ' + (Date.now() - t0) + 'ms'); ok(); },
                         function (e) { clearTimeout(timer); hklog(n + ' bị từ chối: ' + (e && e.message)); ok(); });
                } else { clearTimeout(timer); ok(); }
              } catch (e) { clearTimeout(timer); hklog(n + ' lỗi: ' + (e && e.message)); ok(); }
            });
          };
        });
      } catch (e) {}

      // Các API "cần cử chỉ người dùng" mà trang có thể gọi ngay khi bấm PLAY: ghi lại và không để lời hứa treo vô hạn
      try {
        function guardP(obj, name, ms, label) {
          var o = obj && obj[name];
          if (typeof o !== 'function') return;
          obj[name] = function () {
            hklog(label + '()');
            var p;
            try { p = o.apply(this, arguments); } catch (e) { hklog(label + ' lỗi: ' + (e && e.message)); return Promise.resolve(); }
            if (!p || !p.then) return p;
            return new Promise(function (res, rej) {
              var d = false;
              var t = setTimeout(function () { if (!d) { d = true; hklog(label + ' treo >' + ms + 'ms -> bỏ qua chờ'); res(); } }, ms);
              p.then(function (v) { if (!d) { d = true; clearTimeout(t); res(v); } },
                     function (e) { if (!d) { d = true; clearTimeout(t); hklog(label + ' bị từ chối: ' + (e && e.message)); rej(e); } });
            });
          };
        }
        if (screen.orientation) guardP(screen.orientation, 'lock', 1500, 'screen.orientation.lock');
        if (navigator.keyboard) guardP(navigator.keyboard, 'lock', 1500, 'keyboard.lock');
        if (navigator.wakeLock) guardP(navigator.wakeLock, 'request', 1500, 'wakeLock.request');
        if (navigator.mediaDevices) {
          var _gum = navigator.mediaDevices.getUserMedia;
          if (_gum) navigator.mediaDevices.getUserMedia = function () { hklog('getUserMedia()'); return _gum.apply(this, arguments); };
        }
        // Ghi lại cú chạm / click thật vào nút (để biết trang có nhận PLAY không)
        document.addEventListener('click', function (e) {
          var t = e.target; var txt = ((t && (t.innerText || t.getAttribute && t.getAttribute('aria-label'))) || '').trim().slice(0, 30);
          hklog('click ' + (e.isTrusted ? 'thật' : 'giả') + ' <' + ((t && t.tagName) || '?').toLowerCase() + '> "' + txt + '"');
        }, true);
        // Mọi request POST/PUT tới NVIDIA qua XHR cũng được ghi (phiên GFN có thể đi bằng XHR)
        var _xo = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function (m, u) {
          try { if (/^(POST|PUT|DELETE)$/i.test(m) && /nvidia|geforcenow/i.test(String(u)) && !/telemetry|feedback/i.test(String(u))) hklog('xhr ' + m + ' ' + String(u).split('?')[0].slice(-90)); } catch (e) {}
          return _xo.apply(this, arguments);
        };
      } catch (e) {}

      // Popup: ghi lại; phần mở cửa sổ thật do app (Swift) xử lý
      try {
        var _wo = window.open;
        window.open = function (u) {
          hklog('window.open(' + String(u || '').slice(0, 120) + ')');
          var w = _wo.apply(window, arguments);
          if (!w) hklog('  -> window.open trả về null (popup bị chặn)');
          return w;
        };
      } catch (e) {}

      // ===== 2. Pointer Lock giả + chuột/phím tổng hợp do app gửi vào =====

      // Nơi nhận sự kiện chuột/phím tổng hợp: 'element' (phần tử đang khóa, sự kiện nổi bọt lên
      // document và window), 'document' hoặc 'window'. Thử đổi nếu cần.
      var KBM_TARGET = 'element';

      var lockEl = null;
      var buttonsMask = 0;
      var pressedButtons = {};
      var downKeys = {};
      var mods = { shift: false, ctrl: false, alt: false };

      // Cấu hình do Swift đẩy vào qua config(): dùng tay cầm ảo và/hoặc chuột-phím tổng hợp
      var mode = { pad: true, kbm: false, launcher: false, trigOnly: false, clicks: true, keyAlias: true };   // mặc định dùng tay cầm; Swift sẽ gửi lại qua config()

      function post(v) {
        try { window.webkit.messageHandlers.gfnLock.postMessage(!!v); } catch (e) {}
      }
      function fireLockChange() {
        setTimeout(function () { document.dispatchEvent(new Event('pointerlockchange')); }, 0);
      }
      function ensureFocus() {
        try { window.focus(); } catch (e) {}
      }

      try {
        Object.defineProperty(Document.prototype, 'pointerLockElement', {
          get: function () { return lockEl; }, configurable: true
        });
        Element.prototype.requestPointerLock = function () {
          if (mode.launcher) {       // chế độ Launcher: từ chối khóa chuột => GFN dùng toạ độ tuyệt đối, chạm đâu bấm đó
            setTimeout(function () { document.dispatchEvent(new Event('pointerlockerror')); }, 0);
            var err = window.DOMException ? new DOMException('Pointer lock is disabled in launcher mode', 'NotAllowedError')
                                        : new Error('Pointer lock is disabled in launcher mode');
            return Promise.reject(err);
          }
          lockEl = this; buttonsMask = 0;
          pressedButtons = {};
          ensureFocus();
          syncPad();                 // (tay cầm đã cắm từ lúc tải trang; gọi lại cho chắc)
          post(true); fireLockChange();
          return Promise.resolve();
        };
        Document.prototype.exitPointerLock = function () {
          if (!lockEl) return;
          releaseAll();
          lockEl = null; buttonsMask = 0;
          syncPad();                 // tay cầm vẫn cắm; chỉ rút khi đổi sang chế độ Chuột + Phím
          post(false); fireLockChange();
        };
      } catch (e) {}

      // Khi đang khóa: chặn sự kiện chuột "thật" để khỏi bị nhân đôi với sự kiện native
      ['mousemove', 'mousedown', 'mouseup', 'click', 'dblclick', 'auxclick', 'contextmenu',
       'pointermove', 'pointerdown', 'pointerup'].forEach(function (t) {
        window.addEventListener(t, function (e) {
          // Chế độ Launcher: KHÔNG chặn, để cú chạm thật (isTrusted) tới tay GFN
          if (lockEl && !mode.launcher && e.isTrusted) {
            // Khoá con trỏ bị kẹt (video đã mất / hết stream) sẽ nuốt mọi chạm thật -> tự thả thay vì mất cảm ứng
            if (!lockEl.isConnected || (!window.__gfnStreamActive && !document.querySelector('video'))) {
              try { document.exitPointerLock(); } catch (x) { lockEl = null; }
              return;
            }
            e.stopImmediatePropagation(); e.preventDefault();
          }
        }, true);
      });

      // Nhấn Esc (bàn phím thật) để thả chuột, giống trình duyệt thật
      window.addEventListener('keydown', function (e) {
        if (lockEl && e.key === 'Escape' && e.isTrusted) document.exitPointerLock();
      }, true);

      function kbmTarget() {
        if (KBM_TARGET === 'window') return window;
        if (KBM_TARGET === 'document') return document;
        return lockEl || document.activeElement || document.body;
      }

      function fire(type, init) {
        var t = kbmTarget();
        if (!t) return;
        var r = (lockEl || document.documentElement).getBoundingClientRect();
        var cx = r.left + r.width / 2, cy = r.top + r.height / 2;
        var base = {
          bubbles: true, cancelable: true, composed: true, view: window,
          clientX: cx, clientY: cy, screenX: cx, screenY: cy,
          buttons: buttonsMask
        };
        for (var k in init) base[k] = init[k];
        if (type.indexOf('pointer') === 0) base.pressure = buttonsMask ? 0.5 : 0;
        else if (type === 'mousedown' || type === 'mouseup') base.detail = 1;
        var ev;
        if (type.indexOf('pointer') === 0 && window.PointerEvent) {
          base.pointerType = 'mouse'; base.pointerId = 1; base.isPrimary = true;
          ev = new PointerEvent(type, base);
        } else if (type === 'wheel' && window.WheelEvent) {
          ev = new WheelEvent('wheel', base);
        } else {
          ev = new MouseEvent(type, base);
        }
        if (init.movementX !== undefined) {
          try {
            Object.defineProperty(ev, 'movementX', { value: init.movementX });
            Object.defineProperty(ev, 'movementY', { value: init.movementY });
          } catch (e) {}
        }
        t.dispatchEvent(ev);
        if ((type === 'mousedown' || type === 'pointerdown' || type === 'mouseup' || type === 'pointerup') && ++CLICKLOG <= 60) {
          hklog('chuột ' + type + ' nút=' + (init.button) + ' -> <' + ((t.tagName || '?').toLowerCase()) + '> defaultPrevented=' + ev.defaultPrevented + ' pointerLock=' + (document.pointerLockElement ? (document.pointerLockElement.tagName || '?').toLowerCase() : 'không'));
        }
      }
      var CLICKLOG = 0;

      // Tính lại phím bổ trợ từ các phím đang giữ (hỗ trợ cả trái và phải)
      function setMod() {
        mods.shift = !!(downKeys.ShiftLeft || downKeys.ShiftRight);
        mods.ctrl = !!(downKeys.ControlLeft || downKeys.ControlRight);
        mods.alt = !!(downKeys.AltLeft || downKeys.AltRight);
      }

      function fireKey(type, key, code, keyCode) {
        var t = kbmTarget();
        if (!t) return;
        var ev = new KeyboardEvent(type, {
          key: key, code: code, bubbles: true, cancelable: true, composed: true, view: window,
          shiftKey: mods.shift, ctrlKey: mods.ctrl, altKey: mods.alt, repeat: false
        });
        try {
          Object.defineProperty(ev, 'keyCode', { value: keyCode });
          Object.defineProperty(ev, 'which', { value: keyCode });
        } catch (e) {}
        t.dispatchEvent(ev);
      }

      // Nhả các phím/nút chuột đang giữ trên kênh tổng hợp (không xóa trạng thái)
      function releaseKbmHeld() {
        if (!lockEl) return;
        Object.keys(downKeys).forEach(function (code) {
          var d = downKeys[code];
          fireKey('keyup', d[0], code, d[1]);
        });
        Object.keys(pressedButtons).forEach(function (b) {
          buttonsMask = 0;
          fire('pointerup', { button: Number(b) });
          fire('mouseup', { button: Number(b) });
        });
        buttonsMask = 0;
      }

      function releaseAll() {
        if (mode.kbm) releaseKbmHeld();
        Object.keys(downKeys).forEach(function (code) {
          delete downKeys[code];
        });
        setMod();
        padHeld = {};
        pressedButtons = {};
        buttonsMask = 0;
        leftAnalog.x = 0; leftAnalog.y = 0;
        rightStick.x = 0; rightStick.y = 0;
        recomputePad();
      }

      // ===== 3. Tay cầm Xbox ảo (Gamepad API): GFN đọc polling navigator.getGamepads() =====

      var PAD_ID = 'Xbox 360 Controller (STANDARD GAMEPAD Vendor: 045e Product: 028e)';
      var BTN_COUNT = 17;

      // Phím -> nút tay cầm (chỉ số theo mapping "standard"):
      // 0 A, 1 B, 2 X, 3 Y, 4 LB, 5 RB, 6 LT, 7 RT, 8 Back, 9 Start, 10 L3, 11 R3, 12-15 D-pad, 16 Guide
      // W/A/S/D không nằm ở đây: chúng điều khiển cần gạt trái (axes[0], axes[1]).
      var KEY_BTN = {
        Space: 0,
        ControlLeft: 1, ControlRight: 1, KeyC: 1,
        KeyR: 2, KeyE: 2, KeyF: 2,
        KeyQ: 3, KeyX: 3, Digit1: 3, Digit2: 3, Digit3: 3, Digit4: 3, Digit5: 3,
        AltLeft: 4, AltRight: 4, KeyZ: 4,
        KeyG: 5,
        Tab: 8,
        Escape: 9, Enter: 9,
        ShiftLeft: 10, ShiftRight: 10,
        KeyV: 11,
        ArrowUp: 12, ArrowDown: 13, ArrowLeft: 14, ArrowRight: 15
      };
      // Nút chuột (0 trái, 1 giữa, 2 phải, 3..) -> nút tay cầm
      var MOUSE_BTN = { 0: 7, 2: 6, 1: 11, 3: 4, 4: 5 };   // trái = RT (bắn), phải = LT (ngắm)

      var padOn = false;          // tay cầm ảo đang "cắm"
      var padHeld = {};           // nút tay cầm gán trực tiếp từ HUD (LB, RB, A, B, D-Pad...)
      var padIndex = 0;
      var padTs = 0;
      var padBtn = [];
      var padAx = [0, 0, 0, 0];
      var padSnap = null;
      var leftAnalog = { x: 0, y: 0 };            // joystick đi (analog)
      var rightStick = { x: 0, y: 0, t: 0 };      // vuốt / gyro / chuột
      var polls = 0;
      for (var bi = 0; bi < BTN_COUNT; bi++) padBtn.push(0);

      var rumble = {
        type: 'dual-rumble',
        playEffect: function () { return Promise.resolve('complete'); },
        reset: function () { return Promise.resolve('complete'); }
      };

      function now() { return (window.performance && performance.now) ? performance.now() : Date.now(); }
      function clamp1(v) { v = +v || 0; return v > 1 ? 1 : (v < -1 ? -1 : v); }

      // Tính lại toàn bộ nút + cần gạt từ trạng thái phím/chuột/joystick
      function recomputePad() {
        var b = [], i, k, code;
        for (i = 0; i < BTN_COUNT; i++) b.push(0);
        var dx = 0, dy = 0, keys = Object.keys(downKeys);
        for (k = 0; k < keys.length; k++) {
          code = keys[k];
          i = KEY_BTN[code];
          if (i !== undefined) b[i] = 1;
          if (code === 'KeyW') dy -= 1;
          else if (code === 'KeyS') dy += 1;
          else if (code === 'KeyA') dx -= 1;
          else if (code === 'KeyD') dx += 1;
        }
        var mb = Object.keys(pressedButtons);
        for (k = 0; k < mb.length; k++) {
          i = MOUSE_BTN[mb[k]];
          if (i !== undefined) b[i] = 1;
        }
        var ph = Object.keys(padHeld);
        for (k = 0; k < ph.length; k++) b[ph[k]] = 1;
        var lx, ly;
        if (leftAnalog.x !== 0 || leftAnalog.y !== 0) {      // analog thắng phím số
          lx = leftAnalog.x; ly = leftAnalog.y;
        } else {
          lx = dx; ly = dy;
          if (dx !== 0 && dy !== 0) { lx *= 0.7071; ly *= 0.7071; }
        }
        // Chuột + Phím: tay cầm ảo chỉ mang RT / LT (từ chuột trái / phải), mọi thứ khác để phím chuột lo
        if (mode.trigOnly) {
          for (i = 0; i < BTN_COUNT; i++) { if (i !== 6 && i !== 7) b[i] = 0; }
          lx = 0; ly = 0;
        }
        var a = [lx, ly, mode.trigOnly ? 0 : rightStick.x, mode.trigOnly ? 0 : rightStick.y];
        var changed = false;
        for (i = 0; i < BTN_COUNT; i++) { if (b[i] !== padBtn[i]) { changed = true; break; } }
        if (!changed) { for (i = 0; i < 4; i++) { if (a[i] !== padAx[i]) { changed = true; break; } } }
        if (changed) { padBtn = b; padAx = a; padTs = now(); padSnap = null; }
      }

      function buildSnap() {
        var buttons = [];
        for (var i = 0; i < BTN_COUNT; i++) {
          buttons.push({ pressed: padBtn[i] > 0.5, touched: padBtn[i] > 0, value: padBtn[i] });
        }
        return {
          id: PAD_ID, index: padIndex, connected: padOn, mapping: 'standard',
          timestamp: padTs, axes: padAx.slice(), buttons: buttons,
          vibrationActuator: rumble, hapticActuators: []
        };
      }

      // Danh sách 4 ô tay cầm: tay cầm thật (nếu có) + tay cầm ảo ở ô trống đầu tiên
      var realGetGamepads = Navigator.prototype.getGamepads;
      function buildList() {
        var list = [];
        try {
          var real = realGetGamepads ? realGetGamepads.call(navigator) : null;
          if (real) { for (var i = 0; i < real.length; i++) list.push(real[i] || null); }
        } catch (e) {}
        while (list.length < 4) list.push(null);
        if (padOn) {
          var slot = list.indexOf(null);
          if (slot >= 0) {
            if (slot !== padIndex) { padIndex = slot; padSnap = null; }
            if (!padSnap) padSnap = buildSnap();
            list[slot] = padSnap;
          }
        }
        return list;
      }
      function hookedGetGamepads() {
        polls++;
        // Chống kẹt cần: nếu app ngừng gửi cần phải quá 160ms thì tự về 0
        if (padOn && (rightStick.x !== 0 || rightStick.y !== 0) && now() - rightStick.t > 160) {
          rightStick.x = 0; rightStick.y = 0;
          recomputePad();
        }
        return buildList();
      }
      try {
        Object.defineProperty(Navigator.prototype, 'getGamepads', {
          value: hookedGetGamepads, writable: true, configurable: true, enumerable: true
        });
      } catch (e) {
        try { Navigator.prototype.getGamepads = hookedGetGamepads; } catch (e2) {}
      }

      function makeGamepadEvent(type, snap) {
        var ev = null;
        try {
          ev = new GamepadEvent(type, { gamepad: snap });
          if (ev.gamepad !== snap) ev = null;
        } catch (e) { ev = null; }
        if (!ev) {
          ev = new Event(type);
          try { Object.defineProperty(ev, 'gamepad', { value: snap }); } catch (e) {}
        }
        return ev;
      }
      var padAnnounced = false;      // đã phát gamepadconnected thật cho trang (để không phát bù trùng)
      function emitPadEvent(type, snap) {
        if (type === 'gamepaddisconnected') padAnnounced = false;
        setTimeout(function () {
          if (type === 'gamepadconnected') {
            if (!padOn) return;                       // đã rút trước khi kịp phát
            padAnnounced = true;
          }
          window.dispatchEvent(makeGamepadEvent(type, snap));
        }, 0);
      }

      // Nếu GFN đăng ký lắng nghe 'gamepadconnected' SAU khi tay cầm ảo đã cắm thì gọi bù một lần
      try {
        var addL = EventTarget.prototype.addEventListener;
        EventTarget.prototype.addEventListener = function (type, fn) {
          var r = addL.apply(this, arguments);
          if (type === 'gamepadconnected' && fn && padOn && padAnnounced && padSnap &&
              (this === window || this === undefined || this === null)) {
            setTimeout(function () {
              if (!padOn || !padSnap) return;
              var ev = makeGamepadEvent('gamepadconnected', padSnap);
              try {
                if (typeof fn === 'function') fn.call(window, ev);
                else if (fn.handleEvent) fn.handleEvent(ev);
              } catch (e) {}
            }, 0);
          }
          return r;
        };
      } catch (e) {}

      // Cắm / rút tay cầm ảo: cắm khi (dùng chế độ tay cầm) VÀ (đang khóa chuột)
      // Tay cầm ảo được cắm ngay khi trang tải xong (nếu chế độ có dùng tay cầm), không cần Pointer Lock
      var pageReady = (document.readyState !== 'loading');
      if (!pageReady) {
        document.addEventListener('DOMContentLoaded', function () { pageReady = true; syncPad(); }, { once: true });
        window.addEventListener('load', function () { pageReady = true; syncPad(); }, { once: true });
      }

      function syncPad() {
        var want = !!(mode.pad && pageReady);
        if (want === padOn) return;
        if (want) {
          padOn = true; padSnap = null; padTs = now();
          recomputePad();
          buildList();                                   // chọn ô + tạo snapshot
          if (padSnap) emitPadEvent('gamepadconnected', padSnap);
        } else {
          padOn = false;
          for (var i = 0; i < BTN_COUNT; i++) padBtn[i] = 0;
          padAx = [0, 0, 0, 0];
          leftAnalog.x = 0; leftAnalog.y = 0;
          rightStick.x = 0; rightStick.y = 0;
          padTs = now();
          padSnap = null;
          emitPadEvent('gamepaddisconnected', buildSnap());
        }
      }

      // ===== Gõ chữ từ bàn phím ảo iOS =====
      function isEditable(el) {
        return !!el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.isContentEditable);
      }

      // Trả về true nếu trang đã chặn mặc định (preventDefault) ở keydown
      function typeKey(key, code, keyCode, withPress, shift) {
        var t = document.activeElement || document.body;
        var res = false;
        function mk(type, k, c, kc, sh) {
          var ev = new KeyboardEvent(type, {
            key: k, code: c, shiftKey: !!sh, bubbles: true, cancelable: true, composed: true, view: window
          });
          try {
            Object.defineProperty(ev, 'keyCode', { value: kc });
            Object.defineProperty(ev, 'which', { value: kc });
          } catch (e) {}
          t.dispatchEvent(ev);
          return ev;
        }
        if (shift) mk('keydown', 'Shift', 'ShiftLeft', 16, true);
        ['keydown'].concat(withPress ? ['keypress'] : []).concat(['keyup']).forEach(function (type) {
          var ev = mk(type, key, code, keyCode, shift);
          if (type === 'keydown' && ev.defaultPrevented) res = true;
        });
        if (shift) mk('keyup', 'Shift', 'ShiftLeft', 16, false);
        return res;
      }

      // Bàn phím Mỹ: ký tự -> [code, keyCode, cần Shift]. Cần cho "@", ".", "_", "-", ... trong mail / mật khẩu
      var SYM = {
        '-': ['Minus', 189, 0], '=': ['Equal', 187, 0], '[': ['BracketLeft', 219, 0], ']': ['BracketRight', 221, 0],
        '\\': ['Backslash', 220, 0], ';': ['Semicolon', 186, 0], "'": ['Quote', 222, 0], ',': ['Comma', 188, 0],
        '.': ['Period', 190, 0], '/': ['Slash', 191, 0], '`': ['Backquote', 192, 0],
        '_': ['Minus', 189, 1], '+': ['Equal', 187, 1], '{': ['BracketLeft', 219, 1], '}': ['BracketRight', 221, 1],
        '|': ['Backslash', 220, 1], ':': ['Semicolon', 186, 1], '"': ['Quote', 222, 1], '<': ['Comma', 188, 1],
        '>': ['Period', 190, 1], '?': ['Slash', 191, 1], '~': ['Backquote', 192, 1],
        '!': ['Digit1', 49, 1], '@': ['Digit2', 50, 1], '#': ['Digit3', 51, 1], '$': ['Digit4', 52, 1],
        '%': ['Digit5', 53, 1], '^': ['Digit6', 54, 1], '&': ['Digit7', 55, 1], '*': ['Digit8', 56, 1],
        '(': ['Digit9', 57, 1], ')': ['Digit0', 48, 1]
      };

      function typeChar(ch) {
        var el = document.activeElement;
        if (isEditable(el)) {
          var ok = false;
          try { ok = document.execCommand('insertText', false, ch); } catch (e) {}
          if (ok) return;
        }
        var up = ch.toUpperCase();
        if (/[a-z]/i.test(ch)) { typeKey(ch, 'Key' + up, up.charCodeAt(0), true, ch !== ch.toLowerCase()); return; }
        if (/[0-9]/.test(ch)) { typeKey(ch, 'Digit' + ch, ch.charCodeAt(0), true, false); return; }
        if (ch === ' ') { typeKey(' ', 'Space', 32, true, false); return; }
        var sy = SYM[ch];
        if (sy) { typeKey(ch, sy[0], sy[1], true, !!sy[2]); return; }
        typeKey(ch, '', up.charCodeAt(0), true, false);
      }

      // Đếm số gói gửi qua RTCDataChannel (chỉ đếm để chẩn đoán, không đổi dữ liệu)
      var dcCount = {};
      try {
        var dcSend = RTCDataChannel.prototype.send;
        RTCDataChannel.prototype.send = function () {
          try { var l = this.label || '?'; dcCount[l] = (dcCount[l] || 0) + 1; } catch (e) {}
          return dcSend.apply(this, arguments);
        };
      } catch (e) {}

      // ===== Con trỏ ảo / Trackpad (chế độ Chuột / Launcher): chạm màn hình -> sự kiện chuột tổng hợp =====
      // Swift gửi vị trí con trỏ chuẩn hóa 0...1 (theo WebView) và độ dời của con trỏ (cũng chuẩn hóa).
      //  - Trang CHƯA khóa chuột: sự kiện bắn tại đúng (clientX, clientY) lên phần tử nằm dưới con trỏ, như chuột thật.
      //  - Trang ĐANG khóa chuột (GFN dùng chế độ tương đối): sự kiện bắn lên phần tử đang khóa, mang movementX / movementY.
      //    Lúc này vị trí con trỏ trên máy chủ không đọc được từ toạ độ, nên chỉ có độ dời mới có nghĩa.
      // Bấm chuột luôn có nhịp: rê tới -> (30ms) nhấn -> (70ms) nhả -> click, để máy chủ GFN kịp nhận từng bước
      // (nhấn và nhả trong cùng một khung hình thường bị bỏ qua).
      var ptr = { x: 0, y: 0, buttons: 0, over: null, sent: 0, last: '' };

      // Khung nhìn của trang: dùng visualViewport (tính cả zoom / cuộn) nếu có, không thì innerWidth / innerHeight
      function ptrView() {
        var v = window.visualViewport;
        if (v && v.width > 0 && v.height > 0) {
          return { x0: v.offsetLeft || 0, y0: v.offsetTop || 0, w: v.width, h: v.height };
        }
        return { x0: 0, y0: 0, w: window.innerWidth || 1, h: window.innerHeight || 1 };
      }

      function ptrSet(nx, ny) {
        var v = ptrView();
        ptr.x = v.x0 + (+nx || 0) * v.w;
        ptr.y = v.y0 + (+ny || 0) * v.h;
      }

      // Phần tử nhận sự kiện: đang khóa chuột -> phần tử khóa; không thì phần tử dưới con trỏ (giống chuột thật)
      function ptrTarget() {
        if (lockEl && lockEl.isConnected !== false) return lockEl;
        var el = null;
        try { el = document.elementFromPoint(ptr.x, ptr.y); } catch (e) {}
        return el || document.body || document.documentElement;
      }

      function ptrEv(type, el, init) {
        if (!el) return;
        var base = {
          bubbles: true, cancelable: true, composed: true, view: window,
          clientX: ptr.x, clientY: ptr.y, screenX: ptr.x, screenY: ptr.y,
          buttons: ptr.buttons, button: 0
        };
        for (var k in init) base[k] = init[k];
        var ev;
        try {
          if (type.indexOf('pointer') === 0 && window.PointerEvent) {
            base.pointerType = 'mouse'; base.pointerId = 1; base.isPrimary = true;
            base.width = 1; base.height = 1;
            base.pressure = ptr.buttons ? 0.5 : 0;
            ev = new PointerEvent(type, base);
          } else if (type === 'wheel' && window.WheelEvent) {
            ev = new WheelEvent('wheel', base);
          } else {
            ev = new MouseEvent(type, base);
          }
        } catch (e) { return; }
        if (init.movementX !== undefined) {
          try {
            Object.defineProperty(ev, 'movementX', { value: init.movementX });
            Object.defineProperty(ev, 'movementY', { value: init.movementY });
          } catch (e) {}
        }
        try { el.dispatchEvent(ev); ptr.sent++; ptr.last = type; } catch (e) {}
      }

      function ptrBit(b) { return b === 0 ? 1 : (b === 2 ? 2 : 4); }

      // Rê chuột: pointermove (button -1 theo chuẩn) + mousemove
      function ptrMoveEv(el, dx, dy) {
        ptrEv('pointermove', el, { button: -1, movementX: dx, movementY: dy });
        ptrEv('mousemove', el, { movementX: dx, movementY: dy });
      }

      // Con trỏ đi vào phần tử mới (chỉ khi chưa khóa chuột): out / over để hiệu ứng hover của trang chạy
      function ptrEnter(el) {
        if (ptr.over === el) return;
        var old = ptr.over;
        ptr.over = el;
        if (old) {
          ptrEv('pointerout', old, { relatedTarget: el, button: -1 });
          ptrEv('mouseout', old, { relatedTarget: el });
        }
        ptrEv('pointerover', el, { relatedTarget: old || null, button: -1 });
        ptrEv('mouseover', el, { relatedTarget: old || null });
      }

      function ptrFocus(el) {
        try { if (el && el.focus) el.focus({ preventScroll: true }); } catch (e) {}
      }

      // ===== 4. API cho app Swift gọi =====
      window.__gfnMouse = {
        // {pad: bool, kbm: bool}
        config: function (c) {
          var wasKbm = mode.kbm;
          mode.pad = !!(c && c.pad);
          mode.kbm = !!(c && c.kbm);
          var wasLauncher = mode.launcher;
          mode.launcher = !!(c && c.launcher);
          mode.trigOnly = !!(c && c.trigOnly);
          mode.clicks = !(c && c.clicks === false);
          mode.keyAlias = !(c && c.keyAlias === false);
          if (wasKbm && !mode.kbm) releaseKbmHeld();
          syncPad();                                   // tay cầm ảo vẫn cắm ở chế độ Launcher
          // Vào chế độ Launcher: thả khóa chuột đang giữ để GFN chuyển sang toạ độ tuyệt đối
          if (mode.launcher && !wasLauncher && lockEl) document.exitPointerLock();
        },
        // Độ dời thô (pixel) -> sự kiện chuột tổng hợp
        move: function (dx, dy) {
          if (!lockEl || !mode.kbm) return;
          fire('pointermove', { movementX: dx, movementY: dy });
          fire('mousemove', { movementX: dx, movementY: dy });
        },
        wheel: function (dy) {
          if (!lockEl || !mode.kbm) return;
          fire('wheel', { deltaX: 0, deltaY: +dy || 0, deltaMode: 0 });
        },
        button: function (b, down) {
          if (!lockEl && !padOn) return;
          var bit = b === 0 ? 1 : b === 2 ? 2 : b === 1 ? 4 : (8 << (b - 3));
          if (down) { buttonsMask |= bit; pressedButtons[b] = true; }
          else { buttonsMask &= ~bit; delete pressedButtons[b]; }
          if (mode.kbm && lockEl && mode.clicks) {
            ensureFocus();
            fire(down ? 'pointerdown' : 'pointerup', { button: b });
            fire(down ? 'mousedown' : 'mouseup', { button: b });
            if (!down) {      // nhả nút: gửi đủ chuỗi như chuột thật (click / menu chuột phải / auxclick)
              if (b === 0) fire('click', { button: 0, detail: 1 });
              else if (b === 2) fire('contextmenu', { button: 2 });
              else if (b === 1) fire('auxclick', { button: 1 });
            }
          }
          // Chuột + Phím: gửi KÈM phím tương ứng (LMB -> P, RMB -> 0, MMB -> I), giữ liên tục tới lúc nhả,
          // để gán phím phụ trong game (game không nhận click giả nhưng nhận phím). Vuốt ghìm tâm không làm nhả phím.
          if (mode.kbm && lockEl && mode.keyAlias) {
            var ka = b === 0 ? ['p', 'KeyP', 80] : (b === 2 ? ['0', 'Digit0', 48] : (b === 1 ? ['i', 'KeyI', 73] : null));
            if (ka) window.__gfnMouse.key(ka[0], ka[1], ka[2], down);
          }
          if (padOn) recomputePad();
        },
        key: function (key, code, keyCode, down) {
          if (!lockEl && !padOn) return;
          if (down) {
            if (downKeys[code]) return;
            downKeys[code] = [key, keyCode];
          } else {
            if (!downKeys[code]) return;
            delete downKeys[code];
          }
          setMod();
          if (mode.kbm && lockEl) {
            ensureFocus();
            fireKey(down ? 'keydown' : 'keyup', key, code, keyCode);
          }
          if (padOn) recomputePad();
        },
        // Chế độ Chuột + Phím chơi bằng cảm ứng: chưa ai bấm vào video nên game chưa xin khóa chuột.
        // Tự khóa vào khung video đang phát (khung hình lớn nhất) để chuột / phím tổng hợp có chỗ nhận.
        engage: function () {
          if (lockEl || !mode.kbm || mode.launcher) return false;
          var best = null, area = 0, vw = window.innerWidth * window.innerHeight;
          var vs = document.getElementsByTagName('video');
          for (var i = 0; i < vs.length; i++) {
            var v = vs[i], r = v.getBoundingClientRect(), a = r.width * r.height;
            if (v.videoWidth > 0 && !v.paused && a > area) { best = v; area = a; }
          }
          if (!best || area < vw * 0.4) return false;
          try { best.requestPointerLock(); } catch (e) { return false; }
          return true;
        },
        // Nút tay cầm ảo gán trực tiếp (chỉ số theo mapping standard)
        pad: function (i, down) {
          if (!padOn) { if (down) return; }
          if (down) padHeld[i] = true; else delete padHeld[i];
          if (padOn) recomputePad();
        },
        // Gõ chữ từ bàn phím ảo iOS: ưu tiên chèn thẳng vào ô nhập liệu đang focus
        type: function (text) {
          for (var i = 0; i < text.length; i++) typeChar(text.charAt(i));
        },
        backspace: function () {
          var el = document.activeElement;
          if (isEditable(el)) {
            var ok = false;
            try { ok = document.execCommand('delete'); } catch (e) {}
            if (ok) return;
          }
          typeKey('Backspace', 'Backspace', 8);
        },
        enter: function () {
          var el = document.activeElement;
          var prevented = typeKey('Enter', 'Enter', 13, true);
          if (prevented || !isEditable(el)) return;
          if (el.tagName === 'TEXTAREA' || el.isContentEditable) {
            try { document.execCommand('insertLineBreak'); } catch (e) {}
          } else if (el.form && el.form.requestSubmit) {
            try { el.form.requestSubmit(); } catch (e) {}
          }
        },
        // Cần gạt phải (vuốt / gyro / chuột): x, y trong [-1, 1], y dương = nhìn xuống
        stick: function (x, y) {
          if (!padOn) return;
          rightStick.x = clamp1(x); rightStick.y = clamp1(y);
          rightStick.t = now();
          recomputePad();
        },
        // Cần gạt trái (joystick đi analog)
        left: function (x, y) {
          if (!padOn) return;
          leftAnalog.x = clamp1(x); leftAnalog.y = clamp1(y);
          recomputePad();
        },
        // ----- Con trỏ ảo / Trackpad (chế độ Chuột / Launcher) -----
        // nx, ny: vị trí con trỏ (0...1); ndx, ndy: độ dời của con trỏ lần này (chuẩn hóa, 0 khi vừa chạm xuống)
        ptrMove: function (nx, ny, ndx, ndy) {
          ptrSet(nx, ny);
          var v = ptrView();
          var el = ptrTarget();
          if (!lockEl) ptrEnter(el);
          ptrMoveEv(el, (+ndx || 0) * v.w, (+ndy || 0) * v.h);
        },
        ptrDown: function (nx, ny, b) {
          ptrSet(nx, ny);
          var el = ptrTarget();
          if (!lockEl) ptrEnter(el);
          ptrFocus(el); ensureFocus();
          ptr.buttons |= ptrBit(b);
          ptrEv('pointerdown', el, { button: b, detail: 1 });
          ptrEv('mousedown', el, { button: b, detail: 1 });
        },
        ptrUp: function (nx, ny, b) {
          ptrSet(nx, ny);
          var el = ptrTarget();
          ptr.buttons &= ~ptrBit(b);
          ptrEv('pointerup', el, { button: b });
          ptrEv('mouseup', el, { button: b });
        },
        // Tap: rê tới -> nhấn -> giữ 70ms -> nhả -> click (n = 2: nhấp đúp)
        ptrClick: function (nx, ny, b, n) {
          ptrSet(nx, ny);
          var cx = ptr.x, cy = ptr.y, d = n || 1, bit = ptrBit(b);
          var el = ptrTarget();
          if (!lockEl) ptrEnter(el);
          ptrFocus(el); ensureFocus();
          ptrMoveEv(el, 0, 0);                         // chốt vị trí con trỏ trước khi bấm
          setTimeout(function () {
            ptr.x = cx; ptr.y = cy;
            ptr.buttons |= bit;
            ptrEv('pointerdown', el, { button: b, detail: d });
            ptrEv('mousedown', el, { button: b, detail: d });
            setTimeout(function () {
              ptr.x = cx; ptr.y = cy;
              ptr.buttons &= ~bit;
              ptrEv('pointerup', el, { button: b });
              ptrEv('mouseup', el, { button: b, detail: d });
              if (b === 0) {
                ptrEv('click', el, { button: 0, detail: d });
                if (d === 2) ptrEv('dblclick', el, { button: 0, detail: 2 });
              } else if (b === 2) {
                ptrEv('contextmenu', el, { button: 2 });
              }
            }, 70);
          }, 30);
        },
        ptrWheel: function (nx, ny, dy) {
          ptrSet(nx, ny);
          ptrEv('wheel', ptrTarget(), { deltaX: 0, deltaY: +dy || 0, deltaMode: 0 });
        },
        // Rời chế độ Chuột: nhả nút đang giữ, xóa trạng thái hover
        ptrReset: function () {
          var held = ptr.buttons;
          var el = ptr.over || document.body;
          if (held && el) {
            [0, 2, 1].forEach(function (b) {
              if (held & ptrBit(b)) {
                ptr.buttons &= ~ptrBit(b);
                ptrEv('pointerup', el, { button: b });
                ptrEv('mouseup', el, { button: b });
              }
            });
          }
          ptr.buttons = 0;
          if (ptr.over) {
            ptrEv('pointerout', ptr.over, { relatedTarget: null, button: -1 });
            ptrEv('mouseout', ptr.over, { relatedTarget: null });
          }
          ptr.over = null;
        },
        // Chẩn đoán: gọi từ Web Inspector -> __gfnMouse.stats()
        stats: function () {
          return {
            lock: !!lockEl, pad: mode.pad, kbm: mode.kbm, padOn: padOn, index: padIndex,
            polls: polls, axes: padAx.slice(), buttons: padBtn.join(''), dataChannelSends: dcCount,
            ptr: { x: ptr.x, y: ptr.y, buttons: ptr.buttons, sent: ptr.sent, last: ptr.last, relative: !!lockEl }
          };
        }
      };

      // Cắm tay cầm ảo ngay nếu trang đã sẵn sàng (nếu chưa: DOMContentLoaded / load / config() từ Swift sẽ cắm)
      syncPad();
    })();
    """#
}

// MARK: - Ẩn con trỏ tròn của iPadOS (app tự vẽ mũi tên Windows)

extension WebViewController: UIPointerInteractionDelegate {
    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        defaultRegion
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        // Ngoài game: con trỏ mặc định của iPad (chuột Bluetooth). Trong game: ẩn, game tự vẽ con trỏ của nó.
        isStreaming ? UIPointerStyle.hidden() : nil
    }
}


// MARK: - Nút Chuột trái / Chuột phải (chế độ Chuột)

extension WebViewController: UIGestureRecognizerDelegate {

    /// Chế độ Chuột KHÔNG có nút nổi nào (màn hình sạch như máy tính). Chuột trái / phải chỉ là nút trên HUD khi bật Tay cầm.
    /// Ở đây chỉ ghi nhớ điểm chạm gần nhất (kiểu "Chạm gốc": cú chạm đi thẳng vào trang, app không thấy toạ độ)
    /// để nút Chuột trái / phải của HUD biết click ở đâu.
    fileprivate func setupClickButtons() {
        guard !clickTapInstalled else { return }
        clickTapInstalled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(recordNativeTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        webView.addGestureRecognizer(tap)
    }

    @objc fileprivate func recordNativeTap(_ g: UITapGestureRecognizer) {
        lastNativeTap = g.location(in: view)
    }

    fileprivate func sendRealClick(_ button: Int) {
        let w = max(view.bounds.width, 1), h = max(view.bounds.height, 1)
        let p: CGPoint
        if touchCursorOn { p = touchCursorPos }
        else { p = lastNativeTap ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY) }
        let b = PadStore.shared.settings.swapMouse ? 2 - button : button
        let pos = String(format: "%.5f,%.5f", Double(p.x / w), Double(p.y / h))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        webView.evaluateJavaScript("window.__gfnMouse&&window.__gfnMouse.ptrClick(\(pos),\(b),1)")
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
