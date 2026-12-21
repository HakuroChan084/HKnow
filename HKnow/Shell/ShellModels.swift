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
    /// Nhãn: "fav" (đã tim), "own" (đã sở hữu), "g:<thể loại>" (vd "g:action").
    var tags: [String]? = nil
}

/// Một hàng (đầu mục) trên sảnh, vuốt ngang để xem game.
struct LibrarySection: Identifiable {
    let id: String
    let title: String
    let icon: String
    let games: [Game]
    /// Dòng chú thích dưới tiêu đề (vd "Chưa có trong thư viện · mở web GFN").
    var note: String? = nil
}

/// Kho game có cache. Dữ liệu do cầu nối JS bắt từ web client GFN (xem `BridgeScripts`).
final class LibraryStore: ObservableObject {
    @Published private(set) var games: [Game] = []
    @Published private(set) var lastSync: Date?
    /// Lần đồng bộ đầy đủ (vào từng trang thể loại) gần nhất.
    private(set) var lastFull: Date?

    private let fileURL: URL

    private struct Disk: Codable {
        var games: [Game]
        var lastSync: Date?
        var lastFull: Date?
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

    // MARK: - Đổi tên

    /// Tên GFN hiển thị sai (vd nhãn banner) -> tên game thật. Khóa là `key(tên sai)`.
    private static let titleAliases: [String: String] = [
        "newupdate": "Genshin Impact",
    ]

    static func canonicalTitle(_ t: String) -> String { titleAliases[key(t)] ?? t }

    // MARK: - Lọc "không phải game"

    /// Thể loại, cửa hàng, ô khuyến mãi... mà giao diện GFN cũng vẽ như một thẻ game.
    private static let junkKeys: Set<String> = Set((
        "action adventure arcade casual family fightinggame fighting freetoplay indie rpg roleplaying shooter fps " +
        "strategy simulation sports racing puzzle horror survival openworld platformer sandbox stealth moba mmo rhythm " +
        "demo ingameevent epicgamesstore steam ubisoftconnect eaapp ea battlenet gog xbox microsoftstore uplay origin " +
        "allgames new popular recentlyadded recommended favorites favourites mylibrary library stores genres all featured trending"
    ).split(separator: " ").map(String.init))

