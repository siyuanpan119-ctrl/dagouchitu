//
//  DownloadPinProbe.swift
//  v17 决策数据：「让系统把原图下载到本机」这条路，下载完还留得住吗？
//
//  ## 为什么必须有这个探针
//
//  v17 第二步有两条候选路线：
//    (A) 自己在沙箱里维护一份显示尺寸的磁盘缓存（副本翻倍、但完全可控）；
//    (B) 直接让 PhotoKit 把 iCloud 上的原件下载到**系统相册**（不翻倍、Photos 也受益）。
//
//  (B) 成不成立，全押在一个我们**手上没有任何数据**的问题上：
//    「下载完之后，杀掉进程 + 断网，再用『本机、不联网』的方式请求，还能拿到达标图吗？
//      过了一天、两天、手机空间紧张一点之后，还在吗？」
//
//  Apple 官方能查到的只有两句（都不足以回答上面这句）：
//    · 「优化 iPhone 储存空间」下，*"Your library also optimizes when you need space,
//      starting with photos and videos you access least"*（support.apple.com/en-us/108782）
//      → 会回收，触发条件是**设备需要空间**，顺序是**最少访问优先**；
//    · download-only job 那页写着 *"The system may purge downloaded resources due to
//      disk space constraints"*（developer.apple.com/documentation/photokit/
//      uploading-asset-resources-in-the-background）
//      → 官方明确承认「下载下来的资源可能被系统清掉」。
//  官方**没有**说：普通 `requestImage` / `requestImageDataAndOrientation` 触发的下载
//  会不会持久落成"本机原件"、能留多久、有没有办法钉住（没有任何 pin API）。
//  这两条是产品决策的分界线，只能实测。
//
//  ## 三个阶段（刻意分三次启动，因为要跨进程、跨网络状态）
//
//    SC_DLPIN=pick:<N>      挑 N 张「现在本机拿不到达标图」的照片，清单写进
//                           `Documents/sc-dlpin.json`（跨进程存活）。只读，不下载。
//    SC_DLPIN=dl[:mode]     对清单里每一张触发一次下载（默认 mode=orig）。
//                           下载完**立刻**做一次本机不联网复检 → 回答"下载这件事本身
//                           有没有让它变成本机达标"（若这一步就 0，路线 B 直接判死）。
//    SC_DLPIN=verify        只做本机不联网复检 + 记可用空间。**杀进程 / 飞行模式 /
//                           隔天** 各跑一次，同一份清单可以反复 verify，用来量衰减。
//
//  三种下载口径（`dl:` 后面的 mode），因为"下载了什么"决定"留下了什么"：
//    · `orig` = `requestImageDataAndOrientation` + `version = .original` + 允许联网
//               → 明确拉**整份原件**，最接近"用户在系统相册里点开那张图"的效果；
//    · `res`  = `PHAssetResourceManager.requestData` 流式读主资源，同样是原件口径；
//    · `disp` = App 现在真正在用的那条（`requestImage(targetSize: 屏幕)`）。
//               它有可能只拿到**服务端渲染件**，那种"落不落地"完全没有文档。
//  三种都测，才能说清"要不要为了持久性改取图口径"。
//
//  ## 它绝不会做的事
//
//  · 不删除、不修改、不导出任何一张用户照片（只有读请求 + 一份 id 清单 JSON）；
//  · 不碰发牌、不写进度、不动 `LocalImagePool`、不改任何产品行为；
//  · Release 下整个文件是空壳（`#if DEBUG`）。
//  唯一的副作用：`dl` 阶段会让这几十张照片被下载到本机 —— 等价于用户自己在系统相册
//  里把它们逐张点开一次，会占手机空间（清单里有 `bytes`，跑完可自行在系统相册删缓存）。
//
//  跑法见 `tools/v17_dlpin_device.sh`（Mac 上一条命令跑完三阶段）。
//

import Foundation
import Photos
import QuartzCore
import UIKit

#if DEBUG

@MainActor
enum SCDownloadPinProbe {

    /// `SC_DLPIN=pick:40` / `dl` / `dl:disp` / `verify`；没设就一行都不跑
    static var command: String? {
        guard let raw = ProcessInfo.processInfo.environment["SC_DLPIN"],
              !raw.isEmpty else { return nil }
        return raw
    }

    /// 单张请求的上限（秒）。原件可能好几 MB，给得比 latency 探针宽一点。
    static var timeout: TimeInterval {
        guard let raw = ProcessInfo.processInfo.environment["SC_DLPIN_TIMEOUT"],
              let v = Double(raw), v > 0 else { return 60 }
        return v
    }

