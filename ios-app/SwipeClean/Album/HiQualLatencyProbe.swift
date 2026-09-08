//
//  HiQualLatencyProbe.swift
//  v13 决策数据：「高清图到底什么时候才到」——只测量，不改任何产品行为
//
//  ## 为什么要它
//
//  产品新红线是「没有高清图，就不要把这张展示给用户」。这条红线能不能落地、
//  落地之后用户要等多久，取决于一个我们**目前没有任何真实数据**的量：
//  在这台手机、这个相册上，一张照片从发出请求到拿到「像素足够」的那一版，要多少毫秒。
//  v12 的 ImageProbe 只回答了"能不能拿到"（L1/L2/L3 各给了多大），
//  没有回答"要等多久"、"要等的那部分占多大比例"。没有这个分布就没法选方案：
//  等 200ms 和等 8s 是完全不同的两个产品。
//
//  所以这个文件只干一件事：在真机上按真实相册采样 N 张，逐张把耗时量出来，
//  逐行落进 `Documents/sc-trace.log`，后面用 `handoff/v13-policy/make_latency.py` 出分布。
//  **它不改发牌、不改缓存、不改任何展示逻辑**，Release 下整个文件是空壳。
//
//  ## 量法（每张两趟，顺序固定，先本地后联网）
//
//  A 趟 `.highQualityFormat` + **不联网**：这一趟回答"本机自己能不能出高清、要多久"。
//    先跑它是有意的 —— 这趟是冷的（没人预热过），量到的就是本地解码的真实代价。
//  B 趟 `.opportunistic` + **允许联网**：这一趟回答"如果就这么等着，高清什么时候到"。
//    记录每一次回调：第一次给图（多半是糊的）`Bfirst`、第一次**像素达标** `Bhi`、
//    最终版（deg=0）`Bfin`、总回调数 `Bcbs`、其中低清回调数 `Blow`、
//    iCloud 下载进度首次回调 `Bprog`、是否云端 `Bcloud`、超时 `Bto`。
//
//  于是每张照片的「高清到达耗时」口径很清楚：
//    · A 趟就达标（`Asuf=1`）→ 本地即得，耗时 = `Ams`；
//    · 否则 → 必须走 B 趟，耗时 = `Bhi`；`Bhi=-1` 且 `Bto=1` 就是**这张拿不到高清**。
//
//  两趟之间的缓存偏置是知道并且可接受的：A 趟拿不到达标版的那些照片（正是我们关心的
//  iCloud 那批），B 趟仍然得老老实实下载，所以 `Bhi` 没有被 A 趟"预热"。
//  而 A 趟能达标的那些，本来结论就是"本地即得"，B 趟多快都不影响判断。
//
//  ## 采样：默认**全库均匀铺开**，不是最新 N 张
//
//  最新 N 张几乎必然都在本机（刚拍的还没被"优化储存空间"清走），只测它们会得出
//  "高清都是秒到"的假结论。默认按等间距在整库上取样，让本地图 / iCloud 图按真实比例进来。
//  `SC_LATENCY_SPREAD=0` 可以退回"最新 N 张"做对照。
//
//  跑法（真机 Debug 包）：
//    xcrun devicectl device process launch --device <UDID> \
//      --environment-variables '{"SC_LATENCY":"40"}' com.swipeclean.m1
//  可选：`SC_LATENCY_TIMEOUT`（秒，默认 20）、`SC_LATENCY_SPREAD`（默认 1）。
//

import Foundation
import Photos
import QuartzCore
import UIKit

#if DEBUG

@MainActor
enum SCHiQualLatencyProbe {

    /// `SC_LATENCY=<N>`：采样 N 张。没设就一行都不跑。
    static var requestedCount: Int? {
        guard let raw = ProcessInfo.processInfo.environment["SC_LATENCY"],
              let n = Int(raw), n > 0 else { return nil }
        return n
    }

    /// B 趟等高清的上限，超过就算「这张拿不到高清」。默认 20s。
    static var timeout: TimeInterval {
        guard let raw = ProcessInfo.processInfo.environment["SC_LATENCY_TIMEOUT"],
              let v = Double(raw), v > 0 else { return 20 }
        return v
    }

    /// A 趟（纯本地）的上限。本地解码不该要这么久，超时说明这条路根本不给图。
    static var localTimeout: TimeInterval { min(8, timeout) }

    /// 1 = 全库均匀采样（默认）；0 = 只测最新 N 张
    static var spread: Bool {
        ProcessInfo.processInfo.environment["SC_LATENCY_SPREAD"] != "0"
    }

