import SwiftUI
import UIKit

/// Cửa vào chế độ Native (thử nghiệm): client GFN gốc (đăng nhập NVIDIA, cấp phiên, WebRTC, input nhị phân).
/// Mã Auth / Session / Streaming / Video / UI trong thư mục Native dựa trên CloudNow (MIT, Owen Selles) – xem LICENSE-CloudNow-MIT.txt.
struct NativeRoot: View {
    @State private var authManager = AuthManager()
    var onClose: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if authManager.isAuthenticated {
                    MainTabView()
                } else {
                    LoginView()
                }
            }
            .environment(authManager)
            .task { await authManager.initialize() }

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2).foregroundStyle(.white.opacity(0.85))
                    .padding(10)
            }
        }
        .preferredColorScheme(.dark)
    }
}

extension WebViewController {
    func presentNative() {
        guard presentedViewController == nil else { return }
        let host = UIHostingController(rootView: NativeRoot(onClose: { [weak self] in
            self?.dismiss(animated: true)
        }))
        host.modalPresentationStyle = .fullScreen
        present(host, animated: true)
    }
}
