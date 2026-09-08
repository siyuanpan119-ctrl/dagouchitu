//
//  ScreenFXView.swift
//  屏幕级特效层 —— 移植自 Demo 的 whiteFlash / shake / hitstop / recoil / edgePulse / edgeHit
//  来源: app.js:636-668（顿帧 / 抖屏 / 慢放 / 白闪）、app.js:804-846（recoil / 边缘脉冲 / 侧边冲击光）
//        styles.css:68-89（shake / hitstop / veilflash）、styles.css:773-821（edgePulse / recoil / edgeGo）
//
//  这一层永远 isUserInteractionEnabled = false：它只负责"闪"，绝不吃手势。
//  非删除时刻这层上没有任何可见元素 —— 画面必须完全干净（v0.9 的硬要求）。
//

import UIKit

final class ScreenFXView: UIView {

    /// 抖屏 / 顿帧作用的目标（= 卡片堆所在的舞台，对应 Demo 的 #app）
    weak var stage: UIView?
    /// recoil 作用的目标（= 卡片堆本身，对应 Demo 的 .deck）
    weak var deck: UIView?
    /// 顶栏高度：本层的 y 原点在顶栏顶上，deck-wrap 从 `chromeTopInset` 开始（由 StageView 设置）
    var chromeTopInset: CGFloat = 0 {
        didSet { if chromeTopInset != oldValue { setNeedsLayout() } }
    }

    // 白闪（对应 .shake-veil）
    private let veil = UIView()
    // 屏幕边缘脉冲（对应 .edge-frame）
    private let edgeFrame = EdgePulseView()
    // 方向性冲击光（对应 .edge-l / .edge-r）
    private let edgeLeft = UIView()
    private let edgeRight = UIView()
    private let edgeLeftGradient = CAGradientLayer()
    private let edgeRightGradient = CAGradientLayer()
    // 组末爆发层（rings / shards / rush）
    private let burstLayer = UIView()
    // 释放前的定格：降饱和纱 + 暗场纱（对应 CSS `#app.freeze` 的 filter）
    private let desatVeil = UIView()
    private let darkVeil = UIView()
    // 爆发同一帧的彩虹脉冲（对应 CSS `#app.rainbow`）
    private let hueVeil = UIView()
    private let hueGradient = CAGradientLayer()
    private let brightVeil = UIView()
    // 顿帧的提亮 / 加饱和（A35：不能再和白闪共用 veil，否则同帧被覆写掉）
    private let hitVeil = UIView()
    private let hitSatVeil = UIView()

    private var edgeWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        veil.frame = bounds
        veil.alpha = 0
        veil.backgroundColor = .white
        // 顺序即层序：定格纱最底（要被爆发压住），白闪最顶
        addSubview(desatVeil)
        addSubview(darkVeil)
        addSubview(hueVeil)
        addSubview(brightVeil)
        addSubview(hitSatVeil)
        addSubview(hitVeil)
        addSubview(burstLayer)
        addSubview(edgeLeft)
        addSubview(edgeRight)
        addSubview(edgeFrame)
        addSubview(veil)

        // iOS 没有 CSS filter。`saturate()` 用 CALayer 的混合模式还原：
        // 一层**中性灰**（saturation = 0）以 `saturationBlendMode` 混合，会把底下画面的
        // 饱和度拉向 0，纱的 opacity 就是"拉过去多少"。这是纯 GPU 合成，代价约等于一个普通图层，
        // 比 CIFilter / UIVisualEffectView 便宜一个数量级（后者在滑动时必掉帧）。
        for v in [desatVeil, darkVeil, hueVeil, brightVeil, hitVeil, hitSatVeil] {
            v.isUserInteractionEnabled = false
            v.alpha = 0
        }
        desatVeil.backgroundColor = UIColor(white: 0.5, alpha: 1)
        desatVeil.layer.compositingFilter = "saturationBlendMode"
        darkVeil.backgroundColor = .black
        // brightness(<1) = 直接压黑，用普通 alpha 叠加就够
        hueVeil.layer.addSublayer(hueGradient)
        hueVeil.layer.compositingFilter = "hueBlendMode"
        hueGradient.startPoint = CGPoint(x: 0, y: 0)
        hueGradient.endPoint = CGPoint(x: 1, y: 1)
        // hue-rotate 0°→90° 的近似：一条跨色相的渐变纱，只接管色相不动明度
        hueGradient.colors = (0..<6).map {
            UIColor(hue: CGFloat($0) / 6, saturation: 1, brightness: 1, alpha: 1).cgColor
        }
        brightVeil.backgroundColor = .white
        brightVeil.layer.compositingFilter = "screenBlendMode"
        // 顿帧：白纱 screen 混合 = brightness(>1)；全饱和色纱 saturation 混合 = saturate(>1)
        hitVeil.backgroundColor = .white
        hitVeil.layer.compositingFilter = "screenBlendMode"
        hitSatVeil.backgroundColor = UIColor(hue: 0, saturation: 1, brightness: 0.5, alpha: 1)
        hitSatVeil.layer.compositingFilter = "saturationBlendMode"

