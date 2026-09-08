//
//  PhotoLibraryService.swift
//  相册接入：授权 / 分页 fetch / 预取 / 降采样 / iCloud 网络加载 / 示例图片模式
//
//  对应 Demo 的 data.js（假相册 100 条）+ app.js 的 preloadImgs()：
//    Demo 的 `makePhotos(from, n)` 无限续照片池 → 这里换成 PHAsset 分页 fetch（按创建时间倒序）
//    Demo 的 `preloadImgs()`（当前 + 后 3 张）→ 这里换成 PHCachingImageManager 预取窗口
//

import Combine
import Foundation
import Photos
import PhotosUI
import UIKit

@MainActor
final class PhotoLibraryService: NSObject, ObservableObject {

    static let shared = PhotoLibraryService()

    @Published private(set) var authorization: PHAuthorizationStatus = .notDetermined
    /// 已经取到的照片总数（分页游标）
    @Published private(set) var loadedCount: Int = 0
    /// 相册里一共有多少张
    @Published private(set) var totalCount: Int = 0
    /// 示例图片模式。v9 起**没有用户入口**：设置页那个开关已经删掉，
    /// 现在只由 DEBUG 取色探针 `UIProbe.forceSample` 打开（Release 恒为 false）。
    @Published var sampleMode: Bool = false {
        didSet { if sampleMode != oldValue { reload() } }
    }
    /// 加载完成（第一批可用）
    @Published private(set) var isReady = false

    private var fetchResult: PHFetchResult<PHAsset>?
    private let cachingManager = PHCachingImageManager()
    private var cachedAssets: [PHAsset] = []
    /// 已经算过真实大小的 asset（避免重复走 PHAssetResource）
    private var resolvedSizes: [String: Int64] = [:]

    /// 进度记忆（判重的唯一真值）
    private let progress = ProgressStore.shared
    /// 本次启动里"因为离线取不到而暂缓"的照片。
    ///
    /// 刻意**不持久化**：这不是用户的决定，只是当时没网。下次启动（大概率有网了）
    /// 这些照片必须还能出现，否则一次地铁通勤就会让几十张照片被永久跳过。
    private var offlineDeferred: Set<String> = []
    /// 上一次预取窗口里的 asset（窗口滑出去的要停掉，否则缓存只增不减）
    private var prefetchedWindow: [PHAsset] = []
    /// v17-1：窥视到的"接下来将要发的候选"。
    ///
    /// 只是加速表 —— 丢了最多再翻一次下标。`peekCacheKey` 记的是当时的
    /// 排序 + 两个游标，它们一变这份缓存立刻作废（`peekUpcoming`）。
    private var peekCache: [PhotoItem] = []
    private var peekCacheKey: String = ""
    /// 正在后台生成伪乱序批次（避免同一时刻排两次全库扫描）
    private var isGeneratingBatch = false
    /// 本次启动是否已经对进度记录做过一次体检
    private var didReconcileRecords = false
    /// 本次启动是否已经把进度记录里的视频 id 摘干净（v11）
    private var didPurgeVideoRecords = false
    /// 是否已经把自己注册成相册变化的 observer（注册两次会收到两份回调）
    private var didRegisterObserver = false
    /// id → PHAsset 的加速表（见 `remember(_:)`）
    private var assetIndex: [String: PHAsset] = [:]

