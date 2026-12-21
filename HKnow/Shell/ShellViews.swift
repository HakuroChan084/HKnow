import SwiftUI
import UIKit

// MARK: - Liquid glass (iOS 26+) với phương án dự phòng cho iOS cũ

private let hkGreen = Color(red: 0.463, green: 0.725, blue: 0.0)   // xanh NVIDIA #76B900

struct HKGlass: ViewModifier {
    var cornerRadius: CGFloat
    var interactive: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            )
    }
}

extension View {
    func hkGlass(cornerRadius: CGFloat = 22, interactive: Bool = false) -> some View {
        modifier(HKGlass(cornerRadius: cornerRadius, interactive: interactive))
    }
}

/// Nút chính (Chơi, Đăng nhập...): kính màu xanh NVIDIA.
struct HKPrimaryButton: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glassProminent).tint(hkGreen)
        } else {
            content.buttonStyle(.borderedProminent).tint(hkGreen)
        }
        #else
        content.buttonStyle(.borderedProminent).tint(hkGreen)
        #endif
    }
}

extension View {
    func hkPrimaryButton() -> some View { modifier(HKPrimaryButton()) }
}

/// Nút tròn nhỏ bằng kính.
struct GlassIconButton: View {
    let system: String
    var spinning = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(spinning ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: spinning)
                .hkGlass(cornerRadius: 22, interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// Nền tối có đốm màu mờ để kính có cái để "khúc xạ".
struct HKBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.04, green: 0.07, blue: 0.05), Color(red: 0.05, green: 0.04, blue: 0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(hkGreen.opacity(0.35)).frame(width: 320).blur(radius: 90).offset(x: -140, y: -260)
            Circle().fill(Color.purple.opacity(0.30)).frame(width: 300).blur(radius: 90).offset(x: 160, y: 120)
            Circle().fill(Color.blue.opacity(0.20)).frame(width: 260).blur(radius: 90).offset(x: -120, y: 380)
            HKCustomBackdrop()
        }
        .ignoresSafeArea()
    }
}

// MARK: - Gốc

struct ShellRootView: View {
    @ObservedObject var model: ShellModel
    @ObservedObject var library: LibraryStore

    var body: some View {
        ZStack {
            HKBackdropLayer()
            HomeContent(model: model, library: library)
            if model.phase == .launching || model.phase == .queued {
                QueueOverlay(model: model)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.phase)
        .sheet(item: $model.detail) { game in
            GameDetailSheet(model: model, library: library, game: game)
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsSheet(model: model, library: library)
        }
        .preferredColorScheme(.dark)
    }
}

private struct HKBackdropLayer: View {
    var body: some View { HKBackdrop() }
}

// MARK: - Sảnh (chỉ game đã sở hữu, kiểu PlayStation)

struct HomeContent: View {
    @ObservedObject var model: ShellModel
    @ObservedObject var library: LibraryStore

    @State private var focusedID: String?

    @ObservedObject private var bg = BackgroundStore.shared