        for (view, gradient, isLeft) in [(edgeLeft, edgeLeftGradient, true), (edgeRight, edgeRightGradient, false)] {
            view.alpha = 0
            view.isUserInteractionEnabled = false
            gradient.startPoint = CGPoint(x: isLeft ? 0 : 1, y: 0.5)
            gradient.endPoint = CGPoint(x: isLeft ? 1 : 0, y: 0.5)
            view.layer.addSublayer(gradient)
        }
        burstLayer.isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未使用") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A30/A32/A36：白闪 / 边缘脉冲 / 组末爆发挂 `#app`（含顶栏）→ 用整个 bounds（已含顶栏）
        veil.frame = bounds
        edgeFrame.frame = bounds
        burstLayer.frame = bounds
        for v in [desatVeil, darkVeil, hueVeil, brightVeil, hitVeil, hitSatVeil] { v.frame = bounds }
        hueGradient.frame = bounds
        // A33：方向冲击光 `.edge-hit` 挂在 **deck-wrap** 上（顶栏以下），
        // `width: 34%` 是屏宽的 34% = 133.6，从 x = 0 起。
        let w = bounds.width * Tune.FX.edgeHitWidthRatio
        let top = chromeTopInset
        let h = max(1, bounds.height - top)
        edgeLeft.frame = CGRect(x: 0, y: top, width: w, height: h)
        edgeRight.frame = CGRect(x: bounds.width - w, y: top, width: w, height: h)
        edgeLeftGradient.frame = edgeLeft.bounds
        edgeRightGradient.frame = edgeRight.bounds
    }

    // MARK: 白闪（来源: app.js:664-668 / styles.css:87-89）

    func whiteFlash(_ strength: Double) {
        veil.layer.removeAllAnimations()
        veil.backgroundColor = UIColor(white: 1, alpha: CGFloat(strength))
        veil.alpha = 1
        UIView.animate(withDuration: 0.11, delay: 0, options: [.curveEaseOut]) {
            self.veil.alpha = 0
        }
    }

    // MARK: 抖屏（来源: app.js:648-654 / styles.css:68-74）

    func shake(amplitude: CGFloat, at anchor: FrameAnchor? = nil) {
        guard let stage, amplitude > 0 else { return }
        let a = amplitude.rounded()
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        // @keyframes shake: 10%,90% -a · 25%,75% +a · 40%,60% -a · 50% +a
        anim.values = [0, -a, a, -a, a, -a, a, -a, 0]
        anim.keyTimes = [0, 0.10, 0.25, 0.40, 0.50, 0.60, 0.75, 0.90, 1]
        anim.duration = Tune.FX.shakeMs / 1000 * 0.833     // CSS 动画 .2s，240ms 是清理时刻
        anim.timingFunction = Anim.timing(CGPoint(x: 0.36, y: 0.07), CGPoint(x: 0.19, y: 0.97))
        if let anchor {
            // 首尾值都是 0，所以 backwards 填充在锚点前不会有任何可见变化
            anim.beginTime = stage.layer.convertTime(anchor.mediaTime, from: nil)
            anim.fillMode = .backwards
        }
        stage.layer.add(anim, forKey: "shake")
    }

    // MARK: 顿帧（来源: app.js:637-646 / styles.css:75）

    /// CSS 的 hitstop 是 `scale(1.014) + contrast(1.18) saturate(1.16) brightness(1.07)`。
    ///
    /// A35：这里以前用的是**白闪那一层** `veil` 来做提亮 —— 而删除瞬间 `hitstop()` 和
    /// `whiteFlash(0.15)` 是同一帧发出的，后者会把 `veil` 的 alpha 覆写成 .15 再动画到 0，
    /// 于是顿帧的提亮实际上一帧都没显示出来，屏幕上只剩 `scale(1.014)`。
    /// 现在顿帧用自己的 `hitVeil`（screen 混合 = 提亮）+ `hitSatVeil`（saturation 混合 = 加饱和），
    /// 和白闪各走各的层，互不覆写。
    ///
    /// `contrast(1.18)` 在 CALayer 上没有便宜的等价物（要么上 CIFilter，要么每帧重绘），
    /// 这一项按"能不做就不做"的原则放弃，只保留提亮与加饱和 —— 顿帧只有 8~60ms，
    /// 对比度那一档肉眼分辨不出来，但少一次离屏渲染在 120Hz 上是实打实的。
    func hitstop(ms: Double, at anchor: FrameAnchor? = nil) {
        guard ms > 0, let stage else { return }
        let lead = max(0, (anchor.map { $0.mediaTime - CACurrentMediaTime() } ?? 0) * 1000)
        let apply = {
            stage.transform = CGAffineTransform(scaleX: Tune.FX.hitstopScale, y: Tune.FX.hitstopScale)
            // brightness(1.07) → 白纱 screen 混合，alpha = 0.07
            self.hitVeil.alpha = Tune.FX.hitstopBrightness - 1
            // saturate(1.16) → 用**全饱和**色纱做 saturation 混合，alpha 就是"往上推多少"
            self.hitSatVeil.alpha = Tune.FX.hitstopSaturate - 1
            Anim.after(ms) {
                stage.transform = .identity
                self.hitVeil.alpha = 0
                self.hitSatVeil.alpha = 0
            }
        }
        // hitstop 是"瞬时属性赋值"而不是动画，只能在锚点那一帧真的执行
        if let anchor, lead > 0 {
            FrameSync.shared.run(at: anchor, label: "hitstop", apply)
        } else {
            apply()
        }
    }

    // MARK: 释放前的定格（来源: styles.css:78 `#app.freeze`）

    /// `filter: saturate(.18) brightness(.62)` 的 iOS 等价物。
    /// on=true 时 180ms 淡入（CSS 的 `transition: filter .18s ease`），false 时快速撤掉。
    func setFreeze(_ on: Bool, fadeMs: Double? = nil) {
        let ms = fadeMs ?? (on ? Tune.Session.freezeFadeMs : Tune.Session.freezeReleaseMs)
        let satTarget: CGFloat = on ? 1 - Tune.Session.freezeSaturation : 0
        let darkTarget: CGFloat = on ? 1 - Tune.Session.freezeBrightness : 0
        UIView.animate(withDuration: ms / 1000, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            self.desatVeil.alpha = satTarget
            self.darkVeil.alpha = darkTarget
        }
    }

    /// 定格解除必须**和爆发同一帧**：早一帧画面会先亮起来再爆，晚一帧爆炸看着发灰。
    func clearFreeze(at anchor: FrameAnchor?) {
        guard let anchor else { setFreeze(false); return }
        for (v, from) in [(desatVeil, desatVeil.alpha), (darkVeil, darkVeil.alpha)] {
            guard from > 0 else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = 0
            fade.duration = Tune.Session.freezeReleaseMs / 1000
            fade.beginTime = v.layer.convertTime(anchor.mediaTime, from: nil)
            fade.fillMode = .backwards        // 锚点前保持 from（= 现在的定格状态）
            fade.isRemovedOnCompletion = false
            v.layer.add(fade, forKey: "freezeOut")
        }
        // 模型值同步归零，动画结束后不会跳回来
        FrameSync.shared.run(at: anchor, label: "freeze 解除") { [weak self] in
            self?.desatVeil.alpha = 0
            self?.darkVeil.alpha = 0
        }
    }

    // MARK: 相机 recoil（来源: app.js:805-810 / styles.css:797-802）

    func recoil(dir: CGFloat) {
        guard let deck else { return }
        let dx = -dir * Tune.FX.recoilPx
        let rot = -dir * Tune.FX.recoilDeg * .pi / 180

        let move = CAKeyframeAnimation(keyPath: "transform.translation")
        move.values = [CGPoint.zero, CGPoint(x: dx, y: 2), CGPoint.zero].map { NSValue(cgPoint: $0) }
        move.keyTimes = [0, 0.22, 1]
        let spin = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        spin.values = [0, rot, 0]
        spin.keyTimes = [0, 0.22, 1]

        let group = CAAnimationGroup()
        group.animations = [move, spin]
        group.duration = Tune.FX.recoilMs / 1000
        // CSS: cubic-bezier(.2, 1.5, .35, 1) —— 带过冲的回弹
        group.timingFunction = Anim.timing(CGPoint(x: 0.2, y: 1.5), CGPoint(x: 0.35, y: 1))
        deck.layer.add(group, forKey: "recoil")
    }

    // MARK: 屏幕边缘脉冲（来源: app.js:819-837 / styles.css:773-794）

    /// 只在"删除的那一瞬间"闪现一次：200ms 起、随连击等级最多到 400ms
    func edgePulse(color: UIColor, level: Int) {
        let ms = Tune.FX.edgePulseBaseMs + Tune.FX.edgePulseStepMs * Double(level)
        edgeFrame.pulse(color: color,
                        width: Tune.FX.edgePulseWidthBase + CGFloat(level),
                        glow: Tune.FX.edgePulseGlowBase + Tune.FX.edgePulseGlowStep * CGFloat(level),
                        durationMs: ms)
        edgeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.edgeFrame.clear() }
        edgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (ms + 20) / 1000, execute: work)
    }

    /// 屏幕对应一侧的冲击光：用视觉侧位补出震动的"区域感"（来源: app.js:840-846）
    func edgeHit(dir: CGFloat, color: UIColor) {
        let view = dir < 0 ? edgeLeft : edgeRight
        let gradient = dir < 0 ? edgeLeftGradient : edgeRightGradient
        // A34：`color-mix(in srgb, tier 70%, transparent)` 是**乘法**，不是覆盖 alpha ——
        // 无等级时 tier = rgba(255,255,255,.62)，有效 alpha 应该是 .434 而不是 .70。
        gradient.colors = [Tune.mixTransparent(color, Tune.FX.edgeHitMixRatio).cgColor,
                           color.withAlphaComponent(0).cgColor]
        gradient.locations = [NSNumber(value: 0), NSNumber(value: Double(Tune.FX.edgeHitGradientStop))]
        view.layer.anchorPoint = CGPoint(x: dir < 0 ? 0 : 1, y: 0.5)
        // A33：宽 = 屏宽 34%、从 x=0（或右缘）起；高 = **deck-wrap**（顶栏以下）
        let hitW = bounds.width * Tune.FX.edgeHitWidthRatio
        let hitTop = chromeTopInset
        let hitH = max(1, bounds.height - hitTop)
        view.frame = CGRect(x: dir < 0 ? 0 : bounds.width - hitW, y: hitTop, width: hitW, height: hitH)

        view.layer.removeAllAnimations()
        let scale = CAKeyframeAnimation(keyPath: "transform.scale.x")
        scale.values = [0.5, 1, 1.06]
        scale.keyTimes = [0, 0.16, 1]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, Tune.FX.edgeHitAlpha, 0]
        fade.keyTimes = [0, 0.16, 1]
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = Tune.FX.edgeHitMs / 1000
        group.timingFunction = Anim.timing(CGPoint(x: 0.2, y: 0.9), CGPoint(x: 0.2, y: 1))
        view.alpha = 1
        view.layer.add(group, forKey: "edgeHit")
        Anim.after(Tune.FX.edgeHitMs) { view.alpha = 0 }
    }

    // MARK: 组末爆发（来源: app.js:1094-1157 / styles.css:830-858）

    // ## 为什么全部要挂在锚点上
    //
    // v1 是"收到通知的那一刻立刻建图层 + 立刻起动画"，于是爆发的实际时刻 =
    // 静默定时器抖动 + SwiftUI 提交 + 缩略图等待，累计 40~160ms 晚于音频三连。
    // v2 反过来：**先建图层（可以慢，反正还没到点），动画统一 beginTime = 锚点**，
    // CoreAnimation 由 render server 逐帧求值，落点误差 < 半帧。
    //
    // 三条铁律：
    //   ① 模型值必须是"看不见"（opacity 0）—— 锚点前那 2 帧绝不能有任何东西露出来；
    //   ② 因此**不能**用 fillMode = .backwards（它会把首帧值提前顶上去，直接漏光）；
    //   ③ 清理定时器要加上锚点提前量，否则会在动画还没开始时就把图层删了。

    /// 一帧白爆 + 冲击环 + 大碎片 + 缩略图洪流；返回洪流总时长（ms）
    @discardableResult
    func playBurst(color: UIColor, thumbnails: [UIImage], maxCombo: Int,
                   at anchor: FrameAnchor? = nil) -> Double {
        let base = anchor?.mediaTime ?? CACurrentMediaTime()
        let leadMs = max(0, (base - CACurrentMediaTime()) * 1000)
        // 一次 CATransaction 提交所有爆发图层：render server 当成一次原子更新，
        // 不会出现"环这帧出、碎片下帧才出"
        var total: Double = 0
        FrameSync.commit {
            burstFlash(base: base, leadMs: leadMs)
            rainbowPulse(base: base, leadMs: leadMs)
            shockRings(count: Tune.Session.burstRings, color: color, base: base, leadMs: leadMs)
            burstShards(count: Tune.Session.burstShards, base: base, leadMs: leadMs)
            total = rushFlow(thumbnails: thumbnails, maxCombo: maxCombo, base: base, leadMs: leadMs)
        }
        return total
    }

    private func burstFlash(base: CFTimeInterval, leadMs: Double) {
        let flash = UIView(frame: bounds)
        flash.backgroundColor = .white
        flash.alpha = 0                      // 锚点前完全透明（铁律 ①）
        burstLayer.addSubview(flash)
        // @keyframes burstFlash { 0% .95 → 18% .38 → 100% 0 }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.95, 0.38, 0]
        fade.keyTimes = [0, 0.18, 1]
        fade.duration = 0.5
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.beginTime = flash.layer.convertTime(base, from: nil)
        flash.layer.add(fade, forKey: "burstFlash")
        Anim.after(leadMs + 500) { flash.removeFromSuperview() }
    }

    /// 彩虹脉冲（CSS: `#app.rainbow { animation: rainbowPulse .9s ease-out }`）
    ///
    /// CSS 原文是 `saturate(3.4) brightness(1.5) hue-rotate(0→90deg)`。iOS 无 filter，用：
    ///   · hueBlendMode 的彩色渐变纱 → 接管色相（近似 hue-rotate + 超饱和）
    ///   · screenBlendMode 的白纱   → brightness 提亮
    /// 关键帧时间比照 CSS 的 0% / 40% / 100%。
    private func rainbowPulse(base: CFTimeInterval, leadMs: Double) {
        let dur = Tune.Session.rainbowMs / 1000
        let keyTimes: [NSNumber] = [0, NSNumber(value: Tune.Session.rainbowMidKeyTime), 1]

        let hueFade = CAKeyframeAnimation(keyPath: "opacity")
        hueFade.values = [0.55, 0.3, 0]
        hueFade.keyTimes = keyTimes
        // 渐变本身也转一下：静态渐变看着像贴纸，转起来才有 hue-rotate 的"扫过"感
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = Tune.Session.rainbowHueSpanDeg * .pi / 180

        let bright = CAKeyframeAnimation(keyPath: "opacity")
        bright.values = [Tune.Session.rainbowBrightBoost, Tune.Session.rainbowMidBoost, 0]
        bright.keyTimes = keyTimes

        for (layer, anim) in [(hueVeil.layer, hueFade), (brightVeil.layer, bright)] {
            anim.duration = dur
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            anim.beginTime = layer.convertTime(base, from: nil)
            layer.add(anim, forKey: "rainbow")
        }
        spin.duration = dur
        spin.timingFunction = CAMediaTimingFunction(name: .easeOut)
        spin.beginTime = hueGradient.convertTime(base, from: nil)
        hueGradient.add(spin, forKey: "rainbowSpin")
    }

    private func shockRings(count: Int, color: UIColor, base: CFTimeInterval, leadMs: Double) {
        for i in 0..<count {
            let ring = CALayer()
            let d: CGFloat = 60
            ring.frame = CGRect(x: bounds.midX - d / 2, y: bounds.height * 0.46 - d / 2, width: d, height: d)
            ring.cornerRadius = d / 2
            ring.borderWidth = 6
            ring.borderColor = (i % 2 == 1 ? color : UIColor.white).cgColor
            ring.opacity = 0
            burstLayer.layer.addSublayer(ring)

            // @keyframes ringGo { 0% scale(.2)/.95/6px → 100% scale(9)/0/1px }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.2
            scale.toValue = 9
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.95
            fade.toValue = 0
            let border = CABasicAnimation(keyPath: "borderWidth")
            border.fromValue = 6
            border.toValue = 1
            let group = CAAnimationGroup()
            group.animations = [scale, fade, border]
            group.duration = 0.82
            group.beginTime = ring.convertTime(base, from: nil) + Double(i) * Tune.Session.burstRingDelayMs / 1000
            group.timingFunction = Anim.timing(CGPoint(x: 0.15, y: 0.8), CGPoint(x: 0.25, y: 1))
            // 不用 .backwards：模型 opacity = 0，锚点前必须是全透明的（铁律 ①/②）
            ring.add(group, forKey: "ringGo")
            Anim.after(leadMs + 1200 + Double(count) * Tune.Session.burstRingDelayMs) { ring.removeFromSuperlayer() }
        }
    }

    private func burstShards(count: Int, base: CFTimeInterval, leadMs: Double) {
        let n = Int((Double(min(Int(Double(Tune.FX.particleCap) * Tune.Session.burstShardCapK), count))
                     * PerfMonitor.shared.particleScale).rounded())
        guard n > 0 else { return }
        for _ in 0..<n {
            let sz = CGFloat.random(in: 6...26)
            let shard = CALayer()
            shard.frame = CGRect(x: bounds.width * 0.5, y: bounds.height * 0.46, width: sz, height: sz)
            shard.cornerRadius = 3
            shard.backgroundColor = UIColor.hsla(Double.random(in: 0...360), 0.95,
                                                 0.62 + Double.random(in: 0...0.28), 0.95).cgColor
            shard.opacity = 0                 // 锚点前不可见
            burstLayer.layer.addSublayer(shard)

            let angle = CGFloat.random(in: 0...(2 * .pi))
            let len = CGFloat.random(in: 90...390)
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            move.toValue = NSValue(caTransform3D: CATransform3DConcat(
                CATransform3DMakeScale(0.25, 0.25, 1),
                CATransform3DConcat(
                    CATransform3DMakeRotation(CGFloat.random(in: -400...400) * .pi / 180, 0, 0, 1),
                    CATransform3DMakeTranslation(cos(angle) * len, sin(angle) * len, 0))))
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = 0.62
            group.beginTime = shard.convertTime(base, from: nil)
            group.timingFunction = Anim.timing(CGPoint(x: 0.25, y: 0.6), CGPoint(x: 0.3, y: 1))
            shard.add(group, forKey: "shardGo")
            Anim.after(leadMs + 900) { shard.removeFromSuperlayer() }
        }
    }

    /// 缩略图洪流：待删照片汇聚成一道流冲向屏幕下方（来源: app.js:1131-1157）
    @discardableResult
    private func rushFlow(thumbnails: [UIImage], maxCombo: Int,
                          base: CFTimeInterval, leadMs: Double) -> Double {
        guard !thumbnails.isEmpty else { return 0 }
        let gap = max(Tune.Session.rushGapMin,
                      min(Tune.Session.rushGapBase,
                          Tune.Session.rushGapBase - Double(maxCombo) * Tune.Session.rushGapPerCombo))
        let n = min(thumbnails.count, Tune.Session.rushMaxItems)
        let tx = bounds.width / 2 - 30
        let ty = bounds.height * 0.84

        for i in 0..<n {
            let tile = UIImageView(image: thumbnails[i])
            tile.contentMode = .scaleAspectFill
            tile.clipsToBounds = true
            tile.layer.cornerRadius = 10
            let x0 = CGFloat.random(in: 12...max(13, bounds.width - 84))
            let y0 = bounds.height * 0.14 + CGFloat.random(in: 0...(bounds.height * 0.34))
            tile.frame = CGRect(x: x0, y: y0, width: 60, height: 78)
            tile.alpha = 0
            burstLayer.addSubview(tile)

            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            move.toValue = NSValue(caTransform3D: CATransform3DConcat(
                CATransform3DMakeScale(0.16, 0.16, 1),
                CATransform3DConcat(
                    CATransform3DMakeRotation(CGFloat.random(in: -130...130) * .pi / 180, 0, 0, 1),
                    CATransform3DMakeTranslation(tx - x0, ty - y0, 0))))
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 0.92, 0]
            fade.keyTimes = [0, 0.12, 0.78, 1]
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = 0.68
            group.beginTime = tile.layer.convertTime(base, from: nil) + Double(i) * gap / 1000
            group.timingFunction = Anim.timing(CGPoint(x: 0.35, y: 0.1), CGPoint(x: 0.2, y: 1))
            tile.layer.add(group, forKey: "rushGo")
        }
        let total = Double(n) * gap + Tune.Session.rushTailMs
        Anim.after(leadMs + total + 200) { self.burstLayer.subviews.forEach { $0.removeFromSuperview() } }
        return total
    }
}

