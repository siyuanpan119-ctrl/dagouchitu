//
//  AnimationHelpers.swift
//  CSS → CoreAnimation 的对照工具
//
//  Demo 里所有过渡都是 `cubic-bezier(a,b,c,d)`；iOS 侧统一用
//  UIViewPropertyAnimator(controlPoint1:controlPoint2:) 或 CAMediaTimingFunction 还原，
//  绝不用 easeInOut 之类"差不多"的曲线糊过去 —— 曲线不对，手感立刻就散了。
//

import UIKit

enum Anim {

    /// 与 CSS `cubic-bezier(c1.x, c1.y, c2.x, c2.y)` 完全等价
    static func timing(_ c1: CGPoint, _ c2: CGPoint) -> CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: Float(c1.x), Float(c1.y), Float(c2.x), Float(c2.y))
    }

    /// UIView 动画 + 自定义贝塞尔 + 延迟（对应 CSS transition + transition-delay）
    static func run(duration: TimeInterval,
                    delay: TimeInterval = 0,
                    c1: CGPoint,
                    c2: CGPoint,
                    animations: @escaping () -> Void,
                    completion: (() -> Void)? = nil) {
        let animator = UIViewPropertyAnimator(duration: duration, controlPoint1: c1, controlPoint2: c2,
                                              animations: animations)
        if let completion { animator.addCompletion { _ in completion() } }
        if delay > 0 { animator.startAnimation(afterDelay: delay) } else { animator.startAnimation() }
    }

    /// 延迟执行（毫秒口径，和 Demo 的 setTimeout 一一对应）
    static func after(_ ms: Double, _ block: @escaping () -> Void) {
        guard ms > 0 else { block(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: block)
    }
}

extension CATransform3D {
    static func make(translationX tx: CGFloat, y ty: CGFloat,
                     scale: CGFloat = 1, rotationDeg: CGFloat = 0) -> CATransform3D {
        var t = CATransform3DMakeTranslation(tx, ty, 0)
        if rotationDeg != 0 { t = CATransform3DRotate(t, rotationDeg * .pi / 180, 0, 0, 1) }
        if scale != 1 { t = CATransform3DScale(t, scale, scale, 1) }
        return t
    }
}

extension CGAffineTransform {
    /// 对应 CSS `translate3d(x,y,0) scale(s) rotate(d)`（顺序同 CSS：先平移、再缩放、再旋转）
    static func css(tx: CGFloat, ty: CGFloat, scale: CGFloat = 1, rotationDeg: CGFloat = 0) -> CGAffineTransform {
        CGAffineTransform(translationX: tx, y: ty)
            .scaledBy(x: scale, y: scale)
            .rotated(by: rotationDeg * .pi / 180)
    }
}

extension UIColor {
    /// CSS `hsla()` → UIColor（粒子颜色照搬 Demo 的 hsla 写法）
    static func hsla(_ hueDeg: Double, _ saturation: Double, _ lightness: Double, _ alpha: Double) -> UIColor {
        var h = hueDeg.truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        let s = min(1, max(0, saturation)), l = min(1, max(0, lightness))
        let c = (1 - abs(2 * l - 1)) * s
        let hp = h / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        var rgb: (Double, Double, Double)
        switch Int(hp) {
        case 0: rgb = (c, x, 0)
        case 1: rgb = (x, c, 0)
        case 2: rgb = (0, c, x)
        case 3: rgb = (0, x, c)
        case 4: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        let m = l - c / 2
        return UIColor(red: CGFloat(rgb.0 + m), green: CGFloat(rgb.1 + m), blue: CGFloat(rgb.2 + m),
                       alpha: CGFloat(alpha))
    }
}
