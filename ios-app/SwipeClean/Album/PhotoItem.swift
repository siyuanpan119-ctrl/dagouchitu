//
//  PhotoItem.swift
//  一张待处理的照片：可能来自系统相册（PHAsset），也可能来自「示例图片模式」的 bundle 占位图
//

import Foundation
import Photos
import UIKit

struct PhotoItem: Identifiable, Equatable {

    enum Source: Equatable {
        case library(localIdentifier: String)
        /// 示例图片模式：Resources/SampleAssets/sample_NN.jpg（开发期没相册权限也能试手感）
        case sample(index: Int)
    }

    let id: String
    let source: Source
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let isVideo: Bool
    /// Live Photo（`PHAsset.mediaSubtypes` 里带 `.photoLive`）。
    /// v10：卡片据此决定要不要打 Live 角标、要不要准备播放层。
    let isLive: Bool
    /// 预计释放空间（字节）。相册里用 PHAssetResource 的文件大小之和；拿不到就用估算值。
    var byteSize: Int64
    /// byteSize 是否为估算。v9 起**不再出现在任何 UI 文案里**（"（估算）"后缀已删），
    /// 字段保留：后台解出真实大小时靠它判断要不要回填。
    var byteSizeIsEstimated: Bool

    static func == (lhs: PhotoItem, rhs: PhotoItem) -> Bool { lhs.id == rhs.id }

    var megabytes: Double { Double(byteSize) / 1024 / 1024 }

    // MARK: 构造

    init(asset: PHAsset) {
        self.id = asset.localIdentifier
        self.source = .library(localIdentifier: asset.localIdentifier)
        self.creationDate = asset.creationDate
        self.pixelWidth = asset.pixelWidth
        self.pixelHeight = asset.pixelHeight
        self.isVideo = asset.mediaType == .video
        self.isLive = asset.mediaSubtypes.contains(.photoLive)
        // 先给估算值：真实大小要走 PHAssetResource（异步、可能拿不到）
        let pixels = Double(asset.pixelWidth * asset.pixelHeight)
        self.byteSize = Int64(pixels * 0.32)      // ≈ HEIC 压缩比的粗估
        self.byteSizeIsEstimated = true
    }

    init(sampleIndex: Int) {
        self.id = "sample-\(sampleIndex)"
        self.source = .sample(index: sampleIndex)
        self.creationDate = Calendar.current.date(byAdding: .day, value: -sampleIndex, to: Date())
        self.pixelWidth = 900
        self.pixelHeight = 1600
        self.isVideo = false
        self.isLive = false                        // 示例图片是静态 jpg，没有 Live
        self.byteSize = Int64(1.8 * 1024 * 1024)
        self.byteSizeIsEstimated = true
    }

    var sampleImageName: String? {
        if case .sample(let index) = source {
            return String(format: "sample_%02d", (index % Tune.Album.sampleImageCount) + 1)
        }
        return nil
    }
}

/// MB / GB 文案格式化。来源: app.js:1045 `fmtMB()`
enum SizeFormatter {
    static func string(megabytes v: Double) -> String {
        v >= 1024 ? String(format: "%.2f GB", v / 1024) : String(format: "%.1f MB", v)
    }
    static func string(bytes: Int64) -> String {
        string(megabytes: Double(bytes) / 1024 / 1024)
    }
}
