//
//  FrameSync.swift
//  「同帧起跑」的时间锚 —— 组末结算卡顿的根治手段
//
//  ## 为什么需要它
//
//  Web Demo 里 `playRelease()` 的收尾动作全在**同一个 rAF 回调**里执行：
//  移除 freeze、burst flash、rainbow、rings、shards、rush、shake、hitstop、
//  openGateSheet、音效、震动 —— 浏览器天然把它们塞进同一帧，所以看起来严丝合缝。
//
//  iOS 上这四条链路各有自己的时间轴，v1 直接各自"立即开始"，于是必然错开：
//
//  | 链路 | v1 的启动方式 | 实际落地时刻 |
//  |---|---|---|
//  | 菜单动画 | SwiftUI `withAnimation` + `.sheet` 条件视图 | 下一次 SwiftUI 提交（+1~3 帧，首次还要构建视图 +40ms） |
//  | 背景特效 | `releaseBurst += 1` → SwiftUI → Coordinator → 等缩略图（≤120ms） | +40~160ms |
//  | 音效 | `scheduleBuffer(at: now())` | 被 scheduleLead 夹住，+8~20ms，还没减 outputLatency |
//  | 触感 | `DispatchQueue.main.asyncAfter` | ±8ms 抖动，引擎冷启还要再吞一发 |
//
//  错开 40~160ms 在手感上就是"菜单先跳出来，然后才轰一声"——用户报的"卡顿"其实
//  大半是**不同步**，不是掉帧。
//
//  ## 做法
//
//  iOS 上这四者底层是同一个 mach 时钟：
//
//      CACurrentMediaTime() == AVAudioTime.seconds(forHostTime: mach_absolute_time())
//      CADisplayLink.targetTimestamp 也在这个基准上
//      音频 engine 秒数 = 上述值 - hostZero
//      CHHapticEngine.currentTime 用相对偏移换算（不假设它的绝对基准）
//
//  于是：拿 CADisplayLink 的 `targetTimestamp` 往后推 N 帧得到一个**未来的帧边界**，
//  把它同时翻译成 CoreAnimation 的 beginTime、音频的 AVAudioTime、CoreHaptics 的
//  绝对时刻，四条链路各自"排到"这个时刻。到点时它们在同一帧内一起出现。
//
//  预留 N 帧是必须的：主线程要有时间把视图布局、pattern 编译、buffer 排完。
//  N=2 在 120Hz 上是 16.6ms，用户完全感知不到"迟到"，却足够吸收抖动。
//

import Foundation
import OSLog
import QuartzCore
import UIKit

/// 一个"未来的帧边界"，以及它在四条时间轴上的坐标
struct FrameAnchor {
    /// CoreAnimation / CADisplayLink 基准（= CACurrentMediaTime）
    let mediaTime: CFTimeInterval
    /// 音频调度器的 engine 秒数；音频引擎没起来时为 nil
    let audioEngineTime: Double?
    /// 触感相对"现在"的延迟（s）。CHHapticEngine.currentTime 的绝对基准没有公开保证，
    /// 所以只用相对量，调用方 `engine.currentTime + hapticDelay`。
    let hapticDelay: TimeInterval
    /// 当前帧间隔（120Hz ≈ 0.00833）
    let frameInterval: CFTimeInterval
    /// 生成锚点的时刻（用于统计"锚点提前了多少"）
    let createdAt: CFTimeInterval
    /// 往后推了几帧
    let framesAhead: Int

    /// 距离现在还有多久（s）
    var lead: CFTimeInterval { mediaTime - createdAt }

    /// 已经过期（主线程被卡住导致锚点落到过去）—— HUD 会把它标红
    var isStale: Bool { lead <= 0 }
}

/// 组末结算一次的时序实测记录，喂给 debug HUD
struct SyncSample {
    var label: String
    /// 从触发到锚点的提前量（ms）
    var leadMs: Double
    /// 锚点 → CoreAnimation 首帧真实呈现（ms，理想 0）
    var animDeltaMs: Double
    /// 锚点 → 音频排定时刻（ms，理想 0；含 outputLatency 补偿后的残差）
    var audioDeltaMs: Double
    /// 锚点 → 触感排定时刻（ms）
    var hapticDeltaMs: Double
    /// 这一帧主线程耗时（ms）—— 真正的"卡顿"指标
    var mainThreadMs: Double
    /// 锚点是否已过期
    var stale: Bool
    var at: Date = Date()
}

final class FrameSync {

    static let shared = FrameSync()
    private static let log = Logger(subsystem: "com.swipeclean.app", category: "framesync")

    // MARK: 帧时钟

