import UIKit
import WebKit

/// Vùng server GFN đang chọn (lưu bền). Chuỗi rỗng = Auto (để GFN tự chọn).
enum ServerStore {
    private static let key = "gfnweb.serverZone.v1"

    struct Zone { let id: String; let title: String; let region: String }

    static let regions = ["Châu Á", "Châu Âu", "Bắc Mỹ"]

    /// Cờ quốc gia theo tên zone (emoji nên không tốn dung lượng).
    static func flag(for title: String) -> String {
        let map: [(String, String)] = [
            ("Japan", "🇯🇵"), ("India", "🇮🇳"), ("Netherlands", "🇳🇱"), ("United Kingdom", "🇬🇧"),
            ("France", "🇫🇷"), ("Germany", "🇩🇪"), ("Sweden", "🇸🇪"), ("Poland", "🇵🇱"), ("Bulgaria", "🇧🇬"),
            ("Canada", "🇨🇦"), ("Texas", "🇺🇸"), ("California", "🇺🇸"), ("Oregon", "🇺🇸"), ("Arizona", "🇺🇸"),
            ("Illinois", "🇺🇸"), ("New Jersey", "🇺🇸"), ("Virginia", "🇺🇸"), ("Georgia", "🇺🇸"), ("Florida", "🇺🇸"),
        ]
        return map.first { title.hasPrefix($0.0) }?.1 ?? "🌐"
    }

    private static func zones(_ region: String, _ title: String, _ ids: [String]) -> [Zone] {
        ids.map { Zone(id: $0, title: title, region: region) }
    }

    /// Danh sách zone có sẵn (Auto + 3 khu vực). Mã zone do người dùng cung cấp.
    static let presets: [Zone] = {
        var l: [Zone] = [Zone(id: "", title: "Auto", region: "")]
        // Châu Á
        l += zones("Châu Á", "Japan (Tokyo)", ["NP-TYO-01"])
        l += zones("Châu Á", "India (Mumbai)", ["NP-BOM-01"])
        // Châu Âu
        l += zones("Châu Âu", "Netherlands (Amsterdam)", ["NP-AMS-05", "NP-AMS-06", "NP-AMS-07", "NP-AMS-08"])
        l += zones("Châu Âu", "United Kingdom (London)", ["NP-LON-05", "NP-LON-06", "NP-LON-07", "NP-LON-08"])
        l += zones("Châu Âu", "France (Paris)", ["NP-PAR-04", "NP-PAR-05", "NP-PAR-06", "NP-PAR-07"])
        l += zones("Châu Âu", "Germany (Frankfurt)", ["NP-FRK-06", "NP-FRK-07", "NP-FRK-08"])
        l += zones("Châu Âu", "Sweden (Stockholm)", ["NP-STH-03", "NP-STH-04"])
        l += zones("Châu Âu", "Poland (Warsaw)", ["NP-WAW-01"])
        l += zones("Châu Âu", "Bulgaria (Sofia)", ["NP-SOF-02"])
        // Bắc Mỹ
        l += zones("Bắc Mỹ", "Texas (Dallas)", ["NP-DAL-04", "NP-DAL-05", "NP-DAL-06"])
        l += zones("Bắc Mỹ", "California (San Jose)", ["NP-SJC6-04", "NP-SJC6-06"])
        l += zones("Bắc Mỹ", "California (Los Angeles)", ["NP-LAX-03"])
        l += zones("Bắc Mỹ", "Oregon (Portland)", ["NP-PDX-01"])
        l += zones("Bắc Mỹ", "Arizona (Phoenix)", ["NP-PHX-02"])
        l += zones("Bắc Mỹ", "Illinois (Chicago)", ["NP-CHI-04", "NP-CHI-05"])
        l += zones("Bắc Mỹ", "New Jersey (Newark)", ["NP-NWK-03", "NP-NWK-04"])
        l += zones("Bắc Mỹ", "Virginia (Ashburn)", ["NP-ASH-04"])
        l += zones("Bắc Mỹ", "Georgia (Atlanta)", ["NP-ATL-03", "NP-ATL-04"])
        l += zones("Bắc Mỹ", "Florida (Miami)", ["NP-MIA-03", "NP-MIA-04"])
        l += zones("Bắc Mỹ", "Canada - Ontario (Toronto)", ["NP-YYZ-01"])
        l += zones("Bắc Mỹ", "Canada - Quebec (Montreal)", ["NP-MON-02"])
        return l
    }()

