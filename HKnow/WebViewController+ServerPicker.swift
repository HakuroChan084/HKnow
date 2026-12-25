import UIKit
import WebKit

// Bảng chọn Server native (kiểu Apple). Mở khi chạm hàng "Server location" của GFN
// (script `GFNScripts.serverPickerJS` gửi `hkOpenServerPicker`) hoặc từ menu "Đổi Server GFN".
// Danh sách luôn có: gộp (bắt từ network + quét DOM) với danh sách zone có sẵn của app.
extension WebViewController {

    struct PickerZone {
        var zone: String?      // nil = mục chỉ có tên (không biết mã zone)
        var title: String
        var detail: String
        var region: String = ""     // "" = Auto; "Khác" = mục chỉ quét được từ trang GFN
    }

    // MARK: - Nhận tin nhắn

    func handleServerPickerMessage(_ message: WKScriptMessage) {
        if message.name == "hkServerList" { return }   // đã được script cache; chỉ để chẩn đoán
        guard let body = message.body as? [String: Any] else { return }
        let scanned = body["scanned"] as? [[String: Any]] ?? []
        let network = body["network"] as? [[String: Any]] ?? []
        let current = (body["current"] as? String) ?? ""
        let list = Self.mergedZones(network: network, scanned: scanned)
        presentServerPicker(list, currentLabel: current, frame: message.frameInfo)
    }

    // MARK: - Gộp danh sách

    private static func key(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func mergedZones(network: [[String: Any]], scanned: [[String: Any]]) -> [PickerZone] {
        var list = ServerStore.presets.map {
            PickerZone(zone: $0.id, title: $0.title, detail: $0.id, region: $0.region)
        }
        func index(zone: String?, name: String) -> Int? {
            if let z = zone, !z.isEmpty, let i = list.firstIndex(where: { $0.zone == z }) { return i }
            let n = key(name)
            guard n.count >= 3 else { return nil }
            return list.firstIndex { item in
                let t = key(item.title)
                return t == n || t.hasPrefix(n) || n.hasPrefix(t)
            }
        }
        for entry in network + scanned {
            let rawName = (entry["name"] as? String) ?? ""
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let zone = ServerStore.normalize((entry["zoneId"] as? String) ?? "").flatMap { $0.isEmpty ? nil : $0 }
            let ping = (entry["detail"] as? String) ?? ""
            if name.count > 40 || (name.isEmpty && zone == nil) { continue }
            if let i = index(zone: zone, name: name) {
                if !ping.isEmpty { list[i].detail = [list[i].zone ?? "", ping].filter { !$0.isEmpty }.joined(separator: " · ") }
            } else {
                list.append(PickerZone(
                    zone: zone, title: name.isEmpty ? (zone ?? "") : name,
                    detail: [zone ?? "", ping].filter { !$0.isEmpty }.joined(separator: " · "),
                    region: "Khác"
                ))
            }
        }
        return list
    }

    // MARK: - Hiện bảng chọn

    private func presentServerPicker(_ list: [PickerZone], currentLabel: String, frame: WKFrameInfo?) {
        guard presentedViewController == nil else { return }
        let cur = ServerStore.current
        let sheet = UIAlertController(
            title: "Server location",
            message: currentLabel.isEmpty ? nil : "Hiện tại: \(currentLabel)",
            preferredStyle: .actionSheet
        )
        // Cấp 1: Auto + từng khu vực
        for z in list where z.region.isEmpty {
            let text = (z.zone == cur ? "✓ " : "") + z.title
            sheet.addAction(UIAlertAction(title: text, style: .default) { [weak self] _ in
                self?.applyPickedServer(z, frame: frame)
            })
        }
        for region in ServerStore.regions + ["Khác"] {
            let items = list.filter { $0.region == region }
            if items.isEmpty { continue }
            let hasCur = items.contains { $0.zone != nil && $0.zone == cur }
            sheet.addAction(UIAlertAction(title: "\(hasCur ? "✓ " : "")\(region) (\(items.count))", style: .default) { [weak self] _ in
                self?.presentRegionPicker(region, items: items, all: list, currentLabel: currentLabel, frame: frame)
            })
        }
        sheet.addAction(UIAlertAction(title: "Nhập mã zone khác…", style: .default) { [weak self] _ in
            self?.askCustomZone()
        })
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        anchorPopover(sheet)
        present(sheet, animated: true)
    }

    /// Cấp 2: các máy chủ trong một khu vực.
    private func presentRegionPicker(_ region: String, items: [PickerZone], all: [PickerZone],
                                     currentLabel: String, frame: WKFrameInfo?) {
        guard presentedViewController == nil else { return }
        let cur = ServerStore.current
        let sheet = UIAlertController(title: region, message: nil, preferredStyle: .actionSheet)
        for z in items {
            var text = z.title
            if !z.detail.isEmpty { text += "  ·  \(z.detail)" }
            if let id = z.zone, id == cur { text = "✓ " + text }
            sheet.addAction(UIAlertAction(title: text, style: .default) { [weak self] _ in
                self?.applyPickedServer(z, frame: frame)
            })
        }
        sheet.addAction(UIAlertAction(title: "‹ Quay lại", style: .default) { [weak self] _ in
            self?.presentServerPicker(all, currentLabel: currentLabel, frame: frame)
        })
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        anchorPopover(sheet)
        present(sheet, animated: true)
    }

    private func anchorPopover(_ sheet: UIAlertController) {
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
    }

    // MARK: - Gửi lựa chọn về GFN

    private static func js(_ s: String?) -> String {
        guard let s else { return "null" }
        guard let d = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed]),
              let out = String(data: d, encoding: .utf8) else { return "null" }
        return out
    }

    func applyPickedServer(_ z: PickerZone, frame: WKFrameInfo?) {
        if let zone = z.zone {
            ServerStore.current = zone        // nhớ vùng cho các lần tải trang sau
            installUserScripts()
        }
        refreshMenu()
        regionBlob?.refresh()
        let zoneJS = Self.js(z.zone)
        // Khung nhỏ (nếu hàng nằm trong iframe) cũng cần cập nhật khung chính, nơi GFN tạo phiên stream
        if let zone = z.zone, let f = frame, !f.isMainFrame {
            webView.evaluateJavaScript("window.__hkSetZone&&window.__hkSetZone(\(Self.js(zone)))")
        }
        let call = "window.__hkApplyServer?window.__hkApplyServer(\(zoneJS),\(Self.js(z.title))):null"
        webView.evaluateJavaScript(call, in: frame, in: .page) { [weak self] _ in
            self?.showToast("Đã chuyển vùng sang: \(z.title)")
        }
    }

    /// Bảng chọn vùng dùng danh sách có sẵn (nút nổi đổi vùng).
    func presentRegionPicker() {
        presentServerPicker(Self.mergedZones(network: [], scanned: []), currentLabel: ServerStore.current, frame: nil)
    }

    /// Mở bảng chọn từ menu app (không cần đang ở trang Settings).
    func openServerPickerFromMenu() {
        webView.evaluateJavaScript("window.__hkOpenNativePicker?window.__hkOpenNativePicker():null") { [weak self] result, _ in
            guard let self else { return }
            if result == nil || result is NSNull {   // trang chưa nạp script (không phải GFN)
                self.presentServerPicker(Self.mergedZones(network: [], scanned: []), currentLabel: "", frame: nil)
            }
        }
    }
}