    private var lastTimestamp: CFTimeInterval = 0
    private var lastTarget: CFTimeInterval = 0
    private var lastDuration: CFTimeInterval = 1.0 / 60

    /// 由 PerfMonitor 的 CADisplayLink 每帧喂进来 —— 复用它那一条 link，不再多开一条。
    func capture(_ link: CADisplayLink) {
        lastTimestamp = link.timestamp
        lastTarget = link.targetTimestamp
        // targetTimestamp - timestamp 在 ProMotion 变频时会跳，用它当帧长比 link.duration 准
        let d = link.targetTimestamp - link.timestamp
        if d > 0.002, d < 0.05 { lastDuration = d }
        drainScheduled(target: link.targetTimestamp)
        // 锚点帧已经真的上屏了（link.timestamp = 上一帧的呈现时刻）→ 结算这次实测
        if let p = pending, link.timestamp >= p.anchor.mediaTime {
            noteFirstFrame(presentedAt: link.timestamp)
        }
        // 组末零等待的三个毫秒数也靠这条 link 收口（默认关闭，见 GateTiming）
        GateTiming.shared.noteFrame(timestamp: link.timestamp)
    }

    var frameInterval: CFTimeInterval { lastDuration }
    var estimatedFPS: Double { lastDuration > 0 ? 1 / lastDuration : 60 }

    // MARK: 锚点

    /// 生成一个"往后 N 帧"的共同起跑线。
    ///
    /// 注意用的是 `targetTimestamp`（下一帧的**预定呈现时刻**）而不是 `timestamp`（当前帧
    /// 开始渲染的时刻）—— 我们要对齐的是"用户眼睛看到的那一刻"，那就是 target。
    func anchor(framesAhead: Int = Tune.Sync.anchorFrames) -> FrameAnchor {
        let now = CACurrentMediaTime()
        let interval = lastDuration
        let base: CFTimeInterval
        if lastTarget > now {
            base = lastTarget
        } else {
            // display link 还没跑起来（冷启动第一帧）或已经落后：从现在往前对齐到下一个帧边界
            base = now + max(Tune.Sync.anchorFallbackSec, interval)
        }
        let media = base + interval * Double(max(framesAhead - 1, 0))

        let audio = SerialSyllableScheduler.shared.engineTime(forMediaTime: media)
            .map { $0 - SerialSyllableScheduler.shared.outputLatencySec }

        return FrameAnchor(
            mediaTime: media,
            audioEngineTime: audio,
            hapticDelay: media - now,
            frameInterval: interval,
            createdAt: now,
            framesAhead: framesAhead
        )
    }

    /// 把一个**早就定好的未来时刻**变成锚点。
    ///
    /// 组末结算必须用这个而不是 `anchor(framesAhead:)`：三连音在"松手那一刻"就已经按
    /// `gateDelay + silence` 排进音频渲染管线了（Demo 的 mergeRelease 就是这么干的，
    /// 不能推迟也不能重排，否则正在跑的「叫」会被掐断）。所以**声音的落点是先定的**，
    /// 画面/触感必须去对齐它，而不是反过来。
    ///
    /// 如果这个时刻已经过去或近到来不及排（< N 帧），就退回"往后推 N 帧"。
    func anchor(atMediaTime t: CFTimeInterval,
                framesAhead: Int = Tune.Sync.anchorFrames) -> FrameAnchor {
        let now = CACurrentMediaTime()
        let interval = lastDuration
        guard t - now > interval * Double(max(framesAhead, 1)) else {
            Self.log.notice("计划锚点来不及，退回推帧模式")
            return anchor(framesAhead: framesAhead)
        }
        let audio = SerialSyllableScheduler.shared.engineTime(forMediaTime: t)
            .map { $0 - SerialSyllableScheduler.shared.outputLatencySec }
        return FrameAnchor(
            mediaTime: t,
            audioEngineTime: audio,
            hapticDelay: t - now,
            frameInterval: interval,
            createdAt: now,
            framesAhead: framesAhead
        )
    }

    /// 现在起 `ms` 毫秒后的那一刻（不吸附帧格：吸附几百毫秒之后的帧格在 ProMotion 变频时
    /// 反而更不准，交给 CA / display link 各自做半帧内的取整就够了）
    func plannedMediaTime(afterMs ms: Double) -> CFTimeInterval {
        CACurrentMediaTime() + max(0, ms) / 1000
    }

