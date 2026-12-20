import UIKit
import WebKit

/// Vùng server GFN đang chọn (lưu bền). Chuỗi rỗng = Auto (để GFN tự chọn).
enum ServerStore {
    private static let key = "gfnweb.serverZone.v1"

    struct Zone { let id: String; let title: String }

    static let presets: [Zone] = [
        Zone(id: "",            title: "Auto"),
        Zone(id: "NP-TYO-01",   title: "Japan"),
        Zone(id: "NP-TPE-01",   title: "Taiwan"),
        Zone(id: "NP-SEL-01",   title: "Korea"),
        Zone(id: "NP-SIN-01",   title: "Singapore"),
        Zone(id: "NP-SJC-01",   title: "US West"),
        Zone(id: "NP-DAL-01",   title: "US Central"),
        Zone(id: "NP-ASH-01",   title: "US East"),
        Zone(id: "NP-FRA-01",   title: "EU Central"),
        Zone(id: "NP-LON-01",   title: "EU West"),
    ]

    static var current: String {
        get { UserDefaults.standard.string(forKey: key) ?? "" }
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
        items += ServerStore.presets.map { z -> UIMenuElement in
            return UIAction(title: z.title, subtitle: z.id.isEmpty ? nil : z.id,
                     state: z.id == cur ? .on : .off) { [weak self] _ in
                self?.selectServer(z.id)
            }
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
                                  message: "Ví dụ: NP-TYO-01 (Tokyo), NP-SEL-01…\nĐể trống hoặc 'Auto' = tự chọn.",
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
}
