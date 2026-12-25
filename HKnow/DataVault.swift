import UIKit
import WebKit
import CryptoKit
import CommonCrypto
import Security
import UniformTypeIdentifiers

// MARK: - Mô hình dữ liệu lưu ra file JSON

/// Một bố cục nút điều khiển có tên (mỗi bộ điều khiển lưu thành một mục).
struct LayoutProfile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var settings: PadSettings
    var saved = Date()
}

private struct LayoutsFile: Codable {
    var current: PadSettings
    var profiles: [LayoutProfile]
}

private struct SettingsFile: Codable {
    var serverZone: String
    var browseMode: Int
    var blobPos: [Double]?
}

private struct CookieDTO: Codable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Date?
    var secure: Bool
    var httpOnly: Bool
    var sameSite: String?

    init(_ c: HTTPCookie) {
        name = c.name; value = c.value; domain = c.domain; path = c.path
        expires = c.expiresDate; secure = c.isSecure; httpOnly = c.isHTTPOnly
        sameSite = c.sameSitePolicy?.rawValue
    }

    var cookie: HTTPCookie? {
        var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if let e = expires { p[.expires] = e }
        if secure { p[.secure] = "TRUE" }
        if httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let s = sameSite { p[.sameSitePolicy] = s }
        return HTTPCookie(properties: p)
    }
}

// MARK: - Kho dữ liệu nằm ngoài app

/// Lưu bố cục nút, cài đặt và phiên đăng nhập thành file trong một thư mục người dùng chọn (Files / iCloud Drive).
/// iOS xoá toàn bộ dữ liệu trong app khi gỡ app, nên chỗ lưu phải nằm ngoài app. Cài lại, chọn lại đúng thư mục
/// là app đọc lại hết. File phiên đăng nhập được mã hoá bằng mật khẩu do người dùng đặt.
final class DataVault: NSObject, UIDocumentPickerDelegate {
    static let shared = DataVault()

    private let bookmarkKey = "hknow.vault.bookmark.v1"
    private let profilesKey = "hknow.layoutProfiles.v1"
    private let sessionOnKey = "hknow.vault.sessionOn.v1"
    private let askedKey = "hknow.vault.asked.v1"
    private let subfolder = "HKnow Data"

    private weak var host: WebViewController?
    private var exportWork: DispatchWorkItem?
    private var lastCookieHash = 0
    private var cookieTimer: Timer?

    // MARK: Bố cục có tên

