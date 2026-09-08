//
//  HapticsService.swift
//  触感 —— CoreHaptics 播放器（v2）
//
//  ## v1 为什么"预设摸不出区别"（根因，按影响排序）
//
//  1. **连击覆盖把预设吃了**。`fireSide` 里 `combo >= 2` 就整条换成 `COMBO_HAPTIC[tier]`，
//     用户选的预设直接不参与运算。而实际使用中连击几乎一直 ≥2 → 换预设永远没反应。
//     这是逻辑 bug，不是手感问题。v2 改成"连击调制预设"（见 HapticRecipe.modulated）。
//  2. **全是 transient**。Web `vibrate([42])` 是马达连振 42ms，v1 却把 ms 折成 transient 的
//     振幅。Taptic 的 transient 不管强弱都是同一个"哒"，于是"长/短""闷/糙"这些最好分辨的
//     维度全丢了。v2 引入 `.hapticContinuous` + `CHHapticParameterCurve` 包络。
//  3. **强度被压窄**。`clamp(ms/46, .25, 1) × power(0.75)` → light 0.19，几乎无感。
//  4. **引擎自动关机 + 播放前同步 start()**。`isAutoShutdownEnabled = true` 空闲即停，
//     再播时 `engine.start()` 是**异步**完成的，紧随其后 `player.start()` 排的第一个 event
//     很容易被丢 —— 单事件预设于是完全不响。v2 引擎常驻 + 启动状态机 + 冷启动预热。
//  5. **sharpness 只有两档**（0.72 / 0.42），所有预设共用 → 音色零区分。
//
//  ## v2 的结构
//
//      HapticRecipe（参数化预设）
//        └─ modulated(combo:side:power:)   连击/方向/全局强度调制
//             └─ HapticPatternBuilder      渲染成 events + parameterCurves
//                  └─ HapticsService       缓存 player、常驻引擎、排到绝对时刻
//
//  设置页的「试触」走的是**同一条**渲染路径，所以设置里试出来的手感就是玩到的手感。
//
//  不支持 CoreHaptics 的机型降级到 UIImpactFeedbackGenerator（只能近似）。
//

import CoreHaptics
import Foundation
import OSLog
import UIKit

final class HapticsService {

    static let shared = HapticsService()

    private static let log = Logger(subsystem: "com.swipeclean.app", category: "haptics")

    // MARK: 硬件能力

    /// 机器有没有 Taptic Engine。false 时全部走 UIImpactFeedbackGenerator 降级。
    let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    /// 支不支持 `CHHapticParameterCurve`（包络）。理论上 iOS 13+ 都支持，留个开关便于排查。
    let supportsAudio = CHHapticEngine.capabilitiesForHardware().supportsAudio

    // MARK: 引擎

    private var engine: CHHapticEngine?

    /// 引擎的运行状态。**这是修根因 (4) 的核心**：不再"每次播放前 try start()"，
    /// 而是显式跟踪状态，只在真的停了才异步重启，播放路径上零阻塞。
    private enum EngineState { case absent, starting, running, failed }
    private var state: EngineState = .absent
    private var restartAttempts = 0

    /// 编译好的 player 缓存。key = 预设 + 调制参数的指纹。
    /// 每次滑动都重新 `CHHapticPattern(events:)` + `makePlayer` 要 1~3ms 主线程，
    /// 连击连发时会累积成可感的抖动 —— 缓存掉。
    private var playerCache: [String: CHHapticPatternPlayer] = [:]
    private var cacheOrder: [String] = []
    private let cacheLimit = 48

    // MARK: 可调状态

    /// 全局强度（Demo CFG.pow = 75 → 0.75）
    var power: Double = Tune.Haptics.defaultPower

