//
//  PhotoSequence.swift
//  「伪乱序」发牌顺序 —— 看起来是乱的，实际按清理收益加权
//
//  ## 产品意图
//
//  用户要的是"乱序"，产品要的是"先清掉最容易删的"。两者不矛盾：
//  真乱序（均匀随机）会让用户滑到大量"舍不得删"的生活照，效率极低；
//  纯按收益排（先全部截图、再全部老照片）用户三屏之内就会说"怎么全是截图"。
//  所以做**分桶加权抽样**：桶的权重体现收益，抽样的随机性体现"乱"。
//
//  桶与权重（产品拍板，不要改）：
//    截图 35% / 近 30 天 25% / 老照片（半年以前）20% / 大文件（>10MB）10% / 其他 10%
//
//  硬约束：**连续同桶不超过 2 张**。没有这一条，35% 的截图桶在开局就会连出四五张，
//  用户的第一印象直接变成"这就是个截图清理器"。
//
//  ## 为什么必须一次性生成一批并持久化（300~500 张）
//
//  1. 只有序列**已知**才能提前预取 —— iCloud 上一张原图几百毫秒，实时随机等于每张都白等；
//  2. 只有序列**持久化**，"断点续"才有意义（否则重进 App 顺序全变，进度记忆也就失去参照）；
//  3. 重进 App 顺序一致，用户不会觉得"刚才那张怎么没了"。
//
//  ## 为什么"大文件"用估算字节数而不是 PHAssetResource
//
//  `PHAssetResource.assetResources(for:)` 是一次文件系统级查询（单张 0.4~2.6ms，iCloud 更久）。
//  分桶要对整个候选池（上万张）做一遍 —— 那是几十秒。这里用像素数推算（和 PhotoItem
//  的估算口径一致），把"10MB 以上"当成一个**粗筛**：分错几张对序列观感没有任何影响，
//  而真实大小仍然由 SessionStore 那条后台链路解出来给"预计释放"用。
//

import Foundation

/// 候选照片的廉价快照：分桶只需要这四个字段，绝不碰文件系统
struct SequenceCandidate {
    let id: String
    let creationDate: Date?
    let isScreenshot: Bool
    /// 由像素数推算的字节数（粗筛用）
    let estimatedBytes: Int64
}

/// 分桶。一张照片只属于一个桶，优先级：截图 > 近 30 天 > 老照片 > 大文件 > 其他。
///
/// 为什么截图优先于"近 30 天"：刚截的图既是截图也是新照片，而它作为"截图"的清理收益
/// 明显更高（用户几乎不会舍不得删截图），放进截图桶更符合权重的本意。
enum PhotoBucket: String, CaseIterable {
    case screenshot
    case recent
    case old
    case large
    case other

    var weight: Double {
        switch self {
        case .screenshot: return Tune.Album.bucketWeightScreenshot
        case .recent: return Tune.Album.bucketWeightRecent
        case .old: return Tune.Album.bucketWeightOld
        case .large: return Tune.Album.bucketWeightLarge
        case .other: return Tune.Album.bucketWeightOther
        }
    }
}

enum PseudoShuffle {

    // MARK: 分桶

    static func bucket(for candidate: SequenceCandidate, now: Date = Date()) -> PhotoBucket {
        if candidate.isScreenshot { return .screenshot }
        if let date = candidate.creationDate {
            let days = now.timeIntervalSince(date) / 86_400
            if days <= Double(Tune.Album.recentDays) { return .recent }
            if days >= Double(Tune.Album.oldDays) { return .old }
        }
        if candidate.estimatedBytes > Tune.Album.largeFileBytes { return .large }
        return .other
    }

    // MARK: 抽样

    /// 生成一批 id 序列。
    ///
    /// - Parameters:
    ///   - candidates: 候选池（调用方负责剔除已处理的 id）
    ///   - limit: 想要多少张
    /// - Returns: 长度 ≤ limit 的 id 序列，满足"连续同桶 ≤ maxSameBucketRun"
    ///   （唯一例外：只剩一个非空桶时无从换桶，此时尾部会连续同桶——只发生在候选池即将见底）
    static func generate(from candidates: [SequenceCandidate],
                         limit: Int,
                         now: Date = Date()) -> [String] {
        var rng = SystemRandomNumberGenerator()
        return generate(from: candidates, limit: limit, now: now, using: &rng)
    }

    static func generate<G: RandomNumberGenerator>(from candidates: [SequenceCandidate],
                                                  limit: Int,
                                                  now: Date = Date(),
                                                  using rng: inout G) -> [String] {
        guard limit > 0, !candidates.isEmpty else { return [] }

        // 桶内部先打乱：桶的选择提供"哪一类"，桶内乱序提供"具体哪一张"，
        // 两层随机叠起来，序列里的日期才会真的跳来跳去。
        var pools: [PhotoBucket: [String]] = [:]
        for candidate in candidates {
            pools[bucket(for: candidate, now: now), default: []].append(candidate.id)
        }
        for key in pools.keys {
            pools[key]?.shuffle(using: &rng)
        }

        var out: [String] = []
        out.reserveCapacity(min(limit, candidates.count))
        var runBucket: PhotoBucket?
        var runLength = 0

        while out.count < limit {
            var available = PhotoBucket.allCases.filter { !(pools[$0]?.isEmpty ?? true) }
            guard !available.isEmpty else { break }
            // 硬约束：连续 maxSameBucketRun 张同桶之后强制换桶（还有别的桶可换时）
            if runLength >= Tune.Album.maxSameBucketRun, let current = runBucket, available.count > 1 {
                available.removeAll { $0 == current }
            }
            guard let picked = weightedPick(available, using: &rng),
                  let id = pools[picked]?.popLast() else { break }
            out.append(id)
            if picked == runBucket {
                runLength += 1
            } else {
                runBucket = picked
                runLength = 1
            }
        }
        return out
    }

    /// 按权重在给定桶里抽一个（权重按实际候选桶归一化，所以某个桶空了不会把概率吞掉）
    private static func weightedPick<G: RandomNumberGenerator>(_ buckets: [PhotoBucket],
                                                              using rng: inout G) -> PhotoBucket? {
        guard !buckets.isEmpty else { return nil }
        let total = buckets.reduce(0.0) { $0 + $1.weight }
        guard total > 0 else { return buckets.randomElement(using: &rng) }
        var dart = Double.random(in: 0..<total, using: &rng)
        for bucket in buckets {
            dart -= bucket.weight
            if dart < 0 { return bucket }
        }
        return buckets.last
    }
}