    var profiles: [LayoutProfile] {
        get {
            guard let d = UserDefaults.standard.data(forKey: profilesKey),
                  let p = try? JSONDecoder().decode([LayoutProfile].self, from: d) else { return [] }
            return p
        }
        set {
            if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: profilesKey) }
            scheduleExport()
        }
    }

    var sessionBackupOn: Bool {
        get { UserDefaults.standard.bool(forKey: sessionOnKey) }
        set { UserDefaults.standard.set(newValue, forKey: sessionOnKey) }
    }

    // MARK: Thư mục

    var isLinked: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }

    var folderName: String? {
        guard let u = resolve() else { return nil }
        return u.lastPathComponent
    }

    private func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: bookmarkKey)
        }
        return url
    }

    /// Chạy `body` với thư mục dữ liệu (đã bật quyền truy cập bảo mật).
    private func withFolder<T>(_ body: (URL) -> T?) -> T? {
        guard let root = resolve() else { return nil }
        let ok = root.startAccessingSecurityScopedResource()
        defer { if ok { root.stopAccessingSecurityScopedResource() } }
        let dir = root.appendingPathComponent(subfolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return body(dir)
    }

    @discardableResult
    private func write(_ name: String, _ data: Data) -> Bool {
        withFolder { dir -> Bool in
            let url = dir.appendingPathComponent(name)
            var ok = false
            var coordErr: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordErr) { u in
                ok = (try? data.write(to: u, options: .atomic)) != nil
            }
            return ok
        } ?? false
    }

    private func read(_ name: String) -> Data? {
        withFolder { dir -> Data? in
            let url = dir.appendingPathComponent(name)
            var out: Data?
            var coordErr: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordErr) { u in
                out = try? Data(contentsOf: u)
            }
            return out
        }
    }

    // MARK: Chọn thư mục

    func presentPicker(from host: WebViewController) {
        self.host = host
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        host.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            host?.showToast("Không lưu được quyền truy cập thư mục này")
            return
        }
        UserDefaults.standard.set(data, forKey: bookmarkKey)
        afterLink()
    }

    private func afterLink() {
        guard let host else { return }
        let hasOld = read("layouts.json") != nil || read("settings.json") != nil || read("session.enc") != nil
        if hasOld {
            restoreLayoutsAndSettings()
            if read("session.enc") != nil {
                sessionBackupOn = true
                askPassphrase(title: "Khôi phục đăng nhập",
                              message: "Nhập mật khẩu đã đặt khi sao lưu phiên đăng nhập.") { [weak self] pass in
                    guard let pass else { return }
                    self?.restoreSession(pass: pass)
                }
            } else {
                host.showToast("Đã khôi phục bố cục và cài đặt")
            }
        } else {
            exportNow()
            askPassphrase(title: "Lưu phiên đăng nhập?",
                          message: "Đặt mật khẩu để lưu phiên đăng nhập GFN (mã hoá) vào thư mục này, cài lại app khỏi phải đăng nhập. Để trống = không lưu đăng nhập.",
                          confirm: true) { [weak self] pass in
                guard let self else { return }
                if let pass, !pass.isEmpty {
                    Self.keychainSet(pass)
                    self.sessionBackupOn = true
                    self.exportSession()
                    host.showToast("Đã lưu dữ liệu vào “\(self.folderName ?? "thư mục")”")
                } else {
                    self.sessionBackupOn = false
                    host.showToast("Đã lưu bố cục và cài đặt (không lưu đăng nhập)")
                }
            }
        }
    }

    /// Lần đầu mở app (hoặc sau khi cài lại): hỏi một lần xem có muốn khôi phục / bật lưu dữ liệu ngoài app.
    func offerSetupIfNeeded(host: WebViewController) {
        self.host = host
        guard !isLinked, !UserDefaults.standard.bool(forKey: askedKey) else { return }
        UserDefaults.standard.set(true, forKey: askedKey)
        let a = UIAlertController(
            title: "Lưu dữ liệu ngoài app?",
            message: "Chọn một thư mục trong Files (iCloud Drive hoặc trên máy) để lưu bố cục nút, cài đặt và đăng nhập. Gỡ rồi cài lại app, chọn lại thư mục này là khôi phục hết. Nếu đã từng sao lưu, hãy chọn đúng thư mục cũ.",
            preferredStyle: .alert
        )
        a.addAction(UIAlertAction(title: "Để sau", style: .cancel))
        a.addAction(UIAlertAction(title: "Chọn thư mục", style: .default) { [weak self, weak host] _ in
            guard let self, let host else { return }
            self.presentPicker(from: host)
        })
        host.present(a, animated: true)
    }

    // MARK: Xuất

    /// Gom lệnh ghi (bố cục / cài đặt đổi liên tục) rồi ghi một lần sau 1.5 giây.
    func scheduleExport() {
        guard isLinked else { return }
        exportWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.exportNow() }
        exportWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    func exportNow() {
        guard isLinked else { return }
        let layouts = LayoutsFile(current: PadStore.shared.settings, profiles: profiles)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(layouts) { write("layouts.json", d) }

        var pos: [Double]?
        if let a = UserDefaults.standard.array(forKey: "hknow.regionBlob.pos.v1") as? [Double] { pos = a }
        let s = SettingsFile(
            serverZone: ServerStore.current,
            browseMode: UserDefaults.standard.integer(forKey: "gfnweb.browseMode.v1"),
            blobPos: pos
        )
        if let d = try? enc.encode(s) { write("settings.json", d) }
        exportSession()
    }

    // MARK: Nhập

    private func restoreLayoutsAndSettings() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let d = read("layouts.json"), let f = try? dec.decode(LayoutsFile.self, from: d) {
            PadStore.shared.settings = f.current
            PadStore.shared.save()
            if let pd = try? JSONEncoder().encode(f.profiles) { UserDefaults.standard.set(pd, forKey: profilesKey) }
            host?.commitPad()
        }
        if let d = read("settings.json"), let s = try? dec.decode(SettingsFile.self, from: d) {
            ServerStore.current = s.serverZone
            UserDefaults.standard.set(s.browseMode, forKey: "gfnweb.browseMode.v1")
            if let p = s.blobPos { UserDefaults.standard.set(p, forKey: "hknow.regionBlob.pos.v1") }
            host?.installUserScripts()
            host?.regionBlob?.reloadPosition()
        }
    }

    // MARK: Phiên đăng nhập (cookie, mã hoá)

    private static let cookieDomains = ["nvidia", "geforcenow", "nvidiagrid"]

    private func isGFNCookie(_ c: HTTPCookie) -> Bool {
        let d = c.domain.lowercased()
        return Self.cookieDomains.contains { d.contains($0) }
    }

    /// Bắt đầu sao lưu cookie định kỳ (2 phút) và khi app rời nền.
    func startSessionSync() {
        cookieTimer?.invalidate()
        cookieTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in self?.exportSession() }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.exportSession()
        }
    }

    func exportSession() {
        guard isLinked, sessionBackupOn, let pass = Self.keychainGet() else { return }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else { return }
            let list = cookies.filter { self.isGFNCookie($0) }
            guard !list.isEmpty else { return }
            let dtos = list.map(CookieDTO.init).sorted { ($0.domain + $0.name) < ($1.domain + $1.name) }
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard let plain = try? enc.encode(dtos) else { return }
            let h = plain.hashValue
            if h == self.lastCookieHash { return }
            guard let sealed = Self.seal(plain, pass: pass) else { return }
            if self.write("session.enc", sealed) { self.lastCookieHash = h }
        }
    }

    private func restoreSession(pass: String) {
        guard let blob = read("session.enc"), let plain = Self.open(blob, pass: pass) else {
            host?.showToast("Sai mật khẩu hoặc file phiên đăng nhập hỏng")
            return
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let dtos = try? dec.decode([CookieDTO].self, from: plain) else { return }
        Self.keychainSet(pass)
        sessionBackupOn = true
        let store = WKWebsiteDataStore.default().httpCookieStore
        let group = DispatchGroup()
        for d in dtos {
            if let c = d.cookie { group.enter(); store.setCookie(c) { group.leave() } }
        }
        group.notify(queue: .main) { [weak self] in
            self?.host?.showToast("Đã khôi phục đăng nhập, đang tải lại")
            self?.host?.webView.load(URLRequest(url: WebViewController.homeURL))
        }
    }

    /// Khôi phục thủ công từ nút trong bảng (khi đã chọn thư mục).
    func restoreNow() {
        guard isLinked else { return }
        restoreLayoutsAndSettings()
        if read("session.enc") != nil {
            if let pass = Self.keychainGet() {
                restoreSession(pass: pass)
            } else {
                askPassphrase(title: "Khôi phục đăng nhập", message: "Nhập mật khẩu đã đặt khi sao lưu.") { [weak self] p in
                    if let p { self?.restoreSession(pass: p) }
                }
            }
        } else {
            host?.showToast("Đã khôi phục bố cục và cài đặt")
        }
    }

    func attach(host: WebViewController) { self.host = host }

    private func askPassphrase(title: String, message: String, confirm: Bool = false,
                               done: @escaping (String?) -> Void) {
        guard let host else { done(nil); return }
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addTextField { $0.isSecureTextEntry = true; $0.placeholder = "Mật khẩu" }
        a.addAction(UIAlertAction(title: "Bỏ qua", style: .cancel) { _ in done(nil) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { [weak a] _ in
            done(a?.textFields?.first?.text)
        })
        host.present(a, animated: true)
    }

    // MARK: Mã hoá

    private static func derive(_ pass: String, salt: Data) -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        let pw = Array(pass.utf8)
        _ = salt.withUnsafeBytes { sp in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                pw.map { Int8(bitPattern: $0) }, pw.count,
                sp.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 200_000,
                &out, out.count
            )
        }
        return SymmetricKey(data: Data(out))
    }

    private static func seal(_ plain: Data, pass: String) -> Data? {
        var salt = Data(count: 16)
        let rc = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard rc == errSecSuccess else { return nil }
        guard let box = try? AES.GCM.seal(plain, using: derive(pass, salt: salt)), let comb = box.combined else { return nil }
        return salt + comb
    }

    private static func open(_ blob: Data, pass: String) -> Data? {
        guard blob.count > 16 + 28 else { return nil }
        let salt = blob.prefix(16)
        let rest = blob.dropFirst(16)
        guard let box = try? AES.GCM.SealedBox(combined: rest) else { return nil }
        return try? AES.GCM.open(box, using: derive(pass, salt: Data(salt)))
    }

    // MARK: Keychain (nhớ mật khẩu trên máy này)

    private static let kcService = "hknow.vault"

    static func keychainSet(_ pass: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: kcService, kSecAttrAccount as String: "pass"]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(pass.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func keychainGet() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: kcService, kSecAttrAccount as String: "pass",
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
