//
//  LocalHiQualEstimator.swift
//  v17-7 设置页那两个数：「这台手机上已有清晰照片大约 X 张 / 还只在 iCloud 上的大约 Y 张」
//
//  ## 为什么是抽样估算，而不是数一遍
//
//  两条捷径都被真机实测否掉了（`HiQualGate.swift:11-20`）：
//    · `PHImageResultIsInCloudKey`：40 张里恒为 false，而实际要联网的有 30 张；
//    · `PHAssetResource.locallyAvailable`：40 张里**错判 4 张**（说本机没有，
//      `.highQualityFormat` 照样给出达标图）。
//  可靠的判据只有一条：**真的发一次本机不联网请求，看交付像素够不够**
//  —— 也就是闸口第①步那条路（`HiQualGate.isLocallySufficient`，同一条 `request` +
//  同一个 `PixelFit(0.9)`）。两万多张全跑一遍要几分钟，所以只能抽样。
//
//  ## 误差是算术，不是感觉
//
//  等间距抽 n = 200 张，命中率 p ≈ 0.25（`hiqual-latency.md:51` 的 10/40）：
//  标准误 √(p(1-p)/n) = 3.1% → 95% 置信区间 **±6%** → 两万多张上是 **±1300 张**。
//  所以这两个数：
//    · **只显示到百位**（`Tune.Album.estimateRoundTo`）；
//    · **必须带"大约"**（文案在 `SettingsSheetView`，这里只提供数字）。
//  把它当精确值展示就是在骗人。
//
//  ## 什么时候跑
//
//  · **绝不在冷启动首屏跑**（PLAN §4.2）：唯一的调用点是用户打开设置页；
//  · 结果（命中率 + 时间戳 + 库总数）缓存进 `UserDefaults`，进设置页**先显示上次的数**、
//    后台悄悄刷新；库总数变化超过 5% 或缓存超过 24 小时才重采；
//  · 只读：不碰发牌、不写进度、不动 `LocalImagePool`、不下载任何东西。
//

import Combine
import Foundation
import Photos
import QuartzCore
import UIKit

@MainActor
final class LocalHiQualEstimator: ObservableObject {

    static let shared = LocalHiQualEstimator()

    // MARK: - 一份估算结果

    struct Estimate: Equatable {
        /// 抽样命中率（本机不联网就能出达标图的比例）
        let hitRate: Double
        /// 抽样时的库总张数（只算静态照片，与发牌口径同一个谓词）
        let libraryTotal: Int
        /// 实际抽了几张（库很小时会少于 200）
        let sampled: Int
        /// 抽样完成时间
        let at: Date

        /// 「这台手机上已有清晰照片」—— 只到百位
        var onDeviceRounded: Int { Self.round(Double(libraryTotal) * hitRate) }
        /// 「还只在 iCloud 上的」—— 只到百位
        var cloudOnlyRounded: Int { Self.round(Double(libraryTotal) * (1 - hitRate)) }

        /// 两个数分别取整到百位，所以它们相加不一定等于库总数 ——
        /// 这正是"大约"的含义，不去凑那一百张的账。
        private static func round(_ v: Double) -> Int {
            let unit = Double(Tune.Album.estimateRoundTo)
            return max(0, Int((v / unit).rounded()) * Tune.Album.estimateRoundTo)
        }
    }

    /// 上一次算出来的结果（没有就是从来没算过）
    @Published private(set) var estimate: Estimate?
    /// 正在抽样（设置页据此显示「正在看看有多少张在手机上…」）
    @Published private(set) var isSampling = false

    private var samplingTask: Task<Void, Never>?

    private enum Key {
        static let rate = "swipeclean.warm.est.rate"
        static let total = "swipeclean.warm.est.total"
        static let sampled = "swipeclean.warm.est.sampled"
        static let at = "swipeclean.warm.est.at"
    }

    private let defaults = UserDefaults.standard

    private init() { estimate = loadCached() }

    // MARK: - 入口：进设置页时叫一次

    /// 先亮上次的数，再决定要不要悄悄重采。**可以反复调，自己去重。**
    func refreshIfNeeded() {
        guard PhotoLibraryService.shared.hasLibraryAccess else { return }
        guard samplingTask == nil else { return }
        let total = currentLibraryTotal()
        guard total > 0 else { return }
        guard let cached = estimate else { startSampling(total: total, why: "cold"); return }

        let age = Date().timeIntervalSince(cached.at)
        if age > Tune.Album.estimateMaxAgeSeconds {
            startSampling(total: total, why: "stale")
            return
        }
        let base = max(1, cached.libraryTotal)
        let drift = abs(Double(total - cached.libraryTotal)) / Double(base)
        if drift > Tune.Album.estimateTotalDriftRatio {
            startSampling(total: total, why: "drift")
        }
    }

