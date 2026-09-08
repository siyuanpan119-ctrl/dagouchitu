//
//  ImageAvailability.swift
//  iCloud「优化 iPhone 储存空间」下的取图策略 —— 网络状态 / 离线可用池 / 取图结果口径
//
//  ## 事实前提（产品已确认）
//
//  开启「优化 iPhone 储存空间」后，原图可能根本不在本机上，取图要走网络；但是：
//    · **删除不需要原图** —— 标记和提交删除离线也能完成，这是本 App 的核心动作；
//    · 缩略图通常有本地低清版 —— 所以"看得见、能判断要不要删"多数时候离线也成立；
//    · 空间估算走 PHAssetResource.fileSize，一般本地可得。
//  结论：离线时能滑就滑，取不到图的那几张跳过就好，绝不能让整个 App 停摆。
//
//  ## 双层取图
//
//  第一层：`isNetworkAccessAllowed = false` + `.fastFormat` —— 只问本机有什么，
//         有低清版就先显示（哪怕糊）。这一层永远不会因为网络慢而卡住。
//  第二层：第一层空手时，如果有网，再按需联网取，并在卡片上打一枚很小的「云」角标。
//         没网就报 `.unavailableOffline`，由会话层跳过这一张。
//
//  ## 为什么自己写池子而不是全靠 NSCache
//
//  NSCache 在内存告警时会被系统**整片清掉**，而离线可用池的意义恰恰是"网断了还能翻"。
//  所以这里自己管 LRU：张数与字节预算两道闸，谁先到谁生效
//  —— 满屏尺寸的解码图**单张就是 9.1MB**（14 Pro Max，1290×2796 目标尺寸，
//  按 40 张实测的平均交付像素 2.27MP × 4B/px 算，`latency-tables.md:45-86`），
//  只靠张数限制会直接把内存打爆；只靠字节预算又会在小图场景下留下几千个条目。
//  另外仍然监听内存告警，真到告警时主动砍掉一半，宁可少几张离线图也不要被系统杀掉。
//
//  v17-3 修了一处长期误导：文件头原来写"单张就能到 6MB"、`localPoolCount` 写 200，
//  而真机上字节闸（120MB）永远先触发 → 池子**实际只装得下约 13 张**，200 从未生效。
//  现在预算改成 `min(360MB, 物理内存/16)`（≈40 张），两道闸的口径对齐，
//  依据与代价写在 `Tune.Album.localPoolBudgetBytes` 的注释里。
//

import Foundation
import Network
import Photos
import UIKit

// MARK: - 网络状态

/// 只回答一个问题：现在有没有网。
///
/// 刻意**不区分** Wi-Fi 与蜂窝：产品明确要求两种网络都预取，也不给流量开关。
@MainActor
final class NetworkReachability: ObservableObject {

    static let shared = NetworkReachability()

    /// 冷启动先乐观假设有网：NWPathMonitor 的首个回调要几十毫秒才来，
    /// 这段时间里如果按"没网"处理，会把第一组照片误判成"取不到"然后一路跳过。
    @Published private(set) var isOnline = true

    private let monitor = NWPathMonitor()
    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in
                let me = NetworkReachability.shared
                #if DEBUG
                // 探针把网"按住"的时候，系统的真实状态先记下来，放开时再兑现
                if me.forcedOffline { me.pathOnline = online; return }
                me.pathOnline = online
                #endif
                if me.isOnline != online { me.isOnline = online }
            }
        }
        monitor.start(queue: DispatchQueue(label: "swipeclean.net.monitor", qos: .utility))
        #if DEBUG
        startOfflineSimulationIfRequested()
        #endif
    }

    // MARK: - DEBUG：可重复的"断网 / 恢复"（v13 兜底验收用）

    #if DEBUG
    /// 探针按住的"没网"状态
    private var forcedOffline = false
    /// 系统真实的联网状态（探针放开时兑现它）
    private var pathOnline = true

    /// `SC_OFFLINE=<秒>`：启动后先强制"没网"，到点自动放开。
    ///
    /// 为什么要有它：飞行模式没法用命令行开关，而"离线只发本地达标池 → 终局页 →
    /// 恢复网络自动补齐"这一整条链路必须能**可重复地**跑，不能每次都靠人手拨开关。
    /// 它只改 `isOnline` 这一个信号，闸口和取图链路走的是完全相同的代码路径。
    /// 真机飞行模式实测仍然要做一遍，这个只是自动化版本。
    private func startOfflineSimulationIfRequested() {
        guard let raw = ProcessInfo.processInfo.environment["SC_OFFLINE"],
              let seconds = Double(raw), seconds > 0 else { return }
        forcedOffline = true
        isOnline = false
        SCTrace.log("SC_NET forced offline seconds=\(Int(seconds))")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            self.forcedOffline = false
            self.isOnline = self.pathOnline
            SCTrace.log("SC_NET released online=\(self.pathOnline ? 1 : 0)")
        }
    }
    #endif
}

