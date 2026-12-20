import UIKit
import WebKit
import GameController
import CoreMotion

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
        case .gamepad: return "Tay cầm ảo (khuyên dùng)"
        case .keyboardMouse: return "Chuột + Phím"
        case .both: return "Cả hai (song song)"
        }
    }
}

/// App chỉ gồm 1 WebView toàn màn hình mở trang GeForce NOW, kèm:
///  1. Giả lập Safari trên Mac (không cảm ứng) để GFN luôn hiện giao diện desktop.
///  2. Tay cầm Xbox ảo (Gamepad API) + chuột/phím tổng hợp -> điều khiển nhân vật trong game.
///  3. Chuột native (GCMouse) -> xoay camera 360° trong game FPS.
///  4. Bộ điều khiển ảo tùy chỉnh (joystick đi, vuốt để nhìn, nút bắn/ngắm/phím...) + gyro.
final class WebViewController: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {

    // MARK: - Cấu hình (có thể chỉnh)

    private let startURL = URL(string: "https://play.geforcenow.com")!

    /// GCMouse báo trục Y dương = LÊN, còn web thì dương = XUỐNG nên luôn phải đảo một lần.
    /// Độ nhạy chuột và "đảo hướng dọc" chỉnh trong menu (xem `mouseSettings`), không sửa ở đây.
    private let negateY = true

    /// Số pixel chuột tương ứng 1 radian xoay khi dùng gyro (ở độ nhạy 1.0)
    private let gyroPixelsPerRadian: Double = 700

    // --- Chỉ dùng cho chế độ tay cầm: đổi vuốt/gyro/chuột (pixel) thành cần gạt phải ---

    /// Tốc độ (pixel/giây) tương ứng gạt cần phải hết cỡ. GIẢM nếu camera quay chậm, TĂNG nếu quay quá nhanh.
    private let stickFullSpeed: Double = 2000

    /// Bù vùng chết của game: chuyển động rất nhỏ vẫn gạt cần ít nhất ngần này (0...0.3).
    private let stickDeadzoneBoost: Double = 0.10

    /// Hằng số làm mượt (giây). Nhỏ = nhạy/giật hơn, lớn = mượt nhưng trễ hơn.
    private let stickSmoothing: Double = 0.03

    // MARK: - Trạng thái

    var webView: WKWebView!
    /// Giữ riêng để gắn/gỡ script chèn vào trang khi đổi chế độ trình duyệt.
    private let userContent = WKUserContentController()
    let overlay = ControllerOverlayView()
    let gearButton = UIButton(type: .system)
    /// Vị trí nút tay cầm (kéo được như AssistiveTouch). Ràng buộc để dời nút khi kéo/xoay màn hình.
    var gearLeadingC: NSLayoutConstraint?
    var gearTopC: NSLayoutConstraint?
    /// Đang kéo nút (để không mở menu nhầm)
    var gearDragStart: CGPoint = .zero

    // Lớp giao diện native (SwiftUI) bọc ngoài, xem WebViewController+Shell.swift
    var shell: ShellModel?
    var shellHost: UIViewController?
    var loginDoneButton: UIView?

    /// true khi luồng game WebRTC (<video>) đang phát. Chỉ khi đó lớp điều khiển ảo/chuột giả lập mới hoạt động.
    /// Ngoài stream (sảnh, hồ sơ, cài đặt) cảm ứng đi thẳng vào WKWebView.
    var isStreaming = false {
        didSet {
            guard oldValue != isStreaming else { return }
            // Nếu trang xin khóa chuột trước khi ta kịp biết đang stream, áp dụng lại ở đây
            isMouseCaptured = jsLocked && isStreaming
            applyPadState()
            shell?.engineStreamingChanged(isStreaming)
            updateShellVisibility()
        }
    }
    /// Trang web (JS) đang giữ pointer lock (chưa chắc đã stream)
    private var jsLocked = false

    private var displayLink: CADisplayLink?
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