    private override init() {
        super.init()
        cachingManager.allowsCachingHighQualityImages = false
        // 确认页缩略图 300×375 ≈ 0.45MB/张：按张数与总量各夹一道，内存紧张时由 NSCache 自己丢
        gateThumbs.countLimit = 160
        gateThumbs.totalCostLimit = 72 * 1024 * 1024
        authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    // MARK: 授权

    func requestAuthorization() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                self.authorization = status
                if status == .authorized || status == .limited {
                    self.registerObserverIfNeeded()
                    self.reload()
                }
            }
        }
    }

    /// limited 授权时让用户再选更多照片
    func presentLimitedPicker(from controller: UIViewController) {
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller)
    }

    /// SwiftUI 里没有 view controller 可拿 —— 自己找最上面那个来 present。
    /// v9-7：limited 授权原来只有一句文案说"可以到系统设置里多选一些"，
    /// 但系统本来就提供了「选更多照片」的选择器，让用户绕去设置 App 是没必要的一跳。
    func presentLimitedPickerFromTopMost() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var top = scene.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        presentLimitedPicker(from: top)
    }

    /// 回前台重新体检授权状态。
    ///
    /// 用户可以在系统设置里随时把权限从「所有照片」改成「部分照片」或「不允许」，
    /// 而 PhotoKit 不会为此叫醒 App。不体检就会出现：手上还攥着一份旧的 fetchResult，
    /// 界面一切正常，直到点删除才在系统层失败。
    func refreshAuthorization() {
        let now = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard now != authorization else { return }
        authorization = now
        if hasLibraryAccess {
            registerObserverIfNeeded()
            reload()                      // 权限变大/变小都要重新 fetch
        } else {
            // 权限没了：手上的相册数据全部作废，界面回权限说明页（RootView 的 ready 变 false）
            fetchResult = nil
            cachedAssets = []
            assetIndex.removeAll()
            peekCache = []                // v17-1：窥视缓存跟着 assetIndex 一起作废
            totalCount = 0
            loadedCount = 0
            isReady = false
        }
    }

    /// PhotoKit 的 observer 注册两次就会收到两份回调，这里做一次幂等
    private func registerObserverIfNeeded() {
        guard !didRegisterObserver else { return }
        PHPhotoLibrary.shared().register(self)
        didRegisterObserver = true
    }

    var hasLibraryAccess: Bool {
        authorization == .authorized || authorization == .limited
    }
    var isLimited: Bool { authorization == .limited }

    // MARK: fetch

    func reload() {
        progress.load()                                   // 判重集合必须先在内存里，才能发牌
        if sampleMode {
            fetchResult = nil
            cachedAssets = []
            totalCount = Tune.Album.sampleImageCount * 8      // 示例模式：占位图循环复用
            loadedCount = totalCount
            isReady = true
            return
        }
        guard hasLibraryAccess else { isReady = false; return }
        let options = PHFetchOptions()
        // 按创建时间倒序（最新的先滑）。
        // 伪乱序模式也用这个顺序取 fetchResult —— 它只是"候选池的遍历顺序"，
        // 真正的发牌顺序由 PhotoSequence 生成的 id 序列决定。
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = Self.imageOnlyPredicate
        let result = PHAsset.fetchAssets(with: options)
        fetchResult = result
        totalCount = result.count
        cachedAssets = []
        loadedCount = 0
        assetIndex.removeAll(keepingCapacity: true)
        peekCache = []                    // v17-1：相册变了，上一份窥视结果作废
        peekCacheKey = ""
        loadNextPage()
        isReady = true
        // 上次运行到这次之间，用户可能在系统相册里删了照片 —— 那些 id 要从记录里摘掉
        reconcileRecordsIfNeeded()
        // v11：本轮产品拍板「不支持视频」。之前几版发过的视频 id 还留在进度记录里，
        // 这里一次性摘掉（详见 `purgeVideoRecordsIfNeeded`）。
        purgeVideoRecordsIfNeeded()
    }

    /// v11 唯一的媒体类型闸门：**只要静态照片**。
    ///
    /// 产品拍板"本轮不支持视频"，而真机上视频确实混进了卡组（用户截图为证）——
    /// 原因就是这里过去写的是 `mediaType == image || mediaType == video`。
    /// 现在在 **fetch 层**就挡住，UI 层再也看不到视频。
    ///
    /// Live Photo 不受影响：Live 的 `mediaType` 是 `.image`，只是 `mediaSubtypes`
    /// 里多一个 `.photoLive`，谓词按 mediaType 过滤碰不到它。
    /// （`nonisolated` + 计算属性：`makeCandidates` 在后台线程上也要用它。）
    nonisolated static var imageOnlyPredicate: NSPredicate {
        NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
    }

    /// 分页取下一批（Tune.Album.pageSize 张）
    @discardableResult
    func loadNextPage() -> Int {
        guard let result = fetchResult else { return 0 }
        let start = cachedAssets.count
        guard start < result.count else { return 0 }
        let end = min(result.count, start + Tune.Album.pageSize)
        for i in start..<end { cachedAssets.append(result.object(at: i)) }
        loadedCount = cachedAssets.count
        return end - start
    }

    // MARK: - v6 发牌：进度过滤 + 排序模式
    //
    // ## 唯一入口
    //
    // `nextItems(count:)` 是 Session 拉「下一组」的唯一入口（v5 的 `items(from:count:)`
    // 靠 offset 定址，而 v6 要跳过"已处理"的照片，offset 和相册下标不再是同一个东西）。
    //
    // ## 判重与游标的关系
    //
    // 真值永远是"这个 id 在不在三个集合里"；游标只是**快进提示**。这样即使游标错了
    // （换机、相册顺序变化、外部删除），最坏结果也只是多扫几张，不会重复发牌。
    //
    // 游标走到相册末尾会折回 0 再扫一圈：把"发出去了但用户没处理完就退出"的照片捡回来。
    // 一圈之内一个下标只访问一次，所以同一组里不会出现重复照片。

    /// 拉下一组：按当前排序模式发 n 张，自动跳过三个集合里的 id 与本次启动暂缓的 id。
    /// 返回空数组 = 真的没有可发的了。
    func nextItems(count n: Int) -> [PhotoItem] {
        guard n > 0 else { return [] }
        progress.load()
        if sampleMode { return sampleItems(count: n) }
        switch progress.sortMode {
        case .newestFirst: return sequentialItems(count: n)
        case .pseudoShuffle: return shuffledItems(count: n)
        }
    }

    /// 示例图片模式也走同一套 id 判重（`sample-N` 的 id 跨启动稳定），
    /// 于是模拟器上"杀掉重进不再出现"这条验收可以在没有真实相册时就验。
    private func sampleItems(count n: Int) -> [PhotoItem] {
        let total = max(1, Tune.Album.sampleImageCount * 8)
        var out: [PhotoItem] = []
        var index = min(max(0, progress.cursor), total)
        var scanned = 0
        while out.count < n, scanned < total {
            if index >= total { index = 0 }
            let item = PhotoItem(sampleIndex: index)
            index += 1
            scanned += 1
            guard !progress.isProcessed(item.id), !offlineDeferred.contains(item.id) else { continue }
            out.append(item)
        }
        progress.setCursor(index)
        return out
    }

    /// 倒序（默认）：沿 creationDate 降序的 fetchResult 往下走
    private func sequentialItems(count n: Int) -> [PhotoItem] {
        guard let result = fetchResult, result.count > 0 else { return [] }
        let total = result.count
        var out: [PhotoItem] = []
        var index = min(max(0, progress.cursor), total)
        var scanned = 0
        // 最坏情况（几乎全部处理过）要扫满一圈才知道见底。这只发生一次，
        // 之后 out 为空、Session 直接进"没有更多照片"的状态，不会反复扫。
        while out.count < n, scanned < total {
            if index >= total { index = 0 }
            let asset = result.object(at: index)
            index += 1
            scanned += 1
            let id = asset.localIdentifier
            // fetch 层的谓词已经把视频挡在外面了，这一句是第二道闸：
            // fetchResult 可能是相册变化回调给回来的（v11 之前的谓词生成过的那份），
            // 也可能来自 limited 授权下用户新选的内容。
            guard asset.mediaType == .image else { continue }
            guard !progress.isProcessed(id), !offlineDeferred.contains(id) else { continue }
            assetIndex[id] = asset
            out.append(PhotoItem(asset: asset))
        }
        progress.setCursor(index)
        return out
    }

    /// 乱序：从持久化的伪乱序批次里按序消耗
    private func shuffledItems(count n: Int) -> [PhotoItem] {
        ensureShuffleBatch(minimumNeeded: n)
        var ids: [String] = []
        var consumed = 0
        var offset = 0
        while ids.count < n, let id = progress.peekShuffle(at: offset) {
            offset += 1
            consumed = offset
            guard !progress.isProcessed(id), !offlineDeferred.contains(id) else { continue }
            ids.append(id)
        }
        progress.advanceShuffleCursor(by: consumed)
        // 快见底了就排下一批：这一组已经发出去，用户至少要滑十几秒，后台生成来得及
        if progress.shuffleRemaining < Tune.Album.shuffleRefillThreshold {
            generateShuffleBatchAsync()
        }
        guard !ids.isEmpty else { return [] }
        return items(forIdentifiers: ids)
    }

    /// 手上的序列不够发这一组 → 只能同步生成（首次切到乱序 / 上一批刚好用完）
    private func ensureShuffleBatch(minimumNeeded n: Int) {
        guard progress.shuffleRemaining < n else { return }
        let batch = Self.generateShuffleBatch(excluding: excludedIDs())
        progress.appendShuffleBatch(batch)
    }

    /// 后台生成一批并追加。生成期间不再重复排（全库扫描一次就够）。
    private func generateShuffleBatchAsync() {
        guard !isGeneratingBatch, !sampleMode, hasLibraryAccess else { return }
        isGeneratingBatch = true
        let exclude = excludedIDs()
        DispatchQueue.global(qos: .utility).async {
            let batch = Self.generateShuffleBatch(excluding: exclude)
            Task { @MainActor in
                self.isGeneratingBatch = false
                guard !batch.isEmpty else { return }
                self.progress.appendShuffleBatch(batch)
            }
        }
    }

    /// 生成新批次时要剔除的 id：三个已处理集合 + 本次启动暂缓 + 当前批次里还没发的
    private func excludedIDs() -> Set<String> {
        var out = progress.skipped
        out.formUnion(progress.pendingDelete)
        out.formUnion(progress.kept)
        out.formUnion(offlineDeferred)
        var i = 0
        while let id = progress.peekShuffle(at: i) {
            out.insert(id)
            i += 1
        }
        return out
    }

    /// 候选池 → 伪乱序序列。`nonisolated` 是为了能在后台线程跑（PHAsset 的 fetch 线程安全）。
    nonisolated private static func generateShuffleBatch(excluding exclude: Set<String>) -> [String] {
        let candidates = makeCandidates(excluding: exclude, limit: Tune.Album.shuffleScanLimit)
        return PseudoShuffle.generate(from: candidates, limit: Tune.Album.shuffleBatchSize)
    }

    /// 扫候选池。
    ///
    /// 库比扫描上限大时按**等间距抽样**，而不是"只看最新的两万张" ——
    /// 后者会让重度用户的「老照片」桶永远是空的，20% 的权重就白设了。
    /// 每张只读 4 个已加载的属性，不碰文件系统（大文件靠像素数粗筛，见 PhotoSequence）。
    nonisolated private static func makeCandidates(excluding exclude: Set<String>,
                                                  limit: Int) -> [SequenceCandidate] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = imageOnlyPredicate          // v11：候选池同样只要静态照片
        let result = PHAsset.fetchAssets(with: options)
        let total = result.count
        guard total > 0, limit > 0 else { return [] }

        var indexes = IndexSet()
        if total <= limit {
            indexes.insert(integersIn: 0..<total)
        } else {
            let step = Double(total) / Double(limit)
            for k in 0..<limit { indexes.insert(min(total - 1, Int(Double(k) * step))) }
        }

        var out: [SequenceCandidate] = []
        out.reserveCapacity(indexes.count)
        result.enumerateObjects(at: indexes, options: []) { asset, _, _ in
            let id = asset.localIdentifier
            guard !exclude.contains(id) else { return }
            let pixels = Double(asset.pixelWidth * asset.pixelHeight)
            out.append(SequenceCandidate(id: id,
                                         creationDate: asset.creationDate,
                                         isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                                         estimatedBytes: Int64(pixels * 0.32)))
        }
        return out
    }

    /// id 序列 → PhotoItem，顺序保持不变。fetch 不回来的 id 说明照片已经没了，顺手清记录。
    ///
    /// v11：乱序批次是**持久化**的 —— 上一版按"图片 + 视频"生成的那份序列还躺在
    /// progress.json 里，光改 fetch 谓词挡不住它。所以这里按 `mediaType` 再筛一遍，
    /// 筛掉的视频 id 直接从记录（含乱序队列）里摘掉，下一批就不会再出现。
    private func items(forIdentifiers ids: [String]) -> [PhotoItem] {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var map: [String: PHAsset] = [:]
        var videos = Set<String>()
        result.enumerateObjects { asset, _, _ in
            if asset.mediaType == .video {
                videos.insert(asset.localIdentifier)
            } else {
                map[asset.localIdentifier] = asset
            }
        }
        let missing = Set(ids).subtracting(map.keys).subtracting(videos)
        if !missing.isEmpty { progress.forget(ids: missing) }
        if !videos.isEmpty { progress.forget(ids: videos) }
        let assets = ids.compactMap { map[$0] }
        remember(assets)
        return assets.map { PhotoItem(asset: $0) }
    }

    /// 记住发出去的 asset。
    ///
    /// 乱序模式下发牌走 id 序列，这些 asset 不在 `cachedAssets`（那是倒序分页的产物）里，
    /// 于是 `asset(for:)` 会退化成"每次取图前先查一次 Photos 数据库"——
    /// 取图 / 预取 / 确认页缩略图都要走它，一组 10 张能查出几十次。
    private func remember(_ assets: [PHAsset]) {
        // 超过上限就整表丢掉重新攒：这只是加速表，丢了最多再查一次
        if assetIndex.count > 3000 { assetIndex.removeAll(keepingCapacity: true) }
        for asset in assets { assetIndex[asset.localIdentifier] = asset }
    }

    // MARK: 离线暂缓 / 进度重置

    /// 这张现在取不到（云端图 + 没网）→ 本次启动内不再发它
    func deferOffline(_ item: PhotoItem) {
        offlineDeferred.insert(item.id)
    }

    /// 空态里的「再试一次」：把本次启动的暂缓名单放掉，那些照片可以重新发了
    func clearOfflineDeferrals() {
        offlineDeferred = []
    }

    #if DEBUG
    /// v14 DEBUG：把顺序游标推到「深库冷区」，用于手动复现 v13 的高清红线。
    ///
    /// 为什么需要它：红线只在"**本机没有高清副本**"时才触发，而游标附近（最近拍 / 最近看过的）
    /// 照片在这台机器上 100% 本地就有高清 —— 开飞行模式也全过闸。要触发红线必须把游标
    /// 推到相册深处、且没被前一趟联网下载缓存过的那一段（v13 用 13000 / 18000 / 22000 试出来的）。
    ///
    /// - Parameter index: nil = 自己在相册的 50%…95% 区间里随机挑一个下标
    ///   （每次都换位置，避免上一趟把那一段"焐热"了之后测不出来）。返回真正落到的下标。
    @discardableResult
    func debugJumpToColdZone(index: Int?) -> Int {
        let total = max(1, fetchResult?.count ?? totalCount)
        let target: Int
        if let index {
            target = min(max(0, index), max(0, total - 1))
        } else {
            let lo = Int(Double(total) * 0.5)
            let hi = max(lo + 1, Int(Double(total) * 0.95))
            target = Int.random(in: lo..<hi)
        }
        progress.setCursor(target)
        offlineDeferred = []
        SCTrace.log("SC_COLD cursor=\(target) total=\(total) sort=\(progress.sortMode)")
        return target
    }
    #endif

    /// 设置页「重置浏览进度」：清记录 + 清暂缓 + 重新 fetch
    func resetProgress() {
        progress.resetAll()
        offlineDeferred = []
        reload()
    }

    /// 排序方式变了：清掉旧批次（ProgressStore 负责）后重新 fetch，下一组按新规则发
    func sortModeChanged(_ mode: PhotoSortMode) {
        progress.setSortMode(mode)
        reload()
    }


    func asset(for item: PhotoItem) -> PHAsset? {
        guard case .library(let localID) = item.source else { return nil }
        if let hit = assetIndex[localID] { return hit }
        if let hit = cachedAssets.first(where: { $0.localIdentifier == localID }) {
            assetIndex[localID] = hit
            return hit
        }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil).firstObject
        if let fetched { assetIndex[localID] = fetched }
        return fetched
    }

    func assets(for items: [PhotoItem]) -> [PHAsset] {
        let ids = items.compactMap { item -> String? in
            if case .library(let localID) = item.source { return localID }
            return nil
        }
        guard !ids.isEmpty else { return [] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var out: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in out.append(asset) }
        return out
    }

    // MARK: 取图（v6 双层：先本地降级图，拿不到再按需联网）

    // ## 为什么不能一上来就允许联网
    //
    // v5 是 `isNetworkAccessAllowed = true` + `.opportunistic` 一把梭。在「优化 iPhone
    // 储存空间」开启的相册上，这意味着**每一张**卡片都可能在等一次网络下载：地铁里
    // 就是一屏灰卡片 + 转圈。而这个 App 的核心动作（标记 / 提交删除）根本不需要原图。
    //
    // 所以拆成两层：
    //   第一层 `isNetworkAccessAllowed = false` + `.fastFormat` —— 只问本机有什么。
    //          本机通常有低清版，糊也够用户判断"要不要删"，而且永远不会因为网慢而卡。
    //   第二层 只在"本地什么都没有"或"本地只有低清占位且原图确实在云上"时才联网取，
    //          取到的那一版在卡片上打一枚很小的「云」角标。
    //
    // ## 竞态怎么处理
    //
    // ① 每次请求返回一个 handle，调用方换图时 `cancelDisplayRequest(handle)` ——
    //    卡片被复用（用户滑得快）时不会有旧请求把新照片覆盖掉；
    // ② `.opportunistic` 会回调多次（先低清后高清），只有 `isFinal` 那次才清 handle 记录；
    // ③ 被我们自己取消的回调（`PHImageCancelledKey`）静默丢弃，不报 `.failed`，
    //    否则会被上层误判成"这张坏了"而触发跳过。

    /// 进行中的请求：我们的 handle → PhotoKit 的请求 id
    private var displayRequests: [Int: PHImageRequestID] = [:]
    /// 这个 handle 当初问的是**哪张** asset（回调里做一致性校验，见 `accept(...)`）
    private var displayAssets: [Int: String] = [:]
    /// 已经交付过"非 degraded 终版"的 handle：之后再来的低清回调一律丢弃
    private var displayFinalDone: Set<Int> = []
    private var nextDisplayHandle = 1

    /// 回调守卫（v10 时序保护）。四种回调必须丢掉：
    ///   ① 我们自己取消的（`PHImageCancelledKey`）—— 丢弃且不报 `.failed`；
    ///   ② **过期的请求 id**：同一个 handle 已经换成第二层（升级）请求了，
    ///      第一层慢半拍回来的那次不能再往下走；
    ///   ③ **asset 对不上**：handle 早就被复用给另一张照片了（卡片复用时会发生），
    ///      放过去就会把上一张的图贴到新卡上；
    ///   ④ **高清已经给过之后又来低清**：`.opportunistic` 的多次回调没有到达顺序保证，
    ///      放过去就是"清楚了一下又糊回去"。
    ///      v12：这里的"低清"判据从"degraded 标记"换成 `notFinal` —— 真机上
    ///      `.fastFormat` 给的 120px 缩略图 **degraded = false**，只看标记挡不住它。
    private func accept(handle: Int,
                        asset: PHAsset,
                        info: [AnyHashable: Any]?,
                        notFinal: Bool) -> Bool {
        if (info?[PHImageCancelledKey] as? Bool) ?? false { return false }
        if let rid = (info?[PHImageResultRequestIDKey] as? NSNumber)?.int32Value,
           let current = displayRequests[handle], rid != current { return false }
        guard displayAssets[handle] == asset.localIdentifier else { return false }
        if notFinal, displayFinalDone.contains(handle) { return false }
        return true
    }

    /// 终版已交付 / 这条路走完了：把这个 handle 的三本账一起清掉。
    /// 不清的话一次会话（几千张）会攒下几千条记账；清掉之后再来的回调会被
    /// `accept(...)` 的 asset 校验挡住 —— 正是我们想要的"迟到的低清一律作废"。
    private func retire(_ handle: Int) {
        displayRequests[handle] = nil
        displayAssets[handle] = nil
        displayFinalDone.remove(handle)
    }

    /// 双层取图。返回 handle 供取消用。
    /// - Parameter fit: v11 —— `true` = 按 **aspect-fit** 取（整张照片缩到 targetSize 之内，
    ///   不裁内容）。卡片主图走这条（用户口径：横图要完整显示）；确认页缩略图那些
    ///   格子仍然是裁切显示，所以保持 `false`（aspect-fill），否则小图会被拉着放大变糊。
    @discardableResult
    func requestDisplayImage(for item: PhotoItem,
                             targetSize: CGSize,
                             fit: Bool = false,
                             completion: @escaping (PhotoImageOutcome) -> Void) -> Int {
        let handle = nextDisplayHandle
        nextDisplayHandle += 1

        if let name = item.sampleImageName {
            let image = UIImage(named: name) ?? UIImage(contentsOfFile: Self.sampleImagePath(name) ?? "")
            if let image {
                completion(.ready(image, isFinal: true, fromCloud: false))
            } else {
                completion(.failed)
            }
            return handle
        }
        guard let asset = asset(for: item) else { completion(.failed); return handle }
        displayAssets[handle] = asset.localIdentifier

        // 离线可用池命中：同步给图（网断了也能翻的就是这一层）。
        // v10：池子里现在只有**非 degraded 的终版**，`isFinal` 用池子里记着的真实值 ——
        // 过去这里硬写 `true`，等于"这张被看过一次之后永远不再升级"，本地截图也只剩低清。
        let key = LocalImagePool.key(id: item.id, size: targetSize, fit: fit)
        if let hit = LocalImagePool.shared.image(forKey: key) {
            completion(.ready(hit.image, isFinal: hit.isFinal, fromCloud: hit.fromCloud))
            if hit.isFinal {
                retire(handle)
                return handle
            }
            // 命中的是低清 → 先把它显示出来占位，同时按需要一版高清（纯本地解码，不联网）
            requestUpgrade(handle: handle, asset: asset, key: key,
                           targetSize: targetSize, fit: fit,
                           allowNetwork: false, completion: completion)
            return handle
        }

        let local = PHImageRequestOptions()
        local.isNetworkAccessAllowed = false          // 第一层：绝不联网
        local.deliveryMode = .fastFormat
        // v10：卡片主图这一路改 `.exact` —— `.fast` 允许 PhotoKit 交"接近就行"的尺寸，
        // 在 3x 屏上经常给回一版明显小于目标像素的图，再被 UIImageView 拉满整张卡。
        // （**预取那层仍然是 `.fast`**，见 `updatePrefetch`：那是成本换命中率的地方。）
        local.resizeMode = .exact
        local.isSynchronous = false
        let requestID = cachingManager.requestImage(for: asset, targetSize: targetSize,
                                                    contentMode: fit ? .aspectFit : .aspectFill,
                                                    options: local) { image, info in
            Task { @MainActor in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                // v12：先判"够不够清晰"，再决定这次算不算终版。
                // 真机实测（handoff/v12-verify/before/probe-table.md，30 张 30 中）：
                // `.fastFormat` + 不联网在这台 iPhone 上**恒定**只给最长边 120px 的缩略图，
                // 而且 `PHImageResultIsDegradedKey = false`（PhotoKit 认为"这条请求到此为止"）。
                // 只信这个标记，就等于把 56×120 的图当终版贴到 1134×2436 像素的卡片上。
                let sufficient = image.map {
                    PixelFit.isSufficient($0, asset: asset, targetSize: targetSize)
                } ?? false
                let isFinal = !degraded && sufficient
                guard self.accept(handle: handle, asset: asset, info: info, notFinal: !isFinal) else { return }
                self.displayRequests[handle] = nil
                let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false

                if let image {
                    // 分两种升级路径（都只在"这一版不够清晰"时才发第二次请求）：
                    //   · 原图只在云上 + 有网 → 联网取清晰版，卡片打云角标；
                    //   · 原图就在本机     → 再要一次 `.highQualityFormat`（不联网，纯解码）。
                    //     真机实测：同样 30 张，这一跳 30/30 都拿到了满 need 尺寸（1290×2796 等）。
                    let escalateToCloud = !isFinal && inCloud && NetworkReachability.shared.isOnline
                    let escalateLocally = !isFinal && !escalateToCloud
                    // v10：只有**确认非 degraded** 的高清结果才进池子
                    // v12：再加一道像素闸 —— 不够清晰的一版绝不进池，否则这张照片
                    // 在整个会话里都会命中那版糊图（用户看到的就是"有些图一直是糊的"）。
                    if isFinal {
                        LocalImagePool.shared.insert(image, forKey: key, fromCloud: false, isFinal: true)
                        self.displayFinalDone.insert(handle)
                    } else {
                        SCTrace.log("SC_IMG L1short"
                                    + " got=\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))"
                                    + " need=\(Int(PixelFit.fitted(CGSize(width: CGFloat(asset.pixelWidth), height: CGFloat(asset.pixelHeight)), into: targetSize).width))"
                                    + " deg=\(degraded) cloud=\(inCloud) net=\(escalateToCloud)")
                    }
                    completion(.ready(image, isFinal: isFinal, fromCloud: false))
                    if isFinal { self.retire(handle) }
                    if escalateToCloud || escalateLocally {
                        self.requestUpgrade(handle: handle, asset: asset, key: key,
                                            targetSize: targetSize, fit: fit,
                                            allowNetwork: escalateToCloud,
                                            completion: completion)
                    }
                    return
                }
                // 本地一无所有
                guard NetworkReachability.shared.isOnline else {
                    completion(.unavailableOffline)
                    self.retire(handle)
                    return
                }
                self.requestUpgrade(handle: handle, asset: asset, key: key,
                                    targetSize: targetSize, fit: fit, allowNetwork: true,
                                    completion: completion)
            }
        }
        displayRequests[handle] = requestID
        return handle
    }

    /// 第二层：要一版更清晰的。
    /// `allowNetwork = true` 时才联网（Wi-Fi 与蜂窝都走，产品明确要求，不给流量开关），
    /// 并把结果标成"来自 iCloud"（卡片据此打角标）。
    ///
    /// v12：结果同样过一遍像素闸。本地那一跳还是不够（原件只在云上、本机只有缩略件）
    /// 且有网时，**再补一次联网请求**（`didTryNetwork` 保证只补一次，不会打转）。
    private func requestUpgrade(handle: Int,
                                asset: PHAsset,
                                key: String,
                                targetSize: CGSize,
                                fit: Bool,
                                allowNetwork: Bool,
                                didTryNetwork: Bool = false,
                                completion: @escaping (PhotoImageOutcome) -> Void) {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        options.deliveryMode = allowNetwork ? .opportunistic : .highQualityFormat
        options.resizeMode = .exact                  // v10：同上，卡片主图要按目标像素给
        options.isSynchronous = false
        let requestID = cachingManager.requestImage(for: asset, targetSize: targetSize,
                                                    contentMode: fit ? .aspectFit : .aspectFill,
                                                    options: options) { image, info in
            Task { @MainActor in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let sufficient = image.map {
                    PixelFit.isSufficient($0, asset: asset, targetSize: targetSize)
                } ?? false
                let isFinal = !degraded && sufficient
                guard self.accept(handle: handle, asset: asset, info: info, notFinal: !isFinal) else { return }
                if isFinal { self.displayRequests[handle] = nil }
                if let image {
                    if isFinal {
                        LocalImagePool.shared.insert(image, forKey: key,
                                                     fromCloud: allowNetwork, isFinal: true)
                        self.displayFinalDone.insert(handle)
                        SCTrace.log("SC_IMG upgrade target="
                                    + "\(Int(targetSize.width))x\(Int(targetSize.height)) got="
                                    + "\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))"
                                    + " scale=\(Tune.Album.targetScale) net=\(allowNetwork)")
                    }
                    completion(.ready(image, isFinal: isFinal, fromCloud: allowNetwork))
                    if isFinal {
                        self.retire(handle)
                    } else if !degraded, !allowNetwork, !didTryNetwork,
                              NetworkReachability.shared.isOnline {
                        // 本机这一版就是不够清晰（原件在云上）→ 联网补最后一次
                        SCTrace.log("SC_IMG L2short"
                                    + " got=\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))"
                                    + " → net")
                        self.requestUpgrade(handle: handle, asset: asset, key: key,
                                            targetSize: targetSize, fit: fit,
                                            allowNetwork: true, didTryNetwork: true,
                                            completion: completion)
                    }
                } else if !degraded {
                    // 一张都没拿到：网中途断了就按"离线取不到"处理，其余算失败（不触发跳过）
                    completion(NetworkReachability.shared.isOnline ? .failed : .unavailableOffline)
                    self.retire(handle)
                }
            }
        }
        // 覆盖第一层的 id：cancel(handle) 现在取消的是这条升级请求
        displayRequests[handle] = requestID
    }

    /// 卡片换图 / 视图复用时调用，别让旧请求继续占着网络与解码
    func cancelDisplayRequest(_ handle: Int) {
        displayAssets[handle] = nil
        displayFinalDone.remove(handle)
        guard let id = displayRequests.removeValue(forKey: handle) else { return }
        cachingManager.cancelImageRequest(id)
    }

    // MARK: Live Photo（v10）

    // 取图那套双层逻辑不套用到 Live：Live 只在"卡片成为当前张"和"用户点了一下"这两个
    // 时刻要，量很小，也不该为它抬预取成本。自动播那次**只问本机**（allowNetwork = false），
    // 用户主动点的那次才允许联网 —— 不然地铁里点一下卡片会挂在那儿等下载。

    private var liveRequests: [Int: PHImageRequestID] = [:]
    private var nextLiveHandle = 1

    /// 要一份 PHLivePhoto。返回 handle 供取消用；拿不到就回 nil（调用方静默降级成静态图）。
    @discardableResult
    func requestLivePhoto(for item: PhotoItem,
                          targetSize: CGSize,
                          allowNetwork: Bool,
                          completion: @escaping (PHLivePhoto?) -> Void) -> Int {
        let handle = nextLiveHandle
        nextLiveHandle += 1
        guard item.isLive, let asset = asset(for: item) else { completion(nil); return handle }

        let options = PHLivePhotoRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        // PHLivePhotoRequestOptions 用的是和取图同一套 deliveryMode 枚举（没有 .automatic）。
        // v11：两条路都改成 `.highQualityFormat`。`.fastFormat` 省下的只是解码，
        // 换来的却是"可能只给一版能显示、不一定能播的降级内容"——而 Live 这条链路上
        // 我们唯一在乎的就是"能播"。（本机那次不联网，所以这不会变成网络等待。）
        options.deliveryMode = .highQualityFormat
        let requestID = cachingManager.requestLivePhoto(for: asset, targetSize: targetSize,
                                                        contentMode: .aspectFit,   // v11：同卡片
                                                        options: options) { live, info in
            Task { @MainActor in
                guard !(((info?[PHLivePhotoInfoCancelledKey]) as? Bool) ?? false) else { return }
                // degraded 的那一版也照样能播（只是清晰度低），不能像取图那样丢掉 ——
                // `.fastFormat` 下很可能只有这一版，丢了就永远播不起来。
                let degraded = ((info?[PHLivePhotoInfoIsDegradedKey]) as? Bool) ?? false
                if !degraded { self.liveRequests[handle] = nil }
                SCTrace.log("SC_LIVE fetched got=\(live != nil) degraded=\(degraded) net=\(allowNetwork)")
                completion(live)
            }
        }
        liveRequests[handle] = requestID
        return handle
    }

    /// 卡片复用 / 滑走时调用：别让 Live 的解码继续跑
    func cancelLiveRequest(_ handle: Int) {
        guard let id = liveRequests.removeValue(forKey: handle) else { return }
        cachingManager.cancelImageRequest(id)
    }

    /// 兼容入口（确认页缩略图、组末洪流仍在用这个签名）：内部走同一套双层取图
    func requestImage(for item: PhotoItem,
                      targetSize: CGSize,
                      completion: @escaping (UIImage?, Bool) -> Void) {
        requestDisplayImage(for: item, targetSize: targetSize) { outcome in
            switch outcome {
            case .ready(let image, let isFinal, _):
                completion(image, isFinal)
            case .unavailableOffline, .failed:
                completion(nil, true)
            }
        }
    }

    // MARK: 长按大图预览：接近原图那一版（v12）

    private var originalRequests: [Int: PHImageRequestID] = [:]
    private var nextOriginalHandle = 1

    /// 长按预览要的**接近原图**那一版（用户口径：「预览要接近原图分辨率」）。
    ///
    /// 刻意和卡片那条链路分开，两点原因：
    ///   · **不进离线池**：一张 12MP 的解码图约 46MB，池子总预算才 120MB，
    ///     塞一张进去等于把卡片那几张高清全挤掉，松手回到网格反而更糊；
    ///   · 目标尺寸取 asset 的**原始像素**（长边压到 `previewMaxLongEdge` 以内），
    ///     `resizeMode = .none` 让 PhotoKit 直接给原件的解码结果、不再二次缩放。
    ///
    /// 只接受"够清晰"的那一发（`opportunistic` 会先回一版低清，直接丢掉 —— 预览底下
    /// 已经有 `previewTargetSize` 那一版在显示，不需要这种占位）。
    @discardableResult
    func requestOriginalImage(for item: PhotoItem,
                              completion: @escaping (UIImage) -> Void) -> Int {
        let handle = nextOriginalHandle
        nextOriginalHandle += 1
        guard !sampleMode, let asset = asset(for: item) else { return handle }

        let assetPx = CGSize(width: CGFloat(asset.pixelWidth), height: CGFloat(asset.pixelHeight))
        let cap = Tune.GateConfirm.previewMaxLongEdge
        let target = PixelFit.fitted(assetPx, into: CGSize(width: cap, height: cap))

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true      // 原件可能只在 iCloud 上
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .none                 // 不缩：要的就是原件那一版
        options.isSynchronous = false
        let id = cachingManager.requestImage(for: asset, targetSize: target,
                                             contentMode: .aspectFit,
                                             options: options) { image, info in
            Task { @MainActor in
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                guard !cancelled, let image else { return }
                let got = CGSize(width: image.size.width * image.scale,
                                 height: image.size.height * image.scale)
                // 低清的那一发直接丢：预览已经有一版 990×1410 在顶着
                guard PixelFit.isSufficient(image, asset: asset, targetSize: target) else {
                    SCTrace.log("SC_THUMB previewOrig skip got=\(Int(got.width))x\(Int(got.height))"
                                + " want=\(Int(target.width))x\(Int(target.height))")
                    return
                }
                self.originalRequests[handle] = nil
                SCTrace.log("SC_THUMB previewOrig"
                            + " assetPx=\(Int(assetPx.width))x\(Int(assetPx.height))"
                            + " req=\(Int(target.width))x\(Int(target.height))"
                            + " got=\(Int(got.width))x\(Int(got.height))")
                completion(image)
            }
        }
        originalRequests[handle] = id
        return handle
    }

    /// 松手关掉预览 → 别让原图还在后台解 / 下载
    func cancelOriginalRequest(_ handle: Int) {
        guard let id = originalRequests.removeValue(forKey: handle) else { return }
        cachingManager.cancelImageRequest(id)
    }

    static func sampleImagePath(_ name: String) -> String? {
        Bundle.main.path(forResource: name, ofType: "jpg", inDirectory: "SampleAssets")
            ?? Bundle.main.path(forResource: name, ofType: "jpg")
    }

    // MARK: v17-1 窥视未来的候选（只读，绝不推游标）

    /// 只读地看一眼「接下来将要发的候选」，用来给预取窗口喂真正的未来照片。
    ///
    /// ## 为什么需要它
    ///
    /// 预取窗口过去的输入是 `SessionStore.queue` —— 而 queue 只装**已经过完高清闸**的牌，
    /// 闸口达标那一刻图就已经进了 `LocalImagePool`（`HiQualGate.swift:108`、`:124`）。
    /// 于是"往后看 20 张"的窗口里一张**未来还没取过的照片**都没有，预取等于空转。
    ///
    /// ## 三条硬约束（对着 PhotoSequence.swift:18-22 那条产品性质写的）
    ///
    /// 1. **不调 `progress.setCursor` / `advanceShuffleCursor`** —— 一个游标都不动；
    /// 2. **不生成新的伪乱序批次**（`ensureShuffleBatch` 会写 progress）：手上序列不够长
    ///    就返回少几张，宁可预取少一点，也不为了预取去动发牌顺序的真值；
    /// 3. **不调 `progress.forget`**（`items(forIdentifiers:)` 会顺手清失效 id，
    ///    而清 id 会连带挪 `shuffleCursor`，见 `ProgressStore.swift:227-231`）——
    ///    所以下面自己做一次不带副作用的 id → asset 解析。
    ///
    /// 判重口径与 `nextItems` 完全一致（三个集合 + 本次启动的离线暂缓），
    /// 所以窥视到的顺序就是真的会发出来的顺序。
    /// - Parameters:
    ///   - fanout: 允许翻多少下标才放弃（默认 `count × peekScanFanout`）。
    ///     **v17-17 为下载器加的**：下载器排除掉的 id 会越攒越多（`visited` 上限 3000），
    ///     而 `peekSequential` 的 `scanned` 把"跳过的"也算进预算 —— 默认 4 倍很容易
    ///     在扫到新照片之前就用完，白白判成"序列到头了"。下载器传大值（`warmPeekFanout`）。
    ///   - useCache: 要不要读写那份共享的窥视缓存。**下载器一律传 `false`**：
    ///     它排除的是"这一轮已经处理过的"，把结果写进共享缓存会让发牌侧的预取窗口
    ///     跟着跳过那些照片（预取到错的图）。
    func peekUpcoming(count n: Int, excluding taken: Set<String>,
                      fanout: Int? = nil, useCache: Bool = true) -> [PhotoItem] {
        guard n > 0, !sampleMode, hasLibraryAccess else { return [] }
        progress.load()
        let want = n + Tune.Album.peekReserve
        guard useCache else {
            // 下载器专用：直接扫，不碰 peekCache
            let fresh: [PhotoItem]
            switch progress.sortMode {
            case .newestFirst: fresh = peekSequential(count: want, excluding: taken, fanout: fanout)
            case .pseudoShuffle: fresh = peekShuffled(count: want, excluding: taken, fanout: fanout)
            }
            return Array(fresh.prefix(n))
        }
        // 游标 / 排序一变，上一份窥视结果就作废
        let key = "\(progress.sortMode.rawValue)|\(progress.cursor)|\(progress.shuffleCursor)"
        if key != peekCacheKey {
            peekCacheKey = key
            peekCache = []
        }
        // 已经被处理掉 / 被离线暂缓的从缓存里摘掉（纯集合查询，很便宜）
        peekCache.removeAll { progress.isProcessed($0.id) || offlineDeferred.contains($0.id) }
        let usable = peekCache.filter { !taken.contains($0.id) }
        if usable.count >= n { return Array(usable.prefix(n)) }
        // 缓存不够了才真的去翻下标：一组通常只发生一次
        switch progress.sortMode {
        case .newestFirst: peekCache = peekSequential(count: want, excluding: taken, fanout: fanout)
        case .pseudoShuffle: peekCache = peekShuffled(count: want, excluding: taken, fanout: fanout)
        }
        return Array(peekCache.filter { !taken.contains($0.id) }.prefix(n))
    }

    /// 倒序：从 `progress.cursor` 起往下翻，**只读**（对比 `sequentialItems` 在 `:264` 会写游标）
    private func peekSequential(count n: Int, excluding taken: Set<String>,
                                fanout: Int? = nil) -> [PhotoItem] {
        guard let result = fetchResult, result.count > 0 else { return [] }
        let total = result.count
        var out: [PhotoItem] = []
        var index = min(max(0, progress.cursor), total)
        var scanned = 0
        let limit = min(total, n * max(1, fanout ?? Tune.Album.peekScanFanout))
        while out.count < n, scanned < limit {
            if index >= total { index = 0 }
            let asset = result.object(at: index)
            index += 1
            scanned += 1
            guard asset.mediaType == .image else { continue }
            let id = asset.localIdentifier
            guard !progress.isProcessed(id), !offlineDeferred.contains(id),
                  !taken.contains(id) else { continue }
            assetIndex[id] = asset
            out.append(PhotoItem(asset: asset))
        }
        return out
    }

    /// 乱序：沿 `peekShuffle(at:)` 往后看，**不消耗**（对比 `shuffledItems` 在 `:280` 会消耗）
    private func peekShuffled(count n: Int, excluding taken: Set<String>,
                              fanout: Int? = nil) -> [PhotoItem] {
        var ids: [String] = []
        var offset = 0
        let limit = n * max(1, fanout ?? Tune.Album.peekScanFanout)
        while ids.count < n, offset < limit, let id = progress.peekShuffle(at: offset) {
            offset += 1
            guard !progress.isProcessed(id), !offlineDeferred.contains(id),
                  !taken.contains(id) else { continue }
            ids.append(id)
        }
        guard !ids.isEmpty else { return [] }
        return peekItems(forIdentifiers: ids)
    }

    /// id → PhotoItem，**没有任何副作用**：失效 id 只是被丢掉，不写 progress。
    /// （发牌那条路会由 `items(forIdentifiers:)` 正常清理，窥视不该替它做这件事。）
    private func peekItems(forIdentifiers ids: [String]) -> [PhotoItem] {
        var out: [PhotoItem] = []
        var missing: [String] = []
        for id in ids {
            if let hit = assetIndex[id], hit.mediaType == .image {
                out.append(PhotoItem(asset: hit))
            } else {
                missing.append(id)
            }
        }
        guard !missing.isEmpty else { return out }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: missing, options: nil)
        var map: [String: PHAsset] = [:]
        result.enumerateObjects { asset, _, _ in
            guard asset.mediaType == .image else { return }
            map[asset.localIdentifier] = asset
        }
        remember(Array(map.values))
        // 保持窥视顺序 = 发牌顺序
        var byID: [String: PhotoItem] = [:]
        for item in out { byID[item.id] = item }
        for (id, asset) in map { byID[id] = PhotoItem(asset: asset) }
        return ids.compactMap { byID[$0] }
    }

    /// 预取窗口：当前的前 1 张 / 后 `Tune.Album.prefetchAhead` 张（v6 = 20）。
    ///
    /// 为什么从 4 抬到 20：只有"序列已知"才能提前预取，而 v6 的发牌顺序（倒序或持久化的
    /// 伪乱序批次）恰好是已知的。iCloud 上一张要几百毫秒，4 张的窗口盖不住正常滑动速度。
    /// Wi-Fi 与蜂窝都预取（产品明确要求，不给流量开关）。
    ///
    /// 同时把滑出窗口的那些停掉 —— 只 start 不 stop 的话，PHCachingImageManager 的
    /// 解码缓存会一路涨到系统开始丢别的东西。
    func updatePrefetch(items: [PhotoItem], currentIndex: Int, targetSize: CGSize) {
        guard !sampleMode else { return }
        let lower = max(0, currentIndex - Tune.Album.cacheBehind)
        let upper = min(items.count, currentIndex + Tune.Album.prefetchAhead + 1)
        guard lower < upper else { return }
        let window = Array(items[lower..<upper])
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast

        let assetsInWindow = assets(for: window)
        let keep = Set(assetsInWindow.map { $0.localIdentifier })
        let leaving = prefetchedWindow.filter { !keep.contains($0.localIdentifier) }
        if !leaving.isEmpty {
            cachingManager.stopCachingImages(for: leaving, targetSize: targetSize,
                                             contentMode: .aspectFit, options: options)
        }
        // v11：卡片主图改成 aspect-fit 之后，预取也必须用 `.aspectFit` ——
        // PHCachingImageManager 的缓存是按 (targetSize, contentMode, options) 记的，
        // 两边不一致等于预取全部白做（每张卡都要现解一次）。
        cachingManager.startCachingImages(for: assetsInWindow,
                                          targetSize: targetSize, contentMode: .aspectFit, options: options)
        prefetchedWindow = assetsInWindow
    }

    func stopAllPrefetch() {
        cachingManager.stopCachingImagesForAllAssets()
        prefetchedWindow = []
    }

    /// 一次性给一批照片开缓存（组末确认页的 3 列网格用）。
    ///
    /// 与 `updatePrefetch` 的区别：那个是"当前 ±N 张"的滑动窗口，这里是"这一屏要显示的全部"。
    /// 网格是 `LazyVGrid`，只有滚到才建 cell；缩略图解码放到 PHCachingImageManager 的后台队列上，
    /// 滚动时才不会每行都在主线程等一次解码。
    func startCaching(items: [PhotoItem], targetSize: CGSize) {
        guard !sampleMode, !items.isEmpty else { return }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        cachingManager.startCachingImages(for: assets(for: items),
                                          targetSize: targetSize, contentMode: .aspectFill, options: options)
    }

    func stopCaching(items: [PhotoItem], targetSize: CGSize) {
        guard !sampleMode, !items.isEmpty else { return }
        cachingManager.stopCachingImages(for: assets(for: items),
                                         targetSize: targetSize, contentMode: .aspectFill, options: nil)
    }

    // MARK: - 确认页缩略图：标记即预取（v4）
    //
    // ## 为什么不能等到组末再批量预取
    //
    // v3 是在「本组最后一张松手」那一刻才 `startCaching(items: pending)`，靠 `gateDelay + silence`
    // 那 840ms 的空窗把十几张解完。v4 把这 840ms 归零之后（确认页与最后一张同帧起跑），
    // 那个空窗**不存在了** —— 再靠"等"就只能是灰块。
    //
    // 所以改成**每标记一张待删就立刻预取这一张**：从第 1 张到第 m 张，用户滑一张我们解一张，
    // 滑到最后一张时整组早就在缓存里了。代价被摊到十几次滑动上，每次只有一张的解码量。
    //
    // 两层缓存：
    //   ① `PHCachingImageManager.startCachingImages` —— 系统侧的解码缓存（滚动时不再抖）；
    //   ② `gateThumbs`（本地 NSCache）—— **同步可取**的 UIImage。这一层是"首帧满图"的关键：
    //      `requestImage` 即使命中系统缓存也是异步回调，SwiftUI 的第一帧永远拿不到它；
    //      而确认页与最后一张同帧淡入，第一帧就得有图。
    //
    // 兜底：取不到就是取不到（NSCache 被系统清了 / iCloud 还在下载 / 刚好没解完），
    // 此时 tile 显示原型自带的 `#14161c` 占位底，`GatePhotoView` 的 `.task` 继续异步取，
    // 解完自然填上。**任何路径都不会为了"等满图"去阻塞或延迟确认页。**

    /// 同步可取的确认页缩略图。NSCache 会在内存紧张时自己丢，所以调用方必须能接受 nil。
    private let gateThumbs = NSCache<NSString, UIImage>()
    /// 已经在路上的请求（避免同一张排队多次）
    private var gateThumbInflight: Set<String> = []
    /// v12：`gateThumbs` 里这一张**是不是终版**。
    ///
    /// 预取那一路用 `opportunistic`，第一发常常是极低清的一版（真机实测最长边 120px），
    /// 我们照旧收下当占位。问题出在下游：`GatePhotoView` 以前只要"缓存里有"就不再发请求，
    /// 于是那版 120px 的占位就成了用户在确认页看到的最终画面（= 用户说的"确认菜单也很糊"）。
    /// 这里单独记一笔终版标记，让视图能区分"有图"和"有终版图"。
    private var gateThumbFinal: Set<String> = []

    /// 标记一张待删 → 立刻在后台解它的确认页缩略图（3 列网格尺寸）
    func prefetchGateThumbnail(for item: PhotoItem) {
        let key = item.id
        guard gateThumbs.object(forKey: key as NSString) == nil,
              !gateThumbInflight.contains(key) else { return }
        gateThumbInflight.insert(key)
        startCaching(items: [item], targetSize: Tune.GateConfirm.thumbTargetSize)
        requestImage(for: item, targetSize: Tune.GateConfirm.thumbTargetSize) { [weak self] image, isFinal in
            guard let self else { return }
            // opportunistic 会先给一张低清的：先收下（有图总比灰块强），高清到了再覆盖
            if let image {
                self.gateThumbs.setObject(image, forKey: key as NSString,
                                          cost: Int(image.size.width * image.size.height * 4))
                if isFinal {
                    self.gateThumbFinal.insert(key)
                } else {
                    self.gateThumbFinal.remove(key)
                }
                SCTrace.log("SC_THUMB gatePrefetch"
                            + " req=\(Int(Tune.GateConfirm.thumbTargetSize.width))x\(Int(Tune.GateConfirm.thumbTargetSize.height))"
                            + " got=\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))"
                            + " final=\(isFinal)")
            }
            if isFinal { self.gateThumbInflight.remove(key) }
        }
    }

    /// 取消选中 / 撤销 / 恢复 → 这张不再属于确认页，释放两层缓存
    func releaseGateThumbnail(for item: PhotoItem) {
        gateThumbs.removeObject(forKey: item.id as NSString)
        gateThumbInflight.remove(item.id)
        gateThumbFinal.remove(item.id)
        stopCaching(items: [item], targetSize: Tune.GateConfirm.thumbTargetSize)
    }

    func releaseGateThumbnails(for items: [PhotoItem]) {
        for item in items {
            gateThumbs.removeObject(forKey: item.id as NSString)
            gateThumbInflight.remove(item.id)
            gateThumbFinal.remove(item.id)
        }
        stopCaching(items: items, targetSize: Tune.GateConfirm.thumbTargetSize)
    }

    /// 确认页 / 组末洪流**同步**取图的唯一入口
    func gateThumbnail(for item: PhotoItem) -> UIImage? {
        gateThumbs.object(forKey: item.id as NSString)
    }

    /// v12：这张的同步缓存是不是"够清晰的终版"（决定视图要不要再补一次请求）
    func gateThumbnailIsFinal(for item: PhotoItem) -> Bool {
        gateThumbs.object(forKey: item.id as NSString) != nil && gateThumbFinal.contains(item.id)
    }

    /// debug 打点用：这一批里有几张已经能同步拿到（= 首帧不会是占位）
    func gateThumbnailReadyCount(of items: [PhotoItem]) -> Int {
        items.reduce(0) { $0 + (gateThumbnail(for: $1) != nil ? 1 : 0) }
    }

    /// 屏幕尺寸对应的目标像素
    static func screenTargetSize() -> CGSize {
        let bounds = UIScreen.main.bounds.size
        return CGSize(width: bounds.width * Tune.Album.targetScale,
                      height: bounds.height * Tune.Album.targetScale)
    }

    // MARK: 释放空间估算（PHAssetResource 文件大小之和）

    /// 真实文件大小；拿不到时保留估算值并把 byteSizeIsEstimated 留成 true
    func resolveSize(for item: PhotoItem) -> PhotoItem {
        var out = item
        guard case .library(let localID) = item.source else { return out }
        if let cached = resolvedSizes[localID] {
            out.byteSize = cached
            out.byteSizeIsEstimated = false
            return out
        }
        guard let asset = asset(for: item) else { return out }
        var total: Int64 = 0
        var got = false
        for resource in PHAssetResource.assetResources(for: asset) {
            // fileSize 没有公开 API，只能读 KVC 的 "fileSize"（官方示例里的通用做法）
            if let size = resource.value(forKey: "fileSize") as? CLongLong {
                total += Int64(size)
                got = true
            }
        }
        if got, total > 0 {
            resolvedSizes[localID] = total
            out.byteSize = total
            out.byteSizeIsEstimated = false
        }
        return out
    }

    func resolveSizes(for items: [PhotoItem]) -> [PhotoItem] {
        items.map { resolveSize(for: $0) }
    }

    // MARK: 后台解大小（组末/换组卡顿的真凶之一）

    // ## 为什么必须挪到后台
    //
    // `PHAssetResource.assetResources(for:)` 会走一次 Photos 数据库 + 文件系统查询，
    // 实测**单张 0.4~2.6ms**（iCloud 上更久）。v1 的 `pullPhotos()` 在主线程上
    // 对一整组（默认 10 张、上限 100 张）同步跑一遍：10 张 ≈ 一帧半，100 张直接 200ms+。
    // 这正好发生在"提交删除 → 拉新一组"和 App 冷启动那一下，用户感受就是"菜单一顿"。
    //
    // 做法：先用估算值把牌堆立刻建起来（照片能马上滑），真实大小在后台补，
    // 补完再回主线程把 byteSize 覆盖进去（只影响"预计释放 xx MB"这行文案，晚 100ms 无感）。

    /// 后台增量解析文件大小；回调在主线程，只带**新解出来的** localID → 字节数。
    func resolveSizesAsync(for items: [PhotoItem],
                           completion: @escaping ([String: Int64]) -> Void) {
        var todo: [String] = []
        for item in items {
            guard case .library(let localID) = item.source else { continue }
            if resolvedSizes[localID] == nil { todo.append(localID) }
        }
        guard !todo.isEmpty else { completion([:]); return }

        DispatchQueue.global(qos: .utility).async {
            // PHAsset 的 fetch 是线程安全的，可以在后台直接查
            let result = PHAsset.fetchAssets(withLocalIdentifiers: todo, options: nil)
            var out: [String: Int64] = [:]
            result.enumerateObjects { asset, _, _ in
                var total: Int64 = 0
                var got = false
                for resource in PHAssetResource.assetResources(for: asset) {
                    // fileSize 没有公开 API，只能读 KVC 的 "fileSize"（官方示例里的通用做法）
                    if let size = resource.value(forKey: "fileSize") as? CLongLong {
                        total += Int64(size)
                        got = true
                    }
                }
                if got, total > 0 { out[asset.localIdentifier] = total }
            }
            Task { @MainActor in
                for (k, v) in out { self.resolvedSizes[k] = v }
                completion(out)
            }
        }
    }

    /// 已经解出来的真实大小（给 SessionStore 回填用）
    func cachedSize(for item: PhotoItem) -> Int64? {
        guard case .library(let localID) = item.source else { return nil }
        return resolvedSizes[localID]
    }
}