// MARK: - 离线可用池（LRU）

/// 已经取到的图，按"最近用过"保留，网断了也还能翻。
@MainActor
final class LocalImagePool {

    static let shared = LocalImagePool()

    private struct Entry {
        let image: UIImage
        /// 这张是联网取回来的（用来决定要不要显示「云」角标）
        let fromCloud: Bool
        /// 这一版是不是**非 degraded 的终版**。
        ///
        /// v10：池子过去连第一层 `.fastFormat` 的低清图也存，命中后又被无条件当成
        /// `isFinal = true`，于是"看过一次的照片"永远拿不到升级 —— 连纯本地的截图都只剩低清。
        /// 现在写入方只在拿到非 degraded 结果时才 `insert`，这个字段把那次判定的**真实值**
        /// 一路带到读取方：命中低清（历史数据 / 将来改口径）时读取方仍会去要一版高清。
        let isFinal: Bool
        let cost: Int
    }

    private var entries: [String: Entry] = [:]
    /// 访问顺序：末尾最新。上限见 `Tune.Album.localPoolCount`，数组操作 O(n) 在这个量级上
    /// 无所谓，换成链表只会让代码难读。
    private var order: [String] = []
    private var totalCost = 0

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main) { _ in
                Task { @MainActor in LocalImagePool.shared.dropHalf() }
            }
    }

    /// v11：key 里带上 contentMode —— 卡片主图改成 aspect-fit 之后，同一个 id + 同一个
    /// targetSize 会有"fit 版"和"fill 版"两种像素内容（确认页缩略图仍然是 fill），
    /// 不分开会互相顶掉。
    static func key(id: String, size: CGSize, fit: Bool) -> String {
        "\(id)|\(Int(size.width))x\(Int(size.height))|\(fit ? "fit" : "fill")"
    }

    func image(forKey key: String) -> (image: UIImage, fromCloud: Bool, isFinal: Bool)? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return (entry.image, entry.fromCloud, entry.isFinal)
    }

    /// `isFinal` 必须是调用方从 `PHImageResultIsDegradedKey` 读到的真实值取反，不许写死。
    func insert(_ image: UIImage, forKey key: String, fromCloud: Bool, isFinal: Bool) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        if let old = entries[key] {
            totalCost -= old.cost
            order.removeAll { $0 == key }
        }
        entries[key] = Entry(image: image, fromCloud: fromCloud, isFinal: isFinal, cost: cost)
        order.append(key)
        totalCost += cost
        evictIfNeeded()
    }

    private func touch(_ key: String) {
        guard let idx = order.lastIndex(of: key) else { return }
        order.remove(at: idx)
        order.append(key)
    }

    private func evictIfNeeded() {
        // v17-3：池子的真实容量是"能不能离线接着滑"的直接输入，所以它必须留证据 ——
        // 淘汰发生时把两道闸的现场读数打出来，改前/改后的容量口径才有得对。
        var dropped = 0
        while order.count > Tune.Album.localPoolCount || totalCost > Tune.Album.localPoolBudgetBytes {
            guard let oldest = order.first else { break }
            order.removeFirst()
            if let entry = entries.removeValue(forKey: oldest) { totalCost -= entry.cost }
            dropped += 1
        }
        if dropped > 0 {
            SCTrace.log("SC_POOL evict n=\(dropped) count=\(order.count)"
                        + " mb=\(totalCost / (1024 * 1024))"
                        + " capCount=\(Tune.Album.localPoolCount)"
                        + " capMB=\(Tune.Album.localPoolBudgetBytes / (1024 * 1024))")
        }
    }

    /// 内存告警：砍掉最旧的一半
    private func dropHalf() {
        let target = order.count / 2
        while order.count > target, let oldest = order.first {
            order.removeFirst()
            if let entry = entries.removeValue(forKey: oldest) { totalCost -= entry.cost }
        }
        SCTrace.log("SC_POOL warn dropHalf count=\(order.count) mb=\(totalCost / (1024 * 1024))")
    }

    /// 照片已经不在相册里了 / 重置进度 → 相关条目一起清
    func forget(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for key in order where ids.contains(String(key.split(separator: "|").first ?? "")) {
            if let entry = entries.removeValue(forKey: key) { totalCost -= entry.cost }
        }
        order.removeAll { entries[$0] == nil }
    }

    var count: Int { order.count }
    var isEmpty: Bool { order.isEmpty }
}

