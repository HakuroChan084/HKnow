import UIKit
import WebKit

// MARK: - Nút nổi đổi vùng server (kéo đi khắp màn hình, nhớ vị trí và vùng đã chọn)

final class RegionBlobView: UIView {
    var onTap: (() -> Void)?
    private let icon = UIImageView()
    private let label = UILabel()
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private static let posKey = "hknow.regionBlob.pos.v1"
    /// Vị trí tâm theo tỉ lệ khung nhìn (0...1); nil = chỗ mặc định (góc trên bên trái)
    private var norm: CGPoint?
    private var dragStartCenter = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 46, height: 46))
        layer.cornerRadius = 23
        layer.masksToBounds = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)

        blur.frame = bounds
        blur.layer.cornerRadius = 23
        blur.layer.masksToBounds = true
        blur.layer.borderWidth = 1
        blur.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        blur.isUserInteractionEnabled = false
        addSubview(blur)

        icon.image = UIImage(systemName: "globe.asia.australia.fill",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        icon.frame = CGRect(x: 0, y: 6, width: 46, height: 20)
        addSubview(icon)

        label.font = .systemFont(ofSize: 9, weight: .bold)
        label.textColor = UIColor(red: 0.463, green: 0.725, blue: 0, alpha: 1)
        label.textAlignment = .center
        label.frame = CGRect(x: 0, y: 28, width: 46, height: 12)
        addSubview(label)

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)

        if let a = UserDefaults.standard.array(forKey: Self.posKey) as? [Double], a.count == 2 {
            norm = CGPoint(x: a[0], y: a[1])
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Chữ nhỏ dưới biểu tượng: mã thành phố của zone đang chọn (NP-TYO-01 → TYO), "AUTO" nếu để tự động.
    func refresh() {
        let z = ServerStore.current
        if z.isEmpty {
            label.text = "AUTO"
        } else {
            let parts = z.split(separator: "-")
            label.text = parts.count >= 2 ? String(parts[1]) : z
        }
    }

    @objc private func tapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onTap?()
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard let sv = superview else { return }
        switch g.state {
        case .began:
            dragStartCenter = center
            UIView.animate(withDuration: 0.12) { self.transform = CGAffineTransform(scaleX: 1.12, y: 1.12) }
        case .changed:
            let t = g.translation(in: sv)
            center = clamp(CGPoint(x: dragStartCenter.x + t.x, y: dragStartCenter.y + t.y), in: sv)
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.15) { self.transform = .identity }
            if sv.bounds.width > 0, sv.bounds.height > 0 {
                norm = CGPoint(x: center.x / sv.bounds.width, y: center.y / sv.bounds.height)
                UserDefaults.standard.set([Double(norm!.x), Double(norm!.y)], forKey: Self.posKey)
            }
        default:
            break
        }
    }

    private func clamp(_ p: CGPoint, in sv: UIView) -> CGPoint {
        let m = sv.safeAreaInsets
        let r: CGFloat = 23 + 4
        return CGPoint(
            x: min(max(p.x, r + m.left), sv.bounds.width - r - m.right),
            y: min(max(p.y, r + m.top), sv.bounds.height - r - m.bottom)
        )
    }

    /// Đọc lại vị trí đã lưu (sau khi khôi phục từ thư mục dữ liệu).
    func reloadPosition() {
        if let a = UserDefaults.standard.array(forKey: Self.posKey) as? [Double], a.count == 2 {
            norm = CGPoint(x: a[0], y: a[1])
        }
        place()
    }

    /// Gọi mỗi lần bố cục thay đổi (xoay màn hình...) để giữ nút trong khung nhìn.
    func place() {
        guard let sv = superview, sv.bounds.width > 0 else { return }
        let m = sv.safeAreaInsets
        let p = norm.map { CGPoint(x: $0.x * sv.bounds.width, y: $0.y * sv.bounds.height) }
            ?? CGPoint(x: m.left + 12 + 23, y: m.top + 3 + 23 + 50)
        center = clamp(p, in: sv)
    }
}

extension WebViewController {

    func setupRegionBlob() {
        let blob = RegionBlobView(frame: .zero)
        blob.onTap = { [weak self] in self?.presentSettingsPanel() }
        view.addSubview(blob)
        regionBlob = blob
        blob.place()
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.regionBlob?.refresh()
            self?.resetTouchState()
        }
    }

    /// Cập nhật hiện/ẩn các nút nổi theo trạng thái: thanh cài đặt luôn có; nút đổi vùng ẩn khi đang stream
    /// (đổi vùng giữa trận sẽ ngắt phiên). Nút controller thì do applyPadState lo (chỉ hiện khi vào game).
    func updateChrome() {
        guard isViewLoaded else { return }
        topBar.isHidden = false
        regionBlob?.isHidden = isStreaming
        regionBlob?.refresh()
        if let b = regionBlob { view.bringSubviewToFront(b) }
        if isStreaming { /* bàn phím ảo do refreshMenu quyết định */ }
        refreshMenu()
    }

    /// Mở bảng chọn vùng bằng danh sách có sẵn (41 zone), không cần đang ở trang Settings của GFN.
    func presentRegionPickerFromBlob() {
        guard presentedViewController == nil else { return }
        presentRegionPicker()
    }

    /// Khôi phục cảm ứng: nhả hết nút/phím ảo, tắt-bật lại các bộ nhận cử chỉ, thả khoá con trỏ nếu bị kẹt.
    /// Gọi khi một hộp thoại/sheet đóng, khi app hoạt động lại, hoặc khi stream kết thúc.
    func resetTouchState() {
        guard isViewLoaded else { return }
        overlay.reset(notify: true)
        var recognizers: [UIGestureRecognizer] = (view.gestureRecognizers ?? []) + (overlay.gestureRecognizers ?? [])
        recognizers.append(webView.scrollView.panGestureRecognizer)
        for g in recognizers {
            let on = g.isEnabled
            g.isEnabled = false
            g.isEnabled = on
        }
        view.isUserInteractionEnabled = true
        webView.isUserInteractionEnabled = true
        webView.evaluateJavaScript(
            "(function(){try{if(!window.__gfnStreamActive&&document.exitPointerLock)document.exitPointerLock();}catch(e){}})()"
        )
    }
}

extension WebViewController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        resetTouchState()
    }
}
