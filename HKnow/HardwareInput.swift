import UIKit
import GameController

/// Chuột thật (GCMouse, độ dời thô), touchpad tay cầm PS và "chuột bằng cần gạt" (giữ L3+R3 3 giây để bật/tắt).
/// Chỉ thu thập và quy chuẩn thành độ dời / nút; WebViewController quyết định gửi vào trang khi nào.
final class HardwareInput {
    static let sensKey = "hknow.mouseSens.v1"
    static let stickKey = "hknow.stickMouse.v1"
    static let mouseOnKey = "hknow.mouseEnabled.v1"

    /// Công tắc tổng cho chuột / touchpad thật (mặc định bật). Tắt = app bỏ qua hoàn toàn input này.
    static var mouseOn: Bool {
        get { UserDefaults.standard.object(forKey: mouseOnKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: mouseOnKey) }
    }

    var onMove: ((CGFloat, CGFloat) -> Void)?          // pixel kiểu DOM (y dương = xuống)
    var onButton: ((Int, Bool) -> Void)?               // 0 trái, 1 giữa, 2 phải
    var onScroll: ((CGFloat) -> Void)?                 // deltaY kiểu DOM
    var onToggle: ((Bool) -> Void)?                    // chuột-cần-gạt bật / tắt

    var sensitivity: CGFloat {
        get { let v = UserDefaults.standard.double(forKey: Self.sensKey); return v > 0 ? CGFloat(v) : 1 }
        set { UserDefaults.standard.set(Double(newValue), forKey: Self.sensKey) }
    }
    var stickMouseEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.stickKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.stickKey); updateStickLink() }
    }

    private var link: CADisplayLink?
    private var lastT: CFTimeInterval = 0
    private weak var stickPad: GCExtendedGamepad?
    private var holdTimer: Timer?
    private var tpLast: (Float, Float)?

    func start() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(mouseConnected(_:)), name: .GCMouseDidConnect, object: nil)
        nc.addObserver(self, selector: #selector(controllerConnected(_:)), name: .GCControllerDidConnect, object: nil)
        GCMouse.mice().forEach(attach(mouse:))
        GCController.controllers().forEach(attach(controller:))
    }

    @objc private func mouseConnected(_ n: Notification) {
        if let m = n.object as? GCMouse { attach(mouse: m) }
    }
    @objc private func controllerConnected(_ n: Notification) {
        if let c = n.object as? GCController { attach(controller: c) }
    }

    // MARK: Chuột thật

    private func attach(mouse: GCMouse) {
        guard let mi = mouse.mouseInput else { return }
        mi.mouseMovedHandler = { [weak self] _, dx, dy in
            guard let self = self, Self.mouseOn else { return }
            // GCMouse: y dương = lên; DOM: y dương = xuống
            self.onMove?(CGFloat(dx) * self.sensitivity, CGFloat(-dy) * self.sensitivity)
        }
        mi.leftButton.pressedChangedHandler = { [weak self] _, _, p in if Self.mouseOn { self?.onButton?(0, p) } }
        mi.rightButton?.pressedChangedHandler = { [weak self] _, _, p in if Self.mouseOn { self?.onButton?(2, p) } }
        mi.middleButton?.pressedChangedHandler = { [weak self] _, _, p in if Self.mouseOn { self?.onButton?(1, p) } }
        mi.scroll.valueChangedHandler = { [weak self] _, _, y in
            // y dương = cuộn lên -> deltaY DOM âm
            if Self.mouseOn { self?.onScroll?(CGFloat(-y) * 40) }
        }
    }

    // MARK: Tay cầm: touchpad PS + chuột-cần-gạt

    private func attach(controller c: GCController) {
        guard let pad = c.extendedGamepad else { return }
        stickPad = pad

        if let ds = pad as? GCDualSenseGamepad {
            hookTouchpad(ds.touchpadPrimary, ds.touchpadButton)
        } else if let ds4 = pad as? GCDualShockGamepad {
            hookTouchpad(ds4.touchpadPrimary, ds4.touchpadButton)
        }

        // Giữ L3 + R3 trong 3 giây để bật / tắt chuột bằng cần gạt trái
        let check: () -> Void = { [weak self, weak pad] in
            guard let self = self, let pad = pad else { return }
            let both = (pad.leftThumbstickButton?.isPressed ?? false) && (pad.rightThumbstickButton?.isPressed ?? false)
            self.holdTimer?.invalidate()
            guard both else { return }
            self.holdTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                self.stickMouseEnabled.toggle()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.onToggle?(self.stickMouseEnabled)
            }
        }
        pad.leftThumbstickButton?.pressedChangedHandler = { _, _, _ in check() }
        pad.rightThumbstickButton?.pressedChangedHandler = { _, _, _ in check() }
        updateStickLink()
    }

    private func hookTouchpad(_ dpad: GCControllerDirectionPad, _ button: GCControllerButtonInput) {
        dpad.valueChangedHandler = { [weak self] _, x, y in
            guard let self = self, Self.mouseOn else { return }
            // Nhấc ngón: giá trị về (0,0) -> quên điểm trước
            if x == 0 && y == 0 { self.tpLast = nil; return }
            if let l = self.tpLast {
                let k: CGFloat = 520 * self.sensitivity          // pixel cho cả bề ngang touchpad
                self.onMove?(CGFloat(x - l.0) * k * 0.5, CGFloat(-(y - l.1)) * k * 0.5)
            }
            self.tpLast = (x, y)
        }
        button.pressedChangedHandler = { [weak self] _, _, p in self?.onButton?(0, p) }
    }

    private func updateStickLink() {
        link?.invalidate(); link = nil
        guard stickMouseEnabled, stickPad != nil else { return }
        lastT = 0
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let dt = lastT == 0 ? 1.0 / 60 : min(l.timestamp - lastT, 0.05)
        lastT = l.timestamp
        guard let pad = stickPad else { return }
        let x = pad.leftThumbstick.xAxis.value, y = pad.leftThumbstick.yAxis.value
        let dead: Float = 0.12
        guard abs(x) > dead || abs(y) > dead else { return }
        // Đường cong bậc 2: gạt nhẹ = chậm / chính xác, gạt hết = nhanh
        func curve(_ v: Float) -> CGFloat { CGFloat(v * abs(v)) }
        let speed: CGFloat = 900 * sensitivity * CGFloat(dt)
        onMove?(curve(x) * speed, -curve(y) * speed)
        // R3-style click: nút A = chuột trái, B = chuột phải khi đang ở chế độ chuột-cần-gạt
    }
}