    /// Chế độ gửi input, lưu lại giữa các lần mở app. Mặc định: tay cầm ảo.
    var inputMode: InputMode = InputMode(
        rawValue: UserDefaults.standard.integer(forKey: "gfnweb.inputMode.v1")
    ) ?? .gamepad {
        didSet {
            guard oldValue != inputMode else { return }
            UserDefaults.standard.set(inputMode.rawValue, forKey: "gfnweb.inputMode.v1")
            resetStick()
            applyPadState()
        }
    }

    /// Chế độ trình duyệt, lưu lại giữa các lần mở app. Mặc định: Game (hành vi gốc của app).
    /// Đổi chế độ sẽ tải lại trang (xem `applyBrowseMode`).
    var browseMode: BrowseMode = BrowseMode(
        rawValue: UserDefaults.standard.integer(forKey: "gfnweb.browseMode.v1")
    ) ?? .game {
        didSet {
            guard oldValue != browseMode else { return }
            UserDefaults.standard.set(browseMode.rawValue, forKey: "gfnweb.browseMode.v1")
            applyBrowseMode()
        }
    }

    /// Cài đặt chuột thật (độ nhạy, đảo hướng dọc), lưu lại giữa các lần mở app.
    var mouseSettings = MouseSettings.load() {
        didSet { mouseSettings.save() }
    }

    /// true khi trang web (game) đang xin khóa chuột
    private var isMouseCaptured = false {
        didSet {
            guard oldValue != isMouseCaptured else { return }
            pendingDX = 0; pendingDY = 0
            resetStick()
            setNeedsUpdateOfPrefersPointerLocked()
            applyPadState()
        }
    }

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
    override var prefersPointerLocked: Bool { isMouseCaptured }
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
        userContent.add(self, name: "hkOpenServerPicker")
        userContent.add(self, name: "hkServerList")
        userContent.add(self, name: "hkBridge")

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.customUserAgent = browseMode.userAgent
        installUserScripts()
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
        overlay.onAction = { [weak self] action, down in self?.perform(action, down: down) }
        overlay.onJoystick = { [weak self] x, y in self?.sendLeft(x, y) }
        overlay.onEditButton = { [weak self] id, source in self?.presentButtonEditor(id, from: source) }
        overlay.onEditJoystick = { [weak self] source in self?.presentJoystickEditor(from: source) }
        overlay.reload()

        setupGearButton()
        setupMouse()
        installShell()

