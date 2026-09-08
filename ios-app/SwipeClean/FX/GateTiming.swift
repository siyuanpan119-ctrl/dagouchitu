//
//  GateTiming.swift
//  组末「零等待」的尺子 —— 只量三个数，默认不开
//
//  v4 把 `gateDelayMs + silenceMs` 从 840ms 归零，口号是"最后一张飞出去的同一帧，
//  确认页开始淡入 +「叫叫叫」同时起跑"。这句话必须能被**测出来**，否则就只是口号。
//  所以这里量的就是那三个数：
//
//    ① 最后一张滑出 → 确认页首帧真的上屏      （画面链路）
//    ② 最后一张滑出 → 三连第一声「叫」出声    （音频链路，已含 outputLatency 补偿）
//    ③ 两者偏差 = ① - ②                       （"同帧"到底同不同）
//
//  ## 各个时刻是怎么取的（别把估算说成实测）
//
//  · 最后一张滑出 t0：`SessionStore.commitSwipe` 被调用那一刻，也就是手势判定成立、
//    卡片开始飞出去的那一帧。不是松手那一刻（松手到判定之间还有一次 hit test）。
//  · 确认页首帧：`gateOpen = true` 提交 + `GateConfirmView.onAppear` 都跑完之后，
//    **第一个 CADisplayLink 回调的 `timestamp`** —— 那正是这一帧被送上屏的时刻。
//    这是"上屏时刻"的估计值：如果 SwiftUI 那次更新恰好错过了本帧的 CA 提交窗口，
//    真实上屏会再晚一帧（8.3ms）。量出来的数要按这个口径读。
//  · 第一声「叫」：`SerialSyllableScheduler` 真正排进渲染管线的 engine 时刻
//    （`Voice.t`，采样级），换回 media 基准后再加上 outputLatency ——
//    即"声音从扬声器出来"的预计时刻，而不是"buffer 入队"的时刻。
//
//  ## 开关
//
//  默认关闭（一行日志都不打）。打开：
//      xcrun simctl launch --console-pty <udid> com.swipeclean.app  // 配 SIMCTL_CHILD_ 前缀
//      SIMCTL_CHILD_SWIPECLEAN_GATE_TIMING=1
//  真机在 Xcode scheme 的 Environment Variables 里加 `SWIPECLEAN_GATE_TIMING=1`。
//

import Foundation
import OSLog
import QuartzCore

final class GateTiming {

    static let shared = GateTiming()
    private static let log = Logger(subsystem: "com.swipeclean.app", category: "gatetiming")

    /// 默认关闭：不开的时候所有入口第一行就 return，零开销、零日志。
    let enabled = ProcessInfo.processInfo.environment["SWIPECLEAN_GATE_TIMING"] == "1"

    /// 一次组末结算的实测结果
    struct Report {
        /// full（有释放演出）/ quiet（上滑跳过收尾）
        var kind: String
        /// ① 最后一张滑出 → 确认页首帧上屏（ms）
        var gateFrameMs: Double
        /// ② 最后一张滑出 → 第一声「叫」出声（ms）；静音 / 单音包 / 引擎没起来时为 nil
        var firstJiaoMs: Double?
        /// ③ 画面 - 声音（ms，正数 = 画面晚于声音）
        var skewMs: Double?
        /// 锚点当时提前了多少（ms）—— 用来判断是不是"来不及、退回推帧"了
        var anchorLeadMs: Double
        /// 当时的音频硬件输出延迟（ms）。声音想和画面同帧，就必须比画面**早这么多**送进管线；
        /// 锚点提前量不够它大的时候，声音在物理上就追不上，差多少一目了然。
        var outputLatencyMs: Double
        var at: Date = Date()
    }

    private(set) var reports: [Report] = []
    var last: Report? { reports.last }

    // MARK: 采集

    private struct Take {
        let kind: String
        let t0: CFTimeInterval
        let anchorLeadMs: Double
        var audioFirstShotMedia: Double?
        var gateCommitAt: CFTimeInterval?
        var gateAppearAt: CFTimeInterval?
        var done = false
    }

