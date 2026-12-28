import SwiftUI

/// Màn hình chính của chế độ Native trên iOS: Thư viện (game sở hữu), Tất cả (catalog) và Cài đặt.
/// Dựa trên bố cục CloudNow (MIT) nhưng dùng lưới cảm ứng thay cho focus engine của tvOS.
struct MainTabView: View {
    @Environment(AuthManager.self) var authManager
    @State private var viewModel = GamesViewModel()
    @State private var gameToPlay: GameInfo?
    @State private var sessionToResume: ActiveSessionInfo? = nil
    @State private var directSessionToResume: SessionInfo? = nil

    var body: some View {
        TabView {
            GameGrid(games: viewModel.libraryGames, empty: viewModel.libraryError ?? "Chưa có game nào trong thư viện.",
                     loading: viewModel.isLoading, onPlay: play)
                .tabItem { Label("Thư viện", systemImage: "books.vertical.fill") }
            GameGrid(games: viewModel.mainGames, empty: viewModel.error ?? "Không tải được danh sách game.",
                     loading: viewModel.isLoading, onPlay: play)
                .tabItem { Label("Tất cả", systemImage: "square.grid.2x2.fill") }
            SettingsView()
                .tabItem { Label("Cài đặt", systemImage: "gearshape.fill") }
        }
        .environment(viewModel)
        .task { await viewModel.load(authManager: authManager) }
        .onChange(of: viewModel.streamSettings) { viewModel.saveSettings() }
        .onChange(of: gameToPlay) { _, new in
            if new == nil {
                directSessionToResume = nil
                Task { await viewModel.refreshActiveSessions(authManager: authManager) }
            }
        }
        .fullScreenCover(item: $gameToPlay) { game in
            StreamView(
                game: game,
                settings: viewModel.streamSettings,
                existingSession: sessionToResume,
                directSession: directSessionToResume,
                onDismiss: {
                    gameToPlay = nil
                    sessionToResume = nil
                },
                onLeave: { leftGame, session in
                    viewModel.resumableSession = ResumableSession(game: leftGame, session: session, leftAt: Date())
                }
            )
            .environment(authManager)
            .environment(viewModel)
        }
    }

    private func play(_ game: GameInfo) {
        directSessionToResume = nil
        sessionToResume = viewModel.activeSessions.first { session in
            game.variants.contains { v in
                guard let appId = v.appId, let sid = session.appId else { return false }
                return appId == sid
            }
        }
        gameToPlay = game
    }
}

private struct GameGrid: View {
    let games: [GameInfo]
    let empty: String
    let loading: Bool
    let onPlay: (GameInfo) -> Void
    @State private var query = ""

    private var shown: [GameInfo] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? games : games.filter { $0.title.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if shown.isEmpty {
                    VStack(spacing: 12) {
                        if loading { ProgressView() }
                        Text(loading ? "Đang tải…" : empty)
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 80).padding(.horizontal, 24)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 14) {
                        ForEach(shown) { g in
                            Button { onPlay(g) } label: { card(g) }.buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                }
            }
            .navigationTitle("GeForce NOW")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Tìm game")
        }
    }

    private func card(_ g: GameInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: URL(string: g.boxArtUrl ?? "")) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(Color.white.opacity(0.08)).overlay(Image(systemName: "gamecontroller").foregroundStyle(.secondary))
            }
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(g.title).font(.caption.weight(.semibold)).lineLimit(2)
        }
    }
}
