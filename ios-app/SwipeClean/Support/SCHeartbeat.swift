//
//  SCHeartbeat.swift
//  v14-13：进程存活 + 内存心跳（仅 DEBUG，`SC_MEM=1` 开）。
//
//  为什么要它：v14 验收里观察到「离线深库场景下进程几秒后消失」，但设备上
//  **既没有 SwipeClean 的 crash report，也没有对应时刻的 JetsamEvent**，
//  光看外部现象分不清三件事：
//    1) 真崩溃（应有 .ips 崩溃报告）
//    2) 被 jetsam 杀（应有 JetsamEvent，且内存会先冲高）
//    3) 压根没进前台（锁屏/黑屏时 SwiftUI 不 onAppear，App 被挂起后回收，两者都不产报告）
//  心跳把「App 还活着」和「常驻内存多少」每秒钉一个点，配合 `scenePhase` 一起落盘，
//  就能把 3) 从 1)/2) 里择干净 —— 不用再靠猜。
//

#if DEBUG
import Foundation
import UIKit

enum SCHeartbeat {

    private static var timer: Timer?
    private static var tick = 0

    /// 当前进程常驻内存（MB）。用 task_vm_info 的 phys_footprint —— 这正是 jetsam 用来
    /// 判定"该杀谁"的那个口径，比 resident_size 更贴近系统视角。
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / 1024.0 / 1024.0
    }

    @MainActor
    static func startIfRequested() {
        // v14-14：`SC_NOSLEEP=1` 只在验收跑批时用 —— 关掉自动锁屏。
        // 没有它，无人看管的真机跑批会在 4~5 秒后息屏，App 转 inactive→suspended，
        // 定时器停摆、日志断流、进程被回收，外部看起来跟"崩溃"一模一样。
        // v14 上一轮那个所谓的 P0「6~9s 进程消失」就是这么误判出来的。
        if ProcessInfo.processInfo.environment["SC_NOSLEEP"] == "1" {
            UIApplication.shared.isIdleTimerDisabled = true
            SCTrace.log("SC_HB idleTimerDisabled=true（验收跑批用，防息屏）")
        }
        guard ProcessInfo.processInfo.environment["SC_MEM"] == "1", timer == nil else { return }
        SCTrace.log("SC_HB start footprint=\(String(format: "%.1f", footprintMB()))MB")
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            tick += 1
            let state: String
            switch UIApplication.shared.applicationState {
            case .active:     state = "active"
            case .inactive:   state = "inactive"
            case .background: state = "background"
            @unknown default: state = "?"
            }
            SCTrace.log(String(format: "SC_HB t=%ds mem=%.1fMB state=%@", tick, footprintMB(), state))
        }
        // 心跳必须在滑动/动画跑着的时候也照发，否则正好在出事那几秒断掉。
        RunLoop.main.add(timer!, forMode: .common)
    }
}
#endif