    private var take: Take?
    /// 每一次滑走都刷新；组末那一次留下的就是"最后一张滑出"的时刻
    private var lastSwipeOutAt: CFTimeInterval = 0

    /// 每次左右滑判定成立时调用（组末那一次会被当成 t0）
    func noteSwipeOut() {
        guard enabled else { return }
        lastSwipeOutAt = CACurrentMediaTime()
    }

    /// 组末结算开始：从这里起一次测量
    func begin(kind: String, anchor: FrameAnchor?) {
        guard enabled else { return }
        let now = CACurrentMediaTime()
        take = Take(kind: kind,
                    t0: lastSwipeOutAt > 0 ? lastSwipeOutAt : now,
                    anchorLeadMs: (anchor?.lead ?? 0) * 1000)
    }

    /// 三连第一声真正排进音频管线的 engine 时刻（`Voice.t`）
    func noteAudioFirstShot(engineTime: Double?) {
        guard enabled, take != nil, let t = engineTime else { return }
        guard let media = SerialSyllableScheduler.shared.mediaTime(forEngineTime: t) else { return }
        // 入队时刻 + 硬件输出延迟 = 预计出声时刻
        take?.audioFirstShotMedia = media + SerialSyllableScheduler.shared.outputLatencySec
    }

    /// `gateOpen = true` 这次 SwiftUI 状态提交
    func noteGateCommitted() {
        guard enabled, take != nil, take?.gateCommitAt == nil else { return }
        take?.gateCommitAt = CACurrentMediaTime()
    }

    /// `GateConfirmView.onAppear`（视图真的被构建出来了）
    func noteGateAppear() {
        guard enabled, take != nil, take?.gateAppearAt == nil else { return }
        take?.gateAppearAt = CACurrentMediaTime()
    }

    /// 由 `FrameSync.capture` 每帧转发。`timestamp` = 上一帧真的上屏的时刻。
    func noteFrame(timestamp: CFTimeInterval) {
        guard enabled, var t = take, !t.done else { return }
        // 状态提交和视图构建都完成之后，第一帧上屏才算"确认页出来了"
        guard let commit = t.gateCommitAt, let appear = t.gateAppearAt else { return }
        let mark = max(commit, appear)
        guard timestamp > mark else { return }
        t.done = true
        take = t
        finish(t, presentedAt: timestamp)
    }

    private func finish(_ t: Take, presentedAt: CFTimeInterval) {
        let gateMs = (presentedAt - t.t0) * 1000
        let jiaoMs = t.audioFirstShotMedia.map { ($0 - t.t0) * 1000 }
        let report = Report(kind: t.kind,
                            gateFrameMs: gateMs,
                            firstJiaoMs: jiaoMs,
                            skewMs: jiaoMs.map { gateMs - $0 },
                            anchorLeadMs: t.anchorLeadMs,
                            outputLatencyMs: SerialSyllableScheduler.shared.outputLatencySec * 1000)
        reports.append(report)
        if reports.count > 40 { reports.removeFirst(reports.count - 40) }
        take = nil

        let jiaoText = jiaoMs.map { String(format: "%.1f", $0) } ?? "—（无声）"
        let skewText = report.skewMs.map { String(format: "%+.1f", $0) } ?? "—"
        Self.log.notice("""
            组末零等待实测[\(t.kind, privacy: .public)]：\
            滑出→确认页首帧 \(gateMs, format: .fixed(precision: 1))ms · \
            滑出→第一声叫 \(jiaoText, privacy: .public)ms · \
            画面-声音 \(skewText, privacy: .public)ms · \
            锚点提前 \(t.anchorLeadMs, format: .fixed(precision: 1))ms · \
            音频输出延迟 \(report.outputLatencyMs, format: .fixed(precision: 1))ms
            """)
    }

    func reset() {
        reports.removeAll()
        take = nil
        lastSwipeOutAt = 0
    }
}