    /// 当前预设 key。写入时做 v1→v2 迁移，老用户不会掉到"关闭"。
    var presetKey: String = Tune.Haptics.defaultRecipeKey {
        didSet {
            if resolve(presetKey) == nil,
               let mapped = Tune.Haptics.legacyKeyMap[presetKey] {
                Self.log.notice("预设 key 迁移 \(self.presetKey, privacy: .public) → \(mapped, privacy: .public)")
                presetKey = mapped
            }
        }
    }

    /// 触感相对音频的提前量（s）。负值 = 提前发。真机实测用。
    var hapticLeadSec: Double = Tune.Sync.hapticLeadSec

    // 「叫」跟震的节流（Demo 用 VIB_GAP / VIB_MAX 双保险）。来源: app.js:176-184
    private var lastTickAt: TimeInterval = 0
    private var tickCount = 0

    private lazy var lightFallback = UIImpactFeedbackGenerator(style: .light)
    private lazy var mediumFallback = UIImpactFeedbackGenerator(style: .medium)
    private lazy var heavyFallback = UIImpactFeedbackGenerator(style: .heavy)

    // MARK: - 诊断

    /// 实时诊断（Console 日志 / debug HUD 用）。"没感觉"时第一步就看这个。
    struct Diagnostics {
        var supportsHaptics: Bool
        var engineRunning: Bool
        var lastError: String?
        var lastRecipeKey: String
        var lastEventCount: Int
        var lastTransientCount: Int
        var lastContinuousCount: Int
        var lastCurveCount: Int
        var lastPeakIntensity: Float
        var lastBuildMs: Double
        var cachedPlayers: Int
        var usingFallback: Bool
    }

    private(set) var diagnostics = Diagnostics(
        supportsHaptics: false, engineRunning: false, lastError: nil,
        lastRecipeKey: "-", lastEventCount: 0, lastTransientCount: 0,
        lastContinuousCount: 0, lastCurveCount: 0, lastPeakIntensity: 0,
        lastBuildMs: 0, cachedPlayers: 0, usingFallback: false
    )

    private init() {
        diagnostics.supportsHaptics = supportsHaptics
        diagnostics.usingFallback = !supportsHaptics
    }

    // MARK: - 生命周期