// MARK: - limited 授权下用户改选了照片 / 相册发生变化

extension PhotoLibraryService: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            guard let result = self.fetchResult else { return }
            if let details = changeInstance.changeDetails(for: result) {
                self.fetchResult = details.fetchResultAfterChanges
                self.totalCount = details.fetchResultAfterChanges.count
                self.cachedAssets = []
                self.loadedCount = 0
                self.loadNextPage()

                // ---- v6：记录清理 ----
                //
                // 照片在系统相册里被删掉（本 App 提交的删除，或用户在「照片」里删的）之后，
                // 它的 id 必须从三个集合里摘掉：不摘的话集合只增不减，几个月后
                // progress.json 会长到几 MB，冷启动读盘和判重都被它拖着。
                if details.hasIncrementalChanges {
                    let goneIDs = Set(details.removedObjects.map { $0.localIdentifier })
                    if !goneIDs.isEmpty {
                        self.progress.forget(ids: goneIDs)
                        LocalImagePool.shared.forget(ids: goneIDs)
                        self.offlineDeferred.subtract(goneIDs)
                    }
                } else {
                    // 拿不到增量（系统只说"整批变了"）→ 走一次全量体检
                    self.didReconcileRecords = false
                    self.reconcileRecordsIfNeeded()
                }
            }
        }
    }
}