    /// Game theo danh mục + ô tìm kiếm; game đang chạy sẵn (Resume) đứng đầu.
    private var shown: [Game] {
        var list = library.games(in: model.category)
        let q = model.query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(q) } }
        guard let r = model.runningGame, let i = list.firstIndex(where: { $0.id == r.id }) else { return list }
        var out = list
        out.insert(out.remove(at: i), at: 0)
        return out
    }

    private var focusedGame: Game? {
        let list = shown
        return list.first { $0.id == focusedID } ?? list.first
    }

    var body: some View {
        let list = shown
        let cats = library.categories()
        ZStack {
            // Nền: ảnh mờ của game đang chọn (có thể tắt trong Cài đặt)
            if bg.followGame, let g = focusedGame {
                Color.clear
                    .overlay(CoverImage(urlString: g.imageURL))
                    .clipped()
                    .blur(radius: 50)
                    .opacity(bg.image == nil ? 0.38 : 0.28)
                    .ignoresSafeArea()
                    .id(g.id)
                    .transition(.opacity)
            }
            LinearGradient(colors: [.clear, Color.black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 12) {
                header
                banner
                if !library.games.isEmpty {
                    searchField
                    CategoryBar(categories: cats, selected: $model.category)
                }
                if list.isEmpty {
                    emptyState
                } else {
                    Spacer(minLength: 0)
                    GameCarousel(model: model, library: library, games: list,
                                 focusedID: Binding(get: { focusedGame?.id }, set: { focusedID = $0 }))
                    Spacer(minLength: 0)
                }
            }
            .padding(.top, 8)
        }
        .animation(.easeInOut(duration: 0.45), value: focusedGame?.id)
        .onChange(of: model.category) { _ in focusedID = nil }
        .onChange(of: model.query) { _ in focusedID = nil }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.white.opacity(0.6))
            TextField("Tìm game", text: $model.query)
                .textFieldStyle(.plain)
                .foregroundColor(.white)
                .disableAutocorrection(true)
                .autocapitalization(.none)
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.5))
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .hkGlass(cornerRadius: 20)
        .padding(.horizontal, 16)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "checkmark.seal").font(.system(size: 44)).foregroundColor(hkGreen)
            Text(library.games.isEmpty ? "Chưa có game nào" : "Không có game trong mục này")
                .font(.title3.weight(.bold)).foregroundColor(.white)
            Text(library.games.isEmpty
                 ? "Đăng nhập rồi bấm nút đồng bộ ở góc trên để quét toàn bộ game của GFN. Muốn nối Steam / Epic… thì vào Cài đặt › Truy cập GFN."
                 : "Thử chọn danh mục khác hoặc đổi từ khoá tìm kiếm.")
                .font(.footnote).foregroundColor(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button { model.showSettings = true } label: {
                Label("Mở Cài đặt", systemImage: "gearshape.fill").fontWeight(.semibold)
            }
            .hkPrimaryButton()
            .controlSize(.large)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text("HKnow")
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                Text("GeForce NOW")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(hkGreen)
            }
            Spacer()
            GlassIconButton(system: "arrow.triangle.2.circlepath", spinning: model.syncing) {
                model.sync()
            }
            GlassIconButton(system: "gearshape.fill") {
                model.showSettings = true
            }
        }
        .padding(.horizontal, 16)
    }


    @ViewBuilder
    private var banner: some View {
        if !model.checkedAuth {
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Đang kiểm tra tài khoản GFN…").font(.footnote).foregroundColor(.white.opacity(0.8))
                Spacer()
            }
            .padding(12)
            .hkGlass(cornerRadius: 18)
            .padding(.horizontal, 16)
        } else if !model.loggedIn {
            VStack(alignment: .leading, spacing: 10) {
                Text("Chưa đăng nhập")
                    .font(.headline).foregroundColor(.white)
                Text("Đăng nhập bằng chính tài khoản NVIDIA / GFN của bạn trên trang đăng nhập chính thức của NVIDIA.")
                    .font(.footnote).foregroundColor(.white.opacity(0.7))
                Button { model.login() } label: {
                    Text("Đăng nhập GFN").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .hkPrimaryButton()
                .controlSize(.large)
            }
            .padding(14)
            .hkGlass(cornerRadius: 20)
            .padding(.horizontal, 16)
        } else if model.syncing {
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text(model.syncStatus.isEmpty ? "Đang đồng bộ game từ GFN…" : model.syncStatus).font(.footnote).foregroundColor(.white.opacity(0.8))
                Spacer()
            }
            .padding(12)
            .hkGlass(cornerRadius: 18)
            .padding(.horizontal, 16)
        } else if let last = library.lastSync {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundColor(hkGreen)
                Text("Đã đồng bộ \(library.games.count) game (\(library.games.filter { library.isOwned($0) }.count) của bạn) ·").font(.footnote).foregroundColor(.white.opacity(0.75))
                Text(last, style: .relative).font(.footnote).foregroundColor(.white.opacity(0.75))
                Text("trước").font(.footnote).foregroundColor(.white.opacity(0.75))
                Spacer()
            }
            .padding(.horizontal, 20)
        }
    }
}

/// Dải game: game được chọn phóng to ở giữa, các game khác nhỏ lại hai bên. Vuốt ngang hoặc chạm để chọn.
struct GameCarousel: View {
    @ObservedObject var model: ShellModel
    @ObservedObject var library: LibraryStore
    let games: [Game]
    @Binding var focusedID: String?

    @GestureState private var drag: CGFloat = 0

    private let w: CGFloat = 150
    private let h: CGFloat = 112
    private let gap: CGFloat = 14
    private let zoom: CGFloat = 1.75