    static func runIfRequested() {
        guard let n = requestedCount else { return }
        Task { @MainActor in
            // 采一趟 40 张要几分钟，中途手机自动锁屏 → App 被挂起 → PhotoKit 回调和
            // `DispatchQueue.main.asyncAfter` 的超时**一起停住**，整条采集就死在那一张上
            // （第一次跑真机就是这样：量到第 7 张，日志同一秒全部中断，之后 1140s 一动不动）。
            // 探针期间禁掉自动锁屏；跑完立刻还回去。
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            // 让权限弹窗 / 首屏发牌先过去，避免和卡片预取抢带宽（也更接近"用户已经在用"的状态）
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await run(count: n)
        }
    }

    static func run(count: Int) async {
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard auth == .authorized || auth == .limited else {
            SCTrace.log("SC_LAT abort auth=\(auth.rawValue)")
            return
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = PhotoLibraryService.imageOnlyPredicate
        let result = PHAsset.fetchAssets(with: options)
        guard result.count > 0 else {
            SCTrace.log("SC_LAT abort empty")
            return
        }
        let target = PhotoLibraryService.screenTargetSize()
        let n = min(count, result.count)
        let indices = sampleIndices(total: result.count, n: n)
        SCTrace.log("SC_LAT begin n=\(n) total=\(result.count) "
                    + "target=\(Int(target.width))x\(Int(target.height)) "
                    + "scale=\(UIScreen.main.scale) "
                    + "spread=\(spread ? 1 : 0) timeout=\(Int(timeout)) "
                    + "ratio=\(PixelFit.sufficientRatio) "
                    + "online=\(NetworkReachability.shared.isOnline ? 1 : 0)")

        let manager = PHImageManager.default()
        for (i, idx) in indices.enumerated() {
            let asset = result.object(at: idx)
            let need = PixelFit.fitted(CGSize(width: CGFloat(asset.pixelWidth),
                                              height: CGFloat(asset.pixelHeight)),
                                       into: target)
            var row = "SC_LAT row i=\(i) idx=\(idx)"
            row += " px=\(asset.pixelWidth)x\(asset.pixelHeight)"
            row += " need=\(Int(need.width))x\(Int(need.height))"
            row += " live=\(asset.mediaSubtypes.contains(.photoLive) ? 1 : 0)"
            row += " shot=\(asset.mediaSubtypes.contains(.photoScreenshot) ? 1 : 0)"
            row += " pano=\(asset.mediaSubtypes.contains(.photoPanorama) ? 1 : 0)"
            row += " localRes=\(localResourceState(asset))"
            row += " bytes=\(resourceBytes(asset))"

            let a = await measure(manager, asset, target, plan: .highLocal, limit: localTimeout)
            row += " Ams=\(a.hiMs >= 0 ? a.hiMs : a.finMs)"
            row += " Apx=\(a.lastPx)"
            row += " Asuf=\(a.hiMs >= 0 ? 1 : 0)"
            row += " Ato=\(a.timedOut)"

            // 心跳：卡住时能一眼看出停在第几张的哪一趟（A 还是 B）
            SCTrace.log("SC_LAT step i=\(i) doneA=1")
            let b = await measure(manager, asset, target, plan: .opportunisticNetwork, limit: timeout)
            row += " Bfirst=\(b.firstMs) Bhi=\(b.hiMs) Bfin=\(b.finMs)"
            row += " Bpx=\(b.lastPx) Bcbs=\(b.cbs) Blow=\(b.low)"
            row += " Bprog=\(b.progMs) Bcloud=\(b.cloud) Bto=\(b.timedOut) Berr=\(b.err)"
            row += " online=\(NetworkReachability.shared.isOnline ? 1 : 0)"
            row += " id=\(asset.localIdentifier.prefix(8))"
            SCTrace.log(row)
        }
        SCTrace.log("SC_LAT end")
    }

    /// 等间距铺满整库（含最后一张），保证本地图 / iCloud 图按真实比例进样本
    private static func sampleIndices(total: Int, n: Int) -> [Int] {
        guard spread, n > 1, total > n else { return Array(0..<min(n, total)) }
        let step = Double(total - 1) / Double(n - 1)
        var out: [Int] = []
        for k in 0..<n {
            let idx = Int((Double(k) * step).rounded())
            if out.last != idx { out.append(idx) }
        }
        return out
    }

    // MARK: 一趟测量

    private static func measure(_ manager: PHImageManager,
                                _ asset: PHAsset,
                                _ target: CGSize,
                                plan: SCLatPlan,
                                limit: TimeInterval) async -> SCLatRun {
        let run = SCLatRun()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let box = SCLatResumeBox(cont)
            let id = manager.requestImage(for: asset, targetSize: target,
                                          contentMode: .aspectFit,
                                          options: plan.options(run)) { image, info in
                if run.note(image: image, info: info, asset: asset, target: target) {
                    box.resume()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + limit) {
                if run.finishByTimeout() {
                    manager.cancelImageRequest(id)
                    box.resume()
                }
            }
        }
        return run
    }

    // MARK: 小工具

    /// 本机资源可用性（`locallyAvailable` 没有公开 API，只能 KVC，仅 DEBUG 探针用）
    private static func localResourceState(_ asset: PHAsset) -> String {
        let resources = PHAssetResource.assetResources(for: asset)
        guard !resources.isEmpty else { return "none" }
        var local = 0
        var unknown = 0
        for r in resources {
            if let available = r.value(forKey: "locallyAvailable") as? Bool {
                if available { local += 1 }
            } else {
                unknown += 1
            }
        }
        return "\(local)/\(resources.count)\(unknown > 0 ? "?" : "")"
    }

    /// 所有资源的字节数之和，用来看「耗时是不是被体积带着走」
    private static func resourceBytes(_ asset: PHAsset) -> Int64 {
        var total: Int64 = 0
        for r in PHAssetResource.assetResources(for: asset) {
            if let v = r.value(forKey: "fileSize") as? Int64 { total += v }
            else if let v = r.value(forKey: "fileSize") as? Int { total += Int64(v) }
        }
        return total
    }
}

// MARK: - 测量用的小类型
//
// 刻意放在 `SCHiQualLatencyProbe`（@MainActor）**外面**：这些对象要在 PhotoKit 的
// 回调线程和 `progressHandler` 的任意队列上被写，不能带任何 actor 隔离。
// 线程安全全部靠自己的 `NSLock`。

/// 两趟测量各自的请求参数
fileprivate enum SCLatPlan {
    case highLocal              // A：本机自己能不能出高清
    case opportunisticNetwork   // B：就这么等着，高清什么时候到

    func options(_ run: SCLatRun) -> PHImageRequestOptions {
        let o = PHImageRequestOptions()
        o.resizeMode = .exact
        o.isSynchronous = false
        switch self {
        case .highLocal:
            o.deliveryMode = .highQualityFormat
            o.isNetworkAccessAllowed = false
        case .opportunisticNetwork:
            o.deliveryMode = .opportunistic
            o.isNetworkAccessAllowed = true
            o.progressHandler = { _, _, _, _ in run.noteProgress() }
        }
        return o
    }
}

/// 一趟里攒下来的所有时间点。回调可能来自任意线程，全部走 `NSLock`。
fileprivate final class SCLatRun: @unchecked Sendable {
    private let lock = NSLock()
    private let t0 = CACurrentMediaTime()
    var firstMs = -1      // 第一次拿到任意一版图
    var hiMs = -1         // 第一次拿到**像素达标**的版本
    var finMs = -1        // 第一次拿到 deg=0 的最终版
    var progMs = -1       // iCloud 下载进度第一次回调（= 确认走了网络）
    var cbs = 0
    var low = 0           // 其中"给了图但像素不够"的回调数
    var cloud = 0
    var lastPx = "-"
    var err = "-"
    var timedOut = 0
    private var done = false

    private var elapsedMs: Int { Int(((CACurrentMediaTime() - t0) * 1000).rounded()) }

    func noteProgress() {
        lock.lock(); defer { lock.unlock() }
        if progMs < 0 { progMs = elapsedMs }
    }

    /// 记一次图片回调，返回「这一趟可以收工了吗」
    func note(image: UIImage?, info: [AnyHashable: Any]?,
              asset: PHAsset, target: CGSize) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return false }
        let ms = elapsedMs
        cbs += 1
        let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
        if (info?[PHImageResultIsInCloudKey] as? Bool) ?? false { cloud = 1 }
        if let e = info?[PHImageErrorKey] as? NSError {
            err = "\(e.domain.suffix(24)):\(e.code)"
        }
        let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
        if let image = image {
            let w = Int(image.size.width * image.scale)
            let h = Int(image.size.height * image.scale)
            lastPx = "\(w)x\(h)"
            if firstMs < 0 { firstMs = ms }
            if PixelFit.isSufficient(image, asset: asset, targetSize: target) {
                if hiMs < 0 { hiMs = ms }
            } else {
                low += 1
            }
            if !degraded {
                if finMs < 0 { finMs = ms }
                done = true
                return true
            }
            return false
        }
        // 没给图：报错 / 被取消 / 本机就是没有 —— 这一趟到此为止
        if err != "-" || cancelled || !degraded {
            if finMs < 0 { finMs = ms }
            done = true
            return true
        }
        return false
    }

    /// 超时收口。返回 true 表示是这里第一个把它关掉的（可以安全 resume）
    func finishByTimeout() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return false }
        done = true
        timedOut = 1
        return true
    }
}

/// `withCheckedContinuation` 只能 resume 一次；回调和超时是两条线，必须有人守门
fileprivate final class SCLatResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Void, Never>?
    init(_ c: CheckedContinuation<Void, Never>) { cont = c }
    func resume() {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume()
    }
}

#endif