// MARK: - 进度记录体检

extension PhotoLibraryService {

    /// v11：把进度记录里的**视频 id** 一次性摘掉（每次 `reload()` 走一遍，很便宜）。
    ///
    /// 为什么要摘、而不是留着当"已处理"：
    ///   · `pendingDelete`（待删清单）里的视频**必须**摘 —— 视频这一轮根本不该被我们
    ///     发出去让用户判断，留着就意味着下次提交删除会连视频一起删，那是超出授权范围的操作；
    ///   · `skipped` / `kept` 里的视频摘掉也没有副作用：视频已经在 fetch 层被挡住，
    ///     不会再被发牌，判重集合里留着它只是让 progress.json 白长一截；
    ///   · 用户在待删清单里已经看到的那些视频，`pending` 是**内存态**（不跨启动持久化），
    ///     所以摘记录不会让界面上凭空少东西 —— 界面上的清单本来就只活在这一次会话里。
    /// 做法沿用 `reconcileRecordsIfNeeded` 那套：拿我们自己那几千个 id 去 fetch
    /// （分片 2000 一批、后台队列），带上"只要视频"的谓词，回来的就是要摘的。
    func purgeVideoRecordsIfNeeded() {
        guard !didPurgeVideoRecords, !sampleMode, hasLibraryAccess else { return }
        didPurgeVideoRecords = true
        let known = Array(progress.skipped.union(progress.pendingDelete).union(progress.kept))
        guard !known.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "mediaType == %d",
                                            PHAssetMediaType.video.rawValue)
            var videos = Set<String>()
            for chunk in stride(from: 0, to: known.count, by: 2000) {
                let slice = Array(known[chunk..<min(known.count, chunk + 2000)])
                let result = PHAsset.fetchAssets(withLocalIdentifiers: slice, options: options)
                result.enumerateObjects { asset, _, _ in videos.insert(asset.localIdentifier) }
            }
            guard !videos.isEmpty else { return }
            Task { @MainActor in
                let removed = self.progress.forget(ids: videos)
                LocalImagePool.shared.forget(ids: videos)
                self.offlineDeferred.subtract(videos)
                SCTrace.log("SC_VIDEO purged records=\(videos.count) removedFromSets=\(removed)")
            }
        }
    }

    /// 用"记录里的 id 还能不能 fetch 回来"来判断照片是否已经不在相册里。
    ///
    /// 为什么不是扫全库再取差集：那是几万次 asset materialize。
    /// 这里反过来做 —— 拿我们自己那几千个 id 去 fetch（分片 2000 一批，一次 DB 查询），
    /// fetch 不回来的就是没了。整件事在后台队列上跑，跑完回主线程一次性摘掉。
    func reconcileRecordsIfNeeded() {
        guard !didReconcileRecords, !sampleMode, hasLibraryAccess else { return }
        didReconcileRecords = true
        let known = Array(progress.skipped.union(progress.pendingDelete).union(progress.kept))
        guard !known.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            var alive = Set<String>()
            for chunk in stride(from: 0, to: known.count, by: 2000) {
                let slice = Array(known[chunk..<min(known.count, chunk + 2000)])
                let result = PHAsset.fetchAssets(withLocalIdentifiers: slice, options: nil)
                result.enumerateObjects { asset, _, _ in alive.insert(asset.localIdentifier) }
            }
            let gone = Set(known).subtracting(alive)
            guard !gone.isEmpty else { return }
            Task { @MainActor in
                self.progress.forget(ids: gone)
                LocalImagePool.shared.forget(ids: gone)
                self.offlineDeferred.subtract(gone)
            }
        }
    }
}