    private var index: Int { games.firstIndex { $0.id == focusedID } ?? 0 }
    private var step: CGFloat { w + gap }
    private var extra: CGFloat { w * (zoom - 1) / 2 }

    var body: some View {
        VStack(spacing: 18) {
            GeometryReader { geo in
                let midX = geo.size.width / 2
                // drag < 0 (vuốt sang trái) => tiến tới game kế tiếp
                let pos = CGFloat(index) - drag / step
                ZStack {
                    ForEach(Array(games.enumerated()), id: \.element.id) { i, g in
                        let d = CGFloat(i) - pos
                        let focus = max(0, 1 - abs(d))                  // 1 = đang chọn, 0 = xa
                        let shift = max(-1, min(1, d)) * (extra + 6)   // chừa chỗ cho game phóng to
                        let scale = 1 + (zoom - 1) * focus
                        if abs(d) < 6 {
                            tile(g, focus: focus)
                                .frame(width: w, height: h)
                                .scaleEffect(scale)
                                .offset(x: d * step + shift)
                                .opacity(0.55 + 0.45 * Double(focus))
                                .zIndex(Double(focus))
                                .onTapGesture { select(i) }
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .position(x: midX, y: geo.size.height / 2)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .updating($drag) { v, state, _ in state = v.translation.width }
                        .onEnded { v in
                            let moved = -(v.predictedEndTranslation.width * 0.5 + v.translation.width * 0.5) / step
                            select(index + Int(moved.rounded()))
                        }
                )
                .animation(.spring(response: 0.42, dampingFraction: 0.82), value: index)
            }
            .frame(height: h * zoom + 24)

            if index < games.count { detail(games[index]) }
        }
    }

    private func select(_ i: Int) {
        let c = max(0, min(games.count - 1, i))
        guard games[c].id != focusedID else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { focusedID = games[c].id }
    }

    private func tile(_ g: Game, focus: CGFloat) -> some View {
        Color.clear
            .overlay(CoverImage(urlString: g.imageURL))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.9 * Double(focus)), lineWidth: 1.5)
            )
            .overlay {
                if model.isRunning(g) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.5))
                        Image(systemName: "play.circle.fill").font(.system(size: 22)).foregroundColor(hkGreen)
                    }
                }
            }
            .shadow(color: .black.opacity(0.55 * Double(focus)), radius: 18 * focus, y: 10 * focus)
    }

    /// Tên game + nút Chơi / Resume cho game đang chọn.
    private func detail(_ g: Game) -> some View {
        VStack(spacing: 12) {
            Text(g.title)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if model.isRunning(g) {
                Text("ĐANG CHƠI · phiên vẫn còn trên máy chủ GFN")
                    .font(.caption.weight(.heavy)).foregroundColor(hkGreen)
            } else if library.isNew(g) {
                Text("MỚI TỪ THỨ NĂM").font(.caption.weight(.heavy)).foregroundColor(hkGreen)
            }
            if library.isPlayable(g) {
                Button {
                    model.play(g, resume: model.isRunning(g))
                } label: {
                    Label(playTitle(g), systemImage: model.isRunning(g) ? "arrow.clockwise.circle.fill" : "play.fill")
                        .font(.headline)
                        .frame(minWidth: 180)
                }
                .hkPrimaryButton()
                .controlSize(.large)
            } else {
                Text("Chưa có trong thư viện của bạn")
                    .font(.caption).foregroundColor(.white.opacity(0.6))
                Button { model.openInWeb(g) } label: {
                    Label("Truy cập web GFN", systemImage: "safari")
                        .font(.headline)
                        .frame(minWidth: 180)
                }
                .hkPrimaryButton()
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 24)
        .id(g.id)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func playTitle(_ g: Game) -> String {
        if !model.loggedIn { return "Đăng nhập để chơi" }
        return model.isRunning(g) ? "Resume" : "Chơi"
    }
}

/// Một đầu mục: tiêu đề + hàng game vuốt ngang.
struct SectionRow: View {
    @ObservedObject var model: ShellModel
    @ObservedObject var library: LibraryStore
    let section: LibrarySection

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: section.icon).foregroundColor(hkGreen)
                Text(section.title)
                    .font(.title3.weight(.bold))
                    .foregroundColor(.white)
                Text("\(section.games.count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white.opacity(0.5))
                Spacer()
            }
            if let note = section.note {
                Text(note)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.55))
                    .padding(.top, -6)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(section.games) { g in
                        GameCard(model: model, library: library, game: g)
                            .frame(width: 170)
                    }
                }
            }
        }
    }
}