        // Gửi chuyển động chuột/gyro/vuốt vào trang theo nhịp màn hình (tối đa 120Hz)
        let link = CADisplayLink(target: self, selector: #selector(flushMouse(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link

        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillResign),
            name: UIApplication.willResignActiveNotification, object: nil
        )

        applyPadState()
        webView.load(URLRequest(url: startURL))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutGearButton()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    @objc private func appWillResign() {
        webView.evaluateJavaScript("document.exitPointerLock && document.exitPointerLock()")
        isMouseCaptured = false
    }

    // MARK: - Chế độ trình duyệt (Game / Desktop)

    /// Gắn lại toàn bộ script chèn vào trang theo chế độ hiện tại.
    /// Script mới chỉ có hiệu lực từ lần tải trang kế tiếp.
    func installUserScripts() {
        userContent.removeAllUserScripts()
        var sources: [String] = []
        switch browseMode {
        case .desktop: sources.append(BrowseMode.desktopJS)
        case .mobile: sources.append(BridgeScripts.mobileFlagJS)
        case .game: break
        }
        sources.append(WebViewController.injectedJS)
        for source in sources {
            // forMainFrameOnly: false -> phần giả lập Safari/Mac chạy cả trong iframe.
            // Phần Pointer Lock + tay cầm ảo chỉ hoạt động ở khung chính (xem injectedJS).
            userContent.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
        }
        // Cầu nối với lớp giao diện native: bắt danh sách game, hàng đợi, tự bấm Chơi (khung chính)
        userContent.addUserScript(
            WKUserScript(source: BridgeScripts.bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        // Phát hiện luồng game đang phát (khung chính)
        userContent.addUserScript(
            WKUserScript(source: GFNScripts.streamDetectJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        // Bộ chọn vùng Server (đọc/ghi cấu hình server của GFN + đổi host phiên stream)
        userContent.addUserScript(
            WKUserScript(source: GFNScripts.serverSwitcherJS(zone: ServerStore.current),
                         injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        // Chạm hàng "Server location" -> bảng chọn native (mọi khung, xuyên Shadow DOM)
        userContent.addUserScript(
            WKUserScript(source: GFNScripts.serverPickerJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        // Sửa dropdown GFN bị kẹt trên WebKit 27.3 (chỉ chạy ở trang không stream, xem GFNScripts)
        userContent.addUserScript(
            WKUserScript(source: GFNScripts.dropdownFixJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
    }

    private func applyBrowseMode() {
        guard isViewLoaded, let wv = webView else { return }
        wv.customUserAgent = browseMode.userAgent
        installUserScripts()
        jsLocked = false
        isStreaming = false
        isMouseCaptured = false
        refreshMenu()
        showToast("Chế độ \(browseMode.title): đang tải lại trang…")
        wv.reload()
    }

    // MARK: - Trạng thái bộ điều khiển ảo

    func applyPadState() {
        guard isViewLoaded else { return }
        let s = PadStore.shared.settings
        // Chỉ bật lớp điều khiển ảo khi đang stream game (hoặc đang chỉnh bố cục).
        // Ngoài stream: overlay ẩn VÀ không nhận chạm để cảm ứng đi thẳng vào WKWebView.
        let show = s.enabled && ((isStreaming && isMouseCaptured) || padEditing)
        if !show {
            overlay.reset(notify: false)
            sendLeft(0, 0)
        }
        overlay.isHidden = !show
        overlay.isUserInteractionEnabled = show
        overlay.alpha = padEditing ? 1 : s.opacity
        updateGyro()
        refreshMenu()
        pushInputConfig()
    }

    /// Báo cho JS biết đang dùng tay cầm ảo và/hoặc chuột-phím tổng hợp.
    private func pushInputConfig() {
        guard let wv = webView else { return }
        let m = inputMode
        wv.evaluateJavaScript(
            "window.__gfnMouse&&window.__gfnMouse.config({pad:\(m.usesPad),kbm:\(m.usesKBM)})"
        )
    }

    private func resetStick() {
        stickVX = 0; stickVY = 0
        stickWasActive = false
        lastLeftX = 0; lastLeftY = 0
    }

    private func addLook(_ dx: CGFloat, _ dy: CGFloat) {
        guard isMouseCaptured else { return }
        let k = PadStore.shared.settings.lookSensitivity
        pendingDX += dx * k
        pendingDY += dy * k
    }

    private func perform(_ action: PadAction, down: Bool) {
        switch action {
        case .mouse(let button):
            sendButton(button, down)
        case .key(let spec):
            sendKey(spec, down)
        case .releaseLock:
            if down { webView.evaluateJavaScript("document.exitPointerLock&&document.exitPointerLock()") }
        }
    }

    // MARK: - Gyro

    func updateGyro() {
        let s = PadStore.shared.settings
        let wanted = s.enabled && s.gyroMode != .off && isMouseCaptured && !padEditing && motion.isDeviceMotionAvailable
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
        guard isMouseCaptured else { return }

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

    // MARK: - Chuột native (GameController)

    /// Tên chuột đang kết nối (nil nếu chưa có). Hiện trong menu.
    var connectedMouseName: String? {
        GCMouse.mice().first.map { $0.vendorName ?? "Chuột" }
    }

    private func setupMouse() {
        let nc = NotificationCenter.default
        // Cắm chuột lúc đang chạy: tự nhận ngay, không cần mở lại app
        nc.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let self, let mouse = note.object as? GCMouse else { return }
            self.bind(mouse)
            self.showToast("Đã kết nối chuột: \(mouse.vendorName ?? "chuột")")
            self.refreshMenu()
        }
        // Rút chuột: gỡ handler và nhả các nút đang giữ để game không bị kẹt chuột bấm
        nc.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let self, let mouse = note.object as? GCMouse else { return }
            self.unbind(mouse)
            for b in 0...4 { self.sendButton(b, false) }
            self.showToast("Đã ngắt chuột: \(mouse.vendorName ?? "chuột")")
            // Danh sách GCMouse.mice() có thể chưa cập nhật ngay trong lúc nhận thông báo
            DispatchQueue.main.async { self.refreshMenu() }
        }
        GCMouse.mice().forEach { bind($0) }
    }

    private func unbind(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }
        input.mouseMovedHandler = nil
        input.scroll.valueChangedHandler = nil
        input.leftButton.pressedChangedHandler = nil
        input.rightButton?.pressedChangedHandler = nil
        input.middleButton?.pressedChangedHandler = nil
        input.auxiliaryButtons?.forEach { $0.pressedChangedHandler = nil }
    }

    private func bind(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }

        input.mouseMovedHandler = { [weak self] _, dx, dy in
            guard let self, self.isMouseCaptured else { return }
            let k = self.mouseSettings.sensitivity
            // negateY (GC dương = lên) kết hợp với tùy chọn "đảo hướng dọc" của người dùng
            let flip: CGFloat = (self.negateY != self.mouseSettings.invertLook) ? -1 : 1
            self.pendingDX += CGFloat(dx) * k
            self.pendingDY += CGFloat(dy) * k * flip
        }
        // Con lăn: dùng để đổi vũ khí trong game
        input.scroll.valueChangedHandler = { [weak self] _, x, y in
            self?.sendWheel(x, y)
        }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.sendButton(0, pressed)
        }
        input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.sendButton(2, pressed)
        }
        input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.sendButton(1, pressed)
        }
        if let aux = input.auxiliaryButtons {
            for (i, button) in aux.enumerated() {
                button.pressedChangedHandler = { [weak self] _, _, pressed in
                    self?.sendButton(3 + i, pressed)
                }
            }
        }
    }

    // MARK: - Gửi input vào trang (theo nhịp màn hình)

    @objc private func flushMouse(_ link: CADisplayLink) {
        let t = link.timestamp
        let dt = min(max(lastFlushTime == 0 ? 1.0 / 120.0 : t - lastFlushTime, 1.0 / 240.0), 0.05)
        lastFlushTime = t

        guard isMouseCaptured else { return }
        let dx = pendingDX, dy = pendingDY
        pendingDX = 0; pendingDY = 0
        let mode = inputMode

        var calls: [String] = []
        // Kênh chuột tổng hợp: gửi độ dời thô theo từng khung hình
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

    /// Đổi độ dời (pixel/khung hình) thành cần gạt phải [-1, 1].
    /// Cần gạt là VẬN TỐC, còn vuốt/gyro/chuột là VỊ TRÍ, nên dùng trung bình trượt theo vận tốc:
    /// tổng góc quay vẫn tỉ lệ với quãng vuốt, và cần tự về 0 khi dừng vuốt.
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

        // Bù vùng chết theo hướng (giữ nguyên hướng gạt), giới hạn trong vòng tròn đơn vị
        let out = min(1, stickDeadzoneBoost + (1 - stickDeadzoneBoost) * mag)
        let k = out / mag
        return String(format: "m.stick(%.4f,%.4f)", nx * k, ny * k)
    }

    /// Joystick đi (analog) -> cần gạt trái (axes[0], axes[1]). x, y trong [-1, 1], y dương = xuống.
    private func sendLeft(_ x: CGFloat, _ y: CGFloat) {
        guard isMouseCaptured, inputMode.usesPad else { return }
        var lx = x, ly = y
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

    private func sendButton(_ button: Int, _ pressed: Bool) {
        guard isMouseCaptured else { return }
        webView.evaluateJavaScript(
            "window.__gfnMouse&&window.__gfnMouse.button(\(button),\(pressed ? "true" : "false"))"
        )
    }

    /// Con lăn chuột. GameController: y dương = cuộn LÊN. DOM: deltaY dương = cuộn XUỐNG nên phải đảo dấu.
    private func sendWheel(_ x: Float, _ y: Float) {
        guard isMouseCaptured, x != 0 || y != 0 else { return }
        let dx = max(-300, min(300, Double(x) * 100))
        let dy = max(-300, min(300, Double(-y) * 100))
        webView.evaluateJavaScript(
            String(format: "window.__gfnMouse&&window.__gfnMouse.wheel(%.1f,%.1f)", dx, dy)
        )
    }

    private func sendKey(_ spec: KeySpec, _ down: Bool) {
        guard isMouseCaptured else { return }
        let js = "window.__gfnMouse&&window.__gfnMouse.key(\"\(spec.key)\",\"\(spec.code)\",\(spec.keyCode),\(down ? "true" : "false"))"
        webView.evaluateJavaScript(js)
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
        if message.name == "gfnLock", let locked = (message.body as? NSNumber)?.boolValue {
            // Chỉ nhận khóa chuột khi đang stream; ngoài stream thì để WebKit xử lý chạm bình thường
            jsLocked = locked
            isMouseCaptured = locked && isStreaming
        } else if message.name == "gfnStream", let active = (message.body as? NSNumber)?.boolValue {
            isStreaming = active
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        jsLocked = false
        isStreaming = false
        isMouseCaptured = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Trang mới = ngữ cảnh JS mới, cần gửi lại cấu hình
        pushInputConfig()
    }

    // MARK: - WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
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

    private static let injectedJS = #"""
    (function () {
      'use strict';

      var isTop = (window.parent === window);
      // Chế độ Mobile: giữ nguyên cảm ứng gốc (không giả PC). Các phần còn lại (tay cầm ảo, chuột) vẫn chạy.
      var spoof = !window.__hkMobile;

      // ===== 1. Giả làm Safari trên Mac: không có cảm ứng => GFN hiện giao diện desktop (mọi khung) =====
      if (spoof) try {
        Object.defineProperty(Navigator.prototype, 'maxTouchPoints', { get: function () { return 0; }, configurable: true });
        Object.defineProperty(Navigator.prototype, 'platform', { get: function () { return 'MacIntel'; }, configurable: true });
      } catch (e) {}
      if (spoof) try {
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
      try {
        var _mm = window.matchMedia.bind(window);
        window.matchMedia = function (q) {
          var s = String(q).replace(/\s+/g, '');
          if (spoof && /^\((any-)?(pointer:coarse|pointer:none|hover:none)\)$/.test(s)) return _mm('not all');
          if (spoof && /^\((any-)?(pointer:fine|hover:hover)\)$/.test(s)) return _mm('all');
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

      // ===== 2. Pointer Lock giả + chuột/phím tổng hợp do app gửi vào =====

      // Nơi nhận sự kiện chuột/phím tổng hợp: 'element' (phần tử đang khóa, sự kiện nổi bọt lên
      // document và window), 'document' hoặc 'window'. Thử đổi nếu cần.
      var KBM_TARGET = 'element';

      var lockEl = null;
      var forced = false;        // khóa do app ép (để hiện nút ảo khi game không tự xin khóa chuột)
      var buttonsMask = 0;
      var pressedButtons = {};
      var downKeys = {};
      var mods = { shift: false, ctrl: false, alt: false };

      // Cấu hình do Swift đẩy vào qua config(): dùng tay cầm ảo và/hoặc chuột-phím tổng hợp
      var mode = { pad: true, kbm: false };

      function post(v) {
        try { if (v && window.__gfnCheckStream) window.__gfnCheckStream(); } catch (e) {}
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
          lockEl = this; buttonsMask = 0; forced = false;
          ensureFocus();
          syncPad();                 // cắm tay cầm ảo NGAY khi khóa chuột
          post(true); fireLockChange();
          return Promise.resolve();
        };
        Document.prototype.exitPointerLock = function () {
          if (!lockEl) return;
          releaseAll();
          lockEl = null; buttonsMask = 0; forced = false;
          syncPad();                 // rút tay cầm ảo
          post(false); fireLockChange();
        };
      } catch (e) {}

      // Khi đang khóa: chặn sự kiện chuột "thật" để khỏi bị nhân đôi với sự kiện native
      ['mousemove', 'mousedown', 'mouseup', 'click', 'dblclick', 'auxclick', 'contextmenu',
       'pointermove', 'pointerdown', 'pointerup'].forEach(function (t) {
        window.addEventListener(t, function (e) {
          if (lockEl && e.isTrusted) { e.stopImmediatePropagation(); e.preventDefault(); }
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
        var ev;
        if (type.indexOf('pointer') === 0 && window.PointerEvent) {
          base.pointerType = 'mouse'; base.pointerId = 1; base.isPrimary = true;
          ev = new PointerEvent(type, base);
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
      }

      function setMod(code, down) {
        if (code === 'ShiftLeft') mods.shift = down;
        else if (code === 'ControlLeft') mods.ctrl = down;
        else if (code === 'AltLeft') mods.alt = down;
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
          setMod(code, false);
        });
        pressedButtons = {};
        pulse = {};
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
        ControlLeft: 1, KeyC: 1,
        KeyR: 2, KeyE: 2, KeyF: 2,
        KeyQ: 3, KeyX: 3, Digit1: 3, Digit2: 3, Digit3: 3, Digit4: 3, Digit5: 3,
        AltLeft: 4, KeyZ: 4,
        KeyG: 5,
        Tab: 8,
        Escape: 9, Enter: 9,
        ShiftLeft: 10,
        KeyV: 11,
        ArrowUp: 12, ArrowDown: 13, ArrowLeft: 14, ArrowRight: 15
      };
      // Nút chuột (0 trái, 1 giữa, 2 phải, 3..) -> nút tay cầm
      var MOUSE_BTN = { 0: 7, 2: 6, 1: 11, 3: 4, 4: 5 };   // trái = RT (bắn), phải = LT (ngắm)

      var padOn = false;          // tay cầm ảo đang "cắm"
      var padIndex = 0;
      var padTs = 0;
      var padBtn = [];
      var padAx = [0, 0, 0, 0];
      var padSnap = null;
      var leftAnalog = { x: 0, y: 0 };            // joystick đi (analog)
      var rightStick = { x: 0, y: 0, t: 0 };      // vuốt / gyro / chuột
      var pulse = {};                             // nút tay cầm bấm thoáng qua (con lăn chuột)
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
        var pb = Object.keys(pulse);
        for (k = 0; k < pb.length; k++) b[+pb[k]] = 1;
        var lx, ly;
        if (leftAnalog.x !== 0 || leftAnalog.y !== 0) {      // analog thắng phím số
          lx = leftAnalog.x; ly = leftAnalog.y;
        } else {
          lx = dx; ly = dy;
          if (dx !== 0 && dy !== 0) { lx *= 0.7071; ly *= 0.7071; }
        }
        var a = [lx, ly, rightStick.x, rightStick.y];
        var changed = false;
        for (i = 0; i < BTN_COUNT; i++) { if (b[i] !== padBtn[i]) { changed = true; break; } }
        if (!changed) { for (i = 0; i < 4; i++) { if (a[i] !== padAx[i]) { changed = true; break; } } }
        if (changed) { padBtn = b; padAx = a; padTs = now(); padSnap = null; }
      }

      // Bấm một nút tay cầm trong thoáng chốc (đủ vài khung hình để game kịp đọc)
      function pulseBtn(i) {
        pulse[i] = 1; recomputePad();
        setTimeout(function () { delete pulse[i]; recomputePad(); }, 80);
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
      function emitPadEvent(type, snap) {
        setTimeout(function () { window.dispatchEvent(makeGamepadEvent(type, snap)); }, 0);
      }

      // Nếu GFN đăng ký lắng nghe 'gamepadconnected' SAU khi tay cầm ảo đã cắm thì gọi bù một lần
      try {
        var addL = EventTarget.prototype.addEventListener;
        EventTarget.prototype.addEventListener = function (type, fn) {
          var r = addL.apply(this, arguments);
          if (type === 'gamepadconnected' && fn && padOn && padSnap &&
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
      function syncPad() {
        var want = !!(mode.pad && lockEl);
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

      // Đếm số gói gửi qua RTCDataChannel (chỉ đếm để chẩn đoán, không đổi dữ liệu)
      var dcCount = {};
      try {
        var dcSend = RTCDataChannel.prototype.send;
        RTCDataChannel.prototype.send = function () {
          try { var l = this.label || '?'; dcCount[l] = (dcCount[l] || 0) + 1; } catch (e) {}
          return dcSend.apply(this, arguments);
        };
      } catch (e) {}

      // ===== 4. API cho app Swift gọi =====
      window.__gfnMouse = {
        // {pad: bool, kbm: bool}
        config: function (c) {
          var wasKbm = mode.kbm;
          mode.pad = !!(c && c.pad);
          mode.kbm = !!(c && c.kbm);
          if (wasKbm && !mode.kbm) releaseKbmHeld();
          syncPad();
        },
        // App ép "khóa chuột" để bật lớp nút ảo cả khi game cảm ứng không tự xin khóa
        forceLock: function (on) {
          if (on) {
            if (lockEl) return;
            lockEl = document.querySelector('video') || document.documentElement;
            forced = true; buttonsMask = 0;
            syncPad();
            post(true); fireLockChange();
          } else if (lockEl && forced) {
            document.exitPointerLock();
          }
        },
        // Độ dời thô (pixel) -> sự kiện chuột tổng hợp
        move: function (dx, dy) {
          if (!lockEl || !mode.kbm) return;
          fire('pointermove', { movementX: dx, movementY: dy });
          fire('mousemove', { movementX: dx, movementY: dy });
        },
        button: function (b, down) {
          if (!lockEl) return;
          if (!down && !pressedButtons[b]) return;   // nhả nút chưa từng bấm: bỏ qua
          var bit = b === 0 ? 1 : b === 2 ? 2 : b === 1 ? 4 : (8 << (b - 3));
          if (down) { buttonsMask |= bit; pressedButtons[b] = true; }
          else { buttonsMask &= ~bit; delete pressedButtons[b]; }
          if (mode.kbm) {
            ensureFocus();
            fire(down ? 'pointerdown' : 'pointerup', { button: b });
            fire(down ? 'mousedown' : 'mouseup', { button: b });
          }
          if (padOn) recomputePad();
        },
        // Con lăn chuột: theo quy ước DOM (deltaY dương = cuộn xuống)
        wheel: function (dx, dy) {
          if (!lockEl) return;
          if (mode.kbm) {
            var t = kbmTarget();
            if (t) {
              var r = lockEl.getBoundingClientRect();
              t.dispatchEvent(new WheelEvent('wheel', {
                bubbles: true, cancelable: true, composed: true, view: window,
                clientX: r.left + r.width / 2, clientY: r.top + r.height / 2,
                deltaX: dx, deltaY: dy, deltaMode: 0, buttons: buttonsMask
              }));
            }
          }
          // Tay cầm: cuộn lên = LB, cuộn xuống = RB (đổi vũ khí)
          if (padOn && dy !== 0) pulseBtn(dy < 0 ? 4 : 5);
        },
        key: function (key, code, keyCode, down) {
          if (!lockEl) return;
          if (down) {
            if (downKeys[code]) return;
            downKeys[code] = [key, keyCode];
          } else {
            if (!downKeys[code]) return;
            delete downKeys[code];
          }
          setMod(code, down);
          if (mode.kbm) {
            ensureFocus();
            fireKey(down ? 'keydown' : 'keyup', key, code, keyCode);
          }
          if (padOn) recomputePad();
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
        // Chẩn đoán: gọi từ Web Inspector -> __gfnMouse.stats()
        stats: function () {
          return {
            lock: !!lockEl, pad: mode.pad, kbm: mode.kbm, padOn: padOn, index: padIndex,
            polls: polls, axes: padAx.slice(), buttons: padBtn.join(''), dataChannelSends: dcCount
          };
        }
      };
    })();
    """#
}
