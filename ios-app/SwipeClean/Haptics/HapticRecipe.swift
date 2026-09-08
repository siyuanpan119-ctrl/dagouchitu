import CoreGraphics
import CoreHaptics
import Foundation

// =============================================================================
// 震动预设的参数化模型（v2）
//
// v1 把预设存成 Web 的 `[on, off, on, ...]` 毫秒数组，再一律折算成 transient。
// 那个模型丢掉了 Taptic Engine 上**最可感的三个维度**：持续时长、包络形状、sharpness 走向。
// 结果就是 8 个预设摸起来都像同一下"哒"。
//
// v2 直接按知觉维度建模，6 个内置预设写死在 `Tune.Haptics.recipes` 里。
//
// ## v3 变更：删掉「震动自定义参数」
//
// 这个文件原名 `HapticLab.swift`，除了模型本身还带着震动调试面板的那一套东西
// （`HapticLabStore` 自定义预设持久化、`exportedSwift()` 导出 Swift 字面量、
// 草稿编辑）。产品确认 6 个内置预设定稿、不再需要面板后，那些都删了，
// 文件改名成 `HapticRecipe.swift` —— 现在它就只是"预设模型 + 渲染器"。
//
// **保留下来的部分一个字没动**：`HapticRecipe` 的属性、`modulated()` 的调制公式、
// `envelopeAmplitude()` 的包络数学、`HapticPatternBuilder` 的渲染路径全部原样，
// 所以 6 个预设（脆点/闷击/双响/锯齿/涌浪/心跳）的手感与 v2 逐比特一致。
// 想捡回面板：`git show v2-compiled:SwipeClean/Haptics/HapticLab.swift`。
// =============================================================================

/// 震动的**形态**。这是区分度最大的一维：`tap` 是"哒"，`buzz` 是"嗡"，两者在手上
/// 完全是两种东西，而不是同一种东西的强弱。
enum HapticKind: String, Codable, CaseIterable {
    /// 只有瞬态脉冲。极短、有明确的"起始点"，没有可感的长度。
    case tap
    /// 只有持续振动。有长度、有包络，起始点反而模糊。
    case buzz
    /// 先若干瞬态，最后一记瞬态后面挂一条持续尾音。
    case hybrid

    var label: String {
        switch self {
        case .tap: return "哒（瞬态）"
        case .buzz: return "嗡（持续）"
        case .hybrid: return "哒+尾音"
        }
    }
}

/// 持续振动的**包络形状**。决定这一下的"性格"。
enum HapticEnvelope: String, Codable, CaseIterable {
    /// 梯形恒定：起落由 attack/decay 决定，中段满幅。
    case flat
    /// 慢起快落（attack 大）。听起来像"涨上来"。
    case rampUp
    /// 快起慢落（decay 大）。听起来像"砸下去然后散掉"。
    case rampDown
    /// 恒定频率的断续抖动，叠在梯形上。粗糙感的来源。
    case stutter
    /// 断续抖动，且频率从 stutterHz 加速到 3×。用来做"越来越急"的泄洪感。
    case stutterAccelerating

    var label: String {
        switch self {
        case .flat: return "平顶"
        case .rampUp: return "渐强"
        case .rampDown: return "渐弱"
        case .stutter: return "断续"
        case .stutterAccelerating: return "断续加速"
        }
    }

    var isStutter: Bool { self == .stutter || self == .stutterAccelerating }
}

/// 滑动方向（只影响 sharpness 的走向，不影响事件数量与连击判定）
enum HapticSide {
    case left, right, neutral

    /// 左滑：钝→锐；右滑：锐→钝。中性：不改。
    var sharpnessSweepSign: Float {
        switch self {
        case .left: return 1
        case .right: return -1
        case .neutral: return 0
        }
    }
}

// MARK: - 预设本体

/// ⚠️ 属性声明顺序不能动：`Tune.Haptics.recipes` 用的是**编译器生成的 memberwise init**，
/// 改顺序会让 TuningConstants.swift 编译不过。
struct HapticRecipe: Codable, Equatable, Identifiable, Hashable {

    // --- 身份 ---
    var key: String
    var name: String
    var blurb: String

    // --- 形态 ---
    var kind: HapticKind
    /// 瞬态脉冲个数（kind == .buzz 时忽略）
    var pulses: Int
    /// 相邻瞬态的间隔（ms）
    var gapMs: Double

