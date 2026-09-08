//
//  SliceEffect.swift
//  「真的把照片切开」—— 逐条移植自 Demo app.js:717-943（sliceCard / slicePart / sliceBeam / cutFrags）
//  + styles.css:395-448（.slice-part / .slice-hot / .slice-beam / .frag 的时长与曲线）
//
//  时序（因果必须看得懂：先切开，再分离）：
//    0ms      刀光沿切割线扫过（SLASH_MS = 110ms），光带就是切口本身
//    55ms 起  断面白热描边，190ms 内衰减
//    t1       沿切割线法线反向分离（SEP_MS = 120ms）+ 各自轻微旋转
//             t1 = max(SLASH_MS, hitstop + 20)  ← 顿帧结束、刀光扫完才分离
//    t1+120   沿滑动方向飞出（领先片 520ms / 拖尾片 620ms，速度略有差异）
//  粒子沿切割线均匀取点生成，出生延迟 = u * SLASH_MS * 0.9（跟着刀光走）。
//
//  坐标策略与 Demo 一致：用卡片的**布局盒**（frame，不含 transform）当容器，
//  再把卡片当前的 transform 原样搬到容器上 → 切开的两片和刚才那张卡严丝合缝。
//

import UIKit

final class SliceEffect {

    /// 一次切开所需的全部输入
    struct Input {
        /// 卡片当前画面的快照（含圆角前的原始内容）
        let snapshot: UIImage
        /// 卡片布局盒（在 host 坐标系里，不含 transform）
        let layoutFrame: CGRect
        /// 卡片当前的 transform（原样搬到容器上）
        let transform: CGAffineTransform
        let cornerRadius: CGFloat
        let geometry: CutGeometry
        /// 滑动方向：左 -1 / 右 +1
        let dir: CGFloat
        let combo: Int
        let tierIndex: Int
        /// 顿帧时长（ms），分离要等它结束
        let hitstopMs: Double
    }

    /// 主流程。返回值仅用于调试探针（对应 Demo 的 window.__lastCut）
    @discardableResult
    static func play(_ input: Input, in host: UIView) -> CutGeometry {
        let gm = input.geometry
        let size = input.layoutFrame.size

        let container = UIView(frame: input.layoutFrame)
        container.isUserInteractionEnabled = false
        container.transform = input.transform          // 接住卡片当前的位移 / 缩放 / 倾角
        host.addSubview(container)

        // 两片：多边形 mask 把同一张快照切成左右两半
        let partA = makePart(polygon: gm.leftPolygon, input: input, size: size)
        let partB = makePart(polygon: gm.rightPolygon, input: input, size: size)
        container.addSubview(partA)
        container.addSubview(partB)

        // 刀光（不被 mask 裁掉，它就是"切开"这件事本身）
        let beam = makeBeam(gm: gm)
        container.addSubview(beam)

        // 切口粒子（挂在同一个容器里 → 真的长在切口线上）
        spawnFragments(gm: gm, in: container, input: input)

        // ---- 分离 → 飞出 ----
        let sep = Tune.FX.separationBase
            + CGFloat(min(1, Double(input.combo) / Tune.FX.separationComboSpan)) * Tune.FX.separationGain
        let rotA = -CGFloat.random(in: Tune.FX.sliceSpinRange)
        let rotB = CGFloat.random(in: Tune.FX.sliceSpinRange)
        let t1 = max(Tune.FX.slashMs, input.hitstopMs + Tune.FX.separationHoldPadMs)
        let W = host.bounds.width

        Anim.after(t1) {
            // 沿法线反向分离（120ms，CSS: cubic-bezier(.22,.85,.24,1)）
            Anim.run(duration: Tune.FX.sepMs / 1000,
                     c1: CGPoint(x: 0.22, y: 0.85), c2: CGPoint(x: 0.24, y: 1)) {
                partA.transform = .css(tx: -gm.nx * sep, ty: -gm.ny * sep, rotationDeg: rotA)
                partB.transform = .css(tx: gm.nx * sep, ty: gm.ny * sep, rotationDeg: rotB)
            }
        }

        let lead = input.dir < 0 ? partA : partB
        let trail = input.dir < 0 ? partB : partA
        let leadSpin = input.dir < 0 ? rotA : rotB
        let trailSpin = input.dir < 0 ? rotB : rotA

        Anim.after(t1 + Tune.FX.sepMs) {
            Anim.run(duration: Tune.FX.leadFlyMs / 1000,
                     c1: CGPoint(x: 0.22, y: 0.85), c2: CGPoint(x: 0.24, y: 1)) {
                lead.transform = .css(tx: input.dir * W * Tune.FX.leadFlyXRatio,
                                      ty: Tune.FX.leadFlyY,
                                      scale: Tune.FX.leadFlyScale,
                                      rotationDeg: -input.dir * Tune.FX.leadFlyRotDeg + leadSpin)
                lead.alpha = 0
            }
            Anim.run(duration: Tune.FX.trailFlyMs / 1000,
                     c1: CGPoint(x: 0.22, y: 0.85), c2: CGPoint(x: 0.24, y: 1)) {
                trail.transform = .css(tx: input.dir * W * Tune.FX.trailFlyXRatio,
                                       ty: Tune.FX.trailFlyY,
                                       scale: Tune.FX.trailFlyScale,
                                       rotationDeg: input.dir * Tune.FX.trailFlyRotDeg + trailSpin)
                trail.alpha = 0
            }
        }

        // 回收（来源: app.js:941 `t1 + SEP_MS + 760`）
        Anim.after(t1 + Tune.FX.sepMs + 760) { container.removeFromSuperview() }
        return gm
    }

