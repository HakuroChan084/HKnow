import UIKit
import WebKit

/// Khung phủ toàn màn hình chứa cửa sổ popup do trang GFN mở (`window.open`), có nút "Đóng" ở trên.
final class PopupContainerView: UIView {
    let web: WKWebView
    private let onClose: () -> Void

    init(web: WKWebView, onClose: @escaping () -> Void) {
        self.web = web
        self.onClose = onClose
        super.init(frame: .zero)
        backgroundColor = .black

        let bar = UIView()
        bar.backgroundColor = UIColor(white: 0.08, alpha: 1)
        bar.translatesAutoresizingMaskIntoConstraints = false

        var cfg = UIButton.Configuration.filled()
        cfg.title = "Đóng"
        cfg.image = UIImage(systemName: "xmark")
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        let close = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in self?.onClose() })
        close.translatesAutoresizingMaskIntoConstraints = false

        web.translatesAutoresizingMaskIntoConstraints = false
        addSubview(web)
        addSubview(bar)
        bar.addSubview(close)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 48),
            close.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -12),
            close.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -6),
            web.topAnchor.constraint(equalTo: bar.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: leadingAnchor),
            web.trailingAnchor.constraint(equalTo: trailingAnchor),
            web.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