    // --- 强度与音色（峰值）---
    var intensity: Float
    var sharpness: Float

    // --- 持续段 ---
    /// 持续振动时长（ms）。kind == .tap 时忽略。
    var buzzMs: Double
    var envelope: HapticEnvelope
    /// 上升段占总时长的比例（0...1）
    var attackFraction: Float
    /// 下降段占总时长的比例（0...1）
    var decayFraction: Float
    /// 断续频率（Hz），仅 envelope.isStutter 时有效
    var stutterHz: Double

    // --- 多脉冲的递变 ---
    /// 每个后续脉冲的 intensity 乘以这个系数（<1 = 一记比一记轻）
    var pulseIntensityFalloff: Float
    /// 从头到尾 sharpness 的**总**变化量（正 = 越走越锐）。也用于持续段的 sharpness 扫描。
    var pulseSharpnessDelta: Float

    var id: String { key }

    var isSilent: Bool { key == "none" || intensity <= 0 || (pulses <= 0 && buzzMs <= 0) }

    /// 这一下总共会持续多久（s）—— 组末同帧排程需要知道它，好把音频对齐到峰值。
    var totalDuration: TimeInterval {
        switch kind {
        case .tap:
            return max(0, Double(max(pulses - 1, 0)) * gapMs / 1000)
        case .buzz:
            return buzzMs / 1000
        case .hybrid:
            return Double(max(pulses - 1, 0)) * gapMs / 1000 + buzzMs / 1000
        }
    }
}

// MARK: - 连击 / 方向 / 全局强度的调制

extension HapticRecipe {

    /// v2 的关键行为改动：连击**调制**预设，而不是替换预设。
    ///
    /// v1 里 `combo >= 2` 就整条换成 `COMBO_HAPTIC[tier]`，于是用户在设置里选的预设
    /// 在真实使用中几乎永远不生效（连击几乎一直 ≥2）—— 这是"预设没区别"的第一根因。
    ///
    /// 现在连击只做四件事：加脉冲、加强度、加锐度、拉长持续段。预设的形态/包络/性格
    /// 完全保留，所以换预设一定摸得出来，同时"连击越高手感越猛"的产品基线也没丢。
    func modulated(combo: Int, side: HapticSide, power: Double) -> HapticRecipe {
        guard !isSilent, power > Tune.Haptics.powerFloor else {
            var muted = self
            muted.intensity = 0
            return muted
        }

        var r = self

        // --- 连击等级 ---
        let tier = min(max(combo, 0), Tune.Haptics.comboMaxTier)
        let steps = combo >= Tune.Haptics.comboModulateFrom
            ? max(0, tier - Tune.Haptics.comboModulateFrom + 1)
            : 0
        if steps > 0 {
            let f = Double(steps)
            // 四舍五入而不是向下取整：连击刚进 2 档就多一记脉冲。
            // 向下取整会让 combo=2 只有 +0.05 强度的变化，实测几乎摸不出来，
            // 而 Demo 里 combo 1→2 是 [18] → [14,26,14]（多一下），必须保住这个"多一下"。
            let extraPulses = Int((f * Tune.Haptics.comboPulseStep).rounded())
            if r.kind != .buzz { r.pulses += extraPulses }
            r.intensity += Tune.Haptics.comboIntensityStep * Float(steps)
            r.sharpness += Tune.Haptics.comboSharpnessStep * Float(steps)
            r.buzzMs *= 1 + Tune.Haptics.comboDurationScaleStep * f
        }

        // --- 方向：只掰 sharpness 的走向 ---
        let sign = side.sharpnessSweepSign
        if sign != 0 {
            let d = Tune.Haptics.sideSharpnessDelta * sign
            // 左滑从钝起步、往锐走；右滑反过来。总跨度不变，只是起点和方向镜像。
            r.sharpness -= d * 0.5
            r.pulseSharpnessDelta += d
        }

        // --- 全局强度 ---
        r.intensity *= Float(power)

        r.intensity = r.intensity.clamped(to: Tune.Haptics.intensityRange)
        r.sharpness = r.sharpness.clamped(to: Tune.Haptics.sharpnessRange)
        // 上限沿用 v2 的值（原先写在 Tune.HapticsLab 的滑杆区间里，随调试面板一起删掉后
        // 搬进 Tune.Haptics 成为纯粹的安全上限）：连击叠加不能把脉冲数/持续段推到失控。
        r.pulses = min(max(r.pulses, 0), Tune.Haptics.pulsesHardMax)
        r.buzzMs = min(max(r.buzzMs, 0), Tune.Haptics.buzzMsHardMax)
        return r
    }
}