    /// 组末专用：既要"尽快"，又要"声音赶得上"的锚点。
    ///
    /// `anchor(framesAhead: 2)` 只保证**画面**来得及。声音想在同一帧从扬声器出来，
    /// 得比那一刻更早 `outputLatency + scheduleLead` 送进渲染管线 —— 锚点太近就成了负数，
    /// `slice()` 会把它夹回"现在能排的最早时刻"，于是声音必然晚于画面。
    ///
    /// 所以这里先看一眼硬件延迟：默认 2 帧兜不住就把锚点整体往后挪，挪到声音也够得着为止；
    /// 但最多只让 `Tune.Sync.audioAlignMaxExtraMs`，再多就宁可让声音略晚，画面不等。
    func audioAlignedAnchor(framesAhead: Int = Tune.Sync.anchorFrames) -> FrameAnchor {
        let interval = max(lastDuration, 0.001)
        let needed = SerialSyllableScheduler.shared.outputLatencySec + Tune.Audio.scheduleLeadSec
        let covered = interval * Double(framesAhead)
        let extra = min(max(0, needed - covered), Tune.Sync.audioAlignMaxExtraMs / 1000)
        let extraFrames = Int((extra / interval).rounded(.up))
        return anchor(framesAhead: framesAhead + extraFrames)
    }

    // MARK: 锚点帧闭包（把"在那一帧执行"这件事做准）

    // 为什么不用 `DispatchQueue.main.asyncAfter`：
    // 它只保证"不早于"，实测抖动 ±4~12ms，而一帧只有 8.3ms —— 抖一下就跨帧了。
    // CADisplayLink 的回调本身就跑在"这一帧即将开始渲染"的时刻，且带 targetTimestamp，
    // 所以在回调里判断"这一帧就是锚点帧"再执行闭包，SwiftUI 的提交就一定落在锚点那一帧。
    private struct ScheduledWork {
        let anchor: FrameAnchor
        let label: String
        let body: () -> Void
    }
    private var scheduled: [ScheduledWork] = []

    /// 在"锚点那一帧"的 display link 回调里执行 `body`。
    /// 用于让 SwiftUI 的状态变更（菜单升起）与 CA / 音频 / 触感落在同一帧。
    func run(at anchor: FrameAnchor, label: String = "", _ body: @escaping () -> Void) {
        // 锚点已经过期（主线程被卡住）→ 别再等下一帧，立刻做，宁可略早也不要空等
        guard !anchor.isStale else {
            Self.log.notice("锚点已过期，立即执行 \(label, privacy: .public)")
            body()
            return
        }
        scheduled.append(ScheduledWork(anchor: anchor, label: label, body: body))
    }

    private func drainScheduled(target: CFTimeInterval) {
        guard !scheduled.isEmpty else { return }
        let slack = lastDuration * Tune.Sync.anchorClaimSlackFrames
        var due: [ScheduledWork] = []
        scheduled.removeAll { work in
            let claim = target >= work.anchor.mediaTime - slack
            let timeout = target - work.anchor.mediaTime > Tune.Sync.anchorTimeoutSec
            if claim || timeout { due.append(work); return true }
            return false
        }
        for work in due {
            measureMain("同帧执行 \(work.label)", warnMs: Tune.Sync.mainThreadWarnMs) { work.body() }
        }
    }

    /// 切后台 / 换组时把还没到点的闭包丢掉（否则回前台会一次性放一堆旧演出）
    func cancelScheduled() { scheduled.removeAll() }

    // MARK: CoreAnimation 辅助