    // MARK: 两片

    /// 一片 = 多边形 mask + 照片 + 断面白热描边（描边也被同一个 mask 切一半 → 只亮自己那侧）
    private static func makePart(polygon: [CGPoint], input: Input, size: CGSize) -> UIView {
        let part = UIView(frame: CGRect(origin: .zero, size: size))
        part.isUserInteractionEnabled = false

        let face = UIImageView(image: input.snapshot)
        face.frame = part.bounds
        face.contentMode = .scaleAspectFill
        face.clipsToBounds = true
        face.layer.cornerRadius = input.cornerRadius
        face.layer.cornerCurve = .continuous
        face.backgroundColor = UIColor(red: 0.078, green: 0.086, blue: 0.11, alpha: 1)  // #14161c
        part.addSubview(face)

        // 断面白热描边：整条线画在切口上，被 mask 切掉一半（来源: app.js:744-750）
        let hot = hotEdgeLayer(gm: input.geometry)
        part.layer.addSublayer(hot)

        // 多边形 mask（对应 CSS clip-path: polygon(...)）
        let mask = CAShapeLayer()
        let path = CGMutablePath()
        path.addLines(between: polygon)
        path.closeSubpath()
        mask.path = path
        part.layer.mask = mask
        return part
    }

    /// 断面：白热渐变 + 外发光，55ms 起、190ms 内衰减（来源: styles.css:407-417 + app.js:748-749）
    private static func hotEdgeLayer(gm: CutGeometry) -> CALayer {
        let gradient = CAGradientLayer()
        let rect = lineRect(gm: gm, width: Tune.FX.hotEdgeWidth, lengthK: Tune.FX.hotEdgeLengthK)
        gradient.frame = rect
        // linear-gradient(90deg, hsla(40,100%,80%,0), #fff 40%, #fff 60%, hsla(18,100%,70%,0))
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.colors = [
            UIColor.hsla(40, 1, 0.8, 0).cgColor,
            UIColor.white.cgColor,
            UIColor.white.cgColor,
            UIColor.hsla(18, 1, 0.7, 0).cgColor
        ]
        gradient.locations = [0, 0.4, 0.6, 1]
        gradient.cornerRadius = 3
        gradient.opacity = 0
        gradient.shadowColor = UIColor.hsla(34, 1, 0.74, 0.92).cgColor
        gradient.shadowRadius = 16
        gradient.shadowOpacity = 1
        gradient.shadowOffset = .zero
        gradient.setAffineTransform(CGAffineTransform(rotationAngle: gm.degrees * .pi / 180))

        // @keyframes cutHot { 0% 0 → 16% 1 → 100% 0 }
        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = [0, 1, 0]
        anim.keyTimes = [0, 0.16, 1]
        anim.duration = Tune.FX.hotEdgeFadeMs / 1000
        anim.beginTime = CACurrentMediaTime() + Tune.FX.hotEdgeDelayMs / 1000
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        anim.fillMode = .backwards
        gradient.add(anim, forKey: "cutHot")
        return gradient
    }

    // MARK: 刀光

