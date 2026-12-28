import SwiftUI
import UIKit

/// Ảnh nhân vật (Denia / Lily xen kẽ mỗi lần mở bảng) dùng lại FocalImageView từ PanelArt.swift
private struct PanelArtView: UIViewRepresentable {
    let pic: PanelArt.Pic
    func makeUIView(context: Context) -> UIView {
        let art = FocalImageView()
        art.layer.cornerRadius = 14
        art.layer.borderWidth = 1
        art.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        art.set(pic)
        let fade = BottomFadeView()
        fade.translatesAutoresizingMaskIntoConstraints = false
        art.addSubview(fade)
        let name = UILabel()
        name.text = pic.name
        name.font = .systemFont(ofSize: 13, weight: .heavy)
        name.textColor = .white
        name.translatesAutoresizingMaskIntoConstraints = false
        art.addSubview(name)
        NSLayoutConstraint.activate([
            fade.leadingAnchor.constraint(equalTo: art.leadingAnchor),
            fade.trailingAnchor.constraint(equalTo: art.trailingAnchor),
            fade.bottomAnchor.constraint(equalTo: art.bottomAnchor),
            fade.heightAnchor.constraint(equalToConstant: 48),
            name.leadingAnchor.constraint(equalTo: art.leadingAnchor, constant: 10),
            name.bottomAnchor.constraint(equalTo: art.bottomAnchor, constant: -8),
        ])
        return art
    }
    func updateUIView(_ v: UIView, context: Context) {}
}

private let panelGreen = Color(red: 0.463, green: 0.725, blue: 0.0)

/// Trạng thái của bảng hai cột mở từ cục tròn. View SwiftUI đọc/ghi qua `host` (WebViewController).
final class BlobPanelModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case server, mode, layout, data
        var id: String { rawValue }
        var title: String {
            switch self {
            case .server: return "Vùng server"
            case .mode: return "Chế độ"
            case .layout: return "Bố cục nút"
            case .data: return "Dữ liệu"
            }
        }
        var icon: String {
            switch self {
            case .server: return "globe.asia.australia.fill"
            case .mode: return "slider.horizontal.3"
            case .layout: return "gamecontroller.fill"
            case .data: return "externaldrive.fill.badge.icloud"
            }
        }
    }

    @Published var tab: Tab = .server
    let pic = PanelArt.current()
    @Published var tick = 0                       // đổi giá trị này để buộc vẽ lại sau khi thao tác
    weak var host: WebViewController?
    var close: () -> Void = {}

    func refresh() { tick += 1 }
}

