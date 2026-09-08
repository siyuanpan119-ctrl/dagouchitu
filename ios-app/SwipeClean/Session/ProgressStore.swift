//
//  ProgressStore.swift
//  浏览进度记忆 —— v6 最高优先级：进 App 不再从头开始
//
//  ## 为什么是三个集合，不是一个「已处理」集合
//
//  三类状态的**重置语义完全不同**，合并了就再也拆不开：
//    · 已跳过（skipped）      上滑划过、没标记 —— 用户"看过不删"
//    · 已标记待删（pendingDelete） 标记了但还没走系统删除确认 —— App 被杀也要能恢复，
//                              否则用户滑了 30 张、来个电话、回来全没了
//    · 已保留（kept）         确认页里被取消选中救回来的 —— 用户明确说过"这张别删"，
//                              比"跳过"更强的意愿，默认不再出现
//  统一成一个集合的话，"清空待删清单"就会把"用户明确保留过"的记录一起冲掉。
//
//  ## 为什么不用 UserDefaults
//
//  UserDefaults 是**整个 plist 一次性载入内存 + 每次写整片重写**。几万条 localIdentifier
//  （每条 ~50 字节）意味着冷启动就要解一份几 MB 的 plist，还会被系统当作偏好设置反复同步。
//  这里落一个自己的 JSON 文件到 Application Support：冷启动读一次进内存的 Set，
//  之后判重是 O(1)，写盘走防抖 + 原子替换。
//
//  ## 写盘节流
//
//  每滑一张就 flush = 每秒好几次几 MB 的写盘，闪存和主线程都受不了。
//  策略：改动只更新内存 → 防抖 Tune.Album.progressFlushDebounce 秒后写一次；
//  进后台 / 提交删除这两个"可能再也回不来"的时刻同步 flush 兜底。
//

import Combine
import Foundation

/// 照片发牌顺序。倒序是默认，乱序是「伪乱序」（见 PhotoSequence.swift）。
enum PhotoSortMode: String, CaseIterable {
    /// 最新的先滑（creationDate 降序）
    case newestFirst
    /// 看起来杂、实则按清理收益加权的分桶抽样
    case pseudoShuffle

    /// 用户可见文案（不许出现开发者术语）。
    /// v9：「倒序 / 乱序」是排序算法的说法，换成用户视角的"先看什么"；
    /// 副标题跟着删掉 —— 名字本身已经说清楚了，和音效/震动 chip 保持同一密度。
    var title: String {
        switch self {
        case .newestFirst: return "最新的先看"
        case .pseudoShuffle: return "随机"
        }
    }

}

@MainActor
final class ProgressStore: ObservableObject {

    static let shared = ProgressStore()

    // MARK: 三个集合（内存里就是 Set，判重 O(1)）

    private(set) var skipped: Set<String> = []
    private(set) var pendingDelete: Set<String> = []
    private(set) var kept: Set<String> = []

    // MARK: 游标 / 分组进度 / 排序模式

    /// 倒序模式的相册游标。
    ///
    /// 它是**快进提示**而不是真值：真值永远是"这个 id 在不在三个集合里"。
    /// 有了它，拉下一组时不必从第 0 张开始逐张问"处理过没有"（几万张的 `object(at:)`
    /// 是真的会卡）；走到相册末尾时会从 0 再扫一遍，把"发过但没处理完"的照片捡回来。
    private(set) var cursor: Int = 0
    /// 中途退出时本组已经处理到第几张（只用于顶栏接着数，不参与判重）
    private(set) var groupHandled: Int = 0
    /// 伪乱序的当前批次（id 序列）与消耗位置
    private(set) var shuffleQueue: [String] = []
    private(set) var shuffleCursor: Int = 0

    @Published private(set) var sortMode: PhotoSortMode = .newestFirst

    /// 已经从磁盘载入过（App 启动时调一次 `load()`）
    private(set) var isLoaded = false

    // MARK: 落盘

    private let ioQueue = DispatchQueue(label: "swipeclean.progress.io", qos: .utility)
    private var saveWorkItem: DispatchWorkItem?
    private var dirty = false

    private static let schemaVersion = 1

    private var fileURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("SwipeClean", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("progress.json")
    }

    /// 磁盘格式。加 version 是为了以后能改格式而不是直接把用户进度读崩。
    private struct Snapshot: Codable {
        var version: Int
        var skipped: [String]
        var pendingDelete: [String]
        var kept: [String]
        var cursor: Int
        var groupHandled: Int
        var sortMode: String
        var shuffleQueue: [String]
        var shuffleCursor: Int
    }

    private init() {}

    // MARK: 载入 / 写出