    static func runIfRequested() {
        guard let cmd = command else { return }
        Task { @MainActor in
            // 采一轮要几分钟，中途自动锁屏会把 PhotoKit 回调和超时一起挂住
            //（v13 采集就是这么死在第 7 张的，见 hiqual-latency.md:96-104）
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            try? await Task.sleep(nanoseconds: 3_000_000_000)   // 让权限弹窗/首屏先过去
            await run(cmd)
        }
    }

    static func run(_ cmd: String) async {
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard auth == .authorized || auth == .limited else {
            SCTrace.log("SC_DLPIN abort auth=\(auth.rawValue)")
            return
        }
        let parts = cmd.split(separator: ":", maxSplits: 1).map(String.init)
        let phase = parts.first ?? ""
        let arg = parts.count > 1 ? parts[1] : ""
        SCTrace.log("SC_DLPIN begin phase=\(phase) arg=\(arg) "
                    + "online=\(NetworkReachability.shared.isOnline ? 1 : 0) "
                    + "freeMB=\(freeMB()) ratio=\(PixelFit.sufficientRatio) "
                    + "target=\(Int(target().width))x\(Int(target().height))")
        switch phase {
        case "pick":   await pick(count: Int(arg) ?? 40)
        case "dl":     await download(mode: arg.isEmpty ? "orig" : arg)
        case "verify": await verify()
        default:       SCTrace.log("SC_DLPIN abort unknown-phase")
        }
        SCTrace.log("SC_DLPIN end phase=\(phase)")
    }

    // MARK: - 阶段一：挑「现在本机拿不到达标图」的照片

    /// 只读。等间距扫全库，把"本机不联网请求拿不到达标版"的挑出来 —— 正是离线滑不动的那 75%。
    private static func pick(count n: Int) async {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = PhotoLibraryService.imageOnlyPredicate
        let result = PHAsset.fetchAssets(with: options)
        guard result.count > 0 else { SCTrace.log("SC_DLPIN pick empty"); return }

        // 扫描预算：最多看 6n 张（云端占比实测约 75%，理论上 1.4n 张就够，留足余量）
        let budget = min(result.count, max(n * 6, 60))
        let indices = spread(total: result.count, n: budget)
        var picked: [Entry] = []
        var scanned = 0
        for idx in indices {
            if picked.count >= n { break }
            let asset = result.object(at: idx)
            scanned += 1
            let r = await localCheck(asset)
            if r.sufficient { continue }          // 本机已有高清 → 不是我们要测的对象
            picked.append(Entry(id: asset.localIdentifier,
                                px: "\(asset.pixelWidth)x\(asset.pixelHeight)",
                                bytes: resourceBytes(asset)))
            SCTrace.log("SC_DLPIN pick i=\(picked.count - 1) idx=\(idx) "
                        + "px=\(asset.pixelWidth)x\(asset.pixelHeight) "
                        + "localPx=\(r.px) ms=\(r.ms) bytes=\(resourceBytes(asset)) "
                        + "id=\(asset.localIdentifier.prefix(8))")
        }
        Manifest(entries: picked, mode: "-", dlAt: 0).save()
        SCTrace.log("SC_DLPIN pick done n=\(picked.count) scanned=\(scanned) total=\(result.count)")
    }

    // MARK: - 阶段二：触发下载，并立刻复检

    private static func download(mode: String) async {
        guard var m = Manifest.load(), !m.entries.isEmpty else {
            SCTrace.log("SC_DLPIN dl abort no-manifest（先跑 pick）"); return
        }
        guard NetworkReachability.shared.isOnline else {
            SCTrace.log("SC_DLPIN dl abort offline（这一阶段必须联网）"); return
        }
        let free0 = freeMB()
        var ok = 0, after = 0
        for (i, e) in m.entries.enumerated() {
            guard let asset = fetchAsset(e.id) else {
                SCTrace.log("SC_DLPIN dl i=\(i) gone=1"); continue
            }
            let t0 = CACurrentMediaTime()
            let got: (bytes: Int, err: String)
            switch mode {
            case "res":  got = await downloadResource(asset)
            case "disp": got = await downloadDisplay(asset)
            default:     got = await downloadOriginalData(asset)
            }
            let ms = Int(((CACurrentMediaTime() - t0) * 1000).rounded())
            // 下载完立刻做一次「本机、不联网」复检：这才是闸口真正会走的那条路
            let re = await localCheck(asset)
            if got.err == "-" { ok += 1 }
            if re.sufficient { after += 1 }
            SCTrace.log("SC_DLPIN dl i=\(i) mode=\(mode) ms=\(ms) bytes=\(got.bytes) "
                        + "err=\(got.err) after=\(re.sufficient ? 1 : 0) afterPx=\(re.px) "
                        + "afterMs=\(re.ms) freeMB=\(freeMB()) id=\(e.id.prefix(8))")
        }
        m.mode = mode
        m.dlAt = Date().timeIntervalSince1970
        m.save()
        SCTrace.log("SC_DLPIN dl done n=\(m.entries.count) ok=\(ok) after=\(after) "
                    + "freeMB0=\(free0) freeMB1=\(freeMB())")
    }

