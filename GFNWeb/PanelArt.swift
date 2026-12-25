import UIKit

/// Ảnh nhân vật trong bảng Setting. Xen kẽ Denia (tóc hồng) và Lily (tóc tím).
/// Ảnh của lần mở kế tiếp được chọn sẵn ngay khi bảng đóng, nên lần mở nào cũng đổi ảnh.
enum PanelArt {
    struct Pic {
        let asset: String
        let name: String
        /// Điểm cần giữ lại khi cắt ảnh cho vừa khung (0...1, gốc ở góc trên trái)
        let focus: CGPoint
    }

    static let denia: [Pic] = [
        Pic(asset: "PanelDenia1", name: "Denia", focus: CGPoint(x: 0.50, y: 0.28)),
        Pic(asset: "PanelDenia2", name: "Denia", focus: CGPoint(x: 0.38, y: 0.40)),
        Pic(asset: "PanelDenia3", name: "Denia", focus: CGPoint(x: 0.50, y: 0.48)),
    ]
    static let lily: [Pic] = [
        Pic(asset: "PanelLily1", name: "Lily", focus: CGPoint(x: 0.45, y: 0.30)),
        Pic(asset: "PanelLily2", name: "Lily", focus: CGPoint(x: 0.45, y: 0.22)),
        Pic(asset: "PanelLily3", name: "Lily", focus: CGPoint(x: 0.45, y: 0.30)),
        Pic(asset: "PanelLily4", name: "Lily", focus: CGPoint(x: 0.45, y: 0.24)),
    ]

    private static let turnKey = "panelArt.turn"      // chẵn = Denia, lẻ = Lily
    private static let deniaKey = "panelArt.denia"
    private static let lilyKey = "panelArt.lily"

    /// Ảnh sẽ hiện ở lần mở bảng này.
    static func current() -> Pic {
        let ud = UserDefaults.standard
        if ud.integer(forKey: turnKey) % 2 == 0 {
            return denia[ud.integer(forKey: deniaKey) % denia.count]
        }
        return lily[ud.integer(forKey: lilyKey) % lily.count]
    }

    /// Gọi khi bảng đóng: chuyển sang nhân vật kia (và ảnh kế của nhân vật vừa hiện).
    static func advance() {
        let ud = UserDefaults.standard
        let turn = ud.integer(forKey: turnKey)
        if turn % 2 == 0 {
            ud.set((ud.integer(forKey: deniaKey) + 1) % denia.count, forKey: deniaKey)
        } else {
            ud.set((ud.integer(forKey: lilyKey) + 1) % lily.count, forKey: lilyKey)
        }
        ud.set(turn + 1, forKey: turnKey)
    }
}

/// Khung ảnh tự cắt theo điểm nhấn (giữ mặt nhân vật trong khung dù khung dọc hay ngang).
final class FocalImageView: UIView {
    private var image: UIImage?
    private var focus = CGPoint(x: 0.5, y: 0.5)

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.masksToBounds = true
        layer.contentsGravity = .resize
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ pic: PanelArt.Pic) {
        image = UIImage(named: pic.asset)
        focus = pic.focus
        layer.contents = image?.cgImage
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let img = image, bounds.width > 1, bounds.height > 1, img.size.height > 0 else { return }
        let ia = img.size.width / img.size.height
        let ba = bounds.width / bounds.height
        var r = CGRect(x: 0, y: 0, width: 1, height: 1)
        if ia > ba {                                   // ảnh rộng hơn khung: cắt hai bên
            let w = ba / ia
            r = CGRect(x: min(max(focus.x - w / 2, 0), 1 - w), y: 0, width: w, height: 1)
        } else {                                       // ảnh cao hơn khung: cắt trên / dưới
            let h = ia / ba
            r = CGRect(x: 0, y: min(max(focus.y - h / 2, 0), 1 - h), width: 1, height: h)
        }
        layer.contentsRect = r
    }
}

/// Dải mờ đen ở đáy ảnh để chữ tên nhân vật đọc rõ.
final class BottomFadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let g = layer as! CAGradientLayer
        g.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.65).cgColor]
        g.startPoint = CGPoint(x: 0.5, y: 0)
        g.endPoint = CGPoint(x: 0.5, y: 1)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
