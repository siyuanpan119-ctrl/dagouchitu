//
//  SweepProbe.swift
//  v12 真机自动验收：让 App 自己把「翻 N 张 → 开待删清单 → 组末确认页 → 长按预览」走一趟。
//
//  ## 为什么需要它
//
//  v12 的四条问题里，A（有些图糊）/ C（待删清单糊）/ D（确认页糊）只有在**真实相册**上
//  才复现：模拟器那几张样图既没有 iCloud 态，也没有"本机只剩 120px 缩略件"这种状态。
//  而真机上跑不了 XCUITest —— 本机 Xcode 没登开发者账号，
//  `com.swipeclean.scuitests.xctrunner` 签不出描述文件（`error: No Accounts`）。
//
//  于是换一条不需要签名的路：`SC_SWEEP=<N>` 启动，App 自己按节拍调用会话层的动作，
//  真实的卡片、真实的待删清单、真实的确认页都会被建出来，每一张图的交付像素由
//  `SCTrace` 落到 `Documents/sc-trace.log`，跑完用 devicectl 拉回来出表格。
//
//  ## 安全边界（这是用户自己的手机和相册）
//
//  整趟只用**可逆动作**：`commitSwipe`（只是标记待删）、`skipForward`（跳过）、
//  打开/关闭待删清单、打开/关闭大图预览。**绝不调用任何删除入口**，
//  也不点确认页那颗「删除这 N 张」。
//
//  只在 DEBUG 编译进来；Release 里 `UIProbe.sweep` 恒为 nil，这个类型一次都不会被唤醒。
//

import SwiftUI

@MainActor
final class SweepProbe {

    static let shared = SweepProbe()
    private init() {}

    private var started = false

    /// 主界面出现时调用。没带 `SC_SWEEP` 就直接返回。
    /// - Parameter setTrashOpen: 由 `RootView` 传进来的"开/关待删清单"闭包（面板挂载靠它的 @State）
    func startIfRequested(session: SessionStore,
                          setTrashOpen: @escaping (Bool) -> Void) {
        guard let n = UIProbe.sweep, !started else { return }
        started = true
        Task { @MainActor in
            // 等权限落定 + 第一张图解出来，再开始"翻"
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            SCTrace.log("SC_SWEEP begin n=\(n) queue=\(session.queue.count)"
                        + " pending=\(session.pending.count)")
            for i in 0..<n {
                if session.gateOpen || session.gatePrewarm { break }
                switch i % 3 {
                case 0: _ = session.commitSwipe(side: .left)    // 标记待删
                case 1: _ = session.commitSwipe(side: .right)    // 左右都是"标记待删"
                default: session.skipForward()                   // 上滑 = 跳过（保留）
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)

                // C：翻到第 10 张时把待删清单开一会儿，让每一格都按真实尺寸取一次图
                if i == 9 {
                    setTrashOpen(true)
                    try? await Task.sleep(nanoseconds: 4_500_000_000)
                    SCTrace.log("SC_SWEEP trashOpen pending=\(session.pending.count)")
                    setTrashOpen(false)
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
            }
            SCTrace.log("SC_SWEEP end gateOpen=\(session.gateOpen)"
                        + " pending=\(session.pending.count) queue=\(session.queue.count)")
        }
    }

    // v15 ①：`SC_ASK=thumb|keep` 这颗 DEBUG 探针连同「仅凭缩略图继续」出口一起删了 ——
    // 首屏询问页已经不存在，没有东西可以替用户回答。

    private var previewDone = false

    /// D：确认页露面后自己"长按"第一格，开一次大图预览再松手。
    /// - Parameter show: 由 `GateConfirmView` 传进来的"设置 previewItem"闭包（带它自己的动画曲线）
    ///
    /// v12 第二轮修正：只在确认页**真正露面**（`gateOpen == true`）时才由调用方触发。
    /// 第一轮开在了"预建那一份"上（`gatePrewarm`，opacity 0），随后那份实例被换掉，
    /// `previewItem` 跟着没了，结果 `previewOpen` 有日志、预览却一次都没建出来。
    func openPreviewIfRequested(items: [PhotoItem], show: @escaping (PhotoItem?) -> Void) {
        guard UIProbe.sweep != nil, !previewDone, let first = items.first else { return }
        previewDone = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)   // 等网格那 3 列到终版
            SCTrace.log("SC_SWEEP previewOpen id=\(first.id)")
            show(first)
            try? await Task.sleep(nanoseconds: 6_000_000_000)   // 按住 6s：够本地解原图，也够联网下
            show(nil)
            SCTrace.log("SC_SWEEP previewClose")
        }
    }
}
