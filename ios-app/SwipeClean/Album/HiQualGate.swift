//
//  HiQualGate.swift
//  v13 方案 3：只有高清图才能进发牌队列
//
//  ## 红线
//
//  产品原话：「如果没有高清图，不要展示给用户，因为根本无法决策是否要删除。」
//  这条闸口就是红线的执行点 —— **一张照片在拿到达标（`PixelFit`）的图之前，
//  不会出现在牌堆里**。
//
//  ## 为什么必须"实测"，不能靠标记判断
//
//  真机实测（`handoff/v13-policy/`，Wi-Fi、全库等间距 40 张）否掉了两条捷径：
//
//    · `PHImageResultIsInCloudKey`：40 张里为 1 的有 **0 张**，
//      而实际需要联网才能拿到高清的有 **30 张**。这个标记在真机上恒为 false，不能用。
//    · `PHAssetResource.locallyAvailable`：40 张里有 **4 张**判断错（说本机没有，
//      但 `.highQualityFormat` 照样给出了达标的图，多半命中了系统的渲染缓存）。
//
//  所以可得性只有一个可靠判据：**真的发一次请求，看交付像素够不够**。
//
//  ## 这么做为什么不慢
//
//  同一份实测数据：本机拿不到高清时，PhotoKit 在 **1~6ms**（P50 1ms / max 6ms）内就会
//  给出"不达标"的结果 —— 不是等超时，是立刻返回一版小图。所以"发牌前先验一遍"
//  在不达标的那 75% 上几乎零成本；达标的那 25% 也只要 P50 19ms / max 73ms。
//
//  联网那一跳才是真花时间的：P50 262ms / P90 715ms / P99 1090ms / max 1220ms。
//  上限 `T` 取 2500ms ≈ P99 的 2 倍，把冗余留给弱网（实测只跑过 Wi-Fi）。
//
//  ## 副作用是好的：闸口本身就是预取
//
//  验图用的是**卡片同一套 key**（`LocalImagePool.key(id:size:fit:)`）和同一个目标尺寸，
//  达标的那一版当场进离线池。于是这张牌发出去的时候，卡片是**同步命中**的 ——
//  等待被挪到了发牌前，用户划到它时零延迟。
//

import Foundation
import Photos
import UIKit

/// 一张照片的入场判定
enum HiQualVerdict {
    /// 拿到达标的图了，可以进牌堆（图已经落进 `LocalImagePool`）
    case ready
    /// 这一轮拿不到（本机没有 + 没网 / 超时 / 出错）→ 进 pending，**不算跳过、不算已处理**
    case pending
}

@MainActor
final class HiQualGate {

    static let shared = HiQualGate()
    private init() {}

    /// 单张等待上限。超过就判 pending，绝不让一张照片把整个牌堆堵住。
    ///
    /// 2500ms 的来历：真机 Wi-Fi 实测 P99 = 1090ms、max = 1220ms，取约 2 倍冗余。
    /// 弱网 / 蜂窝没测过，这个冗余就是留给它们的。
    static var timeout: TimeInterval { Tune.Album.hiQualWaitSeconds }

    // MARK: - 本机可得率（首屏那句询问的依据）

    /// 闸口的现场统计。**本次启动内累计**，不持久化。
    ///
    /// 这是 `Asuf` 的在线版本：v13 那次离线采集给的是"这台机器全库 25%"，
    /// 但用户手上这一段相册可能完全不同（比如最近拍的都在本机）。
    /// 与其信历史数据，不如就用刚刚真发生的这几十次请求。
    struct Stats {
        /// 一共判了几张
        var attempts = 0
        /// 其中本机直接就够清晰的几张（= 离线也能发的牌）
        var localReady = 0
        /// 联网补回来才够的几张
        var cloudReady = 0
        /// 拿不到、进 pending 的几张
        var pending = 0

        // v15 ①：`localAvailability(minSamples:)` 一起删了 —— 它唯一的读者是首屏询问页，
        // 而缩略图出口撤销后那一页也没了。四个计数仍然写日志（发牌链取证要用）。
    }

    private(set) var stats = Stats()

    /// 重新开始统计（重置进度 / 换排序时用）
    func resetStats() { stats = Stats() }

