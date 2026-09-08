//
//  PerfMonitor.swift
//  掉帧监控 + 特效降级 —— 移植自 Demo app.js:118-136
//
//  Web 用 requestAnimationFrame 数帧；iOS 用 CADisplayLink（并按 ProMotion 的
//  preferredFrameRateRange 申请高刷，手势跟手必须吃满 120Hz）。
//  连续 2 秒平均 FPS < 42 → 进入低性能模式，粒子数 × 0.35。
//
//  v2 追加两件事（组末卡顿定位 + 同帧对齐都要用它）：
//    ① 把这条 link 喂给 FrameSync —— 全 App 只保留一条 CADisplayLink，
//       多开一条不但浪费，还会让"锚点帧"的判断出现两套时钟。
//    ② 记录**单帧**间隔：平均 FPS 会把一次 120ms 的长卡顿摊平到看不见，
//       而用户抱怨的"组末一顿"恰恰就是这种单帧长卡。hitch 计数才是真指标。
//

import QuartzCore
import UIKit

final class PerfMonitor {

    static let shared = PerfMonitor()

    private(set) var fps: Double = 60
    private(set) var isLowPerf = false

    /// 最近一帧的间隔（ms）
    private(set) var lastFrameMs: Double = 0
    /// 本次会话最长的一帧（ms）—— 组末卡顿就看它
    private(set) var worstFrameMs: Double = 0
    /// 长帧次数（间隔 > 期望帧长 × hitchFrameFactor）
    private(set) var hitches: Int = 0

    private var link: CADisplayLink?
    private var frames = 0
    private var windowStart: CFTimeInterval = 0
    private var lowHits = 0
    private var lastStamp: CFTimeInterval = 0

    /// 粒子数降级系数。来源: app.js:136 `particleScale()`
    var particleScale: Double { isLowPerf ? Tune.FX.particleLowScale : 1 }

    func start() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        // 高刷屏上主动申请 120Hz：默认只给 60，手势会明显发涩
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        windowStart = CACurrentMediaTime()
        lastStamp = 0
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    /// debug HUD 的「重置」按钮用
    func resetStats() {
        worstFrameMs = 0
        hitches = 0
        PerfLog.reset()
        FrameSync.shared.resetSamples()
    }

    @objc private func tick(_ sender: CADisplayLink) {
        // ① 先喂时钟：FrameSync 的锚点闭包要在这一帧最前面执行，
        //    这样它做的活儿才算进"这一帧"，而不是被推到下一帧。
        FrameSync.shared.capture(sender)

        // ② 单帧长度
        if lastStamp > 0 {
            let ms = (sender.timestamp - lastStamp) * 1000
            lastFrameMs = ms
            let expected = (sender.targetTimestamp - sender.timestamp) * 1000
            if expected > 0, ms > expected * Tune.Sync.hitchFrameFactor {
                hitches += 1
                if ms > worstFrameMs { worstFrameMs = ms }
            }
        }
        lastStamp = sender.timestamp

        // ③ 平均 FPS（降级判定）
        frames += 1
        let elapsed = sender.timestamp - windowStart
        guard elapsed >= Tune.Perf.sampleWindow else { return }
        fps = Double(frames) / elapsed
        frames = 0
        windowStart = sender.timestamp
        if fps < Tune.Perf.lowFpsThreshold {
            lowHits += 1
            if lowHits >= Tune.Perf.lowHitsToTrigger { isLowPerf = true }
        } else {
            lowHits = 0
            isLowPerf = false
        }
    }
}
