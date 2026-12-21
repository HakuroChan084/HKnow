import Foundation
import UIKit
import WebKit

/// Trạng thái của lớp giao diện native (SwiftUI) bọc ngoài web client GFN.
/// `WebViewController` là "động cơ" (đăng nhập, stream, tay cầm ảo, chuột); lớp này chỉ đọc dữ liệu
/// từ cầu nối JS và ra lệnh cho động cơ.
final class ShellModel: ObservableObject {

    enum Phase: Equatable {
        case home          // đang ở sảnh native
        case launching     // đang tự bấm "Chơi" trên web client
        case queued        // đang chờ trong hàng đợi của GFN
        case playing       // đang stream: ẩn lớp native, hiện game
    }

    let library = LibraryStore()
    weak var engine: WebViewController?

    @Published var phase: Phase = .home {
        didSet { if oldValue != phase { engine?.updateShellVisibility() } }
    }
    /// Đang hiện trang đăng nhập NVIDIA (ẩn lớp native để người dùng thao tác trực tiếp).
    @Published var showLogin = false {
        didSet { if oldValue != showLogin { engine?.updateShellVisibility() } }
    }
    @Published var checkedAuth = false
    @Published var loggedIn = false
    @Published var syncing = false
    @Published var launching: Game?
    @Published var launchNote = ""
    @Published var queuePosition: Int?
    @Published var detail: Game?
    @Published var showSettings = false
    @Published var query = ""

    // Phản chiếu cài đặt của động cơ để giao diện tự cập nhật
    @Published var browse: BrowseMode = .desktop
    @Published var padEnabled = true

    /// Người dùng bấm "Xong đăng nhập": tin là đã đăng nhập kể cả khi app chưa nhận ra ô tìm kiếm của GFN
    private var manualLogin = false
    private var launchWatchdog: DispatchWorkItem?
    private var syncWatchdog: DispatchWorkItem?
    private var syncAfterLoad = false
    private var ticker: Timer?

    var shellVisible: Bool { phase != .playing && !showLogin }