    /// 判一张：本地够清晰就直接过；不够且有网再联网补一次；都不行就 pending。
    ///
    /// - Note: 不做任何 UI、不写进度、不碰游标。纯粹回答"这张现在能不能给用户看"。
    func admit(_ item: PhotoItem,
               asset: PHAsset,
               targetSize: CGSize,
               fit: Bool) async -> HiQualVerdict {
        let key = LocalImagePool.key(id: item.id, size: targetSize, fit: fit)

        // 池子里已经有达标版 → 之前验过了，直接放行（换组 / 补齐插回时会走到这里）
        if let hit = LocalImagePool.shared.image(forKey: key), hit.isFinal {
            return .ready
        }

        stats.attempts += 1

        // ① 本机自己能不能出高清（不联网）。实测：不行的话 1~6ms 就回来了。
        if let image = await request(asset: asset, targetSize: targetSize, fit: fit,
                                     allowNetwork: false, limit: Tune.Album.hiQualLocalSeconds),
           PixelFit.isSufficient(image, asset: asset, targetSize: targetSize) {
            LocalImagePool.shared.insert(image, forKey: key, fromCloud: false, isFinal: true)
            stats.localReady += 1
            SCTrace.log("SC_GATE ready path=local id=\(item.id.prefix(8))")
            return .ready
        }

        // ② 本机不够 → 只有在线才值得试。离线时**立刻**判 pending，不干等。
        guard NetworkReachability.shared.isOnline else {
            stats.pending += 1
            SCTrace.log("SC_GATE pending reason=offline id=\(item.id.prefix(8))")
            return .pending
        }

        if let image = await request(asset: asset, targetSize: targetSize, fit: fit,
                                     allowNetwork: true, limit: Self.timeout),
           PixelFit.isSufficient(image, asset: asset, targetSize: targetSize) {
            LocalImagePool.shared.insert(image, forKey: key, fromCloud: true, isFinal: true)
            stats.cloudReady += 1
            SCTrace.log("SC_GATE ready path=cloud id=\(item.id.prefix(8))")
            return .ready
        }

        stats.pending += 1
        SCTrace.log("SC_GATE pending reason=timeout/short id=\(item.id.prefix(8))")
        return .pending
    }

    // MARK: - v17-7：只读地问一句「本机现在能不能出高清」（闸口第①步同口径，零副作用）

    /// 和 `admit` 的第①步走**完全同一条请求 + 同一条 `PixelFit(0.9)` 判定**，
    /// 但什么都不改：不联网、不写 `stats`、不往 `LocalImagePool` 里塞图、不做第②步的云端补救。
    ///
    /// 为什么不直接复用 `admit` 而要单开一个只读口子：
    ///   · `admit` 在本机不达标且有网时会**联网补一次**（`:121`）—— 而设置页的估算和
    ///     下载预热器只想问"本机现在有没有"，那一跳会把答案连同流量一起改掉；
    ///   · `admit` 达标就 `insert` 进离线池（`:108`）—— 估算要连抽 200 张、预热器要过 300 张，
    ///     全塞进池子会按 LRU 把用户手上正在滑的那几张挤出去（`ImageAvailability.swift:178-194`）。
    ///
    /// 所以这里只借**判定口径**，不借副作用。**闸口语义一行未改**：`admit` 的四个分支、
    /// 统计口径、pending 语义全都保持原样，这个方法没有任何调用点在发牌链上。
    func isLocallySufficient(asset: PHAsset, targetSize: CGSize, fit: Bool) async -> Bool {
        guard let image = await request(asset: asset, targetSize: targetSize, fit: fit,
                                        allowNetwork: false, limit: Tune.Album.hiQualLocalSeconds)
        else { return false }
        return PixelFit.isSufficient(image, asset: asset, targetSize: targetSize)
    }

    // MARK: - 一次请求（带硬超时）

