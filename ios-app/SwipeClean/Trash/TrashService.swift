//
//  TrashService.swift
//  真正的删除只发生在这里 —— PhotoKit 的批量删除（一定会弹系统确认框）
//
//  安全约束（README「一、手势与安全约束」的硬要求）：
//    · 滑动只把照片放进「待删清单」，一张都不会立刻删；
//    · 只有用户在组末菜单点「提交删除」，才走这一个入口；
//    · 系统弹窗点「不允许」→ 一张都不删，待删清单原样保留（PHPhotosError.userCancelled）；
//    · 删除后照片进系统「最近删除」，30 天后才真正释放空间 —— 文案必须说清楚。
//
//  示例图片模式（开发期）不碰相册，直接按成功处理。
//
//  v9-7 兜底分类：出错的原因要能翻译成用户能处理的下一步，而不是把
//  `NSError.localizedDescription` 原样甩到 toast 上。所以 Outcome 分成四种"坏结果"：
//    · cancelled   系统弹窗上点了「不允许」→ 什么都没变
//    · accessLost  相册权限被收回（提交前就没了，或删的时候被系统拒了）→ 去系统设置
//    · missing     这些照片在相册里已经不存在（用户在别处删了）→ 从清单里摘掉
//    · failed      其余未知情况 → 清单留着，可以再试；原始错误只打到 DEBUG 控制台
//

import Foundation
import Photos

@MainActor
enum TrashService {

    enum Outcome {
        case success(count: Int, megabytes: Double)
        /// 用户在系统弹窗里点了「不允许」
        case cancelled
        /// 相册权限被收回：一张都没删，也删不了
        case accessLost
        /// 这些照片已经不在系统相册里了（不是失败，是清单过期）
        case missing(ids: [String])
        /// 其他未知失败：待删清单原样保留
        case failed
        /// 待删清单是空的
        case nothingToDelete
    }

    static func commit(_ items: [PhotoItem]) async -> Outcome {
        guard !items.isEmpty else { return .nothingToDelete }
        let megabytes = items.reduce(0) { $0 + $1.megabytes }

        let library = PhotoLibraryService.shared

        // 提交前先体检权限：用户完全可能在后台把权限改成「不允许」再切回来。
        // 这时候连弹系统确认框的机会都没有，直接告诉他去哪儿打开，别让他反复点删除。
        if !library.sampleMode && !library.hasLibraryAccess {
            return .accessLost
        }

        // 示例图片模式：没有真 asset，直接算成功（不碰相册）
        var assets = library.assets(for: items)
        #if DEBUG
        // v9.2 验收注入点①（Debug-only）：SC_FORCE_ASSETS_MISSING=1 时，
        // 拿一批"加了后缀、系统里真的不存在"的 localIdentifier 去**真查** PhotoKit，
        // fetch 真的返回空数组，于是下面 `assets.isEmpty` 那条判定是真跑的，不是假装的。
        //
        // 为什么要注入：真机/模拟器上"用户在「照片」里删掉这几张"只是把它们移进
        // 「最近删除」，PHAsset 还 fetch 得回来（实测提交删除照样弹系统确认框），
        // 而「最近删除」在 iOS 16+ 是锁着的、自动化清不掉 —— 这条分支没法靠 UI 造出来。
        if forceAssetsMissing {
            var probe: [PHAsset] = []
            // 注意：localIdentifier 的形状是 `<UUID>/L0/001`，PhotoKit 只认前面那段 UUID，
            // 在真 id 后面接后缀（`真id/GONE`）照样能 fetch 回原图 —— 实测过，不管用。
            // 所以这里换成全新的随机 UUID，系统里绝无此物。
            let ids = items.map { _ in UUID().uuidString + "/L0/001" }
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                .enumerateObjects { asset, _, _ in probe.append(asset) }
            print("SC_FORCE_ASSETS_MISSING: 真查 \(ids.count) 个不存在的 id，fetch 回来 \(probe.count) 个")
            assets = probe
        }
        #endif
        if assets.isEmpty {
            let allSamples = items.allSatisfy { if case .sample = $0.source { return true } else { return false } }
            return allSamples ? .success(count: items.count, megabytes: megabytes)
                              : .missing(ids: items.map(\.id))
        }

        do {
            #if DEBUG
            // v9.2 验收注入点（**只在 Debug 构建里存在**，Release 连这段代码都编不进去）：
            //   xcodebuild test 时给 App 传 SC_FORCE_DELETE_FAILURE=1，
            //   这里就抛一个"未知码"的 PhotoKit 错误，让 `.failed` 那条分支真的跑一次。
            // 为什么需要它：`.failed` 是"其余未知情况"的兜底，正常设备上没法稳定造出来
            // （能造出来的都已经被上面几种明确的错误码接走了），不注入就只能靠读代码断言。
            if let forced = forcedFailureError { throw forced }
            #endif
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            return .success(count: assets.count, megabytes: megabytes)
        } catch {
            return classify(error as NSError, items: items)
        }
    }

    /// 把 PhotoKit 抛出来的错误翻译成"用户能照着做下一步"的四种结果。
    /// 抽成独立函数，是为了让 DEBUG 注入的错误也走**完全同一条**判定路径。
    private static func classify(_ nsError: NSError, items: [PhotoItem]) -> Outcome {
        #if DEBUG
        print("TrashService failed: domain=\(nsError.domain) code=\(nsError.code) \(nsError.localizedDescription)")
        #endif
        guard nsError.domain == PHPhotosErrorDomain else { return .failed }
        switch nsError.code {
        // 用户点「不允许」→ PHPhotosError.userCancelled（3072）
        case PHPhotosError.userCancelled.rawValue:
            return .cancelled
        // 权限在删除过程中被拒（系统设置里关掉 / 受设备管理限制）
        case PHPhotosError.accessUserDenied.rawValue, PHPhotosError.accessRestricted.rawValue:
            return .accessLost
        // 要删的 asset 已经不存在了
        case PHPhotosError.identifierNotFound.rawValue:
            return .missing(ids: items.map(\.id))
        default:
            return .failed
        }
    }

    #if DEBUG
    /// 验收用的"照片已经不在相册里"注入（见 `commit` 里的注释）
    private static var forceAssetsMissing: Bool {
        ProcessInfo.processInfo.environment["SC_FORCE_ASSETS_MISSING"] == "1"
    }

    /// 验收用的失败注入：`SC_FORCE_DELETE_FAILURE=1` 时返回一个未知错误码的 PhotoKit 错误。
    /// 码值故意选一个不在上面 switch 里的（`PHPhotosError.invalidResource` = 3302），
    /// 好让它落到 `default` → `.failed`。
    private static var forcedFailureError: NSError? {
        guard ProcessInfo.processInfo.environment["SC_FORCE_DELETE_FAILURE"] == "1" else { return nil }
        return NSError(domain: PHPhotosErrorDomain,
                       code: PHPhotosError.invalidResource.rawValue,
                       userInfo: [NSLocalizedDescriptionKey: "forced failure for acceptance test"])
    }
    #endif
}