struct GameCard: View {
    @ObservedObject var model: ShellModel
    @ObservedObject var library: LibraryStore
    let game: Game

    var body: some View {
        Button { model.detail = game } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .overlay(CoverImage(urlString: game.imageURL))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        if model.isRunning(game) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.55))
                                VStack(spacing: 6) {
                                    Image(systemName: "play.circle.fill").font(.system(size: 28))
                                    Text("ĐANG CHƠI")
                                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                                        .tracking(1)
                                }
                                .foregroundColor(hkGreen)
                            }
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !library.isPlayable(game) {
                            Image(systemName: "safari")
                                .font(.system(size: 12, weight: .bold))
                                .padding(6)
                                .background(Color.black.opacity(0.55), in: Circle())
                                .foregroundColor(.white)
                                .padding(8)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if library.isNew(game) && !model.isRunning(game) {
                            Text("MỚI")
                                .font(.system(size: 10, weight: .heavy))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(hkGreen, in: Capsule())
                                .foregroundColor(.black)
                                .padding(8)
                        }
                    }
                Text(game.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(model.isRunning(game) ? 0.55 : 1)
        }
        .buttonStyle(.plain)
    }
}

struct CoverImage: View {
    let urlString: String?

    var body: some View {
        ZStack {
            Color.white.opacity(0.08)
            if let s = urlString, let url = URL(string: s) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img): img.resizable().scaledToFill()
                    case .failure: Image(systemName: "photo").foregroundColor(.white.opacity(0.4))
                    default: ProgressView().tint(.white)
                    }
                }
            } else {
                Image(systemName: "gamecontroller").font(.title).foregroundColor(.white.opacity(0.35))
            }
        }
    }
}

// MARK: - Chi tiết game

struct GameDetailSheet: View {
    @ObservedObject var model: ShellModel
    @ObservedObject var library: LibraryStore
    let game: Game