    /// 只取"最后一版够清晰的"。`opportunistic` 会先回一版低清占位，这里直接忽略 ——
    /// 闸口只关心"够不够"，不关心"先看到什么"。
    ///
    /// 超时用 `Task.sleep` 而不是 `DispatchQueue.main.asyncAfter`：v13 采集时踩过一次
    /// —— App 被挂起后主队列的定时器和 PhotoKit 回调会一起冻住，超时兜底自己也睡着了。
    ///
    /// ## v14-24：这里原来是一个会**永久死锁**的 withTaskGroup 竞速（P0 真凶）
    ///
    /// 旧写法是两个 child task 抢跑：一个挂在 `withCheckedContinuation` 上等 PhotoKit
    /// 回调，一个 `Task.sleep(limit)` 当超时。谁先回来就用谁，然后 `group.cancelAll()`。
    ///
    /// 问题出在超时赢了的那一支：
    ///   1. `first == nil` → 调 `box.cancel()`，它**先把 done 置 true**再去
    ///      `cancelImageRequest`；
    ///   2. PhotoKit 随后真的回调时，`box.finish` 看见 `done == true` 直接 return
    ///      —— **continuation 永远没有被 resume**；
    ///   3. `withCheckedContinuation` 不响应取消，那条 child task 就永久挂着；
    ///   4. `withTaskGroup` 退出作用域前必须等所有 child 结束 → `request` 永不返回
    ///      → `admit` 永不返回 → `fillGroup` 的 `await admits(...)` 永久卡死。
    ///
    /// 后果就是用户看到的那块死界面：发牌停在第 N 张，`groupTarget` 还挂着 56，
    /// 队尾再怎么滑都不动；`fillGroup` 末尾的收尾、`evaluateUpfrontAsk()` 一行都跑不到，
    /// 所以既没有询问页也没有终局页。飞行模式下云端取图必然超时，这条必然被踩中。
    ///
    /// 真机证据（/tmp/vd-hot4-seg.log）：
    ///   SC_DEAL gate i=6 id=51BCED44        ← 进闸
    ///   （之后 40 秒只有 SC_VNAV wait=filling，再也没有 admitted / SC_GATE）
    ///
    /// 新写法：只有一条 continuation，超时由一个 detached task 去推它，
    /// 由 `GateRequestBox` 保证"恰好 resume 一次"。没有 task group，也就没有
    /// "等一条永远不结束的 child" 这回事。
    private func request(asset: PHAsset,
                         targetSize: CGSize,
                         fit: Bool,
                         allowNetwork: Bool,
                         limit: TimeInterval) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        options.deliveryMode = allowNetwork ? .opportunistic : .highQualityFormat
        options.resizeMode = .exact
        options.isSynchronous = false

        let box = GateRequestBox()
        return await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
            box.attach(cont)
            let id = PHImageManager.default().requestImage(
                for: asset, targetSize: targetSize,
                contentMode: fit ? .aspectFit : .aspectFill,
                options: options
            ) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                // 低清占位不算数，继续等终版
                if degraded, image != nil { return }
                box.resume(image)
            }
            box.requestID = id
            // 硬超时。用 detached + Task.sleep：不吃主队列定时器那一套，
            // 也不需要谁去 await 它 —— 它只负责把 continuation 推一把。
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                box.timeout()
            }
        }
    }
}

/// 请求句柄 + "恰好 resume 一次"的护栏。PhotoKit 的回调线程不定，全部上锁。
///
/// v14-24：`cancel()` 旧实现只置 done、不 resume，是上面那个死锁的直接成因。
/// 现在只留一条出路 —— 所有路径（PhotoKit 回调 / 超时）都必须走 `settle`，
/// 由它保证 continuation 一定被 resume 且只 resume 一次。
private final class GateRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var id: PHImageRequestID?
    private var cont: CheckedContinuation<UIImage?, Never>?

    var requestID: PHImageRequestID? {
        get { lock.lock(); defer { lock.unlock() }; return id }
        set {
            lock.lock()
            // 已经结束了才拿到句柄（本机命中可能在 requestImage 返回前就回调完）：
            // 那就地把这条请求撤掉，别让它继续占网络和解码。
            let finished = done
            id = newValue
            lock.unlock()
            if finished, let newValue { PHImageManager.default().cancelImageRequest(newValue) }
        }
    }

    func attach(_ c: CheckedContinuation<UIImage?, Never>) {
        lock.lock(); cont = c; lock.unlock()
    }

    /// PhotoKit 给结果了
    func resume(_ image: UIImage?) { settle(image, cancelRequest: false) }

    /// 到点了还没结果 → 判超时，同时把还挂着的 PhotoKit 请求撤掉
    func timeout() { settle(nil, cancelRequest: true) }

    private func settle(_ image: UIImage?, cancelRequest: Bool) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        let c = cont
        cont = nil
        let target = id
        lock.unlock()
        if cancelRequest, let target { PHImageManager.default().cancelImageRequest(target) }
        c?.resume(returning: image)
    }
}
