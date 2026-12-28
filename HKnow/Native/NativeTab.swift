import SwiftUI
import UIKit

/// Trạng thái dùng chung của chế độ Native (đăng nhập NVIDIA + danh sách game), sống cùng app để bảng điều khiển hiển thị trực tiếp.
/// Mã Auth / Session / Streaming / Video dựa trên CloudNow (MIT, Owen Selles) – xem LICENSE-CloudNow-MIT.txt.
@MainActor
final class NativeHub {
    static let shared = NativeHub()
    let auth = AuthManager()
    let games = GamesViewModel()
    private var started = false

    /// Gọi khi mở tab Native lần đầu: khôi phục đăng nhập từ Keychain rồi tải danh sách game.
    func start() async {
        guard !started else { return }
        started = true
        await auth.initialize()
        if auth.isAuthenticated { await games.load(authManager: auth) }
    }

    func reload() async {
        if auth.isAuthenticated { await games.load(authManager: auth) }
    }
}

/// Nội dung cột phải khi chọn "Game Native" trong bảng cục tròn.
struct NativeTab: View {
    @ObservedObject var model: BlobPanelModel
    @State private var showAll = false
    @State private var query = ""
    private let hub = NativeHub.shared

    private var list: [GameInfo] {
        let src = showAll ? hub.games.mainGames : hub.games.libraryGames
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? src : src.filter { $0.title.lowercased().contains(q) }
    }

    var body: some View {
        Group {
            if !hub.auth.isAuthenticated {
                loggedOut
            } else {
                library
            }
        }
        .task {
            await hub.start()
            model.refresh()
        }
    }

    private var loggedOut: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stream gốc, không qua trình duyệt: chuột, bàn phím, tay cầm gửi thẳng tới máy chủ.")
                .font(.caption).foregroundColor(.white.opacity(0.6))
            Button {
                model.host?.presentNativeLogin()
            } label: {
                Label("Đăng nhập NVIDIA", systemImage: "person.badge.key.fill")
                    .font(.subheadline.weight(.semibold)).foregroundColor(.black)
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(Color(red: 0.463, green: 0.725, blue: 0), in: Capsule())
            }
            Text("Có thể bị NVIDIA khoá tài khoản (ToS cấm reverse engineering). Dùng tài khoản phụ nếu ngại.")
                .font(.caption2).foregroundColor(.white.opacity(0.45))
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $showAll) {
                Text("Thư viện").tag(false)
                Text("Tất cả").tag(true)
            }
            .pickerStyle(.segmented)
            TextField("Tìm game", text: $query)
                .textFieldStyle(.roundedBorder)
            if hub.games.isLoading && list.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            } else if list.isEmpty {
                Text(hub.games.libraryError ?? hub.games.error ?? "Không có game nào.")
                    .font(.caption).foregroundColor(.white.opacity(0.55))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 12) {
                ForEach(list) { g in
                    Button { model.host?.playNative(g); model.close() } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            AsyncImage(url: URL(string: g.boxArtUrl ?? "")) { img in
                                img.resizable().scaledToFill()
                            } placeholder: {
                                Rectangle().fill(Color.white.opacity(0.08))
                            }
                            .aspectRatio(3.0 / 4.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Text(g.title).font(.caption2.weight(.semibold)).foregroundColor(.white).lineLimit(2)
                        }
                    }
                }
            }
            HStack {
                Button("Tải lại") { Task { await hub.reload(); model.refresh() } }
                Spacer()
                Button("Cài đặt stream") { model.host?.presentNativeSettings() }
                Button("Đăng xuất") {
                    hub.auth.logout(); model.refresh()
                }.foregroundColor(.red.opacity(0.85))
            }
            .font(.caption.weight(.semibold))
        }
    }
}

// MARK: - Mở các màn hình native từ WebViewController

private struct LoginSheet: View {
    let hub = NativeHub.shared
    var onDone: () -> Void
    var body: some View {
        ZStack(alignment: .topTrailing) {
            LoginView()
            Button(action: onDone) {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.white.opacity(0.85)).padding(10)
            }
        }
        .environment(hub.auth)
        .preferredColorScheme(.dark)
        .onChange(of: hub.auth.isAuthenticated) { _, ok in
            if ok { Task { await hub.reload(); onDone() } }
        }
    }
}

private struct StreamHost: View {
    let game: GameInfo
    var onClose: () -> Void
    let hub = NativeHub.shared
    var body: some View {
        StreamView(
            game: game,
            settings: hub.games.streamSettings,
            existingSession: hub.games.activeSessions.first { s in
                game.variants.contains { v in v.appId != nil && v.appId == s.appId }
            },
            directSession: nil,
            onDismiss: onClose,
            onLeave: { g, session in
                hub.games.resumableSession = ResumableSession(game: g, session: session, leftAt: Date())
            }
        )
        .environment(hub.auth)
        .environment(hub.games)
        .preferredColorScheme(.dark)
    }
}

private struct SettingsHost: View {
    let hub = NativeHub.shared
    var onClose: () -> Void
    var body: some View {
        NavigationStack {
            SettingsView()
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Xong", action: onClose) } }
        }
        .environment(hub.auth)
        .environment(hub.games)
        .onDisappear { hub.games.saveSettings() }
    }
}

extension WebViewController {
    func presentNativeLogin() {
        let h = UIHostingController(rootView: LoginSheet(onDone: { [weak self] in self?.dismiss(animated: true) }))
        h.modalPresentationStyle = .fullScreen
        present(h, animated: true)
    }

    func playNative(_ game: GameInfo) {
        let h = UIHostingController(rootView: StreamHost(game: game, onClose: { [weak self] in
            self?.dismiss(animated: true)
        }))
        h.modalPresentationStyle = .fullScreen
        // Ngay khi vào stream: bỏ con trỏ hệ thống để chuột thô gửi thẳng vào game
        present(h, animated: true)
    }

    func presentNativeSettings() {
        dismissBlobPanel()
        let h = UIHostingController(rootView: SettingsHost(onClose: { [weak self] in self?.dismiss(animated: true) }))
        h.modalPresentationStyle = .pageSheet
        present(h, animated: true)
    }
}
