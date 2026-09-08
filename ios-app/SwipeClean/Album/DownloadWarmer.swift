//
//  DownloadWarmer.swift
//  v17-8 「多下载一些到手机」：按接下来要发的顺序，把云端那些原件下到本机
//
//  ## 这是路线 B（PLAN §2.0 / §2.0.1）
//
//  不自建磁盘缓存、**不留 App 自己的副本**：对"接下来要发的序列"里那些本机还拿不到
//  高清的照片，发一次**允许联网的原件请求**，让系统把副本落进「照片」库，
//  **下完就把 Data 丢掉**。下一次闸口走第②步（本机 `.highQualityFormat` 不联网）
//  自己就命中了 —— `HiQualGate` / 发牌顺序 / 进度记忆一行都不用改。
//
//  ## 一次 300 张**云端图**，但可以点很多次（用户拍板，覆盖 PLAN §2.1 的双档位）
//
//  口径在 2026-09-04 15:57 被用户更正过一次：原先"300"指的是**未来 300 张**
//  （里面本机已经有的会被跳过，所以真实只下 210 张左右），用户原话
//  「应该下载 300 张云端图片，而不是 300 张中的 210 张」→ 现在 300 就是
//  **真的要下的云端图张数**：每张下载前先做一次本机不联网判定
//  （`HiQualGate.isLocallySufficient`，与闸口同口径），已经达标的直接跳过、
//  不耗流量、**也不占那 300 的额度**（`claimed` 只在认领云端图时 +1）。
//
//  **反复点不会重复下同一批**：每一轮里"已经处理掉"的 id 进 `visited`（持久化），
//  下一轮 `peekUpcoming(count:excluding:)` 把它们排除掉 → 窥视起点自然往后推。
//  只有失败的那些**不进** `visited`：它们多半是网络问题，下次点还该轮到它们。
//
//  ## Live Photo 一起下（用户拍板，不做"只下静态图"的省流选项）
//
//  **v17-11 修正：只发一次 `.original` 图片请求是不够的。** 2026-09-04 真机实测
//  （iPhone 14 Pro Max / iOS 26.6 / 26,321 张库 / 家庭 Wi-Fi，`SC_DLPIN` 三阶段）：
//  40 张 `mode=orig` 全部 `ok`，但当场只有 **37 张**被本机闸口认账；
//  杀进程冷启动 228s 后复检 `hit=37 miss=3 gone=0`（跨进程留住了 → 路线 B 成立），
//  那 3 张 miss 全是 `localRes=2/4` —— **4 个资源里只有 2 个在本机**
//  （多资源资产：静态图 + 配对视频 +（可能的）adjustment 数据），
//  只拉 `.original` 图片数据拉不全，闸口自然判不达标。
//
//  所以这里的口径是：`.original` 图片请求打头（这一条最快、也最贴闸口第②步要的那份），
//  紧接着 `PHAssetResource.assetResources(for:)` 枚举**全部资源**，
//  凡是本机还没有的都用 `PHAssetResourceManager.requestData`（`isNetworkAccessAllowed = true`）
//  流式拉一遍、**边收边丢**（只数字节，不落自己的盘），
//  最后**必须再跑一次本机不联网 + `PixelFit(0.9)` 复检**（`after=`），复检过了才算这张成功。
//
//  ## v17-17：点了就下，边扫边下（规划阶段整段删掉）
//
//  2026-09-04 15:57 用户原话：「不需要告诉用户要下载多少张，下载多少分钟，
//  用户点击之后直接开始下载就行，不要弹窗。」+「应该下载 300 张云端图片，
//  而不是 300 张中的 210 张。」→ 两条一起把这个文件的骨架换掉：
//
//    · **没有确认框、没有预估**：`start()` 同步把状态切成 `.running` 就返回，
//      从按下按钮到界面变化之间**一个 `await` 都没有**；
//    · **没有"先窥视 300 张"**：候选改成一小批一小批地流式取
//      （`refillBuffer` 每次 60 张，`peekUpcoming(fanout: 40, useCache: false)`），
//      扫到一张云端图就下一张；
//    · **300 的语义变了**：从"未来 300 张里的缺口"改成"真的要下的云端图张数"。
//      本机已经有高清的照片照样跳过，但**不占额度**（`claimed` 只在认领云端图时 +1）。
//      按同机实测本机达标率 26%，下满 300 张大约要往后扫 400 多张。
//
//  这么改**顺手治好了 v17-14 那个卡死**，不是碰巧：那次 `SC_WARMRUN=60` 之后
//  175 秒零日志、界面不响应，真凶是 `preparePlan` 在 `@MainActor` 上逐张
//  `resolveSize`（→ `PHAssetResource.assetResources`，云端资产按 175s 反推 ≥2.9s/张）。
//  现在**根本没有"先把账算清楚"这一步**，那段代码连同它的时间盒、抽样、外推、ETA
//  一起删干净了（`Tune.Album` 里对应的 9 个常量也删了）。
//
//  另一处同源问题仍然按 v17-14 的办法压着：下载循环里的 `downloadMissingResources` /
//  `localResourceState` 调的也是 `assetResources(for:)` —— 整段在后台任务里跑，
//  只把"字节数/张数/字符串"这种值类型交回主 actor，不跨 actor 传 PhotoKit 对象。
//
//  `library.asset(for:)` **保留在主线程**：窥视时已经把 asset 填进 `assetIndex`，
//  这里是一次字典命中；退化路径也只是 `fetchAssets(withLocalIdentifiers:)` 单条本地库查询，
//  和发牌链自己一直在用的是同一个调用 —— 不是那次 2.9s/张 的嫌疑人，不动它。
//
//  ## 红线与回归防护（这个文件绝不做的事）
//
//  · 不改闸口语义、不改发牌顺序、不写进度、不碰任何删除路径；
//  · 不往 `LocalImagePool` 里塞图（预热 300 张会把用户手上正在滑的挤掉）；
//  · **不引入 `withTaskGroup` 超时竞速**（v14.1 那个 continuation 不 resume 的 P0）——
//    每条请求只有一条 `withCheckedContinuation`，由 `WarmResumeBox` 保证
//    "所有分支恰好 resume 一次"，超时那一支只负责推它一把；
//  · 前台有牌在发（`dealPreparing` / `gateOpen` / `releasing`）就降到 1 路让位。
//
//  ## 关掉设置页照样下 / 后台尽力而为（v17-19）
//
//  这个类是全局单例，下载通道是它自己持有的 `Task` —— **关掉设置页不影响下载**
//  （从来都是这样，v17-9 那版是文案在自己吓自己：状态行写"先留在这一页"）。
//
//  切出 App / 锁屏：`beginBackgroundTask` 拿到的宽限期约 30 秒（社区一致口径，
//  Apple 不承诺具体秒数），到点落断点；`BGProcessingTask` 由系统在它认为合适的时候
//  （通常插着电、闲着）调度，**可能几小时后，也可能不调**。
//  所以 UI 里**一个字都不提后台**（用户 15:57：「可以加 BGProcessingTask，
//  但是不需要写文案」）—— 能续上是白捡的，续不上也没许过愿。
//
//  下载期间 `isIdleTimerDisabled = true`（v13 采集被自动锁屏挂死的教训，
//  `hiqual-latency.md:96-104`），暂停/结束的每一条路径都必须恢复。
//
//  ## 埋点（真机验收靠它，统一前缀 SC_WARM）
//
//    SC_WARM peek   n= ms= excl= claimed=/ scanned= exhausted=  ← 流式窥视一小批候选
//    SC_WARM begin  run= target= claimed= done= lanes= freeMB= capMB=
//    SC_WARM lanes  n= reason=          ← 让位/恢复并发
//    SC_WARM item   i= r=ok|fail(verify)|fail|skip(local)|skip(gone) lane= ms= bytes=
//                   live= res=拉了几个/一共几个 after=1|0|- localRes=本机有几个/一共几个
//                   err= done= freeMB= id=
//                   ↑ `after` 是下载完之后**本机不联网 + PixelFit(0.9) 的复检结果**，
//                     `localRes` 是同一时刻的资源可用性参考列（KVC，会错判，只作参考）：
//                     验收「Live 到底有没有下全」就看这两列。
//    SC_WARM pause  reason= done= claimed=/ ok= skipLocal= fail= vfail= scanned=
//                   bytes= ms= freeMB=
//    SC_WARM end    reason=done|exhausted|nothing|paused ok= skipLocal= fail= vfail=
//                   scanned= claimed=/ done= bytes= ms= freeMB= doneTotal=
//

