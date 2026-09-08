//
//  DemoPalette.swift
//  把 `Tune.Chrome` 里的颜色元组变成 UIColor / Color，并实现 CSS `color-mix()` 的乘法混合。
//
//  为什么需要它：`Tune.Chrome` 存的是 (r, g, b) / (r, g, b, a) 元组（这样常量表里能一眼看出
//  和 styles.css 的对应关系），但 UI 层每次都要写
//  `Color(red: Tune.Chrome.delL.r, green: ..., blue: ...)` —— 又长又容易抄错。
//  统一收在这里，UI 层只写 `Tune.Chrome.delL.color`。
//
//  另外 CSS 的 `color-mix(in srgb, X a%, transparent)` 是**乘法**（alpha 相乘），
//  和 `withAlphaComponent(a)` 完全不是一回事：无等级时 tier = rgba(255,255,255,.62)，
//  `color-mix(tier 62%, transparent)` 的有效 alpha 是 `.62 × .62 = .384`，不是 `.62`。
//  实测佐证：demo-baseline/state_dragging.json 里蓄力描边是 `srgb 1 1 1 / 0.309`
//  = color-mix(tier 40%, rgba(255,255,255,.1)) = .62×.4 + .1×.6 = .308。
//

import SwiftUI
import UIKit

// MARK: - 元组 → 颜色

extension Tune {

    /// (r, g, b) 三元组（0…1）→ UIColor
    static func ui(_ t: (r: Double, g: Double, b: Double), alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat(t.r), green: CGFloat(t.g), blue: CGFloat(t.b), alpha: alpha)
    }

    /// (r, g, b, a) 四元组（0…1）→ UIColor
    static func ui(_ t: (r: Double, g: Double, b: Double, a: Double)) -> UIColor {
        UIColor(red: CGFloat(t.r), green: CGFloat(t.g), blue: CGFloat(t.b), alpha: CGFloat(t.a))
    }

    /// (r, g, b) → SwiftUI Color
    static func c(_ t: (r: Double, g: Double, b: Double)) -> Color {
        Color(red: t.r, green: t.g, blue: t.b)
    }

    /// (r, g, b, a) → SwiftUI Color
    static func c(_ t: (r: Double, g: Double, b: Double, a: Double)) -> Color {
        Color(red: t.r, green: t.g, blue: t.b).opacity(t.a)
    }

    // MARK: CSS color-mix 等价物

    /// `color-mix(in srgb, color ratio%, transparent)` —— **alpha 相乘**，不是覆盖。
    /// 来源: styles.css 里所有 `color-mix(in srgb, var(--tier) N%, transparent)`
    static func mixTransparent(_ color: UIColor, _ ratio: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r, green: g, blue: b, alpha: a * ratio)
    }

    /// `color-mix(in srgb, a ratio%, b)` —— 按预乘 alpha 线性插值（和浏览器一致）。
    /// 实测佐证：`color-mix(tier 20%, rgba(6,7,11,.5))` 在 tier=#ff9f2e 时得到
    /// `srgb 0.348 0.226 0.089 / 0.6016`（demo-baseline/styles_combo_tier2.json）。
    static func mix(_ a: UIColor, _ ratio: CGFloat, _ b: UIColor) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let k = max(0, min(1, ratio))
        let alpha = a1 * k + a2 * (1 - k)
        guard alpha > 0.0001 else {
            // 两端都全透明：CSS 里看不出差别，但 CoreGraphics 会拿这颗色标的 RGB 去插值，
            // 所以必须保住色相（非预乘插值的 RGB + alpha 0），不能退回透明黑。
            return UIColor(red: r1 * k + r2 * (1 - k),
                           green: g1 * k + g2 * (1 - k),
                           blue: b1 * k + b2 * (1 - k), alpha: 0)
        }
        // 预乘后插值，再解预乘 —— 这才是 CSS color-mix 的算法
        let r = (r1 * a1 * k + r2 * a2 * (1 - k)) / alpha
        let g = (g1 * a1 * k + g2 * a2 * (1 - k)) / alpha
        let bb = (b1 * a1 * k + b2 * a2 * (1 - k)) / alpha
        return UIColor(red: r, green: g, blue: bb, alpha: alpha)
    }

    // MARK: CSS 渐变 → CAGradientLayer

    /// **v8 关键修正**：CSS 的 `linear-gradient` / `radial-gradient` 在**预乘 alpha**
    /// 空间里插值，`transparent` 只降 alpha、不动色相；CoreGraphics 的渐变是
    /// **非预乘**逐分量插值，拿 `UIColor.clear`（= 透明**黑**）当终点会一路把 RGB 拉黑，
    /// 同一条「红 → 透明」在 iOS 上会比 Demo 灰一大截（跟手时最明显，见 v8 报告）。
    ///
    /// 这里把 CSS 的色标按预乘插值**重新采样**成一串密集色标：
    /// 采样点都落在 CSS 的真实曲线上，所以不管 CoreGraphics 用哪种插值都对得上。
    ///
    /// - Parameters:
    ///   - stops: CSS 色标 `(颜色, 位置 0…1)`，位置必须递增
    ///   - samples: 每段之间补几个点（同色相的段其实 1 个就够，这里统一给 8）
    static func cssGradient(_ stops: [(color: UIColor, at: CGFloat)],
                            samples: Int = 8) -> (colors: [CGColor], locations: [NSNumber]) {
        guard stops.count >= 2 else {
            let c = stops.first?.color ?? .clear
            return ([c.cgColor, c.cgColor], [0, 1])
        }
        var colors: [CGColor] = []
        var locs: [NSNumber] = []
        for i in 0..<(stops.count - 1) {
            let a = stops[i], b = stops[i + 1]
            let n = max(1, samples)
            for s in 0...n {
                let t = CGFloat(s) / CGFloat(n)
                if s == 0 && i > 0 { continue }              // 段接头不重复写
                colors.append(mix(b.color, t, a.color).cgColor)   // mix 的 ratio 是"第一个色占比"
                locs.append(NSNumber(value: Double(a.at + (b.at - a.at) * t)))
            }
        }
        return (colors, locs)
    }

    /// CSS 的 `transparent`（`rgba(0,0,0,0)`）在预乘插值下的等价物：
    /// **同色相、alpha = 0**。给只有两个色标、颜色相同的渐变用，比 `cssGradient` 省事。
    static func fadeOut(_ color: UIColor) -> UIColor { color.withAlphaComponent(0) }
}

// MARK: - 字重

extension Font.Weight {

    /// CSS 字重 → SwiftUI 字重，映射规则与 `Tune.Chrome.weight(css:)` 完全一致
    /// （700→semibold / 800→bold / 900→heavy），避免 UI 层在两套枚举之间手工换算。
    static func demo(css: Int) -> Font.Weight {
        switch Tune.Chrome.weight(css: css) {
        case .regular:  return .regular
        case .medium:   return .medium
        case .semibold: return .semibold
        case .bold:     return .bold
        default:        return .heavy
        }
    }
}

// MARK: - 曲线

extension Animation {

    /// 把 Tune 里成对的控制点直接变成 SwiftUI 曲线（省掉每处四个 Double 的手抄）
    static func demo(_ ms: Double, _ c1: CGPoint, _ c2: CGPoint) -> Animation {
        .timingCurve(Double(c1.x), Double(c1.y), Double(c2.x), Double(c2.y), duration: ms / 1000)
    }
}