    static func isJunk(_ title: String) -> Bool {
        let k = key(title)
        if k.count < 2 || junkKeys.contains(k) { return true }
        let t = title.trimmingCharacters(in: .whitespaces)
        if t.range(of: #"^-?\s*\d+\s*%$"#, options: .regularExpression) != nil { return true }
        if t.range(of: #"accounts?\s+connected"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        if t.range(of: #"^\d+\s+of\s+\d+"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return false
    }

    /// "Fighting game" / "Fighting" -> "fighting"; "Free-to-Play" -> "free to play"
    static func canonicalGenre(_ raw: String) -> String {
        var s = raw.lowercased().replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" games", " game"] where s.hasSuffix(suffix) { s = String(s.dropLast(suffix.count)) }
        if s == "role playing" || s == "roleplaying" { s = "rpg" }
        return s
    }

    private static let genreNames: [String: (String, String)] = [
        "action": ("Hành động", "bolt.fill"),
        "adventure": ("Phiêu lưu", "map.fill"),
        "arcade": ("Arcade", "gamecontroller.fill"),
        "casual": ("Giải trí nhẹ", "sparkles"),
        "family": ("Gia đình", "person.2.fill"),
        "fighting": ("Đối kháng", "flame.fill"),
        "free to play": ("Miễn phí", "gift.fill"),
        "indie": ("Indie", "leaf.fill"),
        "rpg": ("Nhập vai", "wand.and.stars"),
        "shooter": ("Bắn súng", "scope"),
        "fps": ("Bắn súng góc nhìn thứ nhất", "scope"),
        "strategy": ("Chiến thuật", "square.grid.3x3.fill"),
        "simulation": ("Mô phỏng", "gearshape.2.fill"),
        "sports": ("Thể thao", "sportscourt.fill"),
        "racing": ("Đua xe", "car.fill"),
        "puzzle": ("Giải đố", "puzzlepiece.fill"),
        "horror": ("Kinh dị", "moon.stars.fill"),
        "survival": ("Sinh tồn", "tent.fill"),
        "open world": ("Thế giới mở", "globe.asia.australia.fill"),
        "platformer": ("Đi cảnh", "figure.walk"),
        "sandbox": ("Sandbox", "cube.fill"),
        "stealth": ("Lén lút", "eye.slash.fill"),
        "moba": ("MOBA", "person.3.fill"),
        "mmo": ("MMO", "network"),
        "rhythm": ("Nhịp điệu", "music.note"),
        "demo": ("Bản Demo", "arrow.down.circle.fill"),
        "in game event": ("Sự kiện trong game", "calendar"),
    ]

    static func genreTitle(_ key: String) -> (title: String, icon: String) {
        if let g = genreNames[key] { return (g.0, g.1) }
        return (key.capitalized, "square.grid.2x2.fill")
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

    /// Đồng bộ đầy đủ (vào từng trang thể loại) khi chưa từng làm hoặc đã quá 7 ngày.
    var needsFullSync: Bool {
        // Bản cũ chỉ quét thư viện (chưa có thể loại nào) -> ép quét đầy đủ lại một lần
        guard let f = lastFull, games.contains(where: { ($0.tags ?? []).contains { $0.hasPrefix("g:") } }) else { return true }
        return Date().timeIntervalSince(f) > 7 * 86400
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
            guard let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawTitle.isEmpty else { continue }
            let title = Self.canonicalTitle(rawTitle)
            let k = Self.key(title)
            if k.count < 2 || Self.isJunk(title) { continue }
            let genreTags = ((item["genres"] as? [String]) ?? []).map { "g:" + Self.canonicalGenre($0) }
            let image = (item["image"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let gid = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let store = (item["store"] as? String).flatMap { $0.isEmpty ? nil : $0 }

            if let i = index[k] {
                var g = games[i]
                if g.imageURL == nil, let image { g.imageURL = image }
                if g.gfnId == nil, let gid { g.gfnId = gid }
                if g.store == nil, let store { g.store = store }
                if !genreTags.isEmpty {
                    var t = g.tags ?? []
                    for x in genreTags where !t.contains(x) { t.append(x) }
                    g.tags = t
                }
                if g != games[i] {
                    games[i] = g
                    changed = true
                }
            } else {
                games.append(Game(id: k, gfnId: gid, title: title, imageURL: image, store: store,
                                  firstSeen: Date(), baseline: baseline,
                                  tags: genreTags.isEmpty ? nil : genreTags))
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

    /// Gắn nhãn cho các game thấy được khi vào một trang (thể loại / yêu thích / đã sở hữu).
    /// `replace` = bỏ nhãn khỏi các game không còn trong trang (dùng cho yêu thích, đã sở hữu).
    func applyTag(_ rawTag: String, titles: [String], replace: Bool) {
        var tag = rawTag
        if tag.hasPrefix("g:") { tag = "g:" + Self.canonicalGenre(String(tag.dropFirst(2))) }
        let keys = Set(titles.map { Self.key(Self.canonicalTitle($0)) })
        var changed = false
        for i in games.indices {
            var t = games[i].tags ?? []
            let has = t.contains(tag)
            if keys.contains(games[i].id) {
                if !has { t.append(tag); games[i].tags = t; changed = true }
            } else if replace && has {
                t.removeAll { $0 == tag }
                games[i].tags = t.isEmpty ? nil : t
                changed = true
            }
        }
        if changed { save() }
    }

    // MARK: - Sở hữu / chơi được

    /// Đã đồng bộ mục "My Library" của GFN (có ít nhất một game gắn nhãn "own").
    var hasOwnership: Bool { games.contains { ($0.tags ?? []).contains("own") } }

    func isOwned(_ g: Game) -> Bool { (g.tags ?? []).contains("own") }

    /// Chơi thẳng trong app: đã sở hữu, hoặc game miễn phí / demo (không cần mua).
    /// Chưa đồng bộ thư viện thì cho chơi hết, tránh chặn nhầm.
    func isPlayable(_ g: Game) -> Bool {
        guard hasOwnership else { return true }
        let t = g.tags ?? []
        return t.contains("own") || t.contains("g:free to play") || t.contains("g:demo")
    }

    /// Các đầu mục hiện trên sảnh.
    func sections(running: Game?) -> [LibrarySection] {
        var out: [LibrarySection] = []
        if let r = running {
            out.append(LibrarySection(id: "running", title: "Đang chơi", icon: "play.circle.fill", games: [r]))
        }
        let fav = games.filter { ($0.tags ?? []).contains("fav") }
        if !fav.isEmpty { out.append(LibrarySection(id: "fav", title: "Game yêu thích", icon: "heart.fill", games: fav)) }
        let own = games.filter { isOwned($0) }
        if !own.isEmpty {
            // Ngay đầu sảnh, trước cả yêu thích: những game tài khoản đang sở hữu
            let at = out.firstIndex { $0.id == "fav" } ?? out.count
            out.insert(LibrarySection(id: "own", title: "Game của bạn", icon: "checkmark.seal.fill", games: own,
                                      note: "Đã sở hữu · chơi ngay"), at: at)
        }
        let fresh = newThisWeek
        if !fresh.isEmpty { out.append(LibrarySection(id: "new", title: "Mới từ thứ Năm", icon: "sparkles", games: fresh)) }

        // Phần còn lại: game chưa sở hữu (đã có ở mục trên thì không lặp lại)
        let owning = hasOwnership
        let pool = owning ? games.filter { !isOwned($0) } : games
        let belowNote: String? = owning ? "Chưa có trong thư viện · bấm để mở web GFN" : nil

        var byGenre: [String: [Game]] = [:]
        for g in pool {
            for t in g.tags ?? [] where t.hasPrefix("g:") { byGenre[String(t.dropFirst(2)), default: []].append(g) }
        }
        let ordered = byGenre.sorted { a, b in
            a.value.count != b.value.count ? a.value.count > b.value.count : a.key < b.key
        }
        for (key, list) in ordered {
            let meta = Self.genreTitle(key)
            out.append(LibrarySection(id: "g:" + key, title: meta.title, icon: meta.icon, games: list, note: belowNote))
        }
        if !byGenre.isEmpty {
            let rest = pool.filter { g in !(g.tags ?? []).contains { $0.hasPrefix("g:") } }
            if !rest.isEmpty { out.append(LibrarySection(id: "other", title: "Khác", icon: "square.grid.2x2.fill", games: rest, note: belowNote)) }
        }
        return out
    }

    func markSynced(full: Bool = false) {
        lastSync = Date()
        if full { lastFull = Date() }
        save()
    }

    func clear() {
        games = []
        lastSync = nil
        lastFull = nil
        save()
    }

    // MARK: - Lưu / nạp

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let disk = try? JSONDecoder().decode(Disk.self, from: data) else { return }
        games = disk.games
        lastSync = disk.lastSync
        lastFull = disk.lastFull
        // Dọn các thẻ "không phải game" đã lỡ lưu từ bản cũ
        let before = games.count
        games.removeAll { Self.isJunk($0.title) }
        var changed = games.count != before

        // Đổi tên các thẻ lưu từ bản cũ (vd "New update" -> "Genshin Impact"), gộp nếu đã có thẻ đúng tên
        for i in games.indices.reversed() {
            let fixed = Self.canonicalTitle(games[i].title)
            guard fixed != games[i].title else { continue }
            let nk = Self.key(fixed)
            if let j = games.firstIndex(where: { $0.id == nk && $0.id != games[i].id }) {
                if games[j].imageURL == nil { games[j].imageURL = games[i].imageURL }
                var t = games[j].tags ?? []
                for x in games[i].tags ?? [] where !t.contains(x) { t.append(x) }
                games[j].tags = t.isEmpty ? nil : t
                games.remove(at: i)
            } else {
                games[i].title = fixed
                games[i].id = nk
            }
            changed = true
        }
        if changed {
            games.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            save()
        }
    }

    private func save() {
        let disk = Disk(games: games, lastSync: lastSync, lastFull: lastFull)
        if let data = try? JSONEncoder().encode(disk) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