    /// 冷启动同步读一次：第一组照片必须在"知道哪些滑过"之后才能发牌，
    /// 所以这里刻意不做异步 —— 异步会出现"先发一组旧照片，200ms 后再换掉"的闪动。
    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data),
              snap.version <= Self.schemaVersion else { return }
        skipped = Set(snap.skipped)
        pendingDelete = Set(snap.pendingDelete)
        kept = Set(snap.kept)
        cursor = max(0, snap.cursor)
        groupHandled = max(0, snap.groupHandled)
        sortMode = PhotoSortMode(rawValue: snap.sortMode) ?? .newestFirst
        shuffleQueue = snap.shuffleQueue
        shuffleCursor = min(max(0, snap.shuffleCursor), snap.shuffleQueue.count)
    }

    /// 有改动 → 排一次防抖写盘
    private func scheduleSave() {
        dirty = true
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush(sync: false) }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Tune.Album.progressFlushDebounce,
                                      execute: work)
    }

    /// 立刻写盘。
    /// - Parameter sync: true 时在当前线程写完才返回（进后台用：再晚就可能没机会了）。
    func flush(sync: Bool) {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard dirty else { return }
        dirty = false
        guard let url = fileURL else { return }
        let snap = Snapshot(version: Self.schemaVersion,
                            skipped: Array(skipped),
                            pendingDelete: Array(pendingDelete),
                            kept: Array(kept),
                            cursor: cursor,
                            groupHandled: groupHandled,
                            sortMode: sortMode.rawValue,
                            shuffleQueue: shuffleQueue,
                            shuffleCursor: shuffleCursor)
        // 标 @Sendable：捕获的 snap / url 都是值类型快照，跨线程写是安全的
        let write: @Sendable () -> Void = {
            guard let data = try? JSONEncoder().encode(snap) else { return }
            // .atomic：先写临时文件再替换，中途被杀不会留下半个 JSON（半个文件 = 进度全丢）
            try? data.write(to: url, options: .atomic)
        }
        if sync { write() } else { ioQueue.async(execute: write) }
    }

    // MARK: 判重

    /// 这张照片是否"不该再出现"
    func isProcessed(_ id: String) -> Bool {
        skipped.contains(id) || pendingDelete.contains(id) || kept.contains(id)
    }

    var processedCount: Int { skipped.count + pendingDelete.count + kept.count }

    // MARK: 标记（一个 id 同时只属于一个集合）

    func markSkipped(_ id: String) {
        guard !skipped.contains(id) else { return }
        pendingDelete.remove(id)
        kept.remove(id)
        skipped.insert(id)
        scheduleSave()
    }

    func markPendingDelete(_ id: String) {
        guard !pendingDelete.contains(id) else { return }
        skipped.remove(id)
        kept.remove(id)
        pendingDelete.insert(id)
        scheduleSave()
    }

    /// 确认页里被取消选中 = 用户明确说"这张留着"
    func markKept(_ id: String) {
        guard !kept.contains(id) else { return }
        skipped.remove(id)
        pendingDelete.remove(id)
        kept.insert(id)
        scheduleSave()
    }

    /// 撤销 / 下滑回看 → 这张回到"没看过"的状态
    func unmark(_ id: String) {
        var changed = false
        if skipped.remove(id) != nil { changed = true }
        if pendingDelete.remove(id) != nil { changed = true }
        if kept.remove(id) != nil { changed = true }
        if changed { scheduleSave() }
    }

    /// 照片已经不在系统相册里了（被本 App 删掉，或用户在别处删掉）→ 记录必须摘掉。
    /// 不摘的话三个集合会随着时间无限膨胀，冷启动读盘越来越慢。
    @discardableResult
    func forget(ids: Set<String>) -> Int {
        guard !ids.isEmpty else { return 0 }
        let before = processedCount
        skipped.subtract(ids)
        pendingDelete.subtract(ids)
        kept.subtract(ids)
        let removedFromQueue = shuffleQueue.count
        if !shuffleQueue.isEmpty {
            // 已消耗的前缀也要一起清，否则 shuffleCursor 会指偏
            let consumed = shuffleQueue.prefix(shuffleCursor).filter { !ids.contains($0) }
            let rest = shuffleQueue.dropFirst(shuffleCursor).filter { !ids.contains($0) }
            shuffleQueue = Array(consumed) + Array(rest)
            shuffleCursor = consumed.count
        }
        let removed = before - processedCount
        if removed > 0 || removedFromQueue != shuffleQueue.count { scheduleSave() }
        return removed
    }

    // MARK: 游标 / 排序

    func setCursor(_ value: Int) {
        guard value != cursor else { return }
        cursor = max(0, value)
        scheduleSave()
    }

    func setGroupHandled(_ value: Int) {
        guard value != groupHandled else { return }
        groupHandled = max(0, value)
        scheduleSave()
    }

    func setSortMode(_ mode: PhotoSortMode) {
        guard mode != sortMode else { return }
        sortMode = mode
        // 换了发牌顺序，上一批序列就没意义了（它是按旧规则排的）
        shuffleQueue = []
        shuffleCursor = 0
        scheduleSave()
    }

    // MARK: 伪乱序批次

    /// 当前批次里还没发出去的 id 数
    var shuffleRemaining: Int { max(0, shuffleQueue.count - shuffleCursor) }

    /// 取下一个待发 id（不做处理状态过滤，过滤由调用方做）
    func peekShuffle(at offset: Int) -> String? {
        let i = shuffleCursor + offset
        return i >= 0 && i < shuffleQueue.count ? shuffleQueue[i] : nil
    }

    func advanceShuffleCursor(by n: Int) {
        guard n > 0 else { return }
        shuffleCursor = min(shuffleQueue.count, shuffleCursor + n)
        scheduleSave()
    }

    /// 追加新生成的一批：顺手把已经消耗掉的前缀丢了，数组不会无限长
    func appendShuffleBatch(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let rest = Array(shuffleQueue.dropFirst(shuffleCursor))
        let existing = Set(rest)
        shuffleQueue = rest + ids.filter { !existing.contains($0) }
        shuffleCursor = 0
        scheduleSave()
    }

    // MARK: 重置

    /// 设置页「重置浏览进度」：三个集合 + 游标 + 当前批次全部清空。
    /// 「已保留」也清 —— 产品口径：重置之后那些照片会重新出现。
    func resetAll() {
        skipped = []
        pendingDelete = []
        kept = []
        cursor = 0
        groupHandled = 0
        shuffleQueue = []
        shuffleCursor = 0
        dirty = true
        flush(sync: true)          // 用户刚点了确认，这次必须落地
    }
}