// MARK: - 屏幕边缘脉冲

/// CSS 的 `inset box-shadow` 在 iOS 没有等价物：用「一圈描边 + 四条向内衰减的渐变」还原。
/// 非脉冲时刻所有图层 opacity = 0，屏幕边缘必须完全干净（来源: styles.css:771-794 的注释要求）
private final class EdgePulseView: UIView {

    private let border = CALayer()
    private let glows = [CAGradientLayer(), CAGradientLayer(), CAGradientLayer(), CAGradientLayer()]
    private var glowInset: CGFloat = 24

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        border.opacity = 0
        layer.addSublayer(border)
        for (i, g) in glows.enumerated() {
            g.opacity = 0
            // 0: 上 1: 下 2: 左 3: 右 —— 方向都是「由边缘向内」
            switch i {
            case 0: g.startPoint = CGPoint(x: 0.5, y: 0); g.endPoint = CGPoint(x: 0.5, y: 1)
            case 1: g.startPoint = CGPoint(x: 0.5, y: 1); g.endPoint = CGPoint(x: 0.5, y: 0)
            case 2: g.startPoint = CGPoint(x: 0, y: 0.5); g.endPoint = CGPoint(x: 1, y: 0.5)
            default: g.startPoint = CGPoint(x: 1, y: 0.5); g.endPoint = CGPoint(x: 0, y: 0.5)
            }
            layer.addSublayer(g)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未使用") }

    override func layoutSubviews() {
        super.layoutSubviews()
        border.frame = bounds
        let g = glowInset
        glows[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: g)
        glows[1].frame = CGRect(x: 0, y: bounds.height - g, width: bounds.width, height: g)
        glows[2].frame = CGRect(x: 0, y: 0, width: g, height: bounds.height)
        glows[3].frame = CGRect(x: bounds.width - g, y: 0, width: g, height: bounds.height)
    }

    func pulse(color: UIColor, width: CGFloat, glow: CGFloat, durationMs: Double) {
        glowInset = glow
        setNeedsLayout()
        layoutIfNeeded()

        border.borderColor = color.cgColor
        border.borderWidth = width
        for g in glows {
            // A34：同样是 color-mix 的乘法（62%），不是 withAlphaComponent(0.62)
            g.colors = [Tune.mixTransparent(color, Tune.FX.edgePulseGlowMixRatio).cgColor,
                        color.withAlphaComponent(0).cgColor]
        }

        // @keyframes edgePulseGo { 0% opacity 0 → 22% 1 → 100% 0 }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 0]
        fade.keyTimes = [0, 0.22, 1]
        fade.duration = durationMs / 1000
        fade.timingFunction = Anim.timing(CGPoint(x: 0.2, y: 0.7), CGPoint(x: 0.3, y: 1))
        border.add(fade, forKey: "pulse")
        for g in glows { g.add(fade, forKey: "pulse") }
    }

    func clear() {
        border.borderWidth = 0
        border.removeAllAnimations()
        border.opacity = 0
        for g in glows {
            g.removeAllAnimations()
            g.opacity = 0
            g.colors = nil
        }
    }
}