struct BlobPanelView: View {
    @ObservedObject var model: BlobPanelModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    content
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: 680)
        .frame(height: 410)
        .hkGlass(cornerRadius: 26)
        .id(model.tick)
    }

    // Cột trái: danh mục
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelArtView(pic: model.pic).frame(height: 104)
            ForEach(BlobPanelModel.Tab.allCases) { t in
                let on = model.tab == t
                Button { model.tab = t } label: {
                    HStack(spacing: 8) {
                        Image(systemName: t.icon).frame(width: 22)
                        Text(t.title).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(on ? .black : .white)
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                    .background(on ? AnyShapeStyle(panelGreen) : AnyShapeStyle(Color.white.opacity(0.08)),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            Spacer(minLength: 0)
            Button { model.close() } label: {
                Label("Đóng", systemImage: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
        }
        .padding(12)
        .frame(width: 184)
    }

    // Cột phải: nội dung theo danh mục
    @ViewBuilder private var content: some View {
        switch model.tab {
        case .server: ServerTab(model: model)
        case .mode: ModeTab(model: model)
        case .layout: LayoutTab(model: model)
        case .data: DataTab(model: model)
        }
    }
}

// MARK: - Vùng server

private struct ServerTab: View {
    @ObservedObject var model: BlobPanelModel
    @State private var open: String? = nil

    var body: some View {
        let cur = ServerStore.current
        Text("Vùng hiện tại: \(cur.isEmpty ? "Auto" : cur)")
            .font(.footnote).foregroundColor(.white.opacity(0.6))
        row(title: "Auto", detail: "GFN tự chọn", on: cur.isEmpty) { pick("") }
        ForEach(ServerStore.regions, id: \.self) { region in
            let zones = ServerStore.presets.filter { $0.region == region }
            DisclosureGroup(isExpanded: Binding(get: { open == region }, set: { open = $0 ? region : nil })) {
                VStack(spacing: 6) {
                    ForEach(zones, id: \.id) { z in
                        row(title: z.title, detail: z.id, on: z.id == cur) { pick(z.id) }
                    }
                }
                .padding(.top, 6)
            } label: {
                Text("\(region) (\(zones.count))").font(.subheadline.weight(.bold)).foregroundColor(.white)
            }
            .tint(.white)
        }
    }

    private func pick(_ zone: String) {
        model.host?.selectServer(zone)
        model.close()
    }

    private func row(title: String, detail: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                    if !detail.isEmpty { Text(detail).font(.caption2).foregroundColor(.white.opacity(0.5)) }
                }
                Spacer()
                if on { Image(systemName: "checkmark.circle.fill").foregroundColor(panelGreen) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.white.opacity(on ? 0.16 : 0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

// MARK: - Chế độ

private struct ModeTab: View {
    @ObservedObject var model: BlobPanelModel

    var body: some View {
        let host = model.host
        Text("Trình duyệt").font(.footnote.weight(.bold)).foregroundColor(panelGreen)
        Picker("", selection: Binding(
            get: { host?.browseMode == .mobile ? 1 : 0 },
            set: { host?.browseMode = ($0 == 1) ? .mobile : .desktop; model.refresh() }
        )) {
            Text("Desktop").tag(0)
            Text("Mobile").tag(1)
        }
        .pickerStyle(.segmented)
        Text("Desktop giả máy tính (game ngừng hiện nút cảm ứng). Mobile giữ cảm ứng gốc. Đổi sẽ tải lại trang.")
            .font(.caption).foregroundColor(.white.opacity(0.55))

        Toggle("Nút điều khiển ảo", isOn: Binding(
            get: { PadStore.shared.settings.enabled },
            set: { PadStore.shared.settings.enabled = $0; host?.commitPad(); model.refresh() }
        ))
        .tint(panelGreen).foregroundColor(.white)
        Text("Chỉ hiện khi vào game.").font(.caption).foregroundColor(.white.opacity(0.55))

        Text("Chuột thật / tay cầm").font(.footnote.weight(.bold)).foregroundColor(panelGreen)
        HStack {
            Text("Độ nhạy chuột").foregroundColor(.white).font(.subheadline)
            Slider(value: Binding(
                get: { Double(host?.hardware.sensitivity ?? 1) },
                set: { host?.hardware.sensitivity = CGFloat($0) }
            ), in: 0.2...3).tint(panelGreen)
        }
        Toggle("Chuột bằng cần gạt trái", isOn: Binding(
            get: { host?.hardware.stickMouseEnabled ?? false },
            set: { host?.hardware.stickMouseEnabled = $0; model.refresh() }
        ))
        .tint(panelGreen).foregroundColor(.white)
        Text("Giữ L3 + R3 trong 3 giây để bật/tắt nhanh. Touchpad PS4/PS5 tự làm chuột trong game.")
            .font(.caption).foregroundColor(.white.opacity(0.55))

        Button {
            model.close(); model.host?.presentNative()
        } label: {
            Label("Mở chế độ Native (thử nghiệm)", systemImage: "bolt.horizontal.fill")
                .font(.subheadline.weight(.semibold)).foregroundColor(.black)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(panelGreen, in: Capsule())
        }
        Text("Client gốc, không qua trình duyệt: chuột và bàn phím gửi thẳng tới máy chủ.")
            .font(.caption).foregroundColor(.white.opacity(0.55))

        Text("Kiểu điều khiển").font(.footnote.weight(.bold)).foregroundColor(panelGreen)
        Picker("", selection: Binding(
            get: { host?.controlMode == .mouse ? 1 : 0 },
            set: { host?.setControlMode($0 == 1 ? .mouse : .hud); model.refresh() }
        )) {
            Text("Chiến đấu").tag(0)
            Text("Chuột").tag(1)
        }
        .pickerStyle(.segmented)
    }
}

// MARK: - Bố cục nút (mỗi bộ điều khiển một mục, lưu ra JSON)

private struct LayoutTab: View {
    @ObservedObject var model: BlobPanelModel

    var body: some View {
        let profiles = DataVault.shared.profiles
        Button {
            model.host?.askSaveLayout { model.refresh() }
        } label: {
            Label("Lưu bố cục hiện tại…", systemImage: "square.and.arrow.down")
                .font(.subheadline.weight(.semibold)).foregroundColor(.black)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(panelGreen, in: Capsule())
        }
        Button {
            model.host?.padEditing = true
            model.close()
        } label: {
            Label("Chỉnh sửa bố cục (kéo / thêm nút)", systemImage: "hand.draw")
                .font(.subheadline.weight(.semibold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(Color.white.opacity(0.12), in: Capsule())
        }
        if profiles.isEmpty {
            Text("Chưa có bố cục nào được lưu.").font(.caption).foregroundColor(.white.opacity(0.55))
        }
        ForEach(profiles) { p in
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                    Text("\(p.settings.buttons.count) nút").font(.caption2).foregroundColor(.white.opacity(0.5))
                }
                Spacer()
                Button("Dùng") {
                    PadStore.shared.settings = p.settings
                    PadStore.shared.save()
                    model.host?.commitPad()
                    model.host?.showToast("Đã nạp bố cục “\(p.name)”")
                    model.refresh()
                }
                .foregroundColor(panelGreen)
                Button {
                    DataVault.shared.profiles = DataVault.shared.profiles.filter { $0.id != p.id }
                    model.refresh()
                } label: { Image(systemName: "trash").foregroundColor(.red.opacity(0.85)) }
                .padding(.leading, 10)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

// MARK: - Dữ liệu ngoài app

private struct DataTab: View {
    @ObservedObject var model: BlobPanelModel

    var body: some View {
        let v = DataVault.shared
        HStack(spacing: 8) {
            Image(systemName: v.isLinked ? "checkmark.icloud.fill" : "icloud.slash")
                .foregroundColor(v.isLinked ? panelGreen : .white.opacity(0.6))
            Text(v.isLinked ? "Đang lưu vào: \(v.folderName ?? "…")" : "Chưa chọn thư mục lưu")
                .font(.subheadline.weight(.semibold)).foregroundColor(.white)
        }
        Text("Bố cục nút, cài đặt và phiên đăng nhập được ghi thành file JSON trong thư mục này. Gỡ app rồi cài lại, chọn lại thư mục là khôi phục hết, không cần đăng nhập lại.")
            .font(.caption).foregroundColor(.white.opacity(0.55))

        action("Chọn thư mục lưu", "folder.badge.plus") {
            if let h = model.host { model.close(); v.presentPicker(from: h) }
        }
        if v.isLinked {
            action("Sao lưu ngay", "arrow.up.doc") {
                v.exportNow(); model.host?.showToast("Đã sao lưu"); model.refresh()
            }
            action("Khôi phục từ thư mục", "arrow.down.doc") {
                v.restoreNow(); model.refresh()
            }
            Toggle("Lưu phiên đăng nhập (mã hoá)", isOn: Binding(
                get: { v.sessionBackupOn },
                set: { on in
                    if on && DataVault.keychainGet() == nil {
                        model.host?.showToast("Chọn lại thư mục để đặt mật khẩu mã hoá")
                    } else {
                        v.sessionBackupOn = on
                        if on { v.exportSession() }
                    }
                    model.refresh()
                }
            ))
            .tint(panelGreen).foregroundColor(.white)
        }
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold)).foregroundColor(.white)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(Color.white.opacity(0.12), in: Capsule())
        }
    }
}

// MARK: - Mở / đóng bảng trên WebViewController

extension WebViewController {

    func presentBlobPanel() {
        guard blobPanelHost == nil, presentedViewController == nil else { return }
        let model = BlobPanelModel()
        model.host = self
        model.close = { [weak self] in self?.dismissBlobPanel() }

        let dim = UIControl(frame: view.bounds)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dim.alpha = 0
        dim.addTarget(self, action: #selector(dismissBlobPanelAction), for: .touchUpInside)
        view.addSubview(dim)
        blobPanelDim = dim

        let host = UIHostingController(rootView: BlobPanelView(model: model))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        NSLayoutConstraint.activate([
            host.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            host.view.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            host.view.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            host.view.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            host.view.widthAnchor.constraint(equalToConstant: 680).withPriority(.defaultHigh),
        ])
        host.view.alpha = 0
        host.view.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        blobPanelHost = host
        UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut) {
            dim.alpha = 1
            host.view.alpha = 1
            host.view.transform = .identity
        }
    }

    @objc func dismissBlobPanelAction() { dismissBlobPanel() }

    func dismissBlobPanel() {
        guard let host = blobPanelHost else { return }
        PanelArt.advance()
        let dim = blobPanelDim
        blobPanelHost = nil
        blobPanelDim = nil
        UIView.animate(withDuration: 0.16, animations: {
            dim?.alpha = 0
            host.view.alpha = 0
        }, completion: { _ in
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            dim?.removeFromSuperview()
        })
    }

    /// Hỏi tên rồi lưu bố cục nút hiện tại thành một mục (ghi luôn ra JSON ngoài app nếu đã chọn thư mục).
    func askSaveLayout(done: @escaping () -> Void) {
        let a = UIAlertController(title: "Lưu bố cục", message: "Đặt tên cho bộ điều khiển này (ví dụ tên game).", preferredStyle: .alert)
        a.addTextField { $0.placeholder = "Tên bố cục" }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        a.addAction(UIAlertAction(title: "Lưu", style: .default) { [weak a] _ in
            let name = (a?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            var list = DataVault.shared.profiles
            list.removeAll { $0.name == name }
            list.append(LayoutProfile(name: name, settings: PadStore.shared.settings))
            DataVault.shared.profiles = list
            done()
        })
        present(a, animated: true)
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ p: UILayoutPriority) -> NSLayoutConstraint { priority = p; return self }
}
