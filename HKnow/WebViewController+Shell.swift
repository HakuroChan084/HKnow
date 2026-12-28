import UIKit
import SwiftUI
import WebKit

/// Nối lớp giao diện native (SwiftUI, liquid glass) vào "động cơ" WebView.
/// WebView vẫn là nơi đăng nhập và stream; lớp native nằm đè lên trên khi ở sảnh và biến mất khi vào game.
extension WebViewController {

    static let homeURL = URL(string: "https://play.geforcenow.com")!

    func installShell() {
        let model = ShellModel(engine: self)
        shell = model

        let host = UIHostingController(rootView: ShellRootView(model: model, library: model.library))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Ngay trên WebView, dưới lớp nút ảo và cục cài đặt trong game
        view.insertSubview(host.view, aboveSubview: webView)
        host.didMove(toParent: self)
        shellHost = host

        setupLoginDoneButton()
        setupWebBackButton()
        updateShellVisibility()
    }

    /// Ẩn/hiện lớp native và các nút của động cơ theo trạng thái.
    func updateShellVisibility() {
        guard isViewLoaded else { return }
        guard let shell else {
            // Chế độ web thuần (không có sảnh native): cục Setting luôn hiện, kéo đi đâu cũng được để đổi vùng server;
            // nút chuyển chế độ / nút điều khiển chỉ hiện khi đã vào game.
            topBar.isHidden = false
            topBar.setStreaming(isStreaming)
            if !isStreaming { keyboardButton.isHidden = true }
            refreshMenu()
            return
        }
        shellHost?.view.isHidden = !shell.shellVisible
        // Cục cài đặt nổi (thanh Setting + công tắc Chiến đấu/Chuột) chỉ có khi đang chơi
        let playing = shell.phase == .playing
        topBar.isHidden = !playing
        if !playing {
            dismissSettingsPanel()
            keyboardButton.isHidden = true
        } else {
            refreshMenu()
        }
        loginDoneButton?.isHidden = !shell.showLogin
        if shell.showLogin, let b = loginDoneButton { view.bringSubviewToFront(b) }
        let webBrowsing = shell.showWeb && shell.phase != .playing
        webBackButton?.isHidden = !webBrowsing
        if webBrowsing, let b = webBackButton { view.bringSubviewToFront(b) }
    }

    /// Nút "Xong đăng nhập" hiện trên trang đăng nhập của NVIDIA (để thoát về sảnh nếu không tự nhận).
    func setupLoginDoneButton() {
        var cfg = UIButton.Configuration.filled()
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { cfg = UIButton.Configuration.prominentGlass() }
        #endif
        cfg.title = "Xong đăng nhập"
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)

        let button = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            self?.shell?.loginDone()
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isHidden = true
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
        loginDoneButton = button
    }

    /// Nút "Quay lại ứng dụng" ở dưới màn hình khi đang xem web GFN gốc.
    func setupWebBackButton() {
        var cfg = UIButton.Configuration.filled()
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { cfg = UIButton.Configuration.prominentGlass() }
        #endif
        cfg.title = "Quay lại ứng dụng"
        cfg.image = UIImage(systemName: "chevron.left")
        cfg.imagePadding = 8
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)

        let button = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            self?.shell?.closeWeb()
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isHidden = true
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
        webBackButton = button
    }

    func reloadHome() {
        webView.load(URLRequest(url: Self.homeURL))
    }

    /// Kéo cục cài đặt đi khắp màn hình (giữ trong khung nhìn)
    @objc func dragTopBar(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: view)
        switch g.state {
        case .began:
            topBarDragStart = topBarOffset
            topBar.wake()
        case .changed, .ended:
            topBar.transform = .identity
            let base = topBar.frame
            var o = CGPoint(x: topBarDragStart.x + t.x, y: topBarDragStart.y + t.y)
            o.x = min(max(o.x, 4 - base.minX), view.bounds.width - 4 - base.maxX)
            o.y = min(max(o.y, 4 - base.minY), view.bounds.height - 4 - base.maxY)
            topBarOffset = o
            topBar.transform = CGAffineTransform(translationX: o.x, y: o.y)
            if g.state == .ended { topBar.scheduleDim() }
        default:
            break
        }
    }

    func confirmExitToLobby() {
        let alert = UIAlertController(
            title: "Thoát về sảnh?",
            message: "Phiên chơi hiện tại sẽ bị ngắt.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Ở lại", style: .cancel))
        alert.addAction(UIAlertAction(title: "Thoát", style: .destructive) { [weak self] _ in
            self?.reloadHome()
        })
        present(alert, animated: true)
    }

    // Mobile: để WebKit chọn bố cục theo thiết bị. Game/Desktop: luôn bố cục desktop.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.preferredContentMode = (browseMode == .mobile) ? .recommended : .desktop
        decisionHandler(.allow, preferences)
    }
}
