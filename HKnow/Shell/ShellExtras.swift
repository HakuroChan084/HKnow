import SwiftUI
import UIKit
import PhotosUI

private let extraGreen = Color(red: 0.463, green: 0.725, blue: 0.0)

// MARK: - Nền tuỳ chỉnh

/// Ảnh nền do người dùng chọn cho sảnh HKnow (lưu trong Application Support, không gửi đi đâu).
final class BackgroundStore: ObservableObject {
    static let shared = BackgroundStore()

    @Published private(set) var image: UIImage?
    /// 0...0.85: độ tối phủ lên ảnh để chữ dễ đọc
    @Published var dim: Double { didSet { UserDefaults.standard.set(dim, forKey: "hknow.bg.dim") } }
    /// 0...30: độ mờ của ảnh nền
    @Published var blur: Double { didSet { UserDefaults.standard.set(blur, forKey: "hknow.bg.blur") } }
    /// Hiện thêm ảnh mờ của game đang chọn phía trên nền
    @Published var followGame: Bool { didSet { UserDefaults.standard.set(followGame, forKey: "hknow.bg.follow") } }

    private let fileURL: URL

    private init() {
        let d = UserDefaults.standard
        dim = d.object(forKey: "hknow.bg.dim") as? Double ?? 0.35
        blur = d.object(forKey: "hknow.bg.blur") as? Double ?? 0
        followGame = d.object(forKey: "hknow.bg.follow") as? Bool ?? true
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("hknow-background.jpg")
        if let data = try? Data(contentsOf: fileURL) { image = UIImage(data: data) }
    }

    /// Nhận dữ liệu ảnh gốc, thu nhỏ còn tối đa 1800px rồi lưu.
    func set(data: Data) {
        guard let src = UIImage(data: data) else { return }
        let maxSide: CGFloat = 1800
        let scale = min(1, maxSide / max(src.size.width, src.size.height))
        let size = CGSize(width: src.size.width * scale, height: src.size.height * scale)
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            src.draw(in: CGRect(origin: .zero, size: size))
        }
        if let jpg = small.jpegData(compressionQuality: 0.85) {
            try? jpg.write(to: fileURL, options: .atomic)
            DispatchQueue.main.async { self.image = small }
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: fileURL)
        image = nil
    }
}

/// Lớp nền chung của các màn: ảnh người dùng chọn (nếu có), không thì nền gradient mặc định.
struct HKCustomBackdrop: View {
    @ObservedObject private var bg = BackgroundStore.shared

    var body: some View {
        ZStack {
            if let img = bg.image {
                Color.black
                Color.clear
                    .overlay(Image(uiImage: img).resizable().scaledToFill())
                    .clipped()
                    .blur(radius: bg.blur)
                Color.black.opacity(bg.dim)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Thẻ "Hình nền HKnow" trong Cài đặt.
struct BackgroundSettingsCard: View {
    @ObservedObject private var bg = BackgroundStore.shared
    @State private var pick: PhotosPickerItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Hình nền HKnow").font(.footnote.weight(.bold)).foregroundColor(extraGreen)

            if let img = bg.image {
                Color.clear
                    .frame(height: 120)
                    .overlay(Image(uiImage: img).resizable().scaledToFill())
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            HStack(spacing: 10) {
                PhotosPicker(selection: $pick, matching: .images) {
                    Label(bg.image == nil ? "Chọn ảnh nền" : "Đổi ảnh nền", systemImage: "photo.on.rectangle")
                        .foregroundColor(.white)
                }
                Spacer()
                if bg.image != nil {
                    Button(role: .destructive) { bg.remove() } label: {
                        Label("Xoá", systemImage: "trash")
                    }
                }
            }

            if bg.image != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Độ tối").font(.caption).foregroundColor(.white.opacity(0.6))
                    Slider(value: $bg.dim, in: 0...0.85).tint(extraGreen)
                    Text("Độ mờ").font(.caption).foregroundColor(.white.opacity(0.6))
                    Slider(value: $bg.blur, in: 0...30).tint(extraGreen)
                }
            }
            Toggle("Hiện ảnh mờ của game đang chọn", isOn: $bg.followGame)
                .tint(extraGreen)
                .foregroundColor(.white)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hkGlass(cornerRadius: 22)
        .onChange(of: pick) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    BackgroundStore.shared.set(data: data)
                }
                await MainActor.run { pick = nil }
            }
        }
    }
}

// MARK: - Danh mục

struct HKCategory: Identifiable, Hashable {
    let id: String          // "all", "own", "fav", "new", "g:<thể loại>"
    let title: String
    let icon: String
    let count: Int
}

extension LibraryStore {
    func games(in category: String) -> [Game] {
        switch category {
        case "own": return games.filter { isOwned($0) }
        case "fav": return games.filter { ($0.tags ?? []).contains("fav") }
        case "new": return newThisWeek
        case "all": return games
        default: return games.filter { ($0.tags ?? []).contains(category) }
        }
    }

    /// Chip danh mục: Tất cả, Của tôi, Yêu thích, Mới, rồi các thể loại (chỉ hiện mục có game).
    func categories() -> [HKCategory] {
        var out = [HKCategory(id: "all", title: "Tất cả", icon: "square.grid.2x2.fill", count: games.count)]
        let fixed: [(String, String, String)] = [
            ("own", "Của tôi", "checkmark.seal.fill"),
            ("fav", "Yêu thích", "heart.fill"),
            ("new", "Mới", "sparkles"),
        ]
        for (id, title, icon) in fixed {
            let n = games(in: id).count
            if n > 0 { out.append(HKCategory(id: id, title: title, icon: icon, count: n)) }
        }
        var byGenre: [String: Int] = [:]
        for g in games {
            for t in g.tags ?? [] where t.hasPrefix("g:") { byGenre[t, default: 0] += 1 }
        }
        for (key, n) in byGenre.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }) {
            let meta = Self.genreTitle(String(key.dropFirst(2)))
            out.append(HKCategory(id: key, title: meta.title, icon: meta.icon, count: n))
        }
        return out
    }
}

struct CategoryBar: View {
    let categories: [HKCategory]
    @Binding var selected: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories) { c in
                    let on = c.id == selected
                    Button { selected = c.id } label: {
                        HStack(spacing: 5) {
                            Image(systemName: c.icon).font(.system(size: 12, weight: .semibold))
                            Text(c.title).font(.subheadline.weight(.semibold))
                            Text("\(c.count)").font(.caption.weight(.bold)).opacity(0.6)
                        }
                        .foregroundColor(on ? .black : .white)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(on ? AnyShapeStyle(extraGreen) : AnyShapeStyle(Color.white.opacity(0.14)), in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}
