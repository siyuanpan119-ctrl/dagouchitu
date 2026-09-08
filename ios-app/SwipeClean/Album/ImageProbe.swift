//
//  ImageProbe.swift
//  v12-A 诊断：真机真实相册上，把「每一张展示图」的取图链路逐条量出来
//
//  ## 为什么必须有这个探针
//
//  v11 的清晰度验收是在模拟器上做的，模拟器相册里全是我们自己灌进去的本地大图 ——
//  每一张都本地可得、`.fastFormat` 一把就给满像素，于是"改后 shown ≥ fitPt×3"全过。
//  真机不是这样：开了「优化 iPhone 储存空间」之后，很多照片本机只剩一个**极小的
//  缩略图渲染件**，`.fastFormat` + 不联网就只能给那一版。用户真机日志里的原话（v11 包）：
//
//      SC_IMG card target=1290x2796 shown=56x120 cardPt=406x812 fitPt=378x812 live=false
//
//  56×120 的图铺在 378×812pt（=1134×2436 像素）的卡片上 —— 放大 20 倍，糊得没法看，
//  而它还被当成"终版"进了离线池，于是这张照片**这一次会话里永远不会再清晰**。
//
//  ## 这个探针量什么
//
//  按卡片链路的三种请求各问一遍同一张 asset，逐张打一行：
//    · `px`    asset 原始像素
//    · `need`  按 aspect-fit 缩进 targetSize 之后**应该**拿到的像素（= 清晰度合格线）
//    · `L1`    第一层：`.fastFormat` + 不联网（卡片现在的第一跳）
//    · `L2`    第二层：`.highQualityFormat` + 不联网（纯本地解码升级）
//    · `L3`    第三层：`.highQualityFormat` + 允许联网（iCloud 取回原图）
//  每一项都记 `WxH/deg{0,1}/cloud{0,1}`，nil 就是这条路一张都没给。
//
//  跑法（真机，Debug 包）：
//    xcrun devicectl device process launch --device <UDID> \
//      --environment-variables '{"SC_PROBE_IMG":"30"}' com.swipeclean.m1
//  跑完把 `Documents/sc-trace.log` 拷出来就是逐条表格。
//
//  Release 下整个文件是空壳（`#if DEBUG`），一行都不执行。
//

import Foundation
import Photos
import UIKit

#if DEBUG

@MainActor
enum SCImageProbe {

    /// `SC_PROBE_IMG=<N>`：体检最新的 N 张照片。没设就不跑。
    static var requestedCount: Int? {
        guard let raw = ProcessInfo.processInfo.environment["SC_PROBE_IMG"],
              let n = Int(raw), n > 0 else { return nil }
        return n
    }