    /// Mã zone của danh sách cũ đã bỏ: nếu máy còn lưu thì quay về Auto.
    private static let removedZones: Set<String> = [
        "NP-TPE-01", "NP-SEL-01", "NP-SIN-01", "NP-SJC-01", "NP-DAL-01", "NP-ASH-01", "NP-FRA-01", "NP-LON-01",
    ]

    static var current: String {
        get {
            let v = UserDefaults.standard.string(forKey: key) ?? ""
            if removedZones.contains(v) {
                UserDefaults.standard.set("", forKey: key)
                return ""
            }
            return v
        }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Mã zone hợp lệ dạng NP-XXX-01 (chữ in hoa). Trả về nil nếu sai định dạng.
    static func normalize(_ raw: String) -> String? {
        let z = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if z.isEmpty || z == "AUTO" { return "" }
        let ok = z.range(of: #"^NP-[A-Z0-9]{2,5}-[0-9]{1,3}$"#, options: .regularExpression) != nil
        return ok ? z : nil
    }
}

// Chọn vùng Server ngay trong menu native, không cần đụng dropdown (hỏng) của GFN.
extension WebViewController {

    func serverMenu() -> UIMenu {
        let cur = ServerStore.current
        let nativePicker = UIAction(title: "Chọn bằng bảng native…", image: UIImage(systemName: "list.bullet.rectangle")) { [weak self] _ in
            self?.openServerPickerFromMenu()
        }
        var items: [UIMenuElement] = [nativePicker]
        if let auto = ServerStore.presets.first(where: { $0.id.isEmpty }) {
            items.append(UIAction(title: auto.title, state: cur.isEmpty ? .on : .off) { [weak self] _ in
                self?.selectServer("")
            })
        }
        for region in ServerStore.regions {
            let zs = ServerStore.presets.filter { $0.region == region }
            let acts: [UIMenuElement] = zs.map { z in
                UIAction(title: z.title, subtitle: z.id, state: z.id == cur ? .on : .off) { [weak self] _ in
                    self?.selectServer(z.id)
                }
            }
            items.append(UIMenu(title: region, image: UIImage(systemName: "globe"), children: acts))
        }
        let isCustom = !ServerStore.presets.contains { $0.id == cur }
        items.append(UIAction(
            title: isCustom ? "Tùy chỉnh: \(cur)" : "Nhập mã zone khác…",
            image: UIImage(systemName: "pencil"),
            state: isCustom ? .on : .off
        ) { [weak self] _ in self?.askCustomZone() })
        items.append(UIAction(
            title: "Xem cấu hình server GFN (gửi dev)",
            image: UIImage(systemName: "doc.text.magnifyingglass")
        ) { [weak self] _ in self?.inspectServerStorage() })
        items.append(UIAction(
            title: "Sao chép nhật ký lỗi (gửi dev)",
            image: UIImage(systemName: "ladybug")
        ) { [weak self] _ in self?.copyDiagLog() })

        let name = ServerStore.presets.first { $0.id == cur }?.title ?? cur
        return UIMenu(title: "Server: \(name)", image: UIImage(systemName: "globe.asia.australia"), children: items)
    }

    func selectServer(_ zone: String) {
        guard zone != ServerStore.current else { return }
        let apply = { [weak self] in
            guard let self else { return }
            ServerStore.current = zone
            self.installUserScripts()     // lần tải sau (kể cả đổi chế độ) vẫn giữ vùng này
            self.refreshMenu()
            let js = "window.__hkSetServer ? window.__hkSetServer('\(zone)') : null"
            self.webView.evaluateJavaScript(js) { [weak self] result, _ in
                guard let self else { return }
                if result == nil || result is NSNull { self.webView.reload() }   // trang không phải GFN: chỉ tải lại
                self.showToast(zone.isEmpty ? "Server: Auto" : "Server: \(zone) — đang tải lại")
            }
        }
        if isStreaming {
            let a = UIAlertController(title: "Đổi vùng server?",
                                      message: "Trang sẽ tải lại và game đang stream sẽ bị thoát.",
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Hủy", style: .cancel))
            a.addAction(UIAlertAction(title: "Đổi", style: .default) { _ in apply() })
            present(a, animated: true)
        } else {
            apply()
        }
    }

    func askCustomZone() {
        let a = UIAlertController(title: "Mã zone GFN",
                                  message: "Ví dụ: NP-TYO-01 (Tokyo), NP-BOM-01 (Mumbai)…\nĐể trống hoặc 'Auto' = tự chọn.",
                                  preferredStyle: .alert)
        a.addTextField { tf in
            tf.placeholder = "NP-XXX-01"
            tf.autocapitalizationType = .allCharacters
            tf.autocorrectionType = .no
            tf.text = ServerStore.current
        }
        a.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        a.addAction(UIAlertAction(title: "Áp dụng", style: .default) { [weak self, weak a] _ in
            guard let self, let raw = a?.textFields?.first?.text else { return }
            if let z = ServerStore.normalize(raw) {
                self.selectServer(z)
            } else {
                self.showToast("Mã zone không hợp lệ (dạng NP-XXX-01)")
            }
        })
        present(a, animated: true)
    }

    /// Đọc localStorage/sessionStorage/cookie (che token) để biết GFN lưu server ở khóa nào.
    func inspectServerStorage() {
        webView.evaluateJavaScript("window.__hkDump ? window.__hkDump() : null") { [weak self] result, _ in
            guard let self else { return }
            let text = (result as? String) ?? "Trang hiện tại chưa nạp script (mở play.geforcenow.com rồi thử lại)."
            UIPasteboard.general.string = text
            let a = UIAlertController(title: "Đã sao chép cấu hình",
                                      message: String(text.prefix(900)) + (text.count > 900 ? "\n…" : ""),
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Chia sẻ", style: .default) { [weak self] _ in
                guard let self else { return }
                let vc = UIActivityViewController(activityItems: [text], applicationActivities: nil)
                vc.popoverPresentationController?.sourceView = self.gearButton
                self.present(vc, animated: true)
            })
            a.addAction(UIAlertAction(title: "Đóng", style: .cancel))
            self.present(a, animated: true)
        }
    }

    /// Nhật ký từ trang GFN (popup, fullscreen, lỗi mạng/JS) + sự kiện app. Bấm PLAY xong mà đứng yên thì mở cái này.
    func copyDiagLog() {
        let head = "HKnow log · streaming=\(isStreaming) mode=\(browseMode) zone=\(ServerStore.current)\n"
        let text = head + (diagLog.isEmpty ? "(chưa có dòng nào)" : diagLog.suffix(120).joined(separator: "\n"))
        UIPasteboard.general.string = text
        let a = UIAlertController(title: "Đã sao chép nhật ký (\(diagLog.count) dòng)",
                                  message: String(text.suffix(700)), preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Chia sẻ", style: .default) { [weak self] _ in
            guard let self else { return }
            let vc = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            vc.popoverPresentationController?.sourceView = self.gearButton
            self.present(vc, animated: true)
        })
        a.addAction(UIAlertAction(title: "Đóng", style: .cancel))
        present(a, animated: true)
    }

    func selectLayoutWidth(_ w: Int) {
        guard w != LayoutStore.width else { return }
        let apply = { [weak self] in
            guard let self else { return }
            LayoutStore.width = w
            self.installUserScripts()
            self.refreshMenu()
            self.showToast("Cỡ giao diện: \(w == 0 ? "Tự động" : String(w)) — đang tải lại")
            self.webView.reload()
        }
        if isStreaming {
            let a = UIAlertController(title: "Đổi cỡ giao diện?",
                                      message: "Trang sẽ tải lại và game đang stream sẽ bị thoát.",
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Hủy", style: .cancel))
            a.addAction(UIAlertAction(title: "Đổi", style: .default) { _ in apply() })
            present(a, animated: true)
        } else {
            apply()
        }
    }

    /// Ô "Công cụ" trong bảng cài đặt: cỡ giao diện (bố cục như màn PC lớn) + sao chép nhật ký lỗi.
    func presentToolsSheet() {
        let sheet = UIAlertController(title: "Công cụ", message: "Đổi cỡ giao diện sẽ tải lại trang.", preferredStyle: .actionSheet)
        for opt in LayoutStore.options {
            let mark = LayoutStore.width == opt.width ? "✓ " : ""
            sheet.addAction(UIAlertAction(title: mark + "Giao diện: " + opt.title, style: .default) { [weak self] _ in
                self?.selectLayoutWidth(opt.width)
            })
        }
        sheet.addAction(UIAlertAction(title: "Sao chép nhật ký lỗi (gửi dev)", style: .default) { [weak self] _ in
            self?.copyDiagLog()
        })
        sheet.addAction(UIAlertAction(title: "Đóng", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        present(sheet, animated: true)
    }
}

// MARK: - Menu thả xuống (dropdown) cho bảng cài đặt

extension WebViewController {
    /// Menu chọn vùng: Auto + 3 khu vực, mỗi quốc gia có cờ; quốc gia nhiều máy chủ thì có menu con.
    func makeServerMenu(onChange: @escaping () -> Void) -> UIMenu {
        let cur = ServerStore.current
        let auto = UIAction(title: "🌐 Auto (GFN tự chọn)", state: cur.isEmpty ? .on : .off) { [weak self] _ in
            self?.selectServer(""); onChange()
        }
        var regionMenus: [UIMenuElement] = []
        let regionIcon = ["Châu Á": "🌏", "Châu Âu": "🌍", "Bắc Mỹ": "🌎"]
        for region in ServerStore.regions {
            let zones = ServerStore.presets.filter { $0.region == region }
            var byTitle: [(String, [ServerStore.Zone])] = []
            for z in zones {
                if let i = byTitle.firstIndex(where: { $0.0 == z.title }) { byTitle[i].1.append(z) } else { byTitle.append((z.title, [z])) }
            }
            let items: [UIMenuElement] = byTitle.map { (title, list) in
                let flag = ServerStore.flag(for: title)
                if list.count == 1 {
                    let z = list[0]
                    return UIAction(title: "\(flag) \(title)", state: z.id == cur ? .on : .off) { [weak self] _ in
                        self?.selectServer(z.id); onChange()
                    }
                }
                let subs = list.map { z in
                    UIAction(title: z.id, state: z.id == cur ? .on : .off) { [weak self] _ in
                        self?.selectServer(z.id); onChange()
                    }
                }
                return UIMenu(title: "\(flag) \(title)", children: subs)
            }
            regionMenus.append(UIMenu(title: "\(regionIcon[region] ?? "🌐") \(region)", children: items))
        }
        return UIMenu(title: "Vùng server", children: [auto] + regionMenus)
    }

    /// Menu công cụ: cỡ giao diện + sao chép nhật ký.
    func makeToolsMenu(onChange: @escaping () -> Void) -> UIMenu {
        let sizes = LayoutStore.options.map { opt in
            UIAction(title: opt.title, state: LayoutStore.width == opt.width ? .on : .off) { [weak self] _ in
                self?.selectLayoutWidth(opt.width); onChange()
            }
        }
        let size = UIMenu(title: "Cỡ giao diện (tải lại trang)", options: .displayInline, children: sizes)
        let log = UIAction(title: "Sao chép nhật ký lỗi", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            self?.copyDiagLog()
        }
        return UIMenu(title: "Công cụ", children: [size, log])
    }
}
