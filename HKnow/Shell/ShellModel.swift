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
    /// Đang xem web GFN gốc trong app (mua / giảm giá / nhận game, đăng nhập thêm tài khoản). Có nút "Quay lại" ở dưới.
    @Published var showWeb = false {
        didSet { if oldValue != showWeb { engine?.updateShellVisibility() } }
    }
    @Published var checkedAuth = false
    @Published var loggedIn = false
    @Published var syncing = false
    /// Dòng trạng thái khi đang đồng bộ, vd "Đang quét: Action (4/14)"
    @Published var syncStatus = ""
    @Published var launching: Game?
    @Published var launchNote = ""
    @Published var queuePosition: Int?
    /// Vị trí đầu tiên (lớn nhất) thấy được trong lần xếp hàng này — làm mốc 0% cho thanh tiến độ.
    @Published var queueInitial: Int?
    /// Game đang chạy sẵn trên máy chủ GFN (thấy nút Resume) — hiện mờ + "ĐANG CHƠI".
    @Published var runningGame: Game?
    private var runningSince: Date?
    private var currentGame: Game?
    @Published var detail: Game?
    @Published var showSettings = false
    @Published var query = ""
    /// Danh mục đang xem trên sảnh: all, own, fav, new hoặc g:<thể loại>
    @Published var category = "all"

    // Phản chiếu cài đặt của động cơ để giao diện tự cập nhật
    @Published var browse: BrowseMode = .desktop
    @Published var padEnabled = true

    /// Người dùng bấm "Xong đăng nhập": tin là đã đăng nhập kể cả khi app chưa nhận ra ô tìm kiếm của GFN
    private var manualLogin = false
    private var launchWatchdog: DispatchWorkItem?
    private var syncWatchdog: DispatchWorkItem?
    private var syncAfterLoad = false
    private var syncFull = true
    private var launchLines: [String] = []
    private var ticker: Timer?

    var shellVisible: Bool { phase != .playing && !showLogin && !showWeb }

    /// 0...1: cứ một người rời hàng đợi thì thanh nhích thêm một chút.
    var queueProgress: Double {
        guard let pos = queuePosition, let first = queueInitial, first > 0 else { return 0 }
        return min(max(1.0 - Double(pos) / Double(first), 0), 1)
    }

    func isRunning(_ g: Game) -> Bool { runningGame?.id == g.id }

    private func setRunning(_ g: Game?) {
        runningGame = g
        runningSince = (g == nil) ? nil : Date()
        let ud = UserDefaults.standard
        if let g { ud.set(g.id, forKey: "hknow.running.id"); ud.set(Date(), forKey: "hknow.running.since") }
        else { ud.removeObject(forKey: "hknow.running.id"); ud.removeObject(forKey: "hknow.running.since") }
    }

    /// Nạp lại game "đang chơi" đã lưu (phiên GFN thường còn vài giờ). Gọi sau khi thư viện đã nạp.
    private func restoreRunning() {
        let ud = UserDefaults.standard
        guard let id = ud.string(forKey: "hknow.running.id"),
              let since = ud.object(forKey: "hknow.running.since") as? Date,
              Date().timeIntervalSince(since) < 3 * 3600,
              let g = library.games.first(where: { $0.id == id }) else { return }
        runningGame = g
        runningSince = since
    }

    private var lastAPIQueueAt: Date?

    /// Cập nhật vị trí hàng đợi. Nguồn "api" (gói dữ liệu GFN) là chính; chữ trên trang chỉ dùng khi 15 giây qua
    /// chưa có số từ api (hai nguồn hay lệch nhau 1 nên trước đây số nhảy qua lại).
    /// Vị trí chỉ được giảm dần; số tăng nhẹ (≤ 3) coi là nhiễu, tăng nhiều mới coi là hàng đợi mới.
    private func notifyQueue(_ pos: Int, fromAPI: Bool = false) {
        if fromAPI {
            lastAPIQueueAt = Date()
        } else if let t = lastAPIQueueAt, Date().timeIntervalSince(t) < 15 {
            return
        }
        if let cur = queuePosition, pos > cur, pos - cur <= 3 { return }
        queuePosition = pos
        if queueInitial == nil || pos > (queueInitial ?? 0) { queueInitial = pos }
    }

    init(engine: WebViewController) {
        self.engine = engine
        browse = (engine.browseMode == .mobile) ? .mobile : .desktop
        padEnabled = PadStore.shared.settings.enabled
        restoreRunning()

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
                notifyQueue(pos, fromAPI: (d["source"] as? String) == "api")
                phase = .queued
                launchWatchdog?.cancel()
            }

        case "launch":
            handleLaunchStep(d)

        case "state":
            handleState(d)

        case "tag":
            if let tag = d["tag"] as? String, let titles = d["titles"] as? [String] {
                library.applyTag(tag, titles: titles, replace: d["replace"] as? Bool ?? false)
            }

        case "syncProgress":
            let label = d["label"] as? String ?? ""
            let done = (d["done"] as? NSNumber)?.intValue ?? 0
            let total = (d["total"] as? NSNumber)?.intValue ?? 0
            syncStatus = "Đang quét: \(label) (\(done + 1)/\(max(total, 1)))"
            armSyncWatchdog()                        // còn tiến triển thì chưa tính là kẹt

        case "syncDone":
            finishSync(full: d["full"] as? Bool ?? false)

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
            if let g = launching, isRunning(g) { setRunning(nil) }
        case "screen":
            // Chữ thật GFN đang hiện sau khi bấm Chơi (hộp thoại, trạng thái chuẩn bị…)
            if queuePosition == nil, let t = d["text"] as? String, !t.isEmpty {
                launchLines.append(t)
                launchNote = launchLines.suffix(3).joined(separator: "\n")
            }
        case "resume":
            launchNote = "Đang tiếp tục phiên chơi…"
            launchWatchdog?.cancel()
        case "notRunning":
            if let g = launching, isRunning(g) { setRunning(nil) }
            launchNote = "Phiên cũ đã hết, đang mở game mới…"
        case "resumable":
            // GFN đang hiện nút Resume cho game này: không tự vào, đánh dấu "ĐANG CHƠI"
            launchWatchdog?.cancel()
            if let g = launching { setRunning(g) }
            launching = nil
            queuePosition = nil
            queueInitial = nil
            phase = .home
            engine?.reloadHome()
            engine?.showToast("Game đang chạy sẵn — bấm vào để Resume")
        case "failed":
            failLaunch(d["reason"] as? String ?? "Không mở được game.")
        default:
            break
        }
    }

    private func handleState(_ d: [String: Any]) {
        if showWeb { checkedAuth = true; return }      // đang xem web GFN: không đổi trạng thái đăng nhập theo trang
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

        // GFN đang hiện nút Resume ở đâu đó: nếu đọc được tên game thì đánh dấu "ĐANG CHƠI"
        if phase == .home, runningGame == nil, d["resume"] as? Bool == true,
           let t = d["resumeTitle"] as? String, !t.isEmpty {
            let k = LibraryStore.key(t)
            if let g = library.games.first(where: { $0.id == k }) { setRunning(g) }
        }

        // Dự phòng: đọc số hàng đợi từ chữ trên giao diện GFN
        if (phase == .launching || phase == .queued), let q = (d["queue"] as? NSNumber)?.intValue {
            notifyQueue(q)
            phase = .queued
            launchWatchdog?.cancel()
        }
    }

    // MARK: - Chơi game

    /// `resume: true` = bấm nút Resume của phiên đang chạy sẵn (không dừng lại hỏi nữa).
    func play(_ game: Game, resume: Bool = false) {
        guard loggedIn else {
            detail = nil
            login()
            return
        }
        if syncing {
            cancelSync()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.play(game, resume: resume) }
            return
        }
        guard let engine, phase == .home else { return }
        detail = nil
        launching = game
        queuePosition = nil
        queueInitial = nil
        launchLines = []
        lastAPIQueueAt = nil
        launchNote = resume ? "Đang tiếp tục phiên chơi…" : "Đang chuẩn bị…"
        phase = .launching
        armLaunchWatchdog()

        let js = "window.__hkLaunch ? (window.__hkLaunch(\(Self.js(game.gfnId ?? "")), \(Self.js(game.title)), \(Self.js(resume ? "resume" : "play"))), true) : false"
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
        queueInitial = nil
        phase = .home
        engine?.reloadHome()
    }

    private func failLaunch(_ reason: String) {
        launchWatchdog?.cancel()
        launching = nil
        queuePosition = nil
        queueInitial = nil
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
            if let g = launching ?? runningGame { currentGame = g }
            launching = nil
            queuePosition = nil
            queueInitial = nil
            detail = nil
            showSettings = false
            showWeb = false
            phase = .playing
        } else if phase == .playing {
            // Rời luồng nhưng phiên trên máy chủ GFN vẫn còn -> hiện "ĐANG CHƠI" để Resume
            if let g = currentGame { setRunning(g) }
            currentGame = nil
            phase = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.autoSyncIfNeeded() }
        }
    }

    // MARK: - Đồng bộ thư viện

    func autoSyncIfNeeded() {
        guard loggedIn, phase == .home, !showLogin, !showWeb, !syncing, library.needsAutoSync else { return }
        sync(full: library.needsFullSync)
    }

    /// Tải lại trang chủ GFN rồi cuộn quét toàn bộ các hàng game.
    /// `full: true` = vào từng trang (All Games, Yêu thích, Thư viện, từng thể loại) để lấy đủ game + nhãn.
    func sync(full: Bool = true) {
        guard loggedIn, phase == .home, !showWeb, !syncing, let engine else { return }
        syncing = true
        syncFull = full
        syncStatus = "Đang đồng bộ game từ GFN…"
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
            self.engine?.webView.evaluateJavaScript("window.__hkSync && window.__hkSync(\(self.syncFull ? "true" : "false"))")
            self.armSyncWatchdog()
        }
    }

    private func armSyncWatchdog() {
        syncWatchdog?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.engine?.webView.evaluateJavaScript("window.__hkSyncCancel && window.__hkSyncCancel()")
            self?.finishSync()
        }
        syncWatchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 240, execute: w)
    }

    private func finishSync(full: Bool = false) {
        syncWatchdog?.cancel()
        syncAfterLoad = false
        syncing = false
        syncStatus = ""
        library.markSynced(full: full)
    }

    /// Dừng đồng bộ đang chạy ngầm (vd khi người dùng bấm Chơi) và về lại trang chủ.
    private func cancelSync() {
        syncWatchdog?.cancel()
        syncAfterLoad = false
        syncing = false
        syncStatus = ""
        engine?.webView.evaluateJavaScript("window.__hkSyncCancel && window.__hkSyncCancel()")
        engine?.reloadHome()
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

    // MARK: - Web GFN gốc trong app

    /// Mở trang của game trên web GFN (để mua, xem giảm giá, nhận game...). Nút "Quay lại" nằm ở dưới màn hình.
    func openInWeb(_ game: Game) {
        guard loggedIn else { detail = nil; login(); return }
        let js = "window.__hkLaunch ? (window.__hkLaunch(\(Self.js(game.gfnId ?? "")), \(Self.js(game.title)), 'browse'), true) : false"
        enterWeb(js)
    }

    /// Nút "Truy cập GFN" trong Cài đặt: mở thẳng trang chủ web GFN ngay trong app (có nút "Quay lại ứng dụng").
    func openGFN() {
        guard loggedIn else { showSettings = false; login(); return }
        detail = nil
        showSettings = false
        if syncing { cancelSync() }                                    // dừng đồng bộ ngầm (sẽ tải lại trang chủ)
        else if !(engine?.webView.url?.host?.hasSuffix("geforcenow.com") ?? false) { engine?.reloadHome() }
        showWeb = true
    }

    /// Mở thẳng Settings > Connections của GFN để đăng nhập thêm tài khoản game (Steam, Epic, Ubisoft, GOG...).
    func openConnections() {
        guard loggedIn else { showSettings = false; login(); return }
        enterWeb("window.__hkOpenConnections ? (window.__hkOpenConnections(), true) : false")
    }

    private func enterWeb(_ js: String) {
        detail = nil
        showSettings = false
        var delay = 0.0
        if syncing { cancelSync(); delay = 4 }          // dừng đồng bộ ngầm trước, rồi mới điều khiển trang
        showWeb = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.engine?.webView.evaluateJavaScript(js) { result, _ in
                if (result as? Bool) != true {
                    self?.engine?.showToast("Trang GFN chưa nạp xong, bạn tự mở trong web bên dưới nhé.")
                }
            }
        }
    }

    /// Bấm "Quay lại ứng dụng": về sảnh native và nạp lại trang chủ để cầu nối chạy lại.
    func closeWeb() {
        showWeb = false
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