    var body: some View {
        ZStack {
            HKBackdrop()
            VStack(alignment: .leading, spacing: 16) {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(CoverImage(urlString: game.imageURL))
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

                Text(game.title)
                    .font(.title2.weight(.bold))
                    .foregroundColor(.white)

                HStack(spacing: 8) {
                    if library.isNew(game) { tag("Mới", filled: true) }
                    if let s = game.store { tag(s, filled: false) }
                }

                Spacer(minLength: 0)

                if !model.loggedIn {
                    Text("Bạn cần đăng nhập GFN trước khi chơi.")
                        .font(.footnote).foregroundColor(.white.opacity(0.7))
                }

                if !library.isPlayable(game) {
                    Text("Game này chưa có trong thư viện của bạn. Mở trang GFN để xem giá, giảm giá hoặc nhận game.")
                        .font(.footnote).foregroundColor(.white.opacity(0.75))
                    Button { model.openInWeb(game) } label: {
                        Label("Truy cập web GFN", systemImage: "safari")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .hkPrimaryButton()
                    .controlSize(.large)
                } else if model.isRunning(game) && model.loggedIn {
                    Text("ĐANG CHƠI — phiên của game này vẫn còn trên máy chủ GFN.")
                        .font(.footnote.weight(.semibold)).foregroundColor(hkGreen)
                    Button { model.play(game, resume: true) } label: {
                        Label("Resume", systemImage: "arrow.clockwise.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .hkPrimaryButton()
                    .controlSize(.large)
                } else {
                    Button { model.play(game) } label: {
                        Label(model.loggedIn ? "Chơi" : "Đăng nhập để chơi", systemImage: "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .hkPrimaryButton()
                    .controlSize(.large)
                }
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private func tag(_ text: String, filled: Bool) -> some View {
        Text(text)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundColor(filled ? .black : .white)
            .background(filled ? AnyShapeStyle(hkGreen) : AnyShapeStyle(Color.white.opacity(0.14)), in: Capsule())
    }
}

// MARK: - Hàng đợi

struct QueueOverlay: View {
    @ObservedObject var model: ShellModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                // Trên: game đang mở
                VStack(spacing: 12) {
                    if let g = model.launching {
                        Color.clear
                            .frame(width: 170, height: 128)
                            .overlay(CoverImage(urlString: g.imageURL))
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        Text(g.title)
                            .font(.headline).foregroundColor(.white)
                            .multilineTextAlignment(.center)
                    }
                    if model.queuePosition == nil {
                        ProgressView().tint(.white).scaleEffect(1.2)
                        Text(model.launchNote)
                            .font(.footnote).foregroundColor(.white.opacity(0.8))
                            .multilineTextAlignment(.center)
                    } else {
                        Text("Đang xếp hàng chờ máy chủ")
                            .font(.footnote).foregroundColor(.white.opacity(0.75))
                    }
                }
                .padding(.horizontal, 24)
                Spacer(minLength: 0)

                // Dưới: số người + thanh %
                if let pos = model.queuePosition {
                    QueueBar(position: pos, progress: model.queueProgress)
                        .padding(.horizontal, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                Button { model.cancelLaunch() } label: {
                    Text("Huỷ").fontWeight(.semibold).padding(.horizontal, 28).padding(.vertical, 11)
                        .foregroundColor(.white)
                        .hkGlass(cornerRadius: 22, interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.top, 14)
                .padding(.bottom, 22)
            }
            .frame(maxWidth: 460)
        }
        .animation(.easeInOut(duration: 0.35), value: model.queuePosition)
    }
}

/// Số người đang chờ phía trước + thanh tiến độ theo %: mỗi người rời hàng thì thanh nhích thêm một chút.
struct QueueBar: View {
    let position: Int
    let progress: Double          // 0...1

    private var ahead: Int { max(position - 1, 0) }
    private var percent: Int { Int((progress * 100).rounded(.down)) }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 2) {
                Text("\(ahead)")
                    .font(.system(size: 54, weight: .heavy, design: .rounded))
                    .foregroundColor(hkGreen)
                    .monospacedDigit()
                Text("người đang chờ trước bạn")
                    .font(.footnote.weight(.medium)).foregroundColor(.white.opacity(0.7))
            }

            VStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.14))
                        Capsule()
                            .fill(LinearGradient(colors: [hkGreen.opacity(0.75), hkGreen],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(geo.size.width * progress, progress > 0 ? 10 : 0))
                            .shadow(color: hkGreen.opacity(0.55), radius: 8)
                    }
                }
                .frame(height: 12)
                HStack {
                    Text("Vị trí #\(position)")
                    Spacer()
                    Text("\(percent)%").monospacedDigit().fontWeight(.bold)
                }
                .font(.caption).foregroundColor(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .hkGlass(cornerRadius: 28)
        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: progress)
        .animation(.easeInOut(duration: 0.3), value: position)
    }
}

// MARK: - Cài đặt

struct SettingsSheet: View {
    @ObservedObject var model: ShellModel
    @ObservedObject var library: LibraryStore
    @State private var confirmClear = false

    var body: some View {
        ZStack {
            HKBackdrop()
            ScrollView {
                VStack(spacing: 14) {
                    HStack {
                        Text("Cài đặt").font(.title2.weight(.bold)).foregroundColor(.white)
                        Spacer()
                        Button("Xong") { model.showSettings = false }
                            .fontWeight(.semibold)
                            .foregroundColor(hkGreen)
                    }
                    .padding(.top, 8)

                    card("GeForce NOW") {
                        Button { model.openGFN() } label: {
                            HStack {
                                Image(systemName: "safari.fill")
                                Text("Truy cập GFN")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .foregroundColor(.white)
                        }
                        Text("Mở web GeForce NOW ngay trong app để mua, nhận game, xem giảm giá, đổi cài đặt tài khoản. Có nút \"Quay lại ứng dụng\" ở dưới màn hình.")
                            .font(.caption).foregroundColor(.white.opacity(0.5))
                    }

                    BackgroundSettingsCard()

                    card("Tài khoản") {
                        HStack {
                            Image(systemName: model.loggedIn ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle.badge.exclamationmark")
                                .foregroundColor(model.loggedIn ? hkGreen : .orange)
                            Text(model.loggedIn ? "Đã đăng nhập GFN" : "Chưa đăng nhập")
                                .foregroundColor(.white)
                            Spacer()
                        }
                        if model.loggedIn {
                            Button(role: .destructive) { model.logout(); model.showSettings = false } label: {
                                Text("Đăng xuất").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button { model.showSettings = false; model.login() } label: {
                                Text("Đăng nhập GFN").frame(maxWidth: .infinity)
                            }
                            .hkPrimaryButton()
                        }
                    }

                    card("Chế độ khi chơi") {
                        modeRow(.desktop,
                                title: "Desktop",
                                detail: "Giả máy tính. Dùng khi game nhận ra cảm ứng và hiện nút cảm ứng của nó, khiến bạn không dùng được chuột.")
                        modeRow(.mobile,
                                title: "Mobile",
                                detail: "Giữ giao diện cảm ứng gốc, không giả PC.")
                        Text("Đổi chế độ sẽ tải lại trang GFN.")
                            .font(.caption).foregroundColor(.white.opacity(0.5))
                    }

                    card("Nút cảm ứng ảo") {
                        Toggle("Bật nút điều khiển ảo", isOn: Binding(
                            get: { model.padEnabled }, set: { model.setPad($0) }))
                        Text("Dùng được ở cả hai chế độ. Chỉnh bố cục nút, bật chế độ chuột bằng cảm ứng và gyro trong cục cài đặt nổi khi đang chơi.")
                            .font(.caption).foregroundColor(.white.opacity(0.5))
                    }
                    .tint(hkGreen)

                    card("Tài khoản game") {
                        Button { model.openConnections() } label: {
                            HStack {
                                Image(systemName: "link.badge.plus")
                                Text("Đăng nhập thêm tài khoản game")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .foregroundColor(.white)
                        }
                        Text("Mở Settings › Connections của GFN ngay trong app để nối Steam, Epic, Ubisoft, GOG, Battle.net… Xong bấm \"Quay lại\" ở dưới màn hình rồi đồng bộ lại.")
                            .font(.caption).foregroundColor(.white.opacity(0.5))
                    }

                    card("Server") {
                        Button { model.openServerPicker() } label: {
                            HStack {
                                Image(systemName: "globe.asia.australia.fill")
                                Text("Chọn vị trí server")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .foregroundColor(.white)
                        }
                    }

                    card("Thư viện game") {
                        row("Số game đã lưu", "\(library.games.count)")
                        if let last = library.lastSync {
                            HStack {
                                Text("Đồng bộ lần cuối").foregroundColor(.white.opacity(0.7))
                                Spacer()
                                Text(last, style: .relative).foregroundColor(.white)
                            }
                        }
                        Button { model.showSettings = false; model.sync() } label: {
                            Text(model.syncing ? "Đang đồng bộ…" : "Đồng bộ ngay").frame(maxWidth: .infinity)
                        }
                        .hkPrimaryButton()
                        .disabled(model.syncing || !model.loggedIn)
                        Button(role: .destructive) { confirmClear = true } label: {
                            Text("Xoá cache game").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        Text("Tự đồng bộ khi mở app, sau 6 giờ, và sau mỗi thứ Năm (GFN Thursday).")
                            .font(.caption).foregroundColor(.white.opacity(0.5))
                    }

                    card("Chẩn đoán") {
                        Button { model.copyDiagnostics() } label: {
                            HStack {
                                Image(systemName: "doc.on.doc")
                                Text("Sao chép nhật ký chẩn đoán")
                                Spacer()
                            }
                            .foregroundColor(.white)
                        }
                        Text("Gửi lại nội dung này nếu danh sách game hoặc hàng đợi không hiện đúng.")
                            .font(.caption).foregroundColor(.white.opacity(0.5))
                    }
                }
                .padding(16)
            }
        }
        .confirmationDialog("Xoá toàn bộ cache game?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Xoá", role: .destructive) { library.clear() }
            Button("Huỷ", role: .cancel) {}
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundColor(.white.opacity(0.7))
            Spacer()
            Text(v).foregroundColor(.white)
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.footnote.weight(.bold)).foregroundColor(hkGreen)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hkGlass(cornerRadius: 22)
    }

    private func modeRow(_ mode: BrowseMode, title: String, detail: String) -> some View {
        Button { model.setBrowse(mode) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: model.browse == mode ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(model.browse == mode ? hkGreen : .white.opacity(0.4))
                    .font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundColor(.white)
                    Text(detail).font(.footnote).foregroundColor(.white.opacity(0.65))
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
    }
}