import BackgroundTasks
import Combine
import Foundation
import Photos
import QuartzCore
import UIKit

@MainActor
final class DownloadWarmer: ObservableObject {

    static let shared = DownloadWarmer()

    // MARK: - 对外状态

    /// 停下来的原因。UI 只用它选一句人话，工程读数一个都不上屏。
    enum PauseReason: String, Equatable {
        /// 用户自己按的暂停
        case user
        /// 没网了（有网会自己接着下）
        case offline
        /// 空间不够（低于 2GB 或这一轮已经用掉可用空间的 1/4）
        case lowSpace
        /// 切后台超过系统给的宽限期（回前台自动接着下，UI 不承诺后台能下多少）
        case background
        /// 连续 20 张失败
        case failures
    }

    enum Phase: Equatable {
        /// 什么都没在做
        case idle
        /// 正在下载（v17-17 起点了按钮**直接**进这个状态，中间没有"算账"）
        case running
        /// 停下来了（可以接着下）
        case paused(PauseReason)
        /// 这一轮下完了
        case finished
        /// 往后翻到头也没找到还在云上的照片，没什么可下的
        case nothingToDo
    }

    @Published private(set) var phase: Phase = .idle
    /// 这一轮**真的下好**的张数（复检点头的才算）。设置页显示的就是它。
    ///
    /// v17-17 起它不再包含"本机本来就有、跳过没下"的那些：用户要看的是
    /// 「已经下好多少张」，把跳过的算进去等于虚报。
    @Published private(set) var done = 0
    /// 从装上 App 到现在一共下好多少张（累计，跨进程）
    @Published private(set) var doneTotal = 0

    // MARK: - 内部

    private let library = PhotoLibraryService.shared

    /// 还没判定的候选（一小批一小批地窥视回来，见 `refillBuffer`）
    private var buffer: [PhotoItem] = []
    /// 这一轮已经从 buffer 里拿走过的 id：只防"同一轮里被重复窥视回来"，**不持久化**
    ///（失败的下次点还该轮到它，所以不能让它进 `visited`）
    private var attempted: Set<String> = []
    /// 往后翻到头了（`peekUpcoming` 返回空）—— 再问也是空，别空转
    private var peekExhausted = false

    private var lanes: [Task<Void, Never>] = []
    private var activeLanes = 0
    private var lastLoggedLanes = 0

    /// "现在有没有牌在发"。由设置页把 `SessionStore` 的三个信号接进来（弱引用语义靠闭包）
    private var busyProbe: (() -> Bool)?

    // 这一轮的账
    private var ok = 0
    /// 本机本来就有高清、直接跳过的张数（**不占 300 的额度**）
    private var skippedLocal = 0
    private var failed = 0
    /// 下载没报错、但**复检没过**的张数（v17-11）：不算成功，也不算网络失败。
    /// 真机上这个数如果不是 0，说明"下全了资源闸口还是不认"，是要单独查的一类。
    private var verifyFailed = 0
    private var failStreak = 0
    private var bytes: Int64 = 0
    private var seq = 0                  // 只用来给日志编号
    private var scanned = 0              // 这一轮判定过多少张（含跳过的）
    private var startedAt: CFTimeInterval = 0
    private var capBytes: Int64 = 0      // 单次上限 = 开跑时可用空间 × 1/4

