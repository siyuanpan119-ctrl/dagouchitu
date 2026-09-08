//
//  SerialQueueMath.swift
//  串行音节调度器的「起始时间」规则 —— 从 SerialSyllableScheduler.slice() 里原样抽出来的纯函数
//
//  为什么单独一个文件：调度器本体要 import AVFoundation，沙箱里没有 iOS SDK，只能做语法检查；
//  而"这一声该从什么时候开始响"恰恰是全部时序问题的根，必须能被真正**跑出数来**验证。
//  抽成纯算术后：
//    · 生产代码只有一个调用点（slice() 里），行为与抽出前逐字一致；
//    · 沙箱可以直接编译本文件 + tools/jiao_preempt_check.swift 把毫秒数打出来，
//      不必等 Mac / 真机（见 handoff/v15-verify/）。
//
//  规则来源: audio.js:234-246
//    起始时间 = max(计划时间, now + lead, 声道护栏 guard + gap, 上一声的排队约束)
//      · 上一声 protect      → 必须完整播完：t ≥ prev.endAt + gap
//      · 上一声 非 protect   → 至少错开一个 MIN_STEP：t ≥ prev.start + minStep
//

import Foundation

/// 同一声道内"上一声"的三个约束量（只取排队要用到的字段，不牵扯 AVAudio 类型）
struct SerialQueuePrev {
    /// 可闻起点（engine 秒）
    let start: Double
    /// 可闻结束（engine 秒）
    let endAt: Double
    /// true = protect，必须完整播完
    let isProtected: Bool
}

enum SerialQueueMath {

    /// 算出一声音节「不会盖住任何人」的起始时间（engine 秒）。
    ///
    /// - Parameters:
    ///   - want: 计划时间（调用方希望它响的时刻）
    ///   - now: 当前 engine 时间
    ///   - lead: 交给音频层的最小提前量（Tune.Audio.scheduleLeadSec）
    ///   - gap: 与前一音节之间允许的极小间隙（秒，已夹紧）
    ///   - minStep: 非 protect 上一声的最小错开量（Tune.Audio.minStepSec）
    ///   - guardUntil: 声道护栏（protect 音节把它推到自己的结束时间）
    ///   - prev: 同声道上一声（已经死掉 / 已经响完的传 nil）
    ///   - preempt: v15 抢播 —— 护栏一概不等，就在最早可播的采样点起。
    ///     只有「越过删除阈值的第一声叫」用它：那一声必须和震动落在同一瞬间。
    ///     **重要（v15.1 修正）**：抢播只是"不等"，不是"清场"。
    ///     protect 音节（「大」「狗」）是品牌识别音 —— 既不丢也不截断，它们会照原样播完，
    ///     必要时与这一声「叫」短暂并响；只有非 protect 的上一声（前一声「叫」）
    ///     才由调用方按 CUT_REL 接续淡出。
    static func startTime(want: Double, now: Double, lead: Double,
                         gap: Double, minStep: Double,
                         guardUntil: Double, prev: SerialQueuePrev?,
                         preempt: Bool) -> Double {
        var t = max(now + lead, want)
        if !preempt {
            if guardUntil > now {
                t = max(t, guardUntil + gap)
            }
            if let p = prev {
                if p.isProtected {
                    t = max(t, p.endAt + gap)          // protect：必须完整播完
                } else {
                    t = max(t, p.start + minStep)      // 非 protect：至少错开 MIN_STEP
                }
            }
        }
        return max(t, now + lead)
    }

    /// 抢播省下来的排队延迟（秒）：同一组参数下「不抢播」与「抢播」的起点之差。
    /// 慢滑（过线时「大狗」早播完了）应当是 0 —— 也就是抢播对慢滑毫无影响。
    static func preemptSaving(want: Double, now: Double, lead: Double,
                              gap: Double, minStep: Double,
                              guardUntil: Double, prev: SerialQueuePrev?) -> Double {
        let queued = startTime(want: want, now: now, lead: lead, gap: gap, minStep: minStep,
                               guardUntil: guardUntil, prev: prev, preempt: false)
        let jumped = startTime(want: want, now: now, lead: lead, gap: gap, minStep: minStep,
                               guardUntil: guardUntil, prev: prev, preempt: true)
        return max(0, queued - jumped)
    }
}
