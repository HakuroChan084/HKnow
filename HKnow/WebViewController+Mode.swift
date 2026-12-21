import UIKit

// Đổi chế độ trình duyệt (có hỏi lại) + thông báo nhỏ trên màn hình
extension WebViewController {

    /// Đổi chế độ trình duyệt. Hỏi lại trước vì trang sẽ tải lại, đang stream game sẽ bị thoát.
    func requestBrowseMode(_ mode: BrowseMode) {
        guard mode != browseMode else { return }
        let alert = UIAlertController(
            title: "Đổi sang chế độ \(mode.title)?",
            message: mode.detail + "\n\nTrang sẽ được tải lại (đang stream game thì sẽ bị thoát).",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        alert.addAction(UIAlertAction(title: "Đổi", style: .default) { [weak self] _ in
            self?.browseMode = mode
        })
        present(alert, animated: true)
    }

    /// Thông báo ngắn ở giữa phía trên màn hình, tự biến mất. Không chặn thao tác chạm.
    func showToast(_ text: String) {
        let tag = 0x7057
        view.viewWithTag(tag)?.removeFromSuperview()

        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        let box = UIView()
        box.tag = tag
        box.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        box.layer.cornerRadius = 12
        box.isUserInteractionEnabled = false
        box.alpha = 0
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        view.addSubview(box)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            box.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            box.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            box.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
        ])

        UIView.animate(withDuration: 0.2) { box.alpha = 1 }
        UIView.animate(withDuration: 0.3, delay: 2.2, options: [], animations: {
            box.alpha = 0
        }, completion: { _ in
            box.removeFromSuperview()
        })
    }
}