    init(engine: WebViewController) {
        self.engine = engine
        browse = (engine.browseMode == .mobile) ? .mobile : .desktop
        padEnabled = PadStore.shared.settings.enabled

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.autoSyncIfNeeded() }
        ticker = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            self?.autoSyncIfNeeded()
        }
    }

    deinit { ticker?.invalidate() }

    // MARK: - Tin nhắn từ cầu nối JS

    func handleBridge(_ body: Any) {
        guard let d = body as? [String: Any], let kind = d["kind"] as? String else { return }
        switch kind {
        case "games":
            if let items = d["items"] as? [[String: Any]] { library.merge(items) }

        case "queue":
            guard phase == .launching || phase == .queued else { return }
            if let pos = (d["position"] as? NSNumber)?.intValue {
                queuePosition = pos
                phase = .queued
                launchWatchdog?.cancel()
            }

        case "launch":
            handleLaunchStep(d)

        case "state":
            handleState(d)

        case "syncDone":
            finishSync()

        default:
            break
        }
    }

    private func handleLaunchStep(_ d: [String: Any]) {
        switch d["step"] as? String ?? "" {
        case "search":
            launchNote = "Đang tìm game trên GFN…"
            armLaunchWatchdog()
        case "results":
            launchNote = "Đang mở trang game…"
            armLaunchWatchdog()
        case "detail":
            launchNote = "Đang bấm Chơi…"
            armLaunchWatchdog()
        case "play":
            launchNote = "Đã gửi yêu cầu, đang chờ máy chủ…"
            launchWatchdog?.cancel()
        case "failed":
            failLaunch(d["reason"] as? String ?? "Không mở được game.")
        default:
            break
        }
    }

    private func handleState(_ d: [String: Any]) {
        let host = d["host"] as? String ?? ""
        let onGFN = host.hasSuffix("geforcenow.com")
        let found = d["loggedIn"] as? Bool ?? false
        let li = (found || manualLogin) && onGFN
        let first = !checkedAuth
        checkedAuth = true
        if li != loggedIn {
            loggedIn = li
            if li { showLogin = false }
        }
        if li && (first || syncAfterLoad) { scheduleSyncRun() }

        // Dự phòng: đọc số hàng đợi từ chữ trên giao diện GFN
        if (phase == .launching || phase == .queued), let q = (d["queue"] as? NSNumber)?.intValue {
            queuePosition = q
            phase = .queued
            launchWatchdog?.cancel()
        }
    }

    // MARK: - Chơi game

    func play(_ game: Game) {
        guard loggedIn else {
            detail = nil
            login()
            return
        }
        guard let engine, phase == .home else { return }
        detail = nil
        launching = game
        queuePosition = nil
        launchNote = "Đang chuẩn bị…"
        phase = .launching
        armLaunchWatchdog()

        let js = "window.__hkLaunch ? (window.__hkLaunch(\(Self.js(game.gfnId ?? "")), \(Self.js(game.title))), true) : false"
        engine.webView.evaluateJavaScript(js) { [weak self] result, _ in
            if (result as? Bool) != true {
                self?.failLaunch("Trang GFN chưa nạp cầu nối. Đợi vài giây rồi thử lại.")
            }
        }
    }

    func cancelLaunch() {
        launchWatchdog?.cancel()
        launching = nil
        queuePosition = nil
        phase = .home
        engine?.reloadHome()
    }

    private func failLaunch(_ reason: String) {
        launchWatchdog?.cancel()
        launching = nil
        queuePosition = nil
        phase = .home
        engine?.showToast(reason)
    }

    /// Nếu một bước mở game im lặng quá 45 giây thì báo lỗi (hàng đợi thì không giới hạn).
    private func armLaunchWatchdog() {
        launchWatchdog?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .launching else { return }
            self.failLaunch("Mở game quá lâu không phản hồi. Thử lại hoặc xem nhật ký chẩn đoán.")
        }
        launchWatchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: w)
    }

    /// Động cơ báo luồng game bắt đầu / kết thúc.
    func engineStreamingChanged(_ active: Bool) {
        if active {
            launchWatchdog?.cancel()
            launching = nil
            queuePosition = nil
            detail = nil
            showSettings = false
            phase = .playing
        } else if phase == .playing {
            phase = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.autoSyncIfNeeded() }
        }
    }

    // MARK: - Đồng bộ thư viện

    func autoSyncIfNeeded() {
        guard loggedIn, phase == .home, !showLogin, !syncing, library.needsAutoSync else { return }
        sync()
    }

    /// Tải lại trang chủ GFN rồi cuộn quét toàn bộ các hàng game.
    func sync() {
        guard loggedIn, phase == .home, !syncing, let engine else { return }
        syncing = true
        syncAfterLoad = true
        engine.reloadHome()
        armSyncWatchdog()
    }

    private func scheduleSyncRun() {
        guard syncAfterLoad else { return }
        syncAfterLoad = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.phase == .home else { return }
            self.syncing = true
            self.engine?.webView.evaluateJavaScript("window.__hkSync && window.__hkSync()")
            self.armSyncWatchdog()
        }
    }

    private func armSyncWatchdog() {
        syncWatchdog?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.finishSync() }
        syncWatchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: w)
    }

    private func finishSync() {
        syncWatchdog?.cancel()
        syncAfterLoad = false
        syncing = false
        library.markSynced()
    }

    // MARK: - Tài khoản

    func login() {
        manualLogin = false
        showLogin = true
        engine?.reloadHome()
    }

    /// Bấm "Xong đăng nhập" trên trang đăng nhập NVIDIA.
    func loginDone() {
        showLogin = false
        manualLogin = true
        checkedAuth = true
        syncAfterLoad = true            // chạy quét game ngay khi trang chủ báo về
        engine?.reloadHome()
    }

    func logout() {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let mine = records.filter { r in
                let n = r.displayName.lowercased()
                return n.contains("nvidia") || n.contains("geforce")
            }
            store.removeData(ofTypes: types, for: mine) {
                DispatchQueue.main.async { [weak self] in
                    self?.manualLogin = false
                    self?.loggedIn = false
                    self?.engine?.reloadHome()
                    self?.engine?.showToast("Đã đăng xuất khỏi GFN")
                }
            }
        }
    }

    // MARK: - Cài đặt

    func setBrowse(_ mode: BrowseMode) {
        guard mode != browse else { return }
        browse = mode
        loggedIn = false
        checkedAuth = false
        engine?.browseMode = mode            // đổi chế độ sẽ tải lại trang
    }

    func setPad(_ on: Bool) {
        padEnabled = on
        PadStore.shared.settings.enabled = on
        PadStore.shared.save()
        engine?.overlay.reload()
        engine?.applyPadState()
    }

    func openServerPicker() {
        showSettings = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.engine?.openServerPickerFromMenu()
        }
    }

    func copyDiagnostics() {
        let head = "HKnow diag\nphase=\(phase) loggedIn=\(loggedIn) games=\(library.games.count) " +
                   "lastSync=\(library.lastSync.map { "\($0)" } ?? "nil") mode=\(browse)\n"
        engine?.webView.evaluateJavaScript("window.__hkDiag ? window.__hkDiag() : 'cầu nối chưa nạp'") { [weak self] r, _ in
            let text = head + ((r as? String) ?? "không có dữ liệu từ trang")
            UIPasteboard.general.string = text
            self?.engine?.showToast("Đã sao chép nhật ký chẩn đoán (\(text.count) ký tự)")
        }
    }

    // MARK: - Tiện ích

    static func js(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed]),
              let out = String(data: d, encoding: .utf8) else { return "\"\"" }
        return out
    }
}