    func prepare() {
        Self.log.notice("""
            准备触感：supportsHaptics=\(self.supportsHaptics, privacy: .public) \
            supportsAudio=\(self.supportsAudio, privacy: .public)
            """)
        guard supportsHaptics else {
            // 降级路径也要 prepare，否则第一下会有 ~50ms 的马达唤醒延迟
            lightFallback.prepare()
            mediumFallback.prepare()
            heavyFallback.prepare()
            diagnostics.lastError = "本机不支持 CoreHaptics，已降级到 UIImpactFeedbackGenerator"
            return
        }
        guard engine == nil else { startIfNeeded(); return }

        do {
            let e = try CHHapticEngine()
            e.playsHapticsOnly = true
            // 【根因 4】必须 false。auto shutdown 会让引擎空闲即停，
            // 之后第一次播放的首个 event 极易被吞。常驻的代价只是极小的待机功耗。
            e.isAutoShutdownEnabled = Tune.Haptics.autoShutdown

            // 注意：这两个 handler 由 CoreHaptics 在**任意队列**回调，
            // 而 state / playerCache 只在主线程读写 → 必须切回主线程，否则是数据竞争。
            e.resetHandler = { [weak self] in
                DispatchQueue.main.async {
                    guard let self else { return }
                    Self.log.error("引擎被系统 reset，清空 player 缓存并重启")
                    self.invalidateCache()
                    self.state = .absent
                    self.startIfNeeded()
                }
            }
            e.stoppedHandler = { [weak self] reason in
                DispatchQueue.main.async {
                    guard let self else { return }
                    Self.log.error("引擎停止，reason=\(reason.rawValue, privacy: .public)")
                    self.invalidateCache()
                    self.diagnostics.engineRunning = false
                    switch reason {
                    case .engineDestroyed, .gameControllerDisconnect:
                        self.engine = nil
                        self.state = .absent
                    default:
                        // 含 idleTimeout / audioSessionInterrupt / systemError / applicationSuspended
                        self.state = .absent
                    }
                }
            }
            engine = e
            state = .absent
            startIfNeeded { [weak self] in
                guard let self, Tune.Haptics.warmupOnStart else { return }
                self.warmUp()
            }
        } catch {
            engine = nil
            state = .failed
            diagnostics.lastError = "CHHapticEngine 创建失败：\(error.localizedDescription)"
            Self.log.error("CHHapticEngine 创建失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 异步启动引擎。**播放路径绝不调用同步 start()** —— 那是 v1 掉事件的直接原因。
    private func startIfNeeded(_ done: (() -> Void)? = nil) {
        guard let engine else { done?(); return }
        switch state {
        case .running:
            done?()
            return
        case .starting:
            return
        case .absent, .failed:
            break
        }
        state = .starting
        engine.start { [weak self] error in
            guard let self else { return }
            DispatchQueue.main.async {
                if let error {
                    self.restartAttempts += 1
                    self.state = .failed
                    self.diagnostics.engineRunning = false
                    self.diagnostics.lastError = "引擎启动失败：\(error.localizedDescription)"
                    Self.log.error("引擎启动失败(第 \(self.restartAttempts) 次)：\(error.localizedDescription, privacy: .public)")
                    guard self.restartAttempts < Tune.Haptics.restartMaxAttempts else { return }
                    let backoff = Tune.Haptics.restartBackoffSec * Double(self.restartAttempts)
                    DispatchQueue.main.asyncAfter(deadline: .now() + backoff) { [weak self] in
                        self?.state = .absent
                        self?.startIfNeeded()
                    }
                } else {
                    self.restartAttempts = 0
                    self.state = .running
                    self.diagnostics.engineRunning = true
                    self.diagnostics.lastError = nil
                    Self.log.notice("引擎已启动")
                    done?()
                }
            }
        }
    }

    /// 冷启动预热：空跑一个几乎为 0 的 pattern，把 Taptic 的时钟/DSP 全部推起来。
    /// 不做这一步的话，App 打开后**第一下**滑动的触感明显比后面弱。
    private func warmUp() {
        var r = Tune.Haptics.recipes[0]
        r.intensity = 0.001
        r.sharpness = 0.5
        play(recipe: r, afterDelay: nil, cacheKey: nil)
        Self.log.notice("触感预热完成")
    }

    func enterForeground() {
        guard supportsHaptics else { return }
        if engine == nil { prepare() } else { startIfNeeded() }
    }

    func enterBackground() {
        // 只 stop，不销毁：回前台 startIfNeeded 就能立刻用，省掉重建引擎的几十毫秒
        invalidateCache()
        state = .absent
        diagnostics.engineRunning = false
        engine?.stop(completionHandler: nil)
    }

    // MARK: - 预设查表

    /// 只查 6 个内置预设（+「关闭」）。
    ///
    /// v3 之前这里还会先查 `lab?.custom`（自定义预设）。那条分支其实**从来没生效过** ——
    /// 工程里没有任何地方给 `HapticsService.lab` 赋过值，是条死链。随震动调试面板一起删掉。
    func resolve(_ key: String) -> HapticRecipe? {
        Tune.Haptics.recipes.first { $0.key == key }
    }

    var currentRecipe: HapticRecipe {
        resolve(presetKey)
            ?? Tune.Haptics.recipes.first { $0.key == Tune.Haptics.defaultRecipeKey }
            ?? Tune.Haptics.recipes[0]
    }

    /// 所有可选预设（设置页用）
    var availableRecipes: [HapticRecipe] { Tune.Haptics.recipes }

    // MARK: - 对外接口（与 Demo 的 Haptic.fire / Haptic.tick 一一对应）

    /// 一次删除的主震。来源: app.js:160-168 `hapticSide()`
    ///
    /// v2：预设 **不再被连击替换**，而是被连击调制。方向只掰 sharpness 走向。
    func fireSide(_ side: SwipeSide, combo: Int, tierIndex: Int) {
        fire(recipe: currentRecipe, side: side.hapticSide, combo: combo, at: nil)
    }

    /// 与音节发声时刻对齐的版本：`delay` 是"从现在起多少秒后"（= FrameAnchor.hapticDelay）。
    ///
    /// 为什么用相对延迟而不是绝对时刻：`CHHapticEngine.currentTime` 的绝对基准 Apple
    /// 没有做公开承诺（实测与 mach 时钟同源，但不该赌），而"相对现在多少秒"是文档保证的。
    /// 关键是**不再用 `asyncAfter`** —— 那是 ±8ms 抖动的来源，触感自己排能压到 ±1ms 内。
    func fireSide(_ side: SwipeSide, combo: Int, tierIndex: Int, afterDelay delay: Double) {
        fire(recipe: currentRecipe, side: side.hapticSide, combo: combo,
             afterDelay: delay + hapticLeadSec)
    }

    /// 组末长震。来源: app.js:1210 `Haptic.fire(D.RELEASE_HAPTIC, 1)`
    func fireRelease() {
        fire(recipe: Tune.Haptics.releaseRecipe, side: .neutral, combo: 0, at: nil, powerOverride: 1)
    }

    /// 组末长震（排到锚点，用于与菜单/背景/音频同帧）
    func fireRelease(afterDelay delay: Double) {
        fire(recipe: Tune.Haptics.releaseRecipe, side: .neutral, combo: 0,
             afterDelay: delay + hapticLeadSec, powerOverride: 1)
    }

    /// 组末预热：提前把组末长震那条 pattern 编译进缓存。
    ///
    /// 首次 `makePlayer(with:)` 实测 3~9ms（pattern 越复杂越久），落在爆发那一帧上就是可见的一顿。
    /// 预热只编译不播放，所以对用户完全无感。
    func prewarmRelease() {
        guard supportsHaptics, let engine, state != .failed else { return }
        let r = Tune.Haptics.releaseRecipe.modulated(combo: 0, side: .neutral, power: 1)
        let key = "\(Tune.Haptics.releaseRecipe.key)|0|neutral|100"
        guard playerCache[key] == nil else { return }
        measureMain("预热组末触感", warnMs: Tune.Sync.mainThreadWarnMs) {
            do {
                guard let (pattern, _) = try HapticPatternBuilder.pattern(for: r) else { return }
                store(try engine.makePlayer(with: pattern), for: key)
            } catch {
                Self.log.error("组末触感预热失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 设置页的试触：完全不受连击和方向影响，纯粹听预设本身
    func preview(_ recipe: HapticRecipe, side: HapticSide = .neutral, combo: Int = 0) {
        fire(recipe: recipe, side: side, combo: combo, at: nil)
    }

    /// UI 用的短震（撤销 / 提交 / 菜单升起 …）。来源: app.js:169-171 `uiHaptic()`
    /// 保留 Demo 的 ms 数组入参，内部转成等价的 tap 序列 —— UI 提示音不需要"性格"，
    /// 所以这里不走预设，避免用户选了「涌浪」以后连点个撤销都要嗡 300ms。
    func ui(_ pattern: [Double], intensity: Double = 0.6) {
        let ons = pattern.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        guard !ons.isEmpty else { return }
        let gap = pattern.enumerated().filter { $0.offset % 2 == 1 }.map(\.element).first ?? 40
        var r = HapticRecipe(
            key: "__ui", name: "UI", blurb: "",
            kind: .tap, pulses: ons.count, gapMs: max(gap, Tune.Haptics.minEventGap * 1000),
            intensity: Float(intensity), sharpness: 0.66,
            buzzMs: 0, envelope: .flat,
            attackFraction: 0, decayFraction: 0,
            stutterHz: 0, pulseIntensityFalloff: 0.86, pulseSharpnessDelta: 0
        )
        // 预设选「关闭」时 UI 震也一起静音，符合用户预期
        if currentRecipe.isSilent { return }
        r.intensity = Float(intensity) * Float(max(power, 0.2))
        play(recipe: r, afterDelay: nil, cacheKey: "ui:\(ons.count):\(Int(gap)):\(Int(intensity * 100)):\(Int(power * 100))")
    }

    /// 「叫」连发的跟震：一声一记极短 transient。来源: app.js:176-188 `vibTick()`
    /// 刻意**不走预设** —— 跟震是节奏标记，如果它也带预设的性格，密集连发时会糊成一团。
    func tick(scale: Double) {
        guard !currentRecipe.isSilent else { return }
        let now = CACurrentMediaTime()
        guard (now - lastTickAt) * 1000 >= Tune.Haptics.tickGapMs,
              tickCount < Tune.Haptics.tickMaxPerGesture else { return }
        lastTickAt = now
        tickCount += 1
        let i = Float(scale * power).clamped(to: Tune.Haptics.tickIntensityRange)
        playSingle(intensity: i, sharpness: Tune.Haptics.tickSharpness, key: "tick:\(Int(i * 50))")
    }

    /// 每次手势开始时清零跟震计数。来源: app.js:177 `vibReset()`
    func resetTickBudget() { tickCount = 0 }

    /// 阈值预告：只震不响。来源: app.js:500
    func precue() {
        guard !currentRecipe.isSilent else { return }
        playSingle(intensity: Float(min(1, power * 0.8)), sharpness: 0.9, key: "precue:\(Int(power * 50))")
    }

    // MARK: - 播放

    private func fire(recipe: HapticRecipe, side: HapticSide, combo: Int,
                      at when: Double? = nil, afterDelay delay: Double? = nil,
                      powerOverride: Double? = nil) {
        let p = powerOverride ?? power
        guard !recipe.isSilent, p > Tune.Haptics.powerFloor else { return }
        let modulated = recipe.modulated(combo: combo, side: side, power: p)
        // 指纹：同一预设 + 同一连击档 + 同一方向 + 同一强度 → 复用已编译的 player
        let key = "\(recipe.key)|\(min(combo, Tune.Haptics.comboMaxTier))|\(side)|\(Int(p * 100))"
        play(recipe: modulated, afterDelay: delay ?? when, cacheKey: key)
    }

    private func play(recipe: HapticRecipe, afterDelay delay: Double?, cacheKey: String?) {
        guard supportsHaptics, let engine, state != .failed else {
            fallbackPlay(recipe)
            return
        }
        // 引擎没跑就先踢一脚（异步），本次仍然尝试排 —— CoreHaptics 允许在 starting 期间排。
        if state != .running { startIfNeeded() }

        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            let player: CHHapticPatternPlayer
            if let cacheKey, let cached = playerCache[cacheKey] {
                player = cached
            } else {
                guard let (pattern, rendered) = try HapticPatternBuilder.pattern(for: recipe) else { return }
                player = try engine.makePlayer(with: pattern)
                if let cacheKey { store(player, for: cacheKey) }
                recordDiagnostics(recipe: recipe, rendered: rendered, buildMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000)
            }
            // 相对排程：CoreHaptics 自己按 `engine.currentTime + delay` 落点，
            // 精度由 haptic 渲染线程保证，不受主线程抖动影响。
            if let delay, delay > Tune.Haptics.minScheduleLeadSec {
                try player.start(atTime: engine.currentTime + delay)
            } else {
                try player.start(atTime: CHHapticTimeImmediate)
            }
        } catch {
            diagnostics.lastError = "播放失败：\(error.localizedDescription)"
            Self.log.error("触感播放失败：\(error.localizedDescription, privacy: .public)")
            // 引擎可能已经死了，标脏后走降级，下一帧再重启
            state = .absent
            invalidateCache()
            startIfNeeded()
            fallbackPlay(recipe)
        }
    }

    private func playSingle(intensity: Float, sharpness: Float, key: String) {
        var r = HapticRecipe(
            key: "__single", name: "single", blurb: "",
            kind: .tap, pulses: 1, gapMs: 0,
            intensity: intensity, sharpness: sharpness,
            buzzMs: 0, envelope: .flat,
            attackFraction: 0, decayFraction: 0,
            stutterHz: 0, pulseIntensityFalloff: 1, pulseSharpnessDelta: 0
        )
        r.intensity = intensity.clamped(to: Tune.Haptics.intensityRange)
        play(recipe: r, afterDelay: nil, cacheKey: key)
    }

    // MARK: - player 缓存

    private func store(_ player: CHHapticPatternPlayer, for key: String) {
        playerCache[key] = player
        cacheOrder.append(key)
        while cacheOrder.count > cacheLimit {
            let victim = cacheOrder.removeFirst()
            playerCache.removeValue(forKey: victim)
        }
        diagnostics.cachedPlayers = playerCache.count
    }

    /// 引擎重启后旧 player 全部失效，必须清掉，否则 `player.start` 会抛 engineNotRunning
    private func invalidateCache() {
        playerCache.removeAll()
        cacheOrder.removeAll()
        diagnostics.cachedPlayers = 0
    }

    // MARK: - 诊断记录

    private func recordDiagnostics(recipe: HapticRecipe, rendered: HapticPatternBuilder.Rendered, buildMs: Double) {
        var transient = 0, continuous = 0
        for e in rendered.events {
            if e.type == .hapticTransient { transient += 1 }
            if e.type == .hapticContinuous { continuous += 1 }
        }
        diagnostics.lastRecipeKey = recipe.key
        diagnostics.lastEventCount = rendered.events.count
        diagnostics.lastTransientCount = transient
        diagnostics.lastContinuousCount = continuous
        diagnostics.lastCurveCount = rendered.curves.count
        diagnostics.lastPeakIntensity = recipe.intensity
        diagnostics.lastBuildMs = buildMs
        diagnostics.engineRunning = state == .running
        diagnostics.usingFallback = false
        Self.log.debug("""
            排触感 \(recipe.key, privacy: .public)：\
            transient=\(transient) continuous=\(continuous) curves=\(rendered.curves.count) \
            peak=\(recipe.intensity) dur=\(rendered.duration * 1000, format: .fixed(precision: 1))ms \
            build=\(buildMs, format: .fixed(precision: 2))ms
            """)
    }

    // MARK: - 降级

    /// 不支持 CoreHaptics：只能用 3 档 impact 近似。
    /// 会尽量保留"脉冲个数"这一维（asyncAfter 排），但包络/sharpness 全部丢失 ——
    /// 所以 diagnostics.usingFallback 会置位，日志里能看到"预设差异被压缩"。
    private func fallbackPlay(_ recipe: HapticRecipe) {
        diagnostics.usingFallback = true
        let peak = recipe.intensity
        let generator: UIImpactFeedbackGenerator
        switch recipe.kind {
        case .buzz:  generator = heavyFallback     // 持续段没法模拟，至少给最重的
        case .hybrid: generator = mediumFallback
        case .tap:   generator = peak >= 0.75 ? heavyFallback : (peak >= 0.4 ? mediumFallback : lightFallback)
        }
        let count = max(1, min(recipe.kind == .buzz ? 1 : recipe.pulses, 4))
        let gap = max(recipe.gapMs / 1000, 0.03)
        for i in 0..<count {
            let amp = CGFloat((peak * pow(recipe.pulseIntensityFalloff, Float(i))).clamped(to: 0.05...1))
            if i == 0 {
                generator.impactOccurred(intensity: amp)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + gap * Double(i)) {
                    generator.impactOccurred(intensity: amp)
                }
            }
        }
    }
}

// MARK: - SwipeSide 桥接

extension SwipeSide {
    var hapticSide: HapticSide {
        switch self {
        case .left: return .left
        case .right: return .right
        }
    }
}
