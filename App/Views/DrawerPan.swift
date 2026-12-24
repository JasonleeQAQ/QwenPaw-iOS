import SwiftUI

/// 侧边栏的横向拖动。用 UIKit 手势是为了独占触摸：一旦判定为横滑，手指下的会话行就收不到点按，列表也不会跟着滚。
struct DrawerPan: UIGestureRecognizerRepresentable {
    var enabled = true
    let onChange: (CGFloat) -> Void
    /// 位移与松手速度；手势被系统打断时为 nil。
    let onEnd: ((translation: CGFloat, velocity: CGFloat)?) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view?.window)
            return abs(v.x) > abs(v.y)
        }
        // 竖向滚动等横滑判定失败后才开始；竖滑时横滑会立即失败，没有延迟。
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        if pan.isEnabled != enabled { pan.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        // 视图自身会跟着手指移动，所以按窗口坐标取值。
        let window = pan.view?.window
        switch pan.state {
        case .began: pan.setTranslation(.zero, in: window) // 从识别的位置起步，避免开头跳一下。
        case .changed: onChange(pan.translation(in: window).x)
        case .ended: onEnd((pan.translation(in: window).x, pan.velocity(in: window).x))
        case .cancelled, .failed: onEnd(nil)
        default: break
        }
    }
}