// MARK: - 包络求值

extension HapticRecipe {

    /// 归一化时间 u∈[0,1] 上的振幅系数（0...1）。
    ///
    /// flat / rampUp / rampDown 共用一个梯形：`attackFraction` 上升、`decayFraction` 下降，
    /// 差别只在 attack/decay 的取值和**缓动曲率**：
    ///   · rampDown 用凸曲线（一开始掉得快）—— 更像"敲一下然后散掉"
    ///   · rampUp 用凹曲线（一开始涨得慢）—— 更像"憋着劲涨上来"
    /// stutter 在梯形之上再乘一个振荡器。
    func envelopeAmplitude(atNormalized u: Float) -> Float {
        let t = u.clamped(to: 0...1)
        let a = attackFraction.clamped(to: 0...0.98)
        let d = decayFraction.clamped(to: 0...0.98)

        var base: Float = 1
        if a > 0, t < a {
            let x = t / a
            base = envelope == .rampUp ? x * x : x          // 凹：慢起
        } else if d > 0, t > 1 - d {
            let x = (1 - t) / d                              // 1 → 0
            base = envelope == .rampDown ? x * x : x         // 凸：快落
        }
        // attack + decay > 1 时两段会重叠，取较小值兜底，避免中段突然超过 1
        if a > 0, d > 0, a + d > 1 {
            let rise = min(t / a, 1)
            let fall = min((1 - t) / d, 1)
            base = min(rise, fall)
            if envelope == .rampUp { base *= base }
            if envelope == .rampDown { base *= base }
        }

        guard envelope.isStutter, stutterHz > 0 else { return base.clamped(to: 0...1) }

        // 断续：把振幅在 [stutterFloor, 1] 之间来回推。谷值不归零 ——
        // 归零会被知觉切成"好几下独立的震"，而我们要的是"连着的一条，但发抖"。
        let seconds = Double(t) * max(buzzMs, 1) / 1000
        let phase: Double
        if envelope == .stutterAccelerating {
            // 频率线性从 f 涨到 3f，相位是频率的积分：∫f(1+2t)dt = f·(t + t²)
            let tt = Double(t)
            phase = 2 * .pi * stutterHz * (seconds + tt * tt * max(buzzMs, 1) / 1000)
        } else {
            phase = 2 * .pi * stutterHz * seconds
        }
        let osc = Float(0.5 + 0.5 * sin(phase))
        let floorV = Tune.Haptics.stutterFloor
        return (base * (floorV + (1 - floorV) * osc)).clamped(to: 0...1)
    }

    /// 归一化时间上的 sharpness（绝对值，已含扫描）
    func sharpnessValue(atNormalized u: Float) -> Float {
        (sharpness + pulseSharpnessDelta * u.clamped(to: 0...1))
            .clamped(to: Tune.Haptics.sharpnessRange)
    }
}

// MARK: - 渲染成 CHHapticPattern

/// 把 `HapticRecipe` 编译成 CoreHaptics 的事件 + 参数曲线。
///
/// 单独拆出来是为了让**设置页的试触**和**运行时播放**走同一条渲染路径 ——
/// 否则"设置里试的"和"实际玩到的"会不是一个东西。
struct HapticPatternBuilder {

    struct Rendered {
        var events: [CHHapticEvent]
        var curves: [CHHapticParameterCurve]
        /// 这一 pattern 的总长（s）
        var duration: TimeInterval
        /// 知觉上的"重音"落在哪（s，相对 pattern 起点）。同帧对齐音频时用它当锚。
        var accentOffset: TimeInterval
    }