    /// 一段高光沿切割线扫过（来源: styles.css:418-433 `.slice-beam` + `@keyframes cutBeam`）
    private static func makeBeam(gm: CutGeometry) -> UIView {
        let rect = lineRect(gm: gm, width: Tune.FX.beamWidth, lengthK: Tune.FX.beamLengthK)
        let holder = UIView(frame: rect)
        holder.isUserInteractionEnabled = false
        holder.transform = CGAffineTransform(rotationAngle: gm.degrees * .pi / 180)

        // 光带本体：长度 = 44% 的切口弦长（CSS `.slice-beam i { height: 44% }`）
        let beam = CAGradientLayer()
        let beamHeight = rect.height * 0.44
        beam.frame = CGRect(x: -2, y: 0, width: rect.width + 4, height: beamHeight)
        beam.colors = [
            UIColor.white.withAlphaComponent(0).cgColor,
            UIColor.white.cgColor,
            UIColor.white.cgColor,
            UIColor.white.withAlphaComponent(0).cgColor
        ]
        beam.locations = [0, 0.32, 0.68, 1]
        beam.cornerRadius = 4
        beam.shadowColor = UIColor.white.cgColor
        beam.shadowRadius = 20
        beam.shadowOpacity = 0.85
        beam.shadowOffset = .zero
        holder.layer.addSublayer(beam)

        let dur = Tune.FX.slashMs / 1000
        let timing = Anim.timing(CGPoint(x: 0.3, y: 0.72), CGPoint(x: 0.2, y: 1))

        // translate3d(0,-108%) scaleX(.45) → translate3d(0,218%) scaleX(1)
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = NSValue(caTransform3D: CATransform3DConcat(
            CATransform3DMakeScale(0.45, 1, 1),
            CATransform3DMakeTranslation(0, -1.08 * beamHeight, 0)))
        move.toValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, 2.18 * beamHeight, 0))
        move.duration = dur
        move.timingFunction = timing
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.16, 0.86, 1]
        fade.duration = dur
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false

        beam.add(move, forKey: "beamMove")
        beam.add(fade, forKey: "beamFade")
        Anim.after(Tune.FX.slashMs + 40) { holder.removeFromSuperview() }
        return holder
    }

    /// 把一个矩形摆成「就是那条切割线」：长度 = 切口弦长，中心 = 弦中点（来源: app.js:718-725 `lineStyle()`）
    private static func lineRect(gm: CutGeometry, width w: CGFloat, lengthK: CGFloat) -> CGRect {
        let mid = gm.midPoint
        let len = gm.length * lengthK
        return CGRect(x: mid.x - w / 2, y: mid.y - len / 2, width: w, height: len)
    }

    // MARK: 切口粒子

    /// 沿切割线均匀取点，向两侧法线飞散 + 重力 + 自旋（来源: app.js:768-802 + styles.css:435-448）
    private static func spawnFragments(gm: CutGeometry, in host: UIView, input: Input) {
        var n = Tune.FX.particleBase
            + Int((min(1, Double(input.combo) / Tune.FX.particleComboSpan) * Double(Tune.FX.particleGain)).rounded())
        n = Int((Double(min(Tune.FX.particleCap, n)) * PerfMonitor.shared.particleScale).rounded())
        guard n > 0 else { return }

        // 粒子色相跟着连击等级；没等级时按方向分冷暖（来源: app.js:773-774）
        let hue: Double = input.tierIndex >= 0
            ? Tune.tiers[input.tierIndex].hue
            : (input.dir > 0 ? 22 : 348)

        for i in 0..<n {
            let u = (CGFloat(i) + 0.2 + CGFloat.random(in: 0...0.6)) / CGFloat(n)
            let birth = gm.pointOnCut(u: u)
            let side: CGFloat = (i % 2 == 1) ? 1 : -1
            let speed = CGFloat.random(in: Tune.FX.particleNormalSpeed)
            let vx = gm.nx * side * speed + input.dir * CGFloat.random(in: Tune.FX.particleDirSpeed)
            let vy = gm.ny * side * speed + CGFloat.random(in: -Tune.FX.particleVerticalJitter...Tune.FX.particleVerticalJitter)
            let sz = CGFloat.random(in: Tune.FX.particleSizeRange)

            let frag = CALayer()
            frag.frame = CGRect(x: birth.x - sz / 2, y: birth.y - sz / 2, width: sz, height: sz)
            frag.cornerRadius = 2
            frag.backgroundColor = UIColor.hsla(hue + Double.random(in: -8...22), 0.94,
                                                0.70 + Double.random(in: 0...0.24), 0.94).cgColor
            frag.shadowColor = UIColor.white.cgColor
            frag.shadowRadius = 10
            frag.shadowOpacity = 0.3
            frag.shadowOffset = .zero
            frag.opacity = 0
            host.layer.addSublayer(frag)

            let gravity = CGFloat.random(in: Tune.FX.particleGravity)
            let spin = CGFloat.random(in: -Tune.FX.particleSpinDeg...Tune.FX.particleSpinDeg)
            let delay = Double(u) * Tune.FX.slashMs * Tune.FX.particleDelayK / 1000
            let dur = Tune.FX.particleLifeMs / 1000

            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            move.toValue = NSValue(caTransform3D: CATransform3DConcat(
                CATransform3DMakeScale(0.28, 0.28, 1),
                CATransform3DConcat(
                    CATransform3DMakeRotation(spin * .pi / 180, 0, 0, 1),
                    CATransform3DMakeTranslation(vx, vy + gravity, 0))))

            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 0.92, 0]
            fade.keyTimes = [0, 0.62, 1]

            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = dur
            group.beginTime = CACurrentMediaTime() + delay
            group.timingFunction = Anim.timing(CGPoint(x: 0.2, y: 0.66), CGPoint(x: 0.3, y: 1))
            group.fillMode = .backwards
            group.isRemovedOnCompletion = false
            frag.add(group, forKey: "fragGo")

            Anim.after(Tune.FX.particleReapMs) { frag.removeFromSuperlayer() }
        }
    }
}
