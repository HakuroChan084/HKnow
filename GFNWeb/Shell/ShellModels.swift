import Foundation

/// Một game trong thư viện GFN (lưu cache trên máy).
struct Game: Codable, Identifiable, Hashable {
    /// Khóa chuẩn hóa từ tiêu đề (chữ thường, bỏ ký tự đặc biệt) để gộp trùng giữa các nguồn.
    var id: String
    /// Mã game của GFN nếu bắt được từ mạng (có thể nil khi chỉ quét từ giao diện).
    var gfnId: String?
    var title: String
    var imageURL: String?
    var store: String?
    var firstSeen: Date
    /// true = game có sẵn từ lần đồng bộ đầu tiên, không tính là "mới".
    var baseline: Bool
}

/// Kho game có cache. Dữ liệu do cầu nối JS bắt từ web client GFN (xem `BridgeScripts`).
final class LibraryStore: ObservableObject {
    @Published private(set) var games: [Game] = []
    @Published private(set) var lastSync: Date?

    private let fileURL: URL

    private struct Disk: Codable {
        var games: [Game]
        var lastSync: Date?
    }

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("hknow-library.json")
        load()
    }

    // MARK: - Chuẩn hóa

    static func key(_ s: String) -> String {
        let scalars = s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    // MARK: - Thứ Năm của GFN

    /// 00:00 của thứ Năm gần nhất (hôm nay nếu hôm nay là thứ Năm). GFN thêm game mới vào mỗi thứ Năm.
    static func lastThursday(from now: Date = Date()) -> Date {
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        let weekday = cal.component(.weekday, from: start)      // 1 = Chủ nhật ... 5 = thứ Năm
        let delta = (weekday - 5 + 7) % 7
        return cal.date(byAdding: .day, value: -delta, to: start) ?? start
    }

    func isNew(_ g: Game) -> Bool {
        !g.baseline && g.firstSeen >= Self.lastThursday()
    }

    var newThisWeek: [Game] {
        games.filter { isNew($0) }
    }

    /// Cần đồng bộ lại khi chưa từng đồng bộ, đã quá 6 giờ, hoặc đã qua một thứ Năm kể từ lần cuối.
    var needsAutoSync: Bool {
        guard let last = lastSync else { return true }
        return Date().timeIntervalSince(last) > 6 * 3600 || last < Self.lastThursday()
    }

    // MARK: - Gộp dữ liệu

    /// Gộp danh sách game do cầu nối gửi về. Trả về số game mới thêm.
    @discardableResult
    func merge(_ raw: [[String: Any]]) -> Int {
        let baseline = (lastSync == nil)       // trước khi đồng bộ xong lần đầu, mọi game đều là "có sẵn"
        var index: [String: Int] = [:]
        for (i, g) in games.enumerated() { index[g.id] = i }
        var added = 0
        var changed = false

        for item in raw {
            guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { continue }
            let k = Self.key(title)
            if k.count < 2 { continue }
            let image = (item["image"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let gid = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let store = (item["store"] as? String).flatMap { $0.isEmpty ? nil : $0 }

            if let i = index[k] {
                var g = games[i]
                if g.imageURL == nil, let image { g.imageURL = image }
                if g.gfnId == nil, let gid { g.gfnId = gid }
                if g.store == nil, let store { g.store = store }
                if g != games[i] {
                    games[i] = g
                    changed = true
                }
            } else {
                games.append(Game(id: k, gfnId: gid, title: title, imageURL: image, store: store,
                                  firstSeen: Date(), baseline: baseline))
                index[k] = games.count - 1
                added += 1
                changed = true
            }
        }
        if changed {
            games.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            save()
        }
        return added
    }

    func markSynced() {
        lastSync = Date()
        save()
    }

    func clear() {
        games = []
        lastSync = nil
        save()
    }

    // MARK: - Lưu / nạp

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let disk = try? JSONDecoder().decode(Disk.self, from: data) else { return }
        games = disk.games
        lastSync = disk.lastSync
    }

    private func save() {
        let disk = Disk(games: games, lastSync: lastSync)
        if let data = try? JSONEncoder().encode(disk) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