    /// 把 CAAnimation 挂到绝对锚点上。
    ///
    /// `CAAnimation.beginTime` 是**图层时间空间**的量，直接塞 CACurrentMediaTime 在有
    /// timeOffset / speed 的父图层下会错，必须过一次 `convertTime(_:from:)`。
    /// 另外 `fillMode = .backwards` 很关键：动画在 beginTime 之前就把首帧值顶上去，
    /// 否则等待那 2 帧里图层会闪一下原始状态。
    static func schedule(_ animation: CAAnimation, on layer: CALayer,
                         key: String, at anchor: FrameAnchor) {
        animation.beginTime = layer.convertTime(anchor.mediaTime, from: nil)
        animation.fillMode = .backwards
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: key)
    }

    /// 一整批图层动画包在**同一个 CATransaction** 里提交：确保它们被 render server
    /// 当成一次原子更新，不会出现"一半图层这帧动、另一半下帧才动"。
    static func commit(_ body: () -> Void) {
        CATransaction.begin()
        // 关掉隐式动画，避免 CA 给我们没显式指定的属性偷偷补一条 0.25s 的默认动画
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    // MARK: 实测打点（喂 debug HUD）

    private(set) var samples: [SyncSample] = []
    private var pending: (anchor: FrameAnchor, label: String, t0: CFTimeInterval,
                          audioAt: Double?, hapticAt: Double?)?

    /// 触发时记一笔，随后由 `noteFirstFrame` 补上真实呈现时刻
    func beginMeasurement(_ label: String, anchor: FrameAnchor,
                          audioScheduledAtMedia: Double?, hapticScheduledAtMedia: Double?) {
        pending = (anchor, label, CACurrentMediaTime(), audioScheduledAtMedia, hapticScheduledAtMedia)
    }

    /// 锚点帧真的上屏时调用（由 `capture` 用 CADisplayLink 的 timestamp 自动结算，
    /// 也可以在 CAAnimationDelegate 里手动喂一个呈现时刻）
    func noteFirstFrame(presentedAt: CFTimeInterval? = nil, mainThreadMs: Double? = nil) {
        guard let p = pending else { return }
        pending = nil
        let nowT = presentedAt ?? CACurrentMediaTime()
        let s = SyncSample(
            label: p.label,
            leadMs: p.anchor.lead * 1000,
            animDeltaMs: (nowT - p.anchor.mediaTime) * 1000,
            audioDeltaMs: (p.audioAt.map { $0 - p.anchor.mediaTime } ?? 0) * 1000,
            hapticDeltaMs: (p.hapticAt.map { $0 - p.anchor.mediaTime } ?? 0) * 1000,
            mainThreadMs: mainThreadMs ?? PerfLog.lastMs(matching: p.label),
            stale: p.anchor.isStale
        )
        samples.append(s)
        if samples.count > Tune.Sync.hudSamples { samples.removeFirst(samples.count - Tune.Sync.hudSamples) }
        Self.log.notice("""
            同帧实测 \(s.label, privacy: .public)：\
            提前 \(s.leadMs, format: .fixed(precision: 1))ms · \
            动画偏差 \(s.animDeltaMs, format: .fixed(precision: 1))ms · \
            音频偏差 \(s.audioDeltaMs, format: .fixed(precision: 1))ms · \
            触感偏差 \(s.hapticDeltaMs, format: .fixed(precision: 1))ms · \
            主线程 \(s.mainThreadMs, format: .fixed(precision: 1))ms\(s.stale ? " ⚠️锚点过期" : "")
            """)
    }

    var lastSample: SyncSample? { samples.last }

    /// HUD 上显示的聚合值
    var worstAnimDeltaMs: Double { samples.map { abs($0.animDeltaMs) }.max() ?? 0 }
    var worstAudioDeltaMs: Double { samples.map { abs($0.audioDeltaMs) }.max() ?? 0 }
    var worstMainThreadMs: Double { samples.map(\.mainThreadMs).max() ?? 0 }

    func resetSamples() { samples.removeAll() }
}

// MARK: - 主线程耗时打点

/// 量"这一段在主线程上占了多久"。组末卡顿定位全靠它。
///
/// 用法：
///     let t = MainThreadStopwatch("组末预热")
///     ... 干活 ...
///     t.stop()            // 超过 8ms（半帧）会打 warning
@discardableResult
func measureMain<T>(_ label: String, warnMs: Double = 8, _ body: () throws -> T) rethrows -> T {
    let t0 = CFAbsoluteTimeGetCurrent()
    let r = try body()
    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    PerfLog.record(label, ms: ms, warnMs: warnMs)
    return r
}

/// 极轻量的主线程耗时账本。不用 Instruments 也能在 HUD / Console 上看到是谁在卡。
enum PerfLog {
    private static let log = Logger(subsystem: "com.swipeclean.app", category: "perf")

    struct Entry {
        var label: String
        var ms: Double
        var over: Bool
    }

    private(set) static var entries: [Entry] = []
    /// 只保留最近这么多条，HUD 用
    static let capacity = 24

    static func record(_ label: String, ms: Double, warnMs: Double = 8) {
        let over = ms > warnMs
        entries.append(Entry(label: label, ms: ms, over: over))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        if over {
            log.warning("主线程超时 \(label, privacy: .public) \(ms, format: .fixed(precision: 2))ms（阈值 \(warnMs, format: .fixed(precision: 0))ms）")
        } else {
            log.debug("\(label, privacy: .public) \(ms, format: .fixed(precision: 2))ms")
        }
    }

    static func worst(_ n: Int = 5) -> [Entry] {
        entries.sorted { $0.ms > $1.ms }.prefix(n).map { $0 }
    }

    /// 最近一条 label 里含有关键字的耗时（同帧实测把它当"这一帧主线程忙了多久"）
    static func lastMs(matching keyword: String) -> Double {
        guard !keyword.isEmpty else { return entries.last?.ms ?? 0 }
        return entries.last(where: { $0.label.contains(keyword) })?.ms ?? 0
    }

    static func reset() { entries.removeAll() }
}