    /// 这一轮要下多少张**云端图**（300，或续下时的余量）
    private var runTarget = 0
    /// 已经认领去下的云端图张数（成功/失败都算认领；本机跳过的**不算**）。
    /// 这就是"下满 300 张云端图"这条口径的计数器。
    private var claimed = 0

    /// 已经窥视处理过的 id（持久化，用来把下一轮的起点往后推）
    private var visited: [String] = []
    private var visitedSet: Set<String> = []

    private var cancellables = Set<AnyCancellable>()

    private enum Key {
        static let visited = "swipeclean.warm.visited"
        static let doneTotal = "swipeclean.warm.doneTotal"
        static let runTarget = "swipeclean.warm.runTarget"
        static let runClaimed = "swipeclean.warm.runClaimed"
        static let runDone = "swipeclean.warm.runDone"
        static let phase = "swipeclean.warm.phase"
        static let at = "swipeclean.warm.at"
    }

    private let defaults = UserDefaults.standard

    private init() {
        restore()
        // 断网整体暂停 / 有网自己接着下（抄 SessionStore.observeReachability 那套）
        NetworkReachability.shared.$isOnline
            .removeDuplicates()
            .sink { online in
                Task { @MainActor in DownloadWarmer.shared.reachabilityChanged(online) }
            }
            .store(in: &cancellables)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { _ in
                Task { @MainActor in DownloadWarmer.shared.appDidEnterBackground() }
            }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main) { _ in
                Task { @MainActor in DownloadWarmer.shared.appWillEnterForeground() }
            }
    }

    // MARK: - 设置页用得到的几个只读量

    var isWorking: Bool {
        if case .running = phase { return true }
        return false
    }

    /// 上一轮没下完、可以接着下的余量（进程被杀之后也算得出来）
    var resumableRemaining: Int { max(0, runTarget - claimed) }

    /// 有没有一个"停在半路"的断点（UI 据此把按钮文案换成"继续下载"）
    var hasBreakpoint: Bool {
        if case .paused = phase { return true }
        return false
    }

    /// 把"现在有没有牌在发"接进来。设置页出现时调一次。
    func attachBusyProbe(_ probe: @escaping () -> Bool) { busyProbe = probe }

    // MARK: - 点了就下（v17-17：没有确认框，也没有"先算账"这一步）

    /// 用户拍板（2026-09-04 15:57）：「不需要告诉用户要下载多少张，下载多少分钟，
    /// 用户点击之后直接开始下载就行，不要弹窗。」
    ///
    /// 所以这里**同步**把状态切到 `.running` 就返回 —— 从点下按钮到界面变成"正在下载"
    /// 之间没有任何 `await`：过去那个"先窥视 300 张、逐张判定、再抽样解体积"的规划阶段
    /// 是 175 秒主线程卡死的现场（v17-14），现在整段没了，候选改成边下边窥视。
    /// - Parameter target: 只给真机验收（`SC_WARMRUN=<N>`）用，传 `nil` = 用户口径的 300。
    ///   走的是**同一条路**，只是把额度调小，别在 UI 里传值。
    func start(target: Int? = nil) {
        guard case .idle = phase else { return }
        guard library.hasLibraryAccess, !library.sampleMode else { return }
        runTarget = max(1, target ?? Tune.Album.warmTargetPerRun)
        claimed = 0
        done = 0
        ok = 0; skippedLocal = 0; failed = 0; verifyFailed = 0
        failStreak = 0; bytes = 0; seq = 0; scanned = 0
        buffer = []; attempted = []; peekExhausted = false
        launch(reason: "start")
    }

    /// 接着下：目标和已认领张数都还在（进程被杀过也能从 `UserDefaults` 读回来），
    /// 直接继续往后扫 —— 不需要重新算账。
    func resume() {
        guard !isWorking else { return }
        guard resumableRemaining > 0 else { phase = .idle; return }
        peekExhausted = false      // 上次可能是"扫到头"停的，这次从新的游标重来
        launch(reason: "resume")
    }

    func pauseByUser() { stop(.user) }

    // MARK: - 跑起来

    /// 断点是不是"这次运行里被网络/后台打断"的（只有它允许自动接着下）
    private var autoResumeArmed = false

    private func launch(reason: String) {
        guard resumableRemaining > 0 else { return }
        // BGProcessingTask 也会走到这里，权限/示例模式的闸不能只在 start() 里把
        guard library.hasLibraryAccess, !library.sampleMode else { return }
        autoResumeArmed = false
        phase = .running
        startedAt = CACurrentMediaTime()
        let free = Self.freeBytes()
        // 空间硬闸：开跑前先看一眼
        guard free >= Tune.Album.warmFreeSpaceFloorBytes else { stop(.lowSpace); return }
        guard NetworkReachability.shared.isOnline else { stop(.offline); return }
        capBytes = Int64(Double(free) * Tune.Album.warmSpaceShare)
        // 下载期间不许自动锁屏：v13 采集就是被锁屏把 PhotoKit 回调和定时器一起冻住的。
        // 只在前台设：后台改这个标志没有意义（而 BGProcessingTask 里更不该碰）。
        if UIApplication.shared.applicationState == .active {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        lastLoggedLanes = 0
        let n = max(1, Tune.Album.warmLanes)
        activeLanes = n
        lanes = (0..<n).map { lane in Task { @MainActor in await self.laneLoop(lane) } }
        SCTrace.log("SC_WARM begin run=\(reason) target=\(runTarget) claimed=\(claimed)"
                    + " done=\(done) lanes=\(n) freeMB=\(Self.freeMB())"
                    + " capMB=\(capBytes / 1_048_576)")
    }

    /// 一条下载通道。两条通道共用同一个候选队列（都在主 actor 上取，不存在竞态）。
    ///
    /// 让位规则：前台有牌在发时并发降到 1 路 —— 第 2 条通道**原地打盹**（不退出），
    /// 等发牌那阵子过去再继续。没有 task group，也就没有"等一条永远不结束的 child"。
    private func laneLoop(_ lane: Int) async {
        while true {
            guard case .running = phase else { break }
            // 先看额度用完了没，再看要不要让位 ——
            // 反过来写的话，被让位打盹的那条通道会在额度用完之后一直睡着，
            // `activeLanes` 永远回不到 0，收尾（恢复 idleTimer / 落断点）就不会发生。
            guard claimed < runTarget else { break }
            if lane >= laneBudget() {
                try? await Task.sleep(nanoseconds: UInt64(Tune.Album.warmYieldPollSeconds * 1_000_000_000))
                continue
            }
            guard let item = nextCandidate() else { break }   // 往后翻到头了
            await handle(item, lane: lane)
        }
        activeLanes -= 1
        if activeLanes <= 0 { lanesDidFinish() }
    }

    /// 取下一个候选。**同步**，且从 buffer 里拿走的同一刻就登记进 `attempted` ——
    /// 中间不许有 `await`，否则另一条通道可能把同一张再窥视回来下第二遍。
    private func nextCandidate() -> PhotoItem? {
        if buffer.isEmpty { refillBuffer() }
        guard !buffer.isEmpty else { return nil }
        let item = buffer.removeFirst()
        attempted.insert(item.id)
        return item
    }

    /// 再窥视一小批候选。
    ///
    /// 排除两类：`visited`（历轮已经处理掉的，持久化）+ `attempted`（这一轮已经拿过的）。
    /// 传 `useCache: false` 是**必须的**：这份排除集合是下载器自己的，
    /// 写进共享的窥视缓存会让发牌侧的预取窗口跟着跳过那些照片（预取到错的图）。
    private func refillBuffer() {
        guard !peekExhausted else { return }
        let t0 = CACurrentMediaTime()
        var excluded = visitedSet
        excluded.formUnion(attempted)
        // 扫描预算必须**跟着排除集合一起长**，不能是个固定倍数：
        // `peekSequential` 把"跳过的"也算进预算，而排除集合每点一次按钮就多几百个
        // （`visited` 上限 3000）—— 固定 40 倍（=2400 个下标）跑到第六七轮就会在
        // 扫到新照片之前用完，被误判成"往后翻到头了"，用户看到的就是"没什么可下的"。
        let n = Tune.Album.warmPeekBatch
        let fanout = max(Tune.Album.warmPeekFanout, excluded.count / max(1, n) + 8)
        let batch = library.peekUpcoming(count: n,
                                        excluding: excluded,
                                        fanout: fanout,
                                        useCache: false)
        if batch.isEmpty { peekExhausted = true }
        buffer = batch
        SCTrace.log("SC_WARM peek n=\(batch.count) ms=\(Self.ms(since: t0))"
                    + " excl=\(excluded.count) fanout=\(fanout) claimed=\(claimed)/\(runTarget)"
                    + " scanned=\(scanned) exhausted=\(peekExhausted ? 1 : 0)")
    }

    private func laneBudget() -> Int {
        let busy = busyProbe?() ?? false
        let n = busy ? Tune.Album.warmLanesWhileDealing : max(1, Tune.Album.warmLanes)
        if n != lastLoggedLanes {
            lastLoggedLanes = n
            SCTrace.log("SC_WARM lanes n=\(n) reason=\(busy ? "dealing" : "free")")
        }
        return n
    }

    // MARK: - 一张的完整处理

    /// 顺序刻意是「先判本机 → 再认领额度」：
    /// 本机已经有高清的照片**一个字节都不下、也不占那 300 张的额度**
    ///（用户 15:57 的口径：300 指的是真的要下的云端图张数）。
    private func handle(_ item: PhotoItem, lane: Int) async {
        let t0 = CACurrentMediaTime()
        seq += 1
        let i = seq
        scanned += 1

        guard let asset = library.asset(for: item) else {
            // 照片已经不在库里了：算处理过，不算失败（失败计数是给"网络取不回"用的）
            markVisited(item.id)
            SCTrace.log("SC_WARM item i=\(i) r=skip(gone) lane=\(lane)"
                        + " ms=\(Self.ms(since: t0)) bytes=0 live=0 err=- "
                        + "done=\(done) claimed=\(claimed)/\(runTarget)"
                        + " freeMB=\(Self.freeMB()) id=\(item.id.prefix(8))")
            return
        }

        // ① 本机不联网快速判定：已达标就跳过，一个字节都不下（与闸口同口径）
        let size = PhotoLibraryService.screenTargetSize()
        if await HiQualGate.shared.isLocallySufficient(asset: asset, targetSize: size, fit: true) {
            skippedLocal += 1
            failStreak = 0
            markVisited(item.id)
            SCTrace.log("SC_WARM item i=\(i) r=skip(local) lane=\(lane)"
                        + " ms=\(Self.ms(since: t0)) bytes=0 live=0 res=0/0 after=1"
                        + " err=- done=\(done) claimed=\(claimed)/\(runTarget)"
                        + " freeMB=\(Self.freeMB()) id=\(item.id.prefix(8))")
            return
        }

        // ② 这是一张云端图 —— 先认领额度。额度刚好被另一条通道用光时把它放回去
        //    （不进 `visited`、退出 `attempted`），下一轮点按钮还该轮到它。
        guard claimed < runTarget else {
            attempted.remove(item.id)
            buffer.insert(item, at: 0)
            return
        }
        claimed += 1

        // 每 20 张体检一次空间（PLAN §2.1）
        if claimed % Tune.Album.warmSpaceCheckEvery == 0 || claimed == 1 {
            guard Self.freeBytes() >= Tune.Album.warmFreeSpaceFloorBytes else {
                claimed -= 1                      // 这一张没下，额度还给下一轮
                attempted.remove(item.id)
                stop(.lowSpace); return
            }
        }
        // 单次总量不超过开跑时可用空间的 1/4
        if capBytes > 0, bytes >= capBytes {
            claimed -= 1
            attempted.remove(item.id)
            stop(.lowSpace); return
        }

        // ③ 允许联网的原件请求 + **把本机还缺的资源全部补齐**（Live 的配对视频就在这一步）。
        //    v17-11：只发 ①这一条 orig 请求时，实测 40 张里有 3 张多资源资产（`localRes=2/4`）
        //    下不全、闸口照样不认账 —— 所以必须再走一遍资源枚举。下完全部丢掉，不留副本。
        //    v17-14：资源枚举那一段**整段在后台任务里**跑（`assetResources(for:)` 会卡主线程）。
        let still = await downloadOriginal(asset)
        var got = still.bytes
        var err = still.err
        let isLive = item.isLive        // 窥视时就从 PHAsset 读好了，不必再问一次 PhotoKit
        let res = await Self.downloadMissingResources(id: item.id)
        got += res.bytes
        if res.err != "-" { err = err == "-" ? "res:\(res.err)" : "\(err)+res:\(res.err)" }

        // ④ **复检**：本机不联网 + `PixelFit(0.9)`，与红线闸口完全同口径。
        //    只有它点头才算这一张真的"没网也能滑"—— `ok=` 里绝不放没复检过的。
        let after = await HiQualGate.shared.isLocallySufficient(asset: asset, targetSize: size, fit: true)
        // `localRes` 是补齐那一步在后台顺手读回来的（同一次枚举，省一次 `assetResources`）
        let localRes = res.localState
        let fetched = still.err == "-" && still.bytes > 0

        let result: String
        if after {
            result = "ok"
            ok += 1
            done += 1
            doneTotal += 1
            failStreak = 0
            bytes += Int64(got)
            markVisited(item.id)
        } else if fetched {
            // 下载这一步没报错，可闸口还是不认：**重下不会变**（同一份资源、同一个判定）。
            // 所以它进 visited（否则用户每点一次都会把这几张重下一遍、白烧流量），
            // 但**不算成功、不进 done**；也不涨 failStreak —— 网络是好的，别误报成"取不回"。
            result = "fail(verify)"
            verifyFailed += 1
            failStreak = 0
            bytes += Int64(got)
            markVisited(item.id)
        } else {
            result = "fail"
            failed += 1
            failStreak += 1
            // 失败的**不进 visited**：多半是网络问题，下次点还该轮到它
        }
        SCTrace.log("SC_WARM item i=\(i) r=\(result) lane=\(lane)"
                    + " ms=\(Self.ms(since: t0)) bytes=\(got) live=\(isLive ? 1 : 0)"
                    + " res=\(res.tried)/\(res.total) after=\(after ? 1 : 0) localRes=\(localRes)"
                    + " err=\(err) done=\(done) claimed=\(claimed)/\(runTarget)"
                    + " freeMB=\(Self.freeMB()) id=\(item.id.prefix(8))")

        if failStreak >= Tune.Album.warmFailStreakStop { stop(.failures) }
    }

    // MARK: - 两条下载口径（静态原件 + 本机还缺的全部资源）

    /// 整份原件。口径与 v17-4 探针的 `dl:orig` 完全一致 —— §4.1 的真机实测就是在量它，
    /// 如果实测说 `res` / `disp` 更容易被闸口命中，**只改这一处**。
    private func downloadOriginal(_ asset: PHAsset) async -> (bytes: Int, err: String) {
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = true
        o.deliveryMode = .highQualityFormat
        o.version = .original
        o.isSynchronous = false
        let limit = Tune.Album.warmItemTimeoutSeconds
        return await withCheckedContinuation { (cont: CheckedContinuation<(Int, String), Never>) in
            let box = WarmResumeBox(cont)
            let id = PHImageManager.default()
                .requestImageDataAndOrientation(for: asset, options: o) { data, _, _, info in
                    let err = (info?[PHImageErrorKey] as? NSError)
                        .map { "\($0.domain.suffix(20)):\($0.code)" } ?? "-"
                    // 拿到的 Data 立刻丢掉：我们要的是"系统副本落到本机"，不是自己存一份
                    box.resume((data?.count ?? 0, err))
                }
            box.attach { PHImageManager.default().cancelImageRequest(id) }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                box.timeout((0, "timeout"))
            }
        }
    }

    /// 把这张资产**本机还缺的资源全部**拉一遍（Live 的 `.pairedVideo` /
    /// `.fullSizePairedVideo`、编辑过的照片的 `.fullSizePhoto` / `.adjustmentData` 都在里面）。
    ///
    /// 为什么必须枚举而不是"只补配对视频"：2026-09-04 实测那 3 张 miss 是 `localRes=2/4`，
    /// 4 个资源缺 2 个 —— 缺的具体是哪两个 PhotoKit 不给保证，按类型硬编码迟早漏。
    ///
    /// `locallyAvailable` 只能 KVC 读、而且实测 40 张里错判过 4 张（`HiQualGate.swift:16-18`）。
    /// 这里**故意接受它的错判**：错判方向只会让我们多发一次 `requestData`，
    /// 而那时资源已经在本机，等于一次磁盘读（不耗流量）；读不到时按"要下"处理才是安全的一侧。
    ///
    /// ## v17-14：整段搬进 `Task.detached`，主线程一下都不碰
    ///
    /// `PHAssetResource.assetResources(for:)` 对云端资产实测 ≥2.9s，原来它在主 actor 上
    /// 每张跑两次（补齐 + `localRes` 日志列）—— 300 张下载期间界面就是一顿一顿的。
    ///
    /// 三条纪律：
    ///   ① 进来只带 `localIdentifier`（String），**资产在后台自己重新 fetch** ——
    ///      PHAsset / PHAssetResource 不是 `Sendable`，不跨 actor 传；
    ///   ② 出去只带 `WarmResourceResult`（全是值类型）；
    ///   ③ 下载本身仍然是 `await`（不占线程），只有那两次枚举会占用后台线程。
    ///
    /// 顺手把下载完的 `localRes` 也读回来：同一段代码里再枚举一次（这时资源已经在本机、很快），
    /// 省掉主 actor 上那次 `localResourceState`。
    nonisolated private static func downloadMissingResources(id: String) async -> WarmResourceResult {
        await Task.detached(priority: .utility) { () -> WarmResourceResult in
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
                .firstObject else { return .empty }
            let resources = PHAssetResource.assetResources(for: asset)
            guard !resources.isEmpty else { return .empty }
            var sum = 0
            var tried = 0
            var errs: [String] = []
            for r in resources {
                if let local = r.value(forKey: "locallyAvailable") as? Bool, local { continue }
                tried += 1
                let got = await Self.downloadResource(r)
                sum += got.bytes
                if got.err != "-" { errs.append("\(Self.tag(r.type)):\(got.err)") }
            }
            return WarmResourceResult(bytes: sum, tried: tried, total: resources.count,
                                      err: errs.isEmpty ? "-" : errs.joined(separator: ","),
                                      localState: Self.localState(of: asset))
        }.value
    }

    /// 单个资源：流式读、边收边丢（只数字节），同样不落自己的盘。
    nonisolated private static func downloadResource(_ resource: PHAssetResource)
        async -> (bytes: Int, err: String) {
        let o = PHAssetResourceRequestOptions()
        o.isNetworkAccessAllowed = true
        let counter = WarmByteCounter()
        let limit = Tune.Album.warmItemTimeoutSeconds
        return await withCheckedContinuation { (cont: CheckedContinuation<(Int, String), Never>) in
            let box = WarmResumeBox(cont)
            let id = PHAssetResourceManager.default().requestData(for: resource, options: o) { chunk in
                counter.add(chunk.count)
            } completionHandler: { error in
                let err = (error as NSError?).map { "\($0.domain.suffix(20)):\($0.code)" } ?? "-"
                box.resume((counter.total, err))
            }
            box.attach { PHAssetResourceManager.default().cancelDataRequest(id) }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                box.timeout((counter.total, "timeout"))
            }
        }
    }

    /// 资源类型的短标签（只进日志，方便真机上一眼看出是哪一类没下下来）
    nonisolated private static func tag(_ t: PHAssetResourceType) -> String {
        switch t {
        case .photo: return "photo"
        case .video: return "video"
        case .audio: return "audio"
        case .alternatePhoto: return "altPhoto"
        case .fullSizePhoto: return "fullPhoto"
        case .fullSizeVideo: return "fullVideo"
        case .adjustmentData: return "adj"
        case .adjustmentBasePhoto: return "adjPhoto"
        case .pairedVideo: return "paired"
        case .fullSizePairedVideo: return "fullPaired"
        case .adjustmentBasePairedVideo: return "adjPaired"
        case .adjustmentBaseVideo: return "adjVideo"
        @unknown default: return "r\(t.rawValue)"
        }
    }

    /// 本机资源可用性参考列（KVC，会错判 → 只记录，不作判定依据；判定一律看 `after=`）。
    /// 格式与 v17-4 探针一致：`本机有几个/一共几个`，有读不到的加 `?`。
    ///
    /// **只能在后台调**（`assetResources` 会卡主线程）：给"跳过"那条路用的是下面那个
    /// 按 id 走后台的版本，下载路径上则直接复用补齐那一步的枚举结果。
    nonisolated private static func localState(of asset: PHAsset) -> String {
        let resources = PHAssetResource.assetResources(for: asset)
        guard !resources.isEmpty else { return "none" }
        var local = 0, unknown = 0
        for r in resources {
            if let a = r.value(forKey: "locallyAvailable") as? Bool { if a { local += 1 } }
            else { unknown += 1 }
        }
        return "\(local)/\(resources.count)\(unknown > 0 ? "?" : "")"
    }

    /// `r=skip(local)` 那一行的 `localRes=` 列：同样后台读，只为日志。
    nonisolated private static func localResourceState(id: String) async -> String {
        await Task.detached(priority: .utility) { () -> String in
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
                .firstObject else { return "gone" }
            return Self.localState(of: asset)
        }.value
    }

    // MARK: - 停 / 收尾

    private func stop(_ reason: PauseReason) {
        guard case .running = phase else { return }
        phase = .paused(reason)
        // 只有"这次运行里被网络/后台打断"的才允许自己接着下；
        // 从磁盘恢复出来的断点一律等用户再点一次 —— 不能因为手机连上 Wi-Fi
        // 就替他把几百 MB 下掉。
        autoResumeArmed = (reason == .offline || reason == .background)
        SCTrace.log("SC_WARM pause reason=\(reason.rawValue) done=\(done)"
                    + " claimed=\(claimed)/\(runTarget) ok=\(ok) skipLocal=\(skippedLocal)"
                    + " fail=\(failed) vfail=\(verifyFailed) scanned=\(scanned) bytes=\(bytes)"
                    + " ms=\(Self.ms(since: startedAt)) freeMB=\(Self.freeMB())")
        persist()
        // 通道会在下一次循环检查时自己退出；`isIdleTimerDisabled` 在最后一条通道退出时恢复。
        // 已经发出去的那一两条请求会跑完（最多 60s），不强杀 —— 半路取消对系统副本没有好处。
    }

    private func lanesDidFinish() {
        lanes = []
        if UIApplication.shared.isIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        var reason = "paused"
        if case .running = phase {
            // 还在 running 说明不是被谁停的，是两条通道自己跑完了：
            //   · 额度下满 → 这一轮完成
            //   · 往后翻到头也没找到云端图（`claimed == 0`）→ 本来就没什么可下的
            if claimed == 0, ok == 0 {
                phase = .nothingToDo
                reason = "nothing"
            } else {
                phase = .finished
                reason = claimed >= runTarget ? "done" : "exhausted"
            }
        }
        persist()
        if ok > 0 { LocalHiQualEstimator.shared.invalidate() }
        // 被 BGProcessingTask 驱动的那一趟结束了就还给系统（不还会被记一笔超时）
        finishBackgroundTaskIfNeeded(success: reason == "done" || reason == "exhausted")
        SCTrace.log("SC_WARM end reason=\(reason) ok=\(ok) skipLocal=\(skippedLocal)"
                    + " fail=\(failed) vfail=\(verifyFailed) scanned=\(scanned)"
                    + " claimed=\(claimed)/\(runTarget) done=\(done) bytes=\(bytes)"
                    + " ms=\(Self.ms(since: startedAt))"
                    + " freeMB=\(Self.freeMB()) doneTotal=\(doneTotal)")
    }

    // MARK: - 断网 / 后台

    private func reachabilityChanged(_ online: Bool) {
        if !online {
            if case .running = phase { stop(.offline) }
            return
        }
        // 有网了：只有"这次运行里因为断网停下"的那一种自己接着下 ——
        // 用户按的暂停、空间不够、上次进程留下的断点都不自动动手。
        guard autoResumeArmed, case .paused(.offline) = phase else { return }
        SCTrace.log("SC_WARM resume reason=online done=\(done) claimed=\(claimed)/\(runTarget)")
        resume()
    }

    /// 切后台 / 锁屏：**不再立刻停**（v17-19）。
    ///
    /// 用户原话（2026-09-04 15:39）：「只要 app 在前台或者还活跃在后台，就应该支持下载」。
    /// 能做到的极限是两层，都是"尽力而为"，所以 UI 里一个字都不提（用户 15:57：
    /// 「可以加 BGProcessingTask，但是不需要写文案」）：
    ///
    ///   ① `beginBackgroundTask` 的宽限期 —— 系统给多久由它说，社区一致口径约 30s。
    ///      到点（`expirationHandler`）必须**自己先落断点**，否则会被强杀；
    ///   ② `BGProcessingTask` —— 排一次后台处理，系统在它认为合适的时候
    ///      （通常插着电、闲着）唤起，**可能几小时后，也可能不唤**。
    ///
    /// 关掉设置页不走这条路，那本来就不影响下载（下载通道挂在这个单例上，不在视图上）。
    private func appDidEnterBackground() {
        scheduleBackgroundRefill()          // 无论现在下不下，有余量就排一次
        guard case .running = phase else { return }
        beginGracePeriod()
    }

    private func appWillEnterForeground() {
        endGracePeriod()
        guard autoResumeArmed, case .paused(.background) = phase else { return }
        SCTrace.log("SC_WARM resume reason=foreground done=\(done) claimed=\(claimed)/\(runTarget)")
        resume()
    }

    // MARK: 宽限期（①）

    private var graceTask: UIBackgroundTaskIdentifier = .invalid
    private var graceStartedAt: CFTimeInterval = 0

    private func beginGracePeriod() {
        guard graceTask == .invalid else { return }
        graceStartedAt = CACurrentMediaTime()
        graceTask = UIApplication.shared.beginBackgroundTask(withName: "swipeclean.warm") {
            // 系统要收回了：先落断点再交还，顺序反了会被当成"超时不还"强杀
            Task { @MainActor in
                let held = Self.ms(since: DownloadWarmer.shared.graceStartedAt)
                SCTrace.log("SC_WARM grace expire heldMs=\(held)")
                DownloadWarmer.shared.stop(.background)
                DownloadWarmer.shared.endGracePeriod()
            }
        }
        SCTrace.log("SC_WARM grace begin remainMs="
                    + "\(Int(UIApplication.shared.backgroundTimeRemaining.isFinite ? UIApplication.shared.backgroundTimeRemaining * 1000 : -1))"
                    + " done=\(done) claimed=\(claimed)/\(runTarget)")
    }

    private func endGracePeriod() {
        guard graceTask != .invalid else { return }
        let held = Self.ms(since: graceStartedAt)
        UIApplication.shared.endBackgroundTask(graceTask)
        graceTask = .invalid
        SCTrace.log("SC_WARM grace end heldMs=\(held)")
    }

    // MARK: BGProcessingTask（②）

    /// 注册必须发生在 App 启动完成之前（`SwipeCleanApp.init`），否则系统直接抛异常。
    static let bgTaskID = "com.swipeclean.m1.warm"

    nonisolated static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: bgTaskID, using: nil) { task in
            Task { @MainActor in
                DownloadWarmer.shared.runBackgroundTask(task)
            }
        }
    }

    /// 有余量就排一次。系统对同一个 identifier 只保留一份请求，反复排是安全的。
    private func scheduleBackgroundRefill() {
        guard resumableRemaining > 0 else { return }
        let req = BGProcessingTaskRequest(identifier: Self.bgTaskID)
        req.requiresNetworkConnectivity = true
        // 不要求插电：要求了就几乎只在夜里充电时才可能被唤起。
        // 代价是系统更保守（可能干脆不唤），反正我们没在 UI 上许过愿。
        req.requiresExternalPower = false
        do {
            try BGTaskScheduler.shared.submit(req)
            SCTrace.log("SC_WARM bg submit remain=\(resumableRemaining)")
        } catch {
            // 模拟器 / 关了后台刷新 / 排太多都会走到这里 —— 不是错误路径，只记一行
            SCTrace.log("SC_WARM bg submit err=\(error.localizedDescription)")
        }
    }

    private func runBackgroundTask(_ task: BGTask) {
        SCTrace.log("SC_WARM bg wake remain=\(resumableRemaining) phase=\(phaseTag)")
        // 一唤起就先排下一次：这一趟大概率下不完 300 张
        scheduleBackgroundRefill()
        task.expirationHandler = {
            Task { @MainActor in
                SCTrace.log("SC_WARM bg expire done=\(DownloadWarmer.shared.done)")
                DownloadWarmer.shared.stop(.background)
                task.setTaskCompleted(success: false)
            }
        }
        guard resumableRemaining > 0, !isWorking else {
            task.setTaskCompleted(success: true); return
        }
        bgTask = task
        resume()
    }

    /// 正在被 `BGProcessingTask` 驱动的那一趟（跑完要还给系统）
    private var bgTask: BGTask?

    private func finishBackgroundTaskIfNeeded(success: Bool) {
        guard let t = bgTask else { return }
        bgTask = nil
        SCTrace.log("SC_WARM bg finish success=\(success ? 1 : 0) done=\(done)")
        t.setTaskCompleted(success: success)
    }

    // MARK: - 断点（UserDefaults）

    private func markVisited(_ id: String) {
        guard !visitedSet.contains(id) else { return }
        visited.append(id)
        visitedSet.insert(id)
        if visited.count > Tune.Album.warmVisitedCap {
            let drop = visited.count - Tune.Album.warmVisitedCap
            for old in visited.prefix(drop) { visitedSet.remove(old) }
            visited.removeFirst(drop)
        }
    }

    private func persist() {
        defaults.set(visited, forKey: Key.visited)
        defaults.set(doneTotal, forKey: Key.doneTotal)
        defaults.set(runTarget, forKey: Key.runTarget)
        defaults.set(claimed, forKey: Key.runClaimed)
        defaults.set(done, forKey: Key.runDone)
        defaults.set(phaseTag, forKey: Key.phase)
        defaults.set(Date().timeIntervalSince1970, forKey: Key.at)
    }

    private var phaseTag: String {
        switch phase {
        case .idle: return "idle"
        case .running: return "running"
        case .paused(let r): return "paused:\(r.rawValue)"
        case .finished: return "finished"
        case .nothingToDo: return "nothing"
        }
    }

    /// 进程被杀之后回来：把上次的账读回来，界面能显示"已经下好 N 张 · 暂停了"。
    private func restore() {
        visited = defaults.stringArray(forKey: Key.visited) ?? []
        visitedSet = Set(visited)
        doneTotal = defaults.integer(forKey: Key.doneTotal)
        runTarget = defaults.integer(forKey: Key.runTarget)
        claimed = defaults.integer(forKey: Key.runClaimed)
        done = defaults.integer(forKey: Key.runDone)
        let tag = defaults.string(forKey: Key.phase) ?? "idle"
        guard tag != "idle", tag != "nothing" else { phase = .idle; return }
        if tag == "finished" { phase = .finished; return }
        // 上次停在半路（"running" = 被系统杀掉在下载中）：一律回到"停下了，可以接着下"。
        guard resumableRemaining > 0 else { phase = .finished; return }
        let reason = tag.hasPrefix("paused:")
            ? (PauseReason(rawValue: String(tag.dropFirst("paused:".count))) ?? .background)
            : .background
        phase = .paused(reason)
    }

    // MARK: - 小工具

    /// 「重要用途」可用空间。官方口径里系统就是按磁盘紧张程度回收已下载资源的，
    /// 所以这个数既是闸也是日志里必须带的一列。
    static func freeBytes() -> Int64 {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static func freeMB() -> Int { Int(freeBytes() / 1_048_576) }

    private static func ms(since t0: CFTimeInterval) -> Int {
        Int(((CACurrentMediaTime() - t0) * 1000).rounded())
    }
}