// MARK: - 像素充足度（v12）

/// "这一版够不够清晰"的唯一判定处。
///
/// v11 之前只用 `PHImageResultIsDegradedKey` 判终版，真机上被打穿了：开了「优化 iPhone
/// 储存空间」的照片，本机往往只剩一个 120px 的缩略渲染件，`.fastFormat` + 不联网时
/// PhotoKit 把它当作"这条请求能给的最好结果"交回来 —— **degraded = false**。
/// 用户真机日志（v11 包）：`shown=56x120 ... fitPt=378x812` = 放大 20 倍的糊图，
/// 却被当成终版写进离线池，于是这张照片整个会话里再也不会变清晰。
///
/// 所以从 v12 起判定加一道像素闸：**交付像素必须接近"按 aspect-fit 缩进 targetSize
/// 之后应有的像素"**，否则不算终版、不进池、继续往下一层升级。
enum PixelFit {

    /// 合格线：交付宽度 ≥ 应有宽度 × 这个比例。
    /// 0.9 而不是 1.0 —— PhotoKit 会有几个像素的取整差（`.exact` 也不保证逐像素相等），
    /// 卡死 1.0 会让每一张都白跑一次升级请求。
    static let sufficientRatio: CGFloat = 0.9

    /// aspect-fit 之后的像素尺寸。**不放大**：原图比目标小时，原图就是上限。
    static func fitted(_ size: CGSize, into target: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, target.width > 0, target.height > 0 else { return size }
        let k = min(target.width / size.width, target.height / size.height, 1)
        return CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
    }

    /// 这一版像素够不够（`asset` 的原始像素是天花板，够不到也不算它的错）
    static func isSufficient(_ image: UIImage, asset: PHAsset, targetSize: CGSize) -> Bool {
        let need = fitted(CGSize(width: CGFloat(asset.pixelWidth), height: CGFloat(asset.pixelHeight)),
                          into: targetSize)
        guard need.width > 0, need.height > 0 else { return true }
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        return w >= need.width * sufficientRatio && h >= need.height * sufficientRatio
    }
}

// MARK: - 取图结果

/// 一次取图的结果口径。卡片靠它决定"显示什么 / 要不要打云角标 / 要不要请会话层跳过"。
enum PhotoImageOutcome {
    /// 拿到图了。`isFinal` = 不会再有更清晰的一版；`fromCloud` = 这一版是联网取回来的
    case ready(UIImage, isFinal: Bool, fromCloud: Bool)
    /// 这张在 iCloud 上，而且现在没网 —— 本地什么都没有，只能跳过
    case unavailableOffline
    /// 其他失败（asset 没了 / 请求被取消）。不跳过、不提示，交给下一次重试
    case failed
}