    /// 下载完一批之后这两个数肯定变了 —— 让下一次进设置页强制重采。
    /// （不当场重采：那会和刚结束的下载抢 PhotoKit 队列。）
    func invalidate() {
        defaults.removeObject(forKey: Key.at)
        // 内存里那份留着继续显示（它只是旧了，不是错了），下次 `refreshIfNeeded` 会重采
        if let e = estimate {
            estimate = Estimate(hitRate: e.hitRate, libraryTotal: e.libraryTotal,
                                sampled: e.sampled, at: Date(timeIntervalSince1970: 0))
        }
    }

    func cancel() {
        samplingTask?.cancel()
        samplingTask = nil
        isSampling = false
    }

    // MARK: - 抽样本体

    private func startSampling(total: Int, why: String) {
        isSampling = true
        samplingTask = Task { @MainActor in
            await self.sample(total: total, why: why)
            self.samplingTask = nil
            self.isSampling = false
        }
    }

    private func sample(total: Int, why: String) async {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = PhotoLibraryService.imageOnlyPredicate
        let result = PHAsset.fetchAssets(with: options)
        guard result.count > 0 else { return }

        let target = PhotoLibraryService.screenTargetSize()
        let indices = Self.spread(total: result.count, n: Tune.Album.estimateSampleCount)
        let t0 = CACurrentMediaTime()
        var hits = 0
        var done = 0
        SCTrace.log("SC_EST begin why=\(why) total=\(result.count) want=\(indices.count)"
                    + " ratio=\(PixelFit.sufficientRatio)")

        for idx in indices {
            if Task.isCancelled { SCTrace.log("SC_EST cancelled done=\(done)"); return }
            let asset = result.object(at: idx)
            // 与闸口第①步同一条判定：本机、不联网、`PixelFit(0.9)`
            let ok = await HiQualGate.shared.isLocallySufficient(asset: asset,
                                                                 targetSize: target, fit: true)
            done += 1
            if ok { hits += 1 }
        }
        guard done > 0 else { return }

        let rate = Double(hits) / Double(done)
        let value = Estimate(hitRate: rate, libraryTotal: result.count, sampled: done, at: Date())
        estimate = value
        save(value)
        let ms = Int(((CACurrentMediaTime() - t0) * 1000).rounded())
        // 命中率/抽样这些工程读数只进日志，**一个都不上 UI**（PLAN §2.2）
        SCTrace.log("SC_EST done n=\(done) hit=\(hits) p=\(String(format: "%.3f", rate))"
                    + " total=\(result.count) onDevice=\(value.onDeviceRounded)"
                    + " cloud=\(value.cloudOnlyRounded) ms=\(ms)")
    }

    // MARK: - 缓存

    private func loadCached() -> Estimate? {
        guard let at = defaults.object(forKey: Key.at) as? Double, at > 0 else { return nil }
        let total = defaults.integer(forKey: Key.total)
        let sampled = defaults.integer(forKey: Key.sampled)
        guard total > 0, sampled > 0 else { return nil }
        let rate = defaults.double(forKey: Key.rate)
        return Estimate(hitRate: min(max(rate, 0), 1), libraryTotal: total,
                        sampled: sampled, at: Date(timeIntervalSince1970: at))
    }

    private func save(_ e: Estimate) {
        defaults.set(e.hitRate, forKey: Key.rate)
        defaults.set(e.libraryTotal, forKey: Key.total)
        defaults.set(e.sampled, forKey: Key.sampled)
        defaults.set(e.at.timeIntervalSince1970, forKey: Key.at)
    }

    // MARK: - 小工具

    private func currentLibraryTotal() -> Int {
        let options = PHFetchOptions()
        options.predicate = PhotoLibraryService.imageOnlyPredicate
        return PHAsset.fetchAssets(with: options).count
    }

    /// 全库等间距取 n 个下标（库比 n 小就全取）。与 v17-4 探针同一套算法。
    static func spread(total: Int, n: Int) -> [Int] {
        guard n > 1, total > n else { return Array(0..<max(0, min(n, total))) }
        let step = Double(total - 1) / Double(n - 1)
        var out: [Int] = []
        for k in 0..<n {
            let idx = Int((Double(k) * step).rounded())
            if out.last != idx { out.append(idx) }
        }
        return out
    }
}