    // MARK: - 阶段三：本机不联网复检（可反复跑，用来量衰减）

    private static func verify() async {
        guard let m = Manifest.load(), !m.entries.isEmpty else {
            SCTrace.log("SC_DLPIN verify abort no-manifest"); return
        }
        let age = m.dlAt > 0 ? Int(Date().timeIntervalSince1970 - m.dlAt) : -1
        var hit = 0, miss = 0, gone = 0
        for (i, e) in m.entries.enumerated() {
            guard let asset = fetchAsset(e.id) else { gone += 1; continue }
            let r = await localCheck(asset)
            if r.sufficient { hit += 1 } else { miss += 1 }
            SCTrace.log("SC_DLPIN verify i=\(i) hit=\(r.sufficient ? 1 : 0) px=\(r.px) "
                        + "ms=\(r.ms) localRes=\(localResourceState(asset)) id=\(e.id.prefix(8))")
        }
        SCTrace.log("SC_DLPIN verify done n=\(m.entries.count) hit=\(hit) miss=\(miss) "
                    + "gone=\(gone) mode=\(m.mode) ageSec=\(age) "
                    + "online=\(NetworkReachability.shared.isOnline ? 1 : 0) freeMB=\(freeMB())")
    }

    // MARK: - 三种下载口径

    /// 明确拉整份原件（最大表示 + `.original` 版本）
    private static func downloadOriginalData(_ asset: PHAsset) async -> (bytes: Int, err: String) {
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = true
        o.deliveryMode = .highQualityFormat
        o.version = .original
        o.isSynchronous = false
        return await withCheckedContinuation { (cont: CheckedContinuation<(Int, String), Never>) in
            let box = SCPinResumeBox(cont)
            let id = PHImageManager.default()
                .requestImageDataAndOrientation(for: asset, options: o) { data, _, _, info in
                    let err = (info?[PHImageErrorKey] as? NSError).map { "\($0.domain.suffix(20)):\($0.code)" } ?? "-"
                    box.resume((data?.count ?? 0, err))
                }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                PHImageManager.default().cancelImageRequest(id)
                box.resume((0, "timeout"))
            }
        }
    }

    /// 流式读主资源（同样是原件口径，绕开图片管线）
    private static func downloadResource(_ asset: PHAsset) async -> (bytes: Int, err: String) {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let main = resources.first(where: { $0.type == .photo })
                ?? resources.first(where: { $0.type == .fullSizePhoto })
                ?? resources.first else { return (0, "no-resource") }
        let o = PHAssetResourceRequestOptions()
        o.isNetworkAccessAllowed = true
        let counter = SCPinByteCounter()
        return await withCheckedContinuation { (cont: CheckedContinuation<(Int, String), Never>) in
            let box = SCPinResumeBox(cont)
            let id = PHAssetResourceManager.default().requestData(for: main, options: o) { chunk in
                counter.add(chunk.count)
            } completionHandler: { error in
                let err = (error as NSError?).map { "\($0.domain.suffix(20)):\($0.code)" } ?? "-"
                box.resume((counter.total, err))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                PHAssetResourceManager.default().cancelDataRequest(id)
                box.resume((counter.total, "timeout"))
            }
        }
    }

    /// App 现在真正在走的那条：屏幕尺寸 + 允许联网（可能只拿到服务端渲染件）
    private static func downloadDisplay(_ asset: PHAsset) async -> (bytes: Int, err: String) {
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = true
        o.deliveryMode = .highQualityFormat
        o.resizeMode = .exact
        o.isSynchronous = false
        return await withCheckedContinuation { (cont: CheckedContinuation<(Int, String), Never>) in
            let box = SCPinResumeBox(cont)
            let id = PHImageManager.default().requestImage(for: asset, targetSize: target(),
                                                          contentMode: .aspectFit, options: o) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if degraded { return }              // 糊的那一版不算收工
                let err = (info?[PHImageErrorKey] as? NSError).map { "\($0.domain.suffix(20)):\($0.code)" } ?? "-"
                let px = image.map { Int($0.size.width * $0.scale * $0.size.height * $0.scale * 4) } ?? 0
                box.resume((px, err))               // 这一路没有字节数，记解码后的近似成本
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                PHImageManager.default().cancelImageRequest(id)
                box.resume((0, "timeout"))
            }
        }
    }

    // MARK: - 本机、不联网的达标复检（和 HiQualGate 的 ② 同口径）

    private static func localCheck(_ asset: PHAsset) async -> (sufficient: Bool, px: String, ms: Int) {
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = false
        o.deliveryMode = .highQualityFormat
        o.resizeMode = .exact
        o.isSynchronous = false
        let t0 = CACurrentMediaTime()
        let t = target()
        let r: (Bool, String) = await withCheckedContinuation { (cont: CheckedContinuation<(Bool, String), Never>) in
            let box = SCPinResumeBox(cont)
            let id = PHImageManager.default().requestImage(for: asset, targetSize: t,
                                                          contentMode: .aspectFit, options: o) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if degraded, image != nil { return }
                guard let image = image else { box.resume((false, "-")); return }
                let px = "\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))"
                box.resume((PixelFit.isSufficient(image, asset: asset, targetSize: t), px))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + min(10, timeout)) {
                PHImageManager.default().cancelImageRequest(id)
                box.resume((false, "to"))
            }
        }
        return (r.0, r.1, Int(((CACurrentMediaTime() - t0) * 1000).rounded()))
    }

    // MARK: - 小工具

    private static func target() -> CGSize { PhotoLibraryService.screenTargetSize() }

    private static func fetchAsset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// 「重要用途」可用空间（MB）—— 官方口径里系统就是按磁盘紧张程度回收的，这个数要跟着记
    private static func freeMB() -> Int {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = v?.volumeAvailableCapacityForImportantUsage else { return -1 }
        return Int(bytes / 1_048_576)
    }

    private static func spread(total: Int, n: Int) -> [Int] {
        guard n > 1, total > n else { return Array(0..<min(n, total)) }
        let step = Double(total - 1) / Double(n - 1)
        var out: [Int] = []
        for k in 0..<n {
            let idx = Int((Double(k) * step).rounded())
            if out.last != idx { out.append(idx) }
        }
        return out
    }

    /// `locallyAvailable` 没有公开 API，只能 KVC；且实测 40 张里错判过 4 张
    ///（`HiQualGate.swift:16-18`）→ 只当**参考列**记录，结论一律以 `localCheck` 为准
    private static func localResourceState(_ asset: PHAsset) -> String {
        let resources = PHAssetResource.assetResources(for: asset)
        guard !resources.isEmpty else { return "none" }
        var local = 0, unknown = 0
        for r in resources {
            if let a = r.value(forKey: "locallyAvailable") as? Bool { if a { local += 1 } }
            else { unknown += 1 }
        }
        return "\(local)/\(resources.count)\(unknown > 0 ? "?" : "")"
    }

    private static func resourceBytes(_ asset: PHAsset) -> Int {
        var total = 0
        for r in PHAssetResource.assetResources(for: asset) {
            if let v = r.value(forKey: "fileSize") as? Int64 { total += Int(v) }
            else if let v = r.value(forKey: "fileSize") as? Int { total += v }
        }
        return total
    }

    // MARK: - 跨进程清单（Documents/sc-dlpin.json）

    struct Entry: Codable {
        var id: String
        var px: String
        var bytes: Int
    }

    struct Manifest: Codable {
        var entries: [Entry]
        var mode: String
        var dlAt: Double

        static var url: URL {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            return docs.appendingPathComponent("sc-dlpin.json")
        }

        static func load() -> Manifest? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Manifest.self, from: data)
        }

        func save() {
            guard let data = try? JSONEncoder().encode(self) else { return }
            try? data.write(to: Manifest.url, options: .atomic)
        }
    }
}

// MARK: - 回调 / 超时两条线的守门人（`withCheckedContinuation` 只能 resume 一次）

fileprivate final class SCPinResumeBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?
    init(_ c: CheckedContinuation<T, Never>) { cont = c }
    func resume(_ value: T) {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

/// `requestData` 的分块回调来自任意线程
fileprivate final class SCPinByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add(_ k: Int) { lock.lock(); n += k; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return n }
}

#endif