// MARK: - 跨线程只传值，不传 PhotoKit 对象

/// 后台体积抽样的结果。**故意只有 Int/Int64/Bool**：PHAsset / PHAssetResource
/// 不是 `Sendable`，绝不能从后台队列递到主 actor 上去（v17-14）。
private struct WarmSizeSample: Sendable {
    let measured: Int
    let bytes: Int64
    let ms: Int
    let timedOut: Bool
}

/// 后台"补齐缺失资源"的结果。同上，只有值类型。
private struct WarmResourceResult: Sendable {
    let bytes: Int
    /// 真的发了请求的资源数
    let tried: Int
    /// 这张一共几个资源
    let total: Int
    let err: String
    /// 下完之后**同一时刻**的本机资源可用性参考列（KVC，会错判，只作日志参考）
    let localState: String

    /// 资产没了 / 一个资源都枚举不出来时的空结果（不叫 `none`：那个名字会和 `Optional.none` 撞）
    static let empty = WarmResourceResult(bytes: 0, tried: 0, total: 0, err: "-", localState: "none")
}

// MARK: - "恰好 resume 一次"的护栏

/// 和 `GateRequestBox`（`HiQualGate.swift:208`）同一套思路，也是同一个教训：
/// v14.1 的 P0 就是某条分支把 continuation 落下了没 resume，整条发牌链永久挂死。
/// 这里所有出口（PhotoKit 回调 / 超时）都必须走 `settle`，由它保证恰好一次。
private final class WarmResumeBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?
    private var cancelRequest: (() -> Void)?
    private var done = false

    init(_ c: CheckedContinuation<T, Never>) { cont = c }

    /// 请求句柄要等 `requestXxx` 返回才拿得到，而回调可能更早到 ——
    /// 那种情况下直接把这条请求撤掉（撤一条已经结束的请求是安全的空操作）。
    func attach(cancel: @escaping () -> Void) {
        lock.lock()
        if done { lock.unlock(); cancel(); return }
        cancelRequest = cancel
        lock.unlock()
    }

    func resume(_ value: T) { settle(value, cancelling: false) }
    func timeout(_ value: T) { settle(value, cancelling: true) }

    private func settle(_ value: T, cancelling: Bool) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        let c = cont
        cont = nil
        let cancel = cancelRequest
        cancelRequest = nil
        lock.unlock()
        if cancelling { cancel?() }
        c?.resume(returning: value)
    }
}

/// `requestData` 的分块回调来自任意线程，只数字节、不留数据
private final class WarmByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add(_ k: Int) { lock.lock(); n += k; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return n }
}