    static func render(_ recipe: HapticRecipe) throws -> Rendered? {
        guard !recipe.isSilent else { return nil }

        var events: [CHHapticEvent] = []
        var curves: [CHHapticParameterCurve] = []

        let gap = max(recipe.gapMs / 1000, Tune.Haptics.minEventGap)
        let pulseCount = recipe.kind == .buzz ? 0 : max(recipe.pulses, 0)

        // ---- 瞬态段 ----
        var lastPulseTime: TimeInterval = 0
        if pulseCount > 0 {
            let span = Float(max(pulseCount - 1, 1))
            for i in 0..<pulseCount {
                let u = Float(i) / span
                let t = TimeInterval(i) * gap
                lastPulseTime = t
                let amp = recipe.intensity * pow(recipe.pulseIntensityFalloff, Float(i))
                guard amp > 0.01 else { continue }
                events.append(CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity,
                                               value: amp.clamped(to: Tune.Haptics.intensityRange)),
                        CHHapticEventParameter(parameterID: .hapticSharpness,
                                               value: recipe.sharpnessValue(atNormalized: u))
                    ],
                    relativeTime: t
                ))
            }
        }

        // ---- 持续段 ----
        var duration = lastPulseTime
        if recipe.kind != .tap, recipe.buzzMs > 0 {
            // hybrid：尾音从最后一记瞬态开始；buzz：从 0 开始
            let start = recipe.kind == .hybrid ? lastPulseTime : 0
            let len = max(recipe.buzzMs / 1000, Tune.Haptics.minContinuousDuration)

            events.append(CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity,
                                           value: recipe.intensity.clamped(to: Tune.Haptics.intensityRange)),
                    CHHapticEventParameter(parameterID: .hapticSharpness,
                                           value: recipe.sharpness)
                ],
                relativeTime: start,
                duration: len
            ))

            // 参数曲线：CoreHaptics 的 controlPoint.relativeTime 是**相对该曲线自身的
            // relativeTime**，所以曲线整体挂在 start 上，控制点从 0 开始算。
            let n = max(Tune.Haptics.curveResolution, 2)
            var ampPoints: [CHHapticParameterCurve.ControlPoint] = []
            var sharpPoints: [CHHapticParameterCurve.ControlPoint] = []
            ampPoints.reserveCapacity(n)
            sharpPoints.reserveCapacity(n)
            for i in 0..<n {
                let u = Float(i) / Float(n - 1)
                let t = TimeInterval(u) * len
                ampPoints.append(.init(relativeTime: t, value: recipe.envelopeAmplitude(atNormalized: u)))
                sharpPoints.append(.init(relativeTime: t, value: recipe.sharpnessValue(atNormalized: u)))
            }
            curves.append(CHHapticParameterCurve(parameterID: .hapticIntensityControl,
                                                 controlPoints: ampPoints,
                                                 relativeTime: start))
            curves.append(CHHapticParameterCurve(parameterID: .hapticSharpnessControl,
                                                 controlPoints: sharpPoints,
                                                 relativeTime: start))

            duration = start + len
        }

        guard !events.isEmpty else { return nil }
        if events.count > Tune.Haptics.maxEventsPerPattern {
            events = Array(events.prefix(Tune.Haptics.maxEventsPerPattern))
        }

        // 重音位置：tap/hybrid 的第一记瞬态就是重音；纯 buzz 的重音在包络峰值处。
        let accent: TimeInterval
        if pulseCount > 0 {
            accent = 0
        } else {
            let n = max(Tune.Haptics.curveResolution, 2)
            var best: (Float, TimeInterval) = (-1, 0)
            for i in 0..<n {
                let u = Float(i) / Float(n - 1)
                let v = recipe.envelopeAmplitude(atNormalized: u)
                if v > best.0 { best = (v, TimeInterval(u) * duration) }
            }
            accent = best.1
        }

        return Rendered(events: events, curves: curves, duration: duration, accentOffset: accent)
    }

    static func pattern(for recipe: HapticRecipe) throws -> (CHHapticPattern, Rendered)? {
        guard let r = try render(recipe) else { return nil }
        let p = try CHHapticPattern(events: r.events, parameterCurves: r.curves)
        return (p, r)
    }
}

// MARK: - 摘要文案

extension HapticRecipe {

    /// 一行摘要，设置页的预设列表里显示
    var summaryLine: String {
        var parts: [String] = [kind.label]
        if kind != .buzz, pulses > 0 {
            parts.append("×\(pulses)")
            if pulses > 1 { parts.append("间隔 \(Int(gapMs))ms") }
        }
        if kind != .tap, buzzMs > 0 {
            parts.append("\(Int(buzzMs))ms \(envelope.label)")
        }
        parts.append("强 \(Int(intensity * 100))%")
        parts.append("锐 \(Int(sharpness * 100))%")
        return parts.joined(separator: " · ")
    }
}

// MARK: - 小工具

extension Comparable {
    func clamped(to r: ClosedRange<Self>) -> Self {
        min(max(self, r.lowerBound), r.upperBound)
    }
}