    /// App 启动时调一次（没设环境变量时立刻返回，正常使用零成本）
    static func runIfRequested() {
        guard let n = requestedCount else { return }
        // 让相册权限 / 首屏先跑完，再开始体检（探针自己 fetch，不碰发牌与进度）
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await run(count: n)
        }
    }

    static func run(count: Int) async {
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard auth == .authorized || auth == .limited else {
            SCTrace.log("SC_PROBE abort auth=\(auth.rawValue)")
            return
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = PhotoLibraryService.imageOnlyPredicate
        let result = PHAsset.fetchAssets(with: options)
        let target = PhotoLibraryService.screenTargetSize()
        let n = min(count, result.count)
        SCTrace.log("SC_PROBE begin n=\(n) total=\(result.count) "
                    + "target=\(Int(target.width))x\(Int(target.height)) "
                    + "scale=\(UIScreen.main.scale)")

        let manager = PHImageManager.default()
        for i in 0..<n {
            let asset = result.object(at: i)
            let need = Self.fitted(CGSize(width: asset.pixelWidth, height: asset.pixelHeight),
                                   into: target)
            var row = "SC_PROBE row i=\(i)"
            row += " px=\(asset.pixelWidth)x\(asset.pixelHeight)"
            row += " need=\(Int(need.width))x\(Int(need.height))"
            row += " live=\(asset.mediaSubtypes.contains(.photoLive) ? 1 : 0)"
            row += " shot=\(asset.mediaSubtypes.contains(.photoScreenshot) ? 1 : 0)"
            row += " pano=\(asset.mediaSubtypes.contains(.photoPanorama) ? 1 : 0)"
            row += " localRes=\(Self.localResourceState(asset))"
            row += " L1=\(await Self.probe(manager, asset, target, plan: .fastLocal))"
            row += " L2=\(await Self.probe(manager, asset, target, plan: .highLocal))"
            row += " L3=\(await Self.probe(manager, asset, target, plan: .highNetwork))"
            // v12-D 的两条：确认页长按预览走的是**另一条**链路，UI 走查受面板时序干扰，
            // 这里直接按 GateConfirmView / requestOriginalImage 的真实参数各问一遍。
            //   PT = 预览底下那一版（previewTargetSize，.exact）
            //   PV = 压在上面那一版（原始像素，长边封顶 previewMaxLongEdge，resizeMode = .none）
            let previewTarget = Tune.GateConfirm.previewTargetSize
            let origCap = Tune.GateConfirm.previewMaxLongEdge
            let origTarget = PixelFit.fitted(CGSize(width: asset.pixelWidth, height: asset.pixelHeight),
                                             into: CGSize(width: origCap, height: origCap))
            row += " PTneed=\(Int(Self.fitted(CGSize(width: asset.pixelWidth, height: asset.pixelHeight), into: previewTarget).width))"
            row += " PT=\(await Self.probe(manager, asset, previewTarget, plan: .highNetwork))"
            row += " PVneed=\(Int(origTarget.width))x\(Int(origTarget.height))"
            row += " PV=\(await Self.probe(manager, asset, origTarget, plan: .originalNoResize))"
            row += " id=\(asset.localIdentifier.prefix(8))"
            SCTrace.log(row)
        }
        SCTrace.log("SC_PROBE end")
    }

    // MARK: 三种请求

    private enum Plan {
        case fastLocal      // 卡片第一层
        case highLocal      // 卡片第二层（本地升级）
        case highNetwork    // 允许联网
        case originalNoResize   // 长按预览那一版：不缩放，要原件的解码结果

        var options: PHImageRequestOptions {
            let o = PHImageRequestOptions()
            o.resizeMode = .exact
            o.isSynchronous = false
            switch self {
            case .fastLocal:
                o.deliveryMode = .fastFormat
                o.isNetworkAccessAllowed = false
            case .highLocal:
                o.deliveryMode = .highQualityFormat
                o.isNetworkAccessAllowed = false
            case .highNetwork:
                o.deliveryMode = .highQualityFormat
                o.isNetworkAccessAllowed = true
            case .originalNoResize:
                o.deliveryMode = .highQualityFormat
                o.isNetworkAccessAllowed = true
                o.resizeMode = .none        // 与 requestOriginalImage 保持一致
            }
            return o
        }
    }

    /// 一次请求 → `WxH/deg0/cloud0` 这样一段。`.highQualityFormat` 只回调一次，
    /// 但仍然用 `resumed` 兜一道（多回调时只认第一次，绝不重复 resume）。
    private static func probe(_ manager: PHImageManager,
                              _ asset: PHAsset,
                              _ target: CGSize,
                              plan: Plan) async -> String {
        await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            var resumed = false
            manager.requestImage(for: asset, targetSize: target,
                                 contentMode: .aspectFit, options: plan.options) { image, info in
                guard !resumed else { return }
                resumed = true
                let deg = ((info?[PHImageResultIsDegradedKey] as? Bool) ?? false) ? 1 : 0
                let cloud = ((info?[PHImageResultIsInCloudKey] as? Bool) ?? false) ? 1 : 0
                if let image {
                    let w = Int(image.size.width * image.scale)
                    let h = Int(image.size.height * image.scale)
                    cont.resume(returning: "\(w)x\(h)/deg\(deg)/cloud\(cloud)")
                } else {
                    cont.resume(returning: "nil/deg\(deg)/cloud\(cloud)")
                }
            }
        }
    }

    // MARK: 小工具

    /// aspect-fit 之后的像素（不放大：原图比目标小就是原图那么大）
    static func fitted(_ size: CGSize, into target: CGSize) -> CGSize {
        PixelFit.fitted(size, into: target)
    }

    /// 本机资源可用性。`locallyAvailable` 没有公开 API，只能读 KVC
    /// （和 `PHAssetResource` 的 `fileSize` 同款做法，仅 DEBUG 探针里用）。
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
}

#endif
