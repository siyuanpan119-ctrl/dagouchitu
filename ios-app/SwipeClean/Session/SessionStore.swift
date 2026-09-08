//
//  SessionStore.swift
//  会话状态机 —— 逐条移植自 Demo app.js 的 S 状态 + v0.12 的「已处理」唯一计数
//
//  唯一计数来源（v0.12 修过的 bug，判定必须统一到这一个计数）：
//    左右滑删除 → markHandled；上滑跳过 → markHandled；
//    下滑回看上一张 → unmarkHandled(回看到的那张)；撤销 / 从待删清单恢复 → unmarkHandled。
//  进度条 n/m 与结算判定 groupDone() 都只看 groupHandled()：
//    **只要本组第 m 张被处理掉就立刻结算**，与这一组删了几张、跳过几张无关。
//  来源: app.js:196-223 / app.js:1047-1066 / README v0.12 一节
//

import Combine
import Foundation
import QuartzCore      // CACurrentMediaTime：同帧锚点的时间基准
import SwiftUI

@MainActor
final class SessionStore: ObservableObject {

    // MARK: 依赖

    private let library = PhotoLibraryService.shared
    private let progress = ProgressStore.shared
    private let rhythm = RhythmEngine.shared
    private let sound = SerialSyllableScheduler.shared
    private let haptics = HapticsService.shared
    let settings: SettingsStore

    // MARK: 状态（对应 app.js:96-109 的 S）

    /// 本组照片（进度条的分母 m）
    @Published private(set) var group: [PhotoItem] = []
    /// 还留在牌堆里的照片（被删除的会被摘掉；被上滑跳过的仍留在里面）
    @Published private(set) var queue: [PhotoItem] = []
    /// 正在滑的是 queue 里的第几张
    @Published private(set) var cur: Int = 0
    /// 待删清单（只是标记，必须经过一次系统批量删除确认才真的删）
    @Published private(set) var pending: [PhotoItem] = [] {
        didSet { pendingIDs = Set(pending.map(\.id)) }
    }
    /// `pending` 的 id 索引。组末确认页每张缩略图都要问一次"我是不是选中态"，
    /// 100 张 × 每次重绘走 `pending.contains` 是 O(n²)，所以维护一个集合。
    private(set) var pendingIDs: Set<String> = []
    /// 连击（只看"删了多少张"，与方向无关）
    @Published private(set) var combo: Int = 0
    @Published private(set) var tierIndex: Int = -1
    @Published private(set) var maxCombo: Int = 0
    /// 里程碑（每 5 连）给**连击角标**的信号（A19）。
    ///
    /// Demo 的 `milestone()` 除了白闪 + 抖屏，还会给 `#combo-tag` 加 `.mile`（620ms 脉冲）
    /// 并把 `data-big` 提到 2/3 —— 也就是数字字号从 15 升到 17/19。
    /// iOS 侧这两件事过去完全缺失（`big` 算出来没人用），所以在这里把它发出来：
    /// `milestoneBig` 是字号档位（1/2/3），`milestoneTick` 每次里程碑自增一次当触发器。
    /// 来源: app.js:616-629 `milestone()` + styles.css:270 `.combo-tag.mile`
    @Published private(set) var milestoneBig: Int = 1
    @Published private(set) var milestoneTick: Int = 0
    /// 结算菜单是否升起
    @Published private(set) var gateOpen = false
    /// 组末确认页网格的**快照**：闸门升起那一刻的待删清单。
    ///
    /// 为什么不直接绑 `pending`：确认页里"点一下取消选中"就是把这张从 `pending` 里摘掉，
    /// 如果网格绑的是 `pending` 本身，被取消的那张会**当场从网格里消失** ——
    /// 用户看不到"这张保住了"的状态，也没法再点回来。所以网格用快照，选中态查 `pendingIDs`。
    @Published private(set) var gateItems: [PhotoItem] = []
    /// 确认页**已经预建**（但还不可见）。
    ///
    /// v4 实测发现：等待归零后，"锚点那一帧"要现场构建一整页 SwiftUI 全屏确认页
    /// （3 列网格 + 10 个 tile + 渐变 + 按钮），首次构建在模拟器上 ≈ 46ms —— 一帧只有
    /// 8~16ms，于是锚点帧必然错过呈现窗口，确认页要再等好几帧才上屏。
    ///
    /// 所以把"构建"和"露面"拆开：松手预热那一刻就把确认页挂进视图树（opacity 0、不吃手势），
    /// 锚点那一帧只做一件极便宜的事 —— 把它淡入。旧版的 840ms 空窗其实就是在替这次构建买单。
    @Published private(set) var gatePrewarm = false

    /// 正在播释放演出（此时不吃手势）
    @Published private(set) var releasing = false
    /// 这次结算是"上滑跳过收尾"触发的（克制过渡，无组末释放音）
    @Published private(set) var gateQuiet = false
    /// 相册见底
    @Published private(set) var libraryExhausted = false
    /// 没网 + 手上这些照片本地都取不到 —— 需要一个体面的空态，而不是一屏灰卡片
    @Published private(set) var offlineStalled = false

    // MARK: v13 红线（方案 3）：只有高清才能进发牌队列

    /// 正在为这一组凑够"达标的牌"。首屏 / 换组时可能短暂为 true。
    ///
    /// 实测（Wi-Fi）本地即得 P50 19ms、联网 P50 262ms / P90 715ms，
    /// 所以绝大多数情况下这个状态一闪而过；弱网下它就是"正在取原图"的依据。
    @Published private(set) var dealPreparing = false

    /// **达标池耗尽**：扫到连续 `hiQualStopAfterMisses` 张都拿不到高清，且手上没牌了。
    ///
    /// 这是终局页的触发条件。它和 `libraryExhausted`（相册真的过完了）是**两件事** ——
    /// 混为一谈就会给用户"没有更多照片了"的假结论，而库里其实还有几千张。
    @Published private(set) var hiQualStalled = false

    /// 这一轮因为"拿不到高清"被搁置的照片。
    ///
    /// 口径（红线的关键）：**不算跳过、不算已处理、不进保留/删除统计、不推进度条**。
    /// 它们只是"还没轮到能看的时候"，网络恢复后原样插回队尾。
    @Published private(set) var hiQualPending: [PhotoItem] = []

    /// v17-5：离线续扫**批量预支**但还没轮到过闸的候选。
    ///
    /// 和 `hiQualPending` 必须分开，因为两者语义不同、待遇也不同：
    /// · `hiQualPending` = **已经过闸、判定为"本机现在没有高清"**（离线时重试必然同样结果，
    ///   所以离线重试预算是 0，只等网络回来整批重扫）；
    /// · `scanBuffer` = **一次都还没试过**的候选，只是被 `pullPhotos(8)` 批量取走、
    ///   游标已经走过它们。它们里按实测比例约 25% 是本机有高清的 —— 混进 pending
    ///   就会被离线预算 0 挡住，等于把"能发的牌"白扔了，正好抵消 v17-2 的收益。
    ///
    /// 所以它跨 `fillGroup` 存活、下一组先从这里取，`pullPhotos` 只在它空了才起。
    private var scanBuffer: [PhotoItem] = []

    // v15 ①（产品口径，覆盖 v13）：**默认永远保持高清，不支持缩略图**。
    //
    // v13 曾有一条出口「仅凭缩略图继续」（`thumbnailOnlyMode`）+ 一个首屏询问页
    // （`askThumbnailOnlyUpfront` / `HiQualAskView`），让用户自己按掉红线。
    // v15 整条删除：既然唯一的降级出口没了，"要不要降级"这个问题也就不存在，
    // 询问页失去了全部意义 —— 现在的不变量是**给用户做删除决策的图一定是高清图，没有例外**。
    // 取不到高清时只有两种界面：还在取（`dealPreparing`）/ 取不回来（`hiQualStalled`，
    // 出路是「连上 Wi-Fi 后继续」），绝不会拿糊图糊弄用户。

    /// 一次性提示（对应 Demo 的 toast）
    @Published var toast: String?
    /// 一闪而过的轻提示（离线跳过用；和 toast 分开，避免抢掉"新的一组"这类正经提示）
    @Published var hint: String?
    /// 删除瞬间的事件（边缘脉冲 / 侧边冲击光订阅它）
    @Published private(set) var deleteBeat: DeleteBeat?

    struct DeleteBeat: Equatable {
        let id: Int
        let side: SwipeSide
        let tierIndex: Int
        let combo: Int
    }

    private struct HistoryEntry {
        let photo: PhotoItem
        let side: SwipeSide
        let index: Int
        let groupSerial: Int
    }

    private var history: [HistoryEntry] = []
    private var handled: Set<String> = []
    private var groupSerial = 0                 // 只作内部键（释放演出去重）。来源: app.js:231
    private var released: Set<Int> = []
    private var merged = false
    private var gMaxCombo = 0
    private var beatSerial = 0
    /// v6：相册游标搬到 ProgressStore 里持久化了（Demo 里是 S.made 无限续照片池。来源: app.js:97）。
    /// 这里只留"上次退出时本组已经处理掉几张"的接续量，见 `carryHandled`。
    private var carryHandled = 0
    /// 本组因为"离线取不到"换掉了几张（有上限，否则飞行模式下会无限换牌）
    private var offlineSkipsThisGroup = 0
    /// v13：这一组**打算**发多少张。牌逐张过闸进来，分母不能跟着 `group.count` 跳。
    private var groupTarget = 0
    /// v13：正在过闸填牌（填完之前不算组末）
    private var groupFilling = false
    /// v13：当前那条填牌任务，换组 / 重开时要取消，别让上一组的牌漏到这一组
    private var fillTask: Task<Void, Never>?
    /// v14-20：填牌任务的世代号。`fillGroup` 的 `defer` 只有在自己仍是**当前**那一条时
    /// 才允许清 `groupFilling` / `fillTask` —— 见 `fillGroup` 里的说明。
    private var fillEpoch = 0
    /// v13：联网状态订阅（网络恢复后自动补齐搁置的照片）
    private var cancellables: Set<AnyCancellable> = []
    private var gateWorkItem: DispatchWorkItem?
    /// 已经为这一组做过组末预热
    private var prewarmedSerial = -1
    /// 松手那一刻就定好的「爆发时刻」（CACurrentMediaTime 基准）。
    /// 组末三连音在松手时就排进音频管线了，所以这个时刻是**声音说了算**，画面/触感来对齐它。
    private var plannedReleaseAt: CFTimeInterval?
    /// 松手那一刻算出来的**唯一锚点**。
    ///
    /// v4 之前：音频在 `commitSwipe` 里按锚点 A 排，840ms 后 `playRelease` 又现算一个锚点 B。
    /// 两个锚点相距 840ms，各自"推 2 帧"的取整误差互不影响，所以没人发现。
    /// v4 把 840ms 归零之后，playRelease 紧跟在同一帧里跑 —— 再各算一次就会得到**相差一帧**
    /// 的两个锚点（音频对 A、画面对 B），"同帧"当场破功。所以锚点只算一次，四条链路共用。
    private var releaseAnchor: FrameAnchor?

    // MARK: 初始化

    init(settings: SettingsStore) {
        self.settings = settings
        observeReachability()          // v13：网络恢复后把搁置的照片补回来
    }

    var currentPhoto: PhotoItem? {
        guard cur >= 0, cur < queue.count else { return nil }
        return queue[cur]
    }
    var nextPhoto: PhotoItem? {
        let i = cur + 1
        return i < queue.count ? queue[i] : nil
    }
    var previousPhoto: PhotoItem? {
        let i = cur - 1
        return i >= 0 ? queue[i] : nil
    }
    /// 卡片堆要渲染的窗口：cur-1 ... cur+2。来源: app.js:280
    var visibleWindow: [(offset: Int, photo: PhotoItem)] {
        var out: [(Int, PhotoItem)] = []
        for i in (cur - 1)...(cur + 2) where i >= 0 && i < queue.count {
            out.append((i - cur, queue[i]))
        }
        return out
    }

    // MARK: 进度（唯一计数）

    // v6：`carryHandled` 是"上次退出时这一组已经处理掉的张数"。
    // 用户设定的是"一组 N 张"，中途退出重进时如果又发满 N 张，就等于把已经滑过的功课
    // 重做一遍（分母对了、进度感没了）。所以重进时只补发 N - carry 张，
    // 分子分母都把 carry 算进去 —— 顶栏显示的就是"本组 7/10"，接着上次数。

    /// 本组的分母。
    ///
    /// v13：牌是**逐张过高清闸**进来的，`group` 会从 0 慢慢长到 N。
    /// 分母要用"这一组打算发多少张"（`groupTarget`），否则顶栏会先闪一下「本组 1/1」，
    /// 而且第一张划掉就满足 `groupHandled >= groupSize`，当场误判组末结算。
    /// 填完之后 `groupTarget` 会收敛到真实张数（相册见底 / 达标池耗尽时可能小于设定值）。
    var groupSize: Int { max(groupTarget, group.count + carryHandled) }
    /// 本组已处理张数。来源: app.js:207-211 `groupHandled()`
    var groupHandled: Int { carryHandled + group.reduce(0) { $0 + (handled.contains($1.id) ? 1 : 0) } }
    /// 本组第 m 张也被处理掉了 → 立刻结算。来源: app.js:213-216 `groupDone()`
    ///
    /// v13：**牌还在填的时候永远不算组末**。否则用户划得比闸口填得快时，
    /// 会在只发了三五张的时候就弹出确认页。
    var groupDone: Bool { !groupFilling && groupSize > 0 && groupHandled >= groupSize }
    /// 顶栏「本组 n/m」：n = min(m, handled + 1)。来源: app.js:1059
    var progressLabel: String { "本组 \(min(groupSize, groupHandled + 1))/\(groupSize)" }
    /// 进度条填充 = handled / m。来源: app.js:1060
    var progressFraction: Double {
        groupSize > 0 ? Double(min(groupSize, groupHandled)) / Double(groupSize) : 0
    }
    var canUndo: Bool { !history.isEmpty }
    /// 本组的待删照片。来源: app.js:1041-1044 `groupPending()`
    var groupPending: [PhotoItem] { pending.filter { p in group.contains(where: { $0.id == p.id }) } }
    var pendingMegabytes: Double { pending.reduce(0) { $0 + $1.megabytes } }
    var groupPendingMegabytes: Double { groupPending.reduce(0) { $0 + $1.megabytes } }
    // v9：`pendingSizeEstimated` 删掉 —— 它只服务于"（估算）"那个后缀，后缀已经从 UI 里去掉了。

    private func markHandled(_ p: PhotoItem?) {
        if let p {
            handled.insert(p.id)
            progress.setGroupHandled(groupHandled)
        }
    }
    private func unmarkHandled(_ p: PhotoItem?) {
        if let p {
            handled.remove(p.id)
            progress.setGroupHandled(groupHandled)
        }
    }

    // MARK: 拉组

    func startIfNeeded() {
        guard group.isEmpty else { return }
        // v14-20 P0 根因②：`group.isEmpty` 一条守不住重入。
        // RootView 有两个入口会调它（`onAppear` 里授权已就绪、`onChange(isReady)` 翻真），
        // 而第一张牌要 ~700ms 才发出来 —— 这段窗口里 `group` 一直是空的，
        // 于是第二次调用照样跑 `loadGroup([])`，把正在发牌的那条任务 cancel 掉。
        // 真机日志：`loadGroup ... wasFilling=1` 紧跟 `startFilling` 再跟 `CANCELLED`。
        // 已经在发牌就什么都别做。
        guard !groupFilling else {
            SCTrace.log("SC_DEAL startIfNeeded ignored=alreadyFilling group=\(group.count)"
                        + " target=\(groupTarget)")
            return
        }
        progress.load()
        // v12-B：**不再接续上次那组的计数**。
        //
        // v6 的接续逻辑是 `carry = progress.groupHandled`，然后只补发 `N - carry` 张，
        // 分子分母都把 carry 算进去。当时的想法是"别让用户把滑过的功课重做一遍"——
        // 但那个前提根本不成立：滑过的照片早就进了 `skipped/pendingDelete/kept`，
        // 判重集合会保证它们**永远不会再发出来**。于是接续的真实效果是：
        //   · 顶栏一开机就写「本组 9/20」、进度条已经填掉 40%，可分子记的是上次的功课；
        //   · 这一组只发 12 张**全新**照片，用户设定的"一组 20 张"被悄悄砍短。
        // 真机复现（handoff/v12-verify/before/）：把 groupHandled 写成 8 再启动，
        // `SC_START ... carry=8 dealt=12 label=本组 9/20` —— 照片一张都没被跳过，
        // 错的是计数和这一组的张数。所以冷启动一律发满一组，从 1/N 数起。
        if progress.groupHandled != 0 { progress.setGroupHandled(0) }
        // v13：发牌改成"逐张过高清闸"，所以这里先开一组空的，再异步填满。
        loadGroup([])
        startFilling(target: settings.groupSize, announce: false)
        // v12-B 诊断：到底是**顶栏计数**从 9 起，还是**真的跳过了前 8 张照片**，看这一行
        SCTrace.log("SC_START groupSize=\(settings.groupSize) carry=0 dealt=\(group.count)"
                    + " label=\(progressLabel) frac=\(String(format: "%.2f", progressFraction))"
                    + " skipped=\(progress.skipped.count) kept=\(progress.kept.count)"
                    + " pendingDelete=\(progress.pendingDelete.count) cursor=\(progress.cursor)"
                    + " sort=\(progress.sortMode.rawValue)")
    }

    // MARK: - v13 方案 3：把"候选照片"变成"能发的牌"

    /// 开始（或继续）为这一组凑够达标的牌。可重入：已经在填就不再起第二条。
    ///
    /// - Parameter announce: 填完之后要不要报"新的一组 N 张"（换组时要，冷启动不要）
    func startFilling(target: Int, announce: Bool) {
        groupTarget = max(groupTarget, target)
        guard !groupFilling else {
            SCTrace.log("SC_DEAL startFilling ignored=alreadyFilling target=\(target)"
                        + " groupTarget=\(groupTarget) group=\(group.count)")
            return
        }
        groupFilling = true
        SCTrace.log("SC_DEAL startFilling target=\(target) groupTarget=\(groupTarget)"
                    + " group=\(group.count) carry=\(carryHandled)")
        fillTask?.cancel()
        fillEpoch += 1
        let epoch = fillEpoch
        fillTask = Task { @MainActor [weak self] in
            await self?.fillGroup(upTo: target, announce: announce, epoch: epoch)
        }
    }

    /// 逐张过闸，直到凑够 `target` 张、相册见底、或连续 K 张拿不到高清。
    ///
    /// ## 为什么是"逐张"而不是"先拉一批再批量验"
    ///
    /// 逐张才能让**第一张尽快上屏**：实测本地即得 P50 19ms，25% 的照片是这种，
    /// 一拉一批反而要等最慢那张。而且拿不到的那 75% 判定只要 1~6ms，
    /// 逐张的开销本来就可以忽略。
    ///
    /// ## 三条口径（红线的关键，别改）
    ///
    /// 1. 未达标的进 `hiQualPending`，**不 markHandled、不写 skipped/kept、不推进度**；
    /// 2. **在线**时连续 `hiQualStopAfterMisses` 张拿不到就停手（那是网络在出问题）；
    ///    **离线**时改成跳过云端图继续往后扫，两道预算兜底（v17-2，见 `advanceOfflineScan`）；
    /// 3. 停手且手上没牌 → `hiQualStalled`（终局页），**不是** `libraryExhausted`。
    ///    这两个混起来就会给用户"没有更多照片了"的假结论。
    @MainActor
    private func fillGroup(upTo target: Int, announce: Bool, epoch: Int) async {
        // v14-20 P0 根因①：这个 `defer` 原来是无条件执行的，于是出现「串台」——
        //
        //   t0  loadGroup() → fillTask?.cancel()（任务 A 被标记取消，但它还挂在 await 上）
        //   t0  startFilling() → groupFilling = true，fillTask = 任务 B（B 开始正常发牌）
        //   t0+ε 任务 A 从 await 醒来 → 发现 isCancelled → return
        //        → **A 的 defer 跑了**：groupFilling = false、fillTask = nil
        //
        // 结果：B 还在跑，但会话已经认为"没人在填牌"，而且再也 cancel 不到 B。
        // 更要命的是 A 走的是 `Task.isCancelled` 那条早退，**跳过了收尾**（下面那段
        // `groupTarget = group.count + carryHandled`），于是 `groupTarget` 永远停在 20，
        // 手上却只有十几张牌 —— `groupDone` 不成立、不结算、不弹询问页，
        // 用户滑到队尾就彻底卡死。这正是用户截图里的「本组 11/20 + 滑不动 + 没询问页」。
        //
        // 世代号：只有仍是当前那一条填牌任务，才有资格改这三个共享状态。
        defer {
            if epoch == fillEpoch {
                groupFilling = false
                dealPreparing = false
                fillTask = nil
            }
        }
        dealPreparing = group.isEmpty
        var misses = 0
        var loops = 0
        let t0 = Date().timeIntervalSince1970
        let targetSize = PhotoLibraryService.screenTargetSize()
        // v17-2：离线时按批取候选，v17-5：没轮到过闸的那几张留在 `scanBuffer` 里
        // 跨组存活（**不能塞进 `hiQualPending`** —— 那会让"还没试过"的候选吃到
        // 离线重试预算 0 的待遇，见 `scanBuffer` 的声明处）。
        // 离线续扫用掉的候选数（只统计"本机没高清"那些，达标的不算）
        var offlineScanned = 0
        // 上一轮搁置的先重试：它们已经被游标消费掉了，不在这里捡回来就等于永久丢牌。
        // 重试很便宜 —— 实测本机判"不达标"只要 1~6ms。
        //
        // 用"预算 + 队头取 / 队尾放"的转圈方式，而不是先快照再回填：
        // 中途被 cancel（换组、重开）时队列本身始终是完整的，不会漏掉谁。
        //
        // v17-2：**离线时预算为 0**。pending 的成因就是"本机没有这张的高清"，
        // 离线重试走的是同一条不联网请求 → 必然同样结果。而离线续扫会让 pending
        // 涨到几百张，白等就是几百毫秒，且全压在首张出图上。
        // 网一回来 `reachabilityChanged`（`:454-465`）会把它们整批重扫，那条路径不动。
        var retryBudget = NetworkReachability.shared.isOnline ? hiQualPending.count : 0

        // 注意循环条件读的是 `groupTarget` 而不是入参 `target`：
        // 填牌途中用户改了"一组几张"、或补齐流程抬高了目标时，这条循环要跟着走。
        while group.count + carryHandled < groupTarget {
            loops += 1
            if Task.isCancelled {
                // 取消 = 有人换组或重开了。收尾（收敛分母 / 判定 stalled）交给接手的那一条，
                // 这里只留一行证据；共享状态由上面的世代号 `defer` 保护，不会串台。
                SCTrace.log("SC_DEAL CANCELLED epoch=\(epoch) cur=\(fillEpoch) loops=\(loops)"
                            + " group=\(group.count) carry=\(carryHandled)"
                            + " groupTarget=\(groupTarget)")
                return
            }
            let candidate: PhotoItem
            let online = NetworkReachability.shared.isOnline
            if retryBudget > 0, !hiQualPending.isEmpty {
                retryBudget -= 1
                candidate = hiQualPending.removeFirst()
            } else {
                // v17-2：离线续扫要探测上百张候选，一张一张地 `pullPhotos(1)` 就是上百次
                // PHAssetResource 体积解析（`pullPhotos` 每次都会起一趟）。按批取，
                // 剩下的留在 `scanBuffer` 里等下一轮（v17-5）。在线路径仍然是一张一张取。
                if scanBuffer.isEmpty {
                    scanBuffer = pullPhotos(online ? 1 : Tune.Album.offlineScanBatch)
                }
                if !scanBuffer.isEmpty {
                    candidate = scanBuffer.removeFirst()
                } else {
                    // 拉不到新候选。只有在**没有搁置照片**时才敢说"相册过完了" ——
                    // 手上还压着一堆取不回原图的，那是网络问题，不是库见底。
                    libraryExhausted = hiQualPending.isEmpty
                    SCTrace.log("SC_DEAL nomore i=\(loops) pending=\(hiQualPending.count)"
                                + " exhausted=\(libraryExhausted ? 1 : 0)")
                    break
                }
            }
            // v14-23：这一行和下面的 admitted 成对出现。只见 gate 不见 admitted，
            // 就说明 HiQualGate.admit 那一趟没回来（发牌整条链卡死在这里，屏幕上是空的）。
            SCTrace.log("SC_DEAL gate i=\(loops) id=\(candidate.id.prefix(8))")
            let ok = await admits(candidate, targetSize: targetSize)
            SCTrace.log("SC_DEAL admitted i=\(loops) ok=\(ok ? 1 : 0)"
                        + " ms=\(Int((Date().timeIntervalSince1970 - t0) * 1000))")
            if ok {
                misses = 0
                group.append(candidate)
                queue.append(candidate)
                dealPreparing = false
                SCTrace.log("SC_DEAL step i=\(loops) ok group=\(group.count)/\(groupTarget)"
                            + " ms=\(Int((Date().timeIntervalSince1970 - t0) * 1000))")
                prefetch()
            } else {
                misses += 1
                hiQualPending.append(candidate)
                SCTrace.log("SC_DEAL pending n=\(hiQualPending.count) misses=\(misses)"
                            + " group=\(group.count)/\(groupTarget)")
                if online {
                    // 在线还连续拿不到 = 网络在出问题（超时 / 弱网），继续扫也是白扫。
                    if misses >= Tune.Album.hiQualStopAfterMisses { break }
                } else if !advanceOfflineScan(scanned: &offlineScanned, since: t0) {
                    break
                }
            }
        }

        // 没轮到重试的原样留着（下一轮 / 网络恢复时再说）。
        // 这一组实际就这么多张了 —— 把分母收敛到真实值，别让顶栏一直写 /20
        groupTarget = group.count + carryHandled
        // 手上一张能发的都没有 → 终局页。注意与"相册过完了"分开。
        hiQualStalled = group.isEmpty && !hiQualPending.isEmpty
        SCTrace.log("SC_DEAL filled dealt=\(group.count) target=\(target)"
                    + " pending=\(hiQualPending.count) stalled=\(hiQualStalled ? 1 : 0)"
                    + " exhausted=\(libraryExhausted ? 1 : 0)"
                    + " offscan=\(offlineScanned) buf=\(scanBuffer.count)"
                    + " online=\(NetworkReachability.shared.isOnline ? 1 : 0)")
        if announce, !group.isEmpty {
            toast = "新的一组 \(group.count) 张"
        }
        // v14-21 P0 根因③的另一半：分母刚被收敛（20 → 实际张数）时，
        // 用户可能**早就把这几张都处理完了**（在队尾反复上滑的那种）。
        // `groupDone` 是计算属性，没人推它一把就不会有人开结算页 —— 会话又是死的。
        // `scheduleGate` 的 work item 自己会复查 `groupDone`，这里推一把是安全的。
        if !group.isEmpty, groupHandled >= group.count + carryHandled {
            SCTrace.log("SC_DEAL settle groupTarget=\(groupTarget) handled=\(groupHandled)")
            scheduleGate(after: Tune.Session.gateDelayMs, mode: .full)
        }
    }

    /// v17-2 离线续扫：还能不能再往后找一张？
    ///
    /// ## 为什么离线不能沿用"连续 5 张不达标就停"
    ///
    /// 离线时一张不达标只说明**这张的原件在云上**，完全不说明"这一段整体不可得" ——
    /// 本机还留着高清的那 25%（实测 10/40，`hiqual-latency.md:51`；两万多张里五千张以上）
    /// 就散落在后面。25% 命中率下"连续 5 张不达标"的概率是 0.75⁵ ≈ 24%，几乎每组都撞上，
    /// 于是一组 10 张常常只发出 2~4 张就进终局页 —— 这就是"飞机上滑一下就没了"。
    /// 改成：**跳过云端图、继续往后扫**，直到凑满这一组或预算用尽。
    ///
    /// ## 三条防线（缺一条都不能上）
    ///
    /// 1. **不烧电 / 不烧内存**：整组续扫上限 `offlineScanBudget`（120 张，= 凑满默认
    ///    一组所需期望值 40 张的 3 倍）。不达标的候选**不会进 `LocalImagePool`**
    ///    （`PixelFit` 不过就不 insert，`HiQualGate.swift:107`），所以续扫只花 CPU 不涨内存；
    ///    单张成本是实测 1~6ms 的本机探测，不发一条网络请求（离线时闸口第②步直接 pending）。
    /// 2. **不拖慢首张出图**：`group.isEmpty` 期间另有一条更紧的时间闸
    ///    `offlineScanFirstCardBudgetMs`（v17-10 实测改为 1500ms —— 这是**上限不是必等**，
    ///    落点附近有本机高清图时首张实测仍是 113ms；40ms 那版只够探 2 张，
    ///    直接把「没网了」终局页糊到用户脸上，详见常量注释里的两组对照）。
    ///    首张出去之后才敢花那 120 张的预算。
    /// 3. **被跳过的云端图不算跳过**：调用方把它们 `append` 到 `hiQualPending` ——
    ///    沿用现有语义：不 markHandled、不写 skipped/kept、不推进度、不计入本组已处理。
    ///
    /// - Returns: `true` = 继续往后扫；`false` = 预算到了，停。
    private func advanceOfflineScan(scanned: inout Int, since t0: TimeInterval) -> Bool {
        scanned += 1
        let ms = Int((Date().timeIntervalSince1970 - t0) * 1000)
        if group.isEmpty, ms >= Tune.Album.offlineScanFirstCardBudgetMs {
            SCTrace.log("SC_DEAL offscan stop=firstcard scanned=\(scanned) ms=\(ms)")
            return false
        }
        if scanned >= Tune.Album.offlineScanBudget {
            SCTrace.log("SC_DEAL offscan stop=budget scanned=\(scanned) ms=\(ms)")
            return false
        }
        return true
    }

    /// 终局页的「连 Wi-Fi 继续」：用户去连了网再回来，重扫一遍搁置的照片。
    ///
    /// 不清 `hiQualPending` —— 它们是本来就该给用户看的照片，只是还没取回来。
    func retryHiQual() {
        hiQualStalled = false
        offlineStalled = false
        SCTrace.log("SC_DEAL retry pending=\(hiQualPending.count)"
                    + " online=\(NetworkReachability.shared.isOnline ? 1 : 0)")
        startFilling(target: max(settings.groupSize, groupTarget), announce: false)
    }

    // MARK: - v13：网络恢复后自动补齐

    /// 订阅联网状态。**只在 false → true 那一跳**做事：把搁置的照片重新过闸，
    /// 达标的插回**队尾**（不插当前位置，免得手里正在滑的那张被顶掉）。
    private func observeReachability() {
        NetworkReachability.shared.$isOnline
            .removeDuplicates()
            .sink { [weak self] online in
                guard let self else { return }
                Task { @MainActor in self.reachabilityChanged(online) }
            }
            .store(in: &cancellables)
    }

    private func reachabilityChanged(_ online: Bool) {
        guard online, !hiQualPending.isEmpty else { return }
        // 组末确认页开着 / 正在放释放演出时不要动牌堆，等下一组填牌时自然会重试
        guard !gateOpen, !releasing else { return }
        SCTrace.log("SC_DEAL online recovered pending=\(hiQualPending.count)"
                    + " queue=\(queue.count) stalled=\(hiQualStalled ? 1 : 0)")
        if !hiQualStalled { hint = "网络回来了，正在把剩下的照片取回来" }
        hiQualStalled = false
        offlineStalled = false
        // 目标抬回"用户设定的一组几张"：卡在半路的那一组现在有机会补满了
        startFilling(target: max(settings.groupSize, groupTarget), announce: false)
    }

    /// 这一张现在能不能给用户看。
    ///
    /// v15 ①：判据只剩"高清闸放行"这一条 —— 没有任何"用户按掉红线"的旁路。
    /// 唯一的例外是内置示例图（本来就随包，没有高清/缩略之分）。
    private func admits(_ item: PhotoItem, targetSize: CGSize) async -> Bool {
        if item.sampleImageName != nil { return true }
        guard let asset = library.asset(for: item) else { return true }
        let verdict = await HiQualGate.shared.admit(item, asset: asset,
                                                    targetSize: targetSize, fit: true)
        return verdict == .ready
    }

    private func pullPhotos(_ n: Int) -> [PhotoItem] {
        // v6：游标与"已处理"判重都在 PhotoLibraryService / ProgressStore 里，
        // 这里只管要 n 张 —— 拿回来的一定是没滑过的（也不含本次启动因离线暂缓的）。
        let list = library.nextItems(count: max(0, n))
        libraryExhausted = list.isEmpty
        // 待删清单要显示"预计释放"，但 PHAssetResource 解大小是**主线程上的文件系统查询**，
        // 一组 10 张 ≈ 一帧半、100 张 200ms+ —— 换组/冷启动那一顿就是它。
        // v2：先用估算值（或缓存值）立刻建牌堆，真实大小后台解完再回填文案。
        var out = list
        for i in out.indices {
            if let size = library.cachedSize(for: out[i]), size > 0 {
                out[i].byteSize = size
                out[i].byteSizeIsEstimated = false
            }
        }
        library.resolveSizesAsync(for: list) { [weak self] sizes in
            self?.applyResolvedSizes(sizes)
        }
        return out
    }

    /// 后台解出来的真实大小回填到三个数组里（只影响"预计释放 xx MB"这行文案）
    private func applyResolvedSizes(_ sizes: [String: Int64]) {
        guard !sizes.isEmpty else { return }
        func patch(_ arr: inout [PhotoItem]) {
            for i in arr.indices {
                guard case .library(let localID) = arr[i].source,
                      let size = sizes[localID], size > 0 else { continue }
                arr[i].byteSize = size
                arr[i].byteSizeIsEstimated = false
            }
        }
        patch(&group)
        patch(&queue)
        patch(&pending)
    }

    /// 来源: app.js:230-244 `loadGroup()`
    /// - Parameter carry: 上次退出时这一组已经处理掉的张数（只在冷启动接续时非 0）
    private func loadGroup(_ list: [PhotoItem], carry: Int = 0) {
        groupSerial += 1
        SCTrace.log("SC_DEAL loadGroup n=\(list.count) carry=\(carry)"
                    + " wasGroup=\(group.count) wasFilling=\(groupFilling ? 1 : 0)"
                    + " wasTarget=\(groupTarget)")
        // v13：上一组那条填牌任务必须先停，否则它还会往新一组里 append 旧候选
        fillTask?.cancel()
        fillTask = nil
        groupFilling = false
        groupTarget = list.count + carry
        hiQualStalled = false
        dealPreparing = false
        group = list
        queue = list
        cur = 0
        gMaxCombo = 0
        merged = false
        handled = []
        carryHandled = carry
        offlineSkipsThisGroup = 0
        offlineStalled = false
        gateQuiet = false
        progress.setGroupHandled(carry)
        rhythm.abort(relMs: Tune.Release.groupChangeMs)   // 换组：上一组还在响的安全收掉
        plannedReleaseAt = nil
        releaseAnchor = nil
        gatePrewarm = false
        StageBridge.shared.clearThumbnails()
        resetCombo()
        prefetch()
    }

    /// 结算完 → 直接续上新一组。来源: app.js:1256-1261 `nextGroup()`
    func nextGroup() {
        gateOpen = false
        gatePrewarm = false          // 确认页退出视图树，下一组重新预建
        releasing = false
        gateQuiet = false
        // v13：牌要逐张过高清闸，所以先开空组再异步填。
        // "相册过完了"这个结论**不能在这里下** —— 现在拉不到牌可能只是当前网络取不回原图，
        // 库里其实还有几千张。真正的见底判断在 fillGroup 里（拉不到候选才算）。
        loadGroup([])
        startFilling(target: settings.groupSize, announce: true)
        // v9：去掉「连击已重置」——连击是玩法内部计数，换组时归零是理所当然的，不必汇报
    }

    /// 分组上限变化 → 立刻重新拉一组。来源: app.js:1521-1525
    func groupSizeChanged() {
        released = []
        loadGroup([])
        startFilling(target: settings.groupSize, announce: false)
        toast = "已换成一组 \(settings.groupSize) 张"
    }

    /// 排序方式变化 → 立刻重新拉一组（沿用"分组上限改完立刻重来"的口径）
    func sortModeChanged(_ mode: PhotoSortMode) {
        released = []
        library.sortModeChanged(mode)
        // v17-5：换了排序，预支的那批候选已经不属于新顺序了 —— 必须丢掉，
        // 不然会看到几张"上一个顺序里的照片"混在新的一组前面。
        scanBuffer = []
        loadGroup([])
        startFilling(target: settings.groupSize, announce: false)
        toast = "已按「\(mode.title)」重新排过了"
    }

    /// 设置页「重置浏览进度」确认之后的落点：
    /// 已跳过 / 已标记待删 / 已保留三份记录 + 游标全部清空，当前待删清单也一起清
    /// （那些标记的依据已经没了，留着会让"待删 3 张"和记录对不上）。
    func resetBrowsingProgress() {
        gateWorkItem?.cancel()
        library.releaseGateThumbnails(for: pending)
        pending = []
        history = []
        released = []
        gateItems = []
        gateOpen = false
        gatePrewarm = false
        releasing = false
        resetCombo()
        library.resetProgress()
        // v13：搁置名单和闸口统计都跟着清 —— 进度清空后所有照片都会重新发一遍，
        // 旧的 pending 里全是"已经不在这一轮语境里"的条目，留着只会污染计数和补齐。
        hiQualPending = []
        scanBuffer = []                            // v17-5：预支的候选也一起清
        HiQualGate.shared.resetStats()
        loadGroup([])
        startFilling(target: settings.groupSize, announce: false)
        toast = "已重新开始，滑过的照片会重新出现"
    }

    #if DEBUG
    /// v14 DEBUG 调试入口：一键跳到「深库冷区」，重发一组。
    ///
    /// 用途（任务一）：用户开飞行模式测不到红线，是因为游标附近的照片本机全都有高清。
    /// 这颗入口把游标推到相册深处再重发一组，配合飞行模式就能自己复现终局页。
    /// 只清"这一轮的发牌上下文"（搁置名单、闸口统计），**不动**任何已跳过 /
    /// 已标记 / 已保留的记录，也**绝不删除照片**。
    func debugJumpToColdZone(index: Int?) {
        gateWorkItem?.cancel()
        let landed = library.debugJumpToColdZone(index: index)
        hiQualPending = []
        scanBuffer = []                            // v17-5：游标跳走了，预支的候选作废
        HiQualGate.shared.resetStats()
        hiQualStalled = false
        offlineStalled = false
        loadGroup([])
        startFilling(target: settings.groupSize, announce: false)
        toast = "DEBUG：游标已跳到第 \(landed) 张（深库冷区）"
        SCTrace.log("SC_COLD jump landed=\(landed) online=\(NetworkReachability.shared.isOnline ? 1 : 0)")
    }
    #endif

    // MARK: - 离线取不到 → 跳过这一张（不计入本组已处理张数）

    /// 卡片报告"这张在 iCloud 上，本地什么都取不到，而且现在没网"。
    ///
    /// 关键口径：**不 markHandled**。组末结算只看"本组已处理张数"，
    /// 这一张是我们替用户跳过的，不是用户处理的，绝不能算进去 ——
    /// 所以从本组名单里摘掉、再补一张进来，用户设定的"一组 N 张"依然是 N 张真照片。
    ///
    /// 补牌有上限（`Tune.Album.offlineSkipMaxPerGroup`）：飞行模式 + 全云端相册时
    /// 没有上限就会变成无限换牌，最后靠空态收场才体面。
    func noteOfflineUnavailable(_ item: PhotoItem) {
        guard !gateOpen, !releasing else { return }
        guard let current = currentPhoto, current.id == item.id else { return }
        guard offlineSkipsThisGroup < Tune.Album.offlineSkipMaxPerGroup else {
            offlineStalled = true
            return
        }
        offlineSkipsThisGroup += 1
        library.deferOffline(item)                 // 本次启动内不再发它（不持久化）

        if let qi = queue.firstIndex(where: { $0.id == item.id }) { queue.remove(at: qi) }
        if let gi = group.firstIndex(where: { $0.id == item.id }) { group.remove(at: gi) }
        // v13：补的那一张也必须过高清闸，不能再 `pullPhotos(1)` 直接塞进来 ——
        // 否则闸口守住的红线会从这个后门漏掉。摘掉的这张进 pending（不算跳过），
        // 由 `startFilling` 异步补回来，补回来的位置是队尾而不是原位，这是有意的：
        // 队尾那张同样已经达标，用户看到的永远是能决策的图。
        if !hiQualPending.contains(where: { $0.id == item.id }) {
            hiQualPending.append(item)
        }
        if cur > queue.count - 1 { cur = max(0, queue.count - 1) }
        startFilling(target: max(groupTarget, group.count + carryHandled + 1), announce: false)
        offlineStalled = queue.isEmpty && hiQualPending.isEmpty
        hint = "这张在 iCloud 上，先跳过了"
        prefetch()
    }

    /// 离线空态里的「再试一次」：放掉本次启动的暂缓名单，重新发一组
    func retryAfterOffline() {
        library.clearOfflineDeferrals()
        offlineStalled = false
        loadGroup([])
        startFilling(target: settings.groupSize, announce: false)
    }

    /// 预取窗口的输入。
    ///
    /// ## v17-1：这里过去接错了源
    ///
    /// 老写法是 `updatePrefetch(items: queue, ...)`。`queue` 每次 `loadGroup` 被整组替换
    /// （`:531`），而且进 queue 的牌**都已经过完高清闸**（`:390-397`）—— 闸口达标那一刻
    /// 图就进了 `LocalImagePool`（`HiQualGate.swift:108`、`:124`）。所以"往后看 20 张"的
    /// 窗口里，一张**未来还没取过的照片**都没有：预取名义上 20 张，实际 0 张。
    ///
    /// 新写法把窗口按发牌顺序拼成四段：
    ///   ① `queue`      —— 手上这一组（含当前位置往前 `cacheBehind` 张，回退用）
    ///   ② `scanBuffer` —— 已经预支、下一轮第一批要过闸的候选（v17-5，最近的未来）
    ///   ③ `hiQualPending` —— 等网的那些（网一回来就是它们先补回队尾，`:454-465`）
    ///   ④ `library.peekUpcoming` —— 更远的未来候选，**只读窥视、不推任何游标**
    ///
    /// ## 为什么 `dealPreparing` 时只取第①段
    ///
    /// 那一刻用户正盯着空屏等第一张牌，而预取用的 options 是
    /// `isNetworkAccessAllowed = true`（`PhotoLibraryService.swift:869-872`）——
    /// 20 条 iCloud 请求会和闸口那一跳抢 PhotoKit 队列和带宽。
    /// v13 实测冷启动首张出图 0.155s 是手感基线，不拿它换预取命中率。
    /// 同理 `queue` 空时（`loadGroup([])` 之后、填牌还没开始）也只是空跑一次，
    /// 不趁这个空档去甩 20 条请求。
    private func prefetch() {
        let targetSize = PhotoLibraryService.screenTargetSize()
        var window = queue
        let index = max(0, min(cur, max(0, window.count - 1)))
        if !dealPreparing, !window.isEmpty {
            let tail = window.count - 1 - index          // 队尾还剩几张没滑到
            var need = Tune.Album.prefetchAhead - tail
            if need > 0 {
                var seen = Set(window.map { $0.id })
                for item in scanBuffer + hiQualPending {
                    if need == 0 { break }
                    guard !seen.contains(item.id) else { continue }
                    window.append(item)
                    seen.insert(item.id)
                    need -= 1
                }
                if need > 0 {
                    let future = library.peekUpcoming(count: need, excluding: seen)
                    window.append(contentsOf: future)
                    SCTrace.log("SC_PRE window=\(window.count) cur=\(index)"
                                + " buf=\(scanBuffer.count)"
                                + " pending=\(hiQualPending.count) future=\(future.count)")
                }
            }
        }
        library.updatePrefetch(items: window, currentIndex: index, targetSize: targetSize)
    }

    // MARK: 连击

    private func resetCombo() {
        combo = 0
        tierIndex = -1
        // 连击归零时字号档位也回落到 1（Demo：`data-big` 随 combo 清零复位）。来源: app.js:610
        milestoneBig = 1
        rhythm.reset()
    }

    /// 里程碑命中：把字号档位与触发器发给连击角标（视觉部分在 DeckView.playMilestone 里另有白闪/抖屏）。
    /// 来源: app.js:616-629
    func noteMilestone(big: Int) {
        milestoneBig = max(1, min(Tune.Chrome.ComboTag.numberFontSizeByBig.count, big))
        milestoneTick += 1
    }

    // MARK: 音频时间线的四个入口（对应 app.js:431-454）

    /// ① 横向位移过 START_PX：起手「大狗」。来源: app.js:431-439
    func phraseStart() {
        haptics.resetTickBudget()
        haptics.tick(scale: Tune.Haptics.leadTickScale)      // 起手一记轻震
        guard settings.audible else { return }
        syncAudio()
        rhythm.start(pack: settings.pack, combo: combo + 1)
    }

    /// ② 越过阈值：第一声「叫」立刻起，然后一直叫。来源: app.js:440-446
    func jiaoOn(progress: Double) {
        guard settings.audible else { return }
        syncAudio()
        rhythm.jiaoStart(pack: settings.pack, combo: combo + 1, progress: progress)
    }

    func jiaoMove(progress: Double) { rhythm.jiaoMove(progress: progress) }

    /// ③ 拖回阈值内：立刻停（28~30ms 淡出，档位留着）。来源: app.js:447-450
    func jiaoOff() { rhythm.jiaoStop(relMs: Tune.Release.jiaoStopMs) }

    /// ④ 回弹 / 手势取消 / 切后台：整条时间线快速淡出，不删除。来源: app.js:452-454
    func abortPhrase(relMs: Double = Tune.Release.abortMs) { rhythm.abort(relMs: relMs) }

    /// 阈值预告：只震不响。来源: app.js:500
    func precue() { haptics.precue() }

    /// 「叫」连发的跟震回调。来源: app.js:186-188 `onJiaoShot()`
    ///
    /// v14：第二个参数从"五声音阶档位（0 最高）"改成"逐声上行的级数 `rung`（3 最高）"，
    /// 方向反过来了，所以这里的换算也跟着倒过来 —— **震感强弱与音高高低的对应关系不变**。
    func bindShotHaptics() {
        rhythm.onShot = { [weak self] _, rung in
            guard self != nil else { return }
            let scale = Tune.Haptics.jiaoTickBase
                + Tune.Haptics.jiaoTickGain * Double(max(0, min(3, rung))) / 3
            HapticsService.shared.tick(scale: scale)
        }
    }

    private func syncAudio() {
        sound.setMasterVolume(settings.volume)
        rhythm.setVolume(settings.audible ? 1 : 0)
        rhythm.setRiseEnabled(true)          // Demo CFG.comboRise 硬编码 true
        haptics.presetKey = settings.hapticKey
        haptics.power = settings.power
    }

    // MARK: 左右滑删除（一次滑动只标记这一张，绝不批量）

    /// 返回 true 表示这一下真的删除了（调用方才播斩开特效）。来源: app.js:946-1016 `commitSwipe()`
    @discardableResult
    func commitSwipe(side: SwipeSide) -> PhotoItem? {
        guard let photo = currentPhoto, !gateOpen, !releasing else { return nil }
        guard !groupDone else { return nil }        // 本组已经处理满、正在等菜单升起

        GateTiming.shared.noteSwipeOut()            // 实测尺子的 t0（默认关闭）
        queue.remove(at: cur)
        history.append(HistoryEntry(photo: photo, side: side, index: cur, groupSerial: groupSerial))

        // —— 只标记这一张 ——
        pending.append(photo)
        markHandled(photo)
        // 落进度记录：App 被杀也要能恢复"这张已经标记待删"（三个集合里的第二类）
        progress.markPendingDelete(photo.id)
        // v4：标记即预取。组末不再有"840ms 空窗"可以拿来解图，所以每标记一张就立刻
        // 把这一张的确认页缩略图解出来（详见 PhotoLibraryService「确认页缩略图」一节）。
        library.prefetchGateThumbnail(for: photo)

        combo += 1
        maxCombo = max(maxCombo, combo)
        gMaxCombo = max(gMaxCombo, combo)
        tierIndex = Tune.tierIndex(forCombo: combo)

        // ---- 音频：时间线的收尾（阶段 3 / 阶段 4）----
        let lastOfGroup = groupDone && !released.contains(groupSerial) && !merged && !groupPending.isEmpty
        if lastOfGroup {
            // 松手这一刻就把「爆发时刻」定死，三连音马上要按它排进音频渲染管线，
            // 之后画面 / 触感 / 确认页全部对齐同一个锚点。
            //
            // v4：等待归零 → 锚点就是"这一帧之后最早能落地的那个帧边界"（外加为音频硬件
            // 延迟让出的一两帧，见 `audioAlignedAnchor`）。等待没归零时（把 Demo 原值调回来
            // 做对照）仍走老路：按 gateDelay + silence 算出未来时刻再吸附。
            let waitMs = Tune.Session.gateDelayMs + Tune.Session.silenceMs
            let anchor = waitMs > 0
                ? FrameSync.shared.anchor(atMediaTime: FrameSync.shared.plannedMediaTime(afterMs: waitMs))
                : FrameSync.shared.audioAlignedAnchor()
            releaseAnchor = anchor
            plannedReleaseAt = anchor.mediaTime
            GateTiming.shared.begin(kind: "full", anchor: anchor)
            prewarmGroupEnd()
        }
        if settings.audible {
            syncAudio()
            if lastOfGroup {
                merged = true
                // 有绝对锚点就钉采样级落点；没有（音频引擎还没起）退回 leadMs 老路
                let audioAt = releaseAnchor?.audioEngineTime
                rhythm.mergeRelease(pack: settings.pack,
                                    maxCombo: max(gMaxCombo, combo),
                                    leadMs: Tune.Session.gateDelayMs + Tune.Session.silenceMs,
                                    atEngineTime: audioAt)
            } else {
                rhythm.land(pack: settings.pack, combo: combo)   // 落定「叫」：即时、承接档位、不叠音
            }
        } else {
            rhythm.abort(relMs: Tune.Release.resetMs)
        }

        // 触感：方向镜像 + 连击质变
        haptics.fireSide(side, combo: combo, tierIndex: tierIndex)

        // 通知视觉层做边缘脉冲 / 侧边冲击光
        beatSerial += 1
        deleteBeat = DeleteBeat(id: beatSerial, side: side, tierIndex: tierIndex, combo: combo)

        // v0.12：本组已经处理满 m 张时，cur 允许停在队列末端之后（画面留空等菜单升起）
        if !groupDone, cur > queue.count - 1 { cur = max(0, queue.count - 1) }
        if cur > queue.count { cur = queue.count }
        prefetch()

        // 只要本组第 m 张被处理掉就结算
        if groupDone { scheduleGate(after: Tune.Session.gateDelayMs, mode: .full) }
        return photo
    }

    // MARK: 上滑跳过（前进一张）

    /// 来源: app.js:548-561 `skipForward()`
    ///
    /// 返回值 = **这一下有没有真的改变会话状态**。v14-18 加的（`@discardableResult`，
    /// 现有调用方一个都不用改）：`cur` 是 `@Published`，`handled` 不是 —— 所以当 `cur`
    /// 停在队尾、这一下只往 `handled` 里塞了一条时，SwiftUI 收不到任何变化通知，
    /// `updateUIView` 不会跑，`DeckView.apply()` 自然也不会跑。手势看上去就"没反应"。
    /// 先把这件事量出来，别急着改行为。
    @discardableResult
    func skipForward() -> Bool {
        #if DEBUG
        let before = (cur: cur, q: queue.count, handled: groupHandled)
        func trace(_ outcome: String) {
            SCTrace.log("SC_VNAV skipForward \(outcome)"
                        + " cur=\(before.cur)→\(cur) q=\(before.q)→\(queue.count)"
                        + " handled=\(before.handled)→\(groupHandled)/\(groupSize)"
                        + " done=\(groupDone ? 1 : 0) filling=\(groupFilling ? 1 : 0)"
                        + " gate=\(gateOpen ? 1 : 0) rel=\(releasing ? 1 : 0)"
                        + " pending=\(hiQualPending.count) exhausted=\(libraryExhausted ? 1 : 0)")
        }
        #else
        func trace(_ outcome: String) {}
        #endif
        guard !queue.isEmpty, !gateOpen, !releasing else { trace("blocked=busy"); return false }
        guard !groupDone else { trace("blocked=groupDone"); return false }
        // v14-21 P0 根因③：站在队尾、而这一组**还没发满**。
        //
        // 旧逻辑在这里照样 markSkipped + markHandled，然后 `cur = min(cur+1, count-1)`
        // 原地不动 —— 于是：照片被记进"已跳过"（下次再也不出现）、顶栏分子 +1，
        // 可屏幕上还是同一张。用户连滑几下，`handled` 追平 `queue.count` 却追不上
        // 分母 20，`groupDone` 永远不成立，结算页 / 询问页一个都不来。
        // 加上 DeckView 那条不回位的早退，界面就彻底死了。
        //
        // 正确的做法是**不消费这一下**：牌还在路上就等，没人在发就补发一次。
        // 补不到时 `fillGroup` 收尾会把分母收敛到真实张数并顺手开结算页，
        // 所以这里不会变成无限重试。
        if cur >= queue.count - 1, group.count + carryHandled < groupTarget {
            hint = "下一张还在准备…"
            if groupFilling {
                trace("wait=filling")
            } else {
                startFilling(target: groupTarget, announce: false)
                trace("wait=refill")
            }
            return false
        }
        GateTiming.shared.noteSwipeOut()        // 静默结算也从"最后一张被处理掉"开始量
        if let photo = currentPhoto { progress.markSkipped(photo.id) }   // 已跳过：下次不再出现
        markHandled(currentPhoto)
        if !groupDone {
            let advanced = cur < queue.count - 1
            cur = min(cur + 1, queue.count - 1)
            prefetch()
            // advanced=0 就是"卡片停在队尾、@Published 一个字没动"的那一下
            trace(advanced ? "ok=advance" : "STUCK=tail")
            return advanced
        }
        // 第 m 张被上滑跳过 → 静默结算
        openGate(mode: .quiet)
        trace("ok=quietGate")
        return true
    }

    /// 下滑回看上一张：索引回退，并把回看到的那张重新算成"正在滑"。来源: app.js:218-223 `stepBack()`
    @discardableResult
    func stepBack() -> Bool {
        guard cur > 0 else {
            // v14-21：队头下滑原来是**彻底静默**的 —— 卡片被 DeckView 推下去又不回位，
            // 用户只看见半屏灰底，完全不知道"这已经是第一张了"。
            hint = "已经是这一组的第一张了"
            #if DEBUG
            SCTrace.log("SC_VNAV stepBack STUCK=atHead cur=0 q=\(queue.count)"
                        + " handled=\(groupHandled)/\(groupSize) canUndo=\(canUndo ? 1 : 0)")
            #endif
            return false
        }
        cur -= 1
        // 回看 = 这张重新变成"没处理过"，进度记录也要跟着退回去
        progress.unmark(queue[cur].id)
        unmarkHandled(queue[cur])
        prefetch()
        #if DEBUG
        SCTrace.log("SC_VNAV stepBack ok cur=\(cur + 1)→\(cur) q=\(queue.count)"
                    + " handled=\(groupHandled)/\(groupSize)")
        #endif
        return true
    }

    // MARK: 撤销

    /// 来源: app.js:1019-1037 `undo()`
    func undo() {
        guard let entry = history.popLast() else {
            toast = "没有可撤销的操作"
            return
        }
        rhythm.abort(relMs: Tune.Release.backgroundMs)
        merged = false
        progress.unmark(entry.photo.id)            // 记录也退回"没看过"
        unmarkHandled(entry.photo)                 // 有照片被还回来了 → 进度同步回退
        gateWorkItem?.cancel()
        releaseAnchor = nil                        // 这一组的组末锚点作废
        plannedReleaseAt = nil
        gatePrewarm = false                        // 预建的确认页收回去
        if entry.groupSerial == groupSerial {
            queue.insert(entry.photo, at: min(entry.index, queue.count))
            cur = min(entry.index, queue.count - 1)
        }
        if let i = pending.firstIndex(of: entry.photo) {
            pending.remove(at: i)
            library.releaseGateThumbnail(for: entry.photo)      // 不在待删清单里了 → 释放缓存
        }
        resetCombo()
        prefetch()
        haptics.ui([10, 40, 10], intensity: 0.7)
        // v9：「撤销栈还剩 N 步」是开发者词汇，用户只需要知道"上一张回来了"
        toast = "已撤回上一张"
    }

    /// 从待删清单里移出一张。来源: app.js:1394-1414 `restore()`
    func restore(_ photo: PhotoItem) {
        guard let idx = pending.firstIndex(of: photo) else { return }
        pending.remove(at: idx)
        progress.markKept(photo.id)          // 用户明确救回来的：默认不再出现
        library.releaseGateThumbnail(for: photo)
        if let hi = history.lastIndex(where: { $0.photo == photo }) { history.remove(at: hi) }
        if group.contains(where: { $0.id == photo.id }) {
            queue.insert(photo, at: min(cur, queue.count))
            unmarkHandled(photo)                   // 本组又有照片回来了 → 重新算"没处理过"
        }
        haptics.ui([10, 40, 10], intensity: 0.7)
        toast = "已移出待删 · 还剩 \(pending.count) 张"
    }

    // MARK: 结算闸门

    enum GateMode { case full, quiet }

    private func scheduleGate(after ms: Double, mode: GateMode) {
        gateWorkItem?.cancel()
        gateWorkItem = nil
        // v4：延迟归零 → **不要**再绕一次 `asyncAfter(0)`。
        // `asyncAfter(deadline: .now())` 不是"立刻"，它是"下一轮 main runloop"——
        // 而这一轮 runloop 之后 CA 就提交这一帧了，于是排程整体晚一帧，
        // 音频（已经按锚点钉进管线）和画面当场错开。同一次调用栈里同步走完才是同帧。
        guard ms > 0 else {
            if groupDone { openGate(mode: mode) }
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // 中途撤销 / 恢复过就别硬开闸门。来源: app.js:1013-1015
            if self.groupDone { self.openGate(mode: mode) }
        }
        gateWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: work)
    }

    /// 来源: app.js:1239-1254 `openGate()`
    func openGate(mode: GateMode) {
        guard !gateOpen, !releasing else { return }
        if mode == .quiet {
            GateTiming.shared.begin(kind: "quiet", anchor: nil)
            raiseGate()
            playQuietSettle()
            return
        }
        gateQuiet = false
        // 只有这一组第一次走到菜单、且确实有待删照片时才做释放演出（「再看看」后重开不重播）
        if !released.contains(groupSerial), !groupPending.isEmpty {
            released.insert(groupSerial)
            // 注意：这里**不**立刻 gateOpen = true。
            // v1 是"先升菜单，再静默 380ms，然后才爆炸"——菜单比爆发早了整整 380ms，
            // 这正是用户说的"菜单和演出对不上"。v2 把 gateOpen 也排到爆发那一帧（见 playRelease）。
            playRelease()
        } else {
            raiseGate()
            haptics.ui([18, 50, 18], intensity: 0.7)
        }
    }

    /// 闸门升起的唯一入口：**同一帧**里定下确认页要展示的清单快照。
    ///
    /// 快照必须和 `gateOpen = true` 同帧提交，否则 SwiftUI 会先拿空数组建一次视图，
    /// 下一帧才填内容 —— 那就是"确认页先闪一下空白网格"。
    private func raiseGate() {
        // 预建路径已经在松手那一刻定过快照了；这里再定一次是为了覆盖"没走预建"的路径
        // （静默结算、「再看看」后重开）。同一份数组，重复赋值不会让视图重建。
        if gateItems != pending { gateItems = pending }
        gatePrewarm = true
        gateOpen = true
        GateTiming.shared.noteGateCommitted()
    }

    /// 组末预热：在静默期之前（松手那一刻）把爆发要用的东西全部准备好。
    ///
    /// 组末那一帧要干的活儿：解 18 张缩略图（每张 1~4ms）、编译触感 pattern（3~9ms）、
    /// 构建 SwiftUI 菜单视图（首次 ~20ms）。全挤在爆发帧上 = 必掉帧。
    /// 挪到松手那一刻做，反正那时用户正看着卡片飞出去，多几毫秒无感。
    ///
    /// v3 追加：确认页的 3 列网格也在这里开始预取。从松手到确认页出现有
    /// `gateDelayMs + silenceMs` = 840ms，足够 PHCachingImageManager 把首屏那十几张解完，
    /// 页面淡入时就不会是一片占位灰。
    private func prewarmGroupEnd() {
        guard prewarmedSerial != groupSerial else { return }
        prewarmedSerial = groupSerial
        measureMain("组末预热", warnMs: Tune.Sync.mainThreadWarnMs) {
            StageBridge.shared.prewarmThumbnails(Array(groupPending.prefix(Tune.Session.rushMaxItems)))
            library.startCaching(items: pending, targetSize: Tune.GateConfirm.thumbTargetSize)
            haptics.prewarmRelease()
            // 确认页的清单快照现在就定下来（这一刻的 pending 已经是最终名单），
            // 并把页面挂进视图树预建 —— 见 `gatePrewarm`。它此刻 opacity 0、不吃手势。
            gateItems = pending
            gatePrewarm = true
        }
    }

    /// 完整释放演出：爆发 + 洪流 + 确认页淡入 +「叫叫叫」+ 长震 —— v4 起全部落在**同一帧**。
    ///
    /// v2 的关键改动：四条链路排到同一个 FrameAnchor 上，而不是各自"现在立刻开始"。
    ///   · 画面：CA 动画的 beginTime = 锚点（现在就排好，锚点前模型值不可见）
    ///   · 音频：三连在松手时就按锚点钉进渲染管线（采样级）
    ///   · 触感：CoreHaptics 自己按 `engine.currentTime + delay` 排，不走 asyncAfter
    ///   · 菜单：SwiftUI 的 gateOpen 在锚点那一帧的 display link 回调里提交
    ///
    /// v4 的关键改动：**锚点不再由 playRelease 现算，而是复用松手那一刻定死的那一个。**
    ///   840ms 归零之后 playRelease 紧跟在 `commitSwipe` 的同一次调用栈里执行，
    ///   此时再算一次 `anchor(atMediaTime:)`，因为"来不及"会退回推帧模式，
    ///   得到的是**比音频那个锚点晚一帧**的新锚点 —— 声音对 A、画面对 B，同帧当场破功。
    private func playRelease() {
        releasing = true
        if !merged { rhythm.abort(relMs: Tune.Release.groupChangeMs) }

        // ① 共同起跑线：优先用松手那一刻定死的唯一锚点（三连已经按它排进音频管线）
        let anchor = releaseAnchor
            ?? FrameSync.shared.anchor(atMediaTime: plannedReleaseAt
                ?? FrameSync.shared.plannedMediaTime(afterMs: Tune.Session.silenceMs))
        releaseAnchor = nil
        plannedReleaseAt = nil

        let fx = StageBridge.shared.stage?.fx
        // ② 静默定格（降饱和 + 压暗）：只有锚点前真的留出一段可看的时间才有意义。
        //    v4 把等待归零后这段只剩 1~2 帧：滤镜 180ms 才淡入完，挂上去只会在爆发前
        //    "莫名其妙闪暗一下"。所以窗口不够就不挂 —— 但仍然 clearFreeze，
        //    把上一次演出可能残留的滤镜按同一帧收干净。
        let freezeWindowMs = (anchor.mediaTime - CACurrentMediaTime()) * 1000
        if freezeWindowMs >= Tune.Session.freezeMinWindowMs { fx?.setFreeze(true) }

        // ③ 画面：全部挂到锚点（现在排，锚点到点才可见）
        if let fx {
            let color = Tune.tierColor(index: tierIndex)
            fx.playBurst(color: color,
                         thumbnails: StageBridge.shared.releaseThumbnails,
                         maxCombo: gMaxCombo,     // 来源: app.js:1202 `rushFlow(gp, S.gMaxCombo)`
                         at: anchor)
            fx.shake(amplitude: Tune.Session.burstShake, at: anchor)
            fx.hitstop(ms: Tune.Session.burstHitstopMs, at: anchor)
            fx.clearFreeze(at: anchor)          // 定格解除必须与爆发同一帧
        }

        // ④ 音频：merge 路径已经钉好；非 merge（快甩/静音后重开）在这里按 engine 时刻排
        if settings.audible, !merged {
            syncAudio()
            rhythm.release(pack: settings.pack, maxCombo: gMaxCombo,
                           atEngineTime: anchor.audioEngineTime)
        }
        merged = false

        // ⑤ 触感
        haptics.fireRelease(afterDelay: anchor.hapticDelay)

        // ⑥ SwiftUI 状态：菜单升起 + 视觉层订阅信号，都落在锚点那一帧
        FrameSync.shared.beginMeasurement(
            "组末结算", anchor: anchor,
            audioScheduledAtMedia: anchor.audioEngineTime
                .flatMap { SerialSyllableScheduler.shared.mediaTime(forEngineTime: $0) },
            hapticScheduledAtMedia: anchor.mediaTime + haptics.hapticLeadSec)
        FrameSync.shared.run(at: anchor, label: "组末结算") { [weak self] in
            self?.openGateAtAnchor()
        }
        // 兜底：display link 停了（切后台）会让锚点闭包迟到，超时就直接开
        let deadline = max(0, anchor.mediaTime - CACurrentMediaTime()) + Tune.Sync.anchorTimeoutSec
        DispatchQueue.main.asyncAfter(deadline: .now() + deadline) { [weak self] in
            self?.openGateAtAnchor()
        }
    }

    /// 爆发那一帧真正要提交的 SwiftUI 状态（幂等，兜底路径可能重入）
    private func openGateAtAnchor() {
        guard releasing, !gateOpen else { return }
        raiseGate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.releasing = false
        }
    }

    /// 跳过收尾的克制结算：菜单升起 + 一记轻震，绝不播组末释放音。来源: app.js:1223-1235
    ///
    /// v4：`quietSilenceMs` 也归零 —— 这条路径原本是"黑屏静默 260ms 再震一下"，
    /// 而组末舞台上本来就什么都没有，那 260ms 就是纯粹的空白等待。归零后轻震
    /// 与确认页在同一次调用栈里发出，不再绕 `asyncAfter`。
    private func playQuietSettle() {
        releasing = true
        gateQuiet = true
        rhythm.abort(relMs: Tune.Release.quietMs)
        let settle: () -> Void = { [weak self] in
            guard let self else { return }
            self.haptics.ui([14, 46, 14], intensity: 0.5)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { self.releasing = false }
        }
        if Tune.Session.quietSilenceMs <= 0 {
            settle()
        } else {
            DispatchQueue.main.asyncAfter(
                deadline: .now() + Tune.Session.quietSilenceMs / 1000, execute: settle)
        }
    }

    /// 组末菜单下滑关闭 = 回到本组再看看（不提交、不换组）。来源: app.js:1264-1273 `gateBack()`
    func gateBack() {
        gateOpen = false
        gatePrewarm = false
        releasing = false
        gateQuiet = false
        if cur > queue.count - 1 { cur = max(0, queue.count - 1) }
        unmarkHandled(currentPhoto)
        if queue.isEmpty { nextGroup() }
    }

    // MARK: - 组末全屏确认页（v3：sheet → 全屏，原型第三轮变体 4）

    // v2 的组末是个底部 sheet，只有"标题 + 待删张数 + 预计释放 + 三个动作"，
    // 用户看不到**到底哪几张要被删**。v3 换成全屏确认页，把网格摆出来逐张核对。
    // 因此 `gateTitle` / `gateCommitLabel` 这两个 sheet 文案不再需要，改由下面这套口径供页面使用
    // （旧文案见 `git show v2-compiled:SwipeClean/Session/SessionStore.swift`）。
    //
    // 语义只有一条：**选中 = 会被删除**。所以"选中态"不是页面自己的局部状态，
    // 而就是"这张还在 `pending` 里"。点一下取消选中 = 真的把它从待删清单里摘掉，
    // 用户接着下滑回本组，就能重新滑这一张 —— 与「待删清单」页的 `restore()` 口径一致。

    /// 这张是不是"会被删除"
    func isMarkedForDeletion(_ item: PhotoItem) -> Bool { pendingIDs.contains(item.id) }

    /// 确认页里当前被选中（= 会被删除）的照片
    var gateSelected: [PhotoItem] { gateItems.filter { pendingIDs.contains($0.id) } }
    var gateSelectedCount: Int { gateItems.reduce(0) { $0 + (pendingIDs.contains($1.id) ? 1 : 0) } }
    /// 被取消选中、"保住了"的张数
    var gateKeptCount: Int { gateItems.count - gateSelectedCount }
    var gateSelectedMegabytes: Double {
        gateItems.reduce(0) { $0 + (pendingIDs.contains($1.id) ? $1.megabytes : 0) }
    }
    // v9：`gateSelectedSizeEstimated` 同样删掉（原来也只用来拼"（估算）"）。
    var gateAllSelected: Bool { !gateItems.isEmpty && gateSelectedCount == gateItems.count }
    /// 静默结算（本组一张都没标记删除）时，确认页拿本组最后一张当虚化背景 —— 否则就是一整屏黑。
    var gateBackdrop: PhotoItem? { group.last }

    /// 点一下：选中 ↔ 取消选中
    func gateToggle(_ item: PhotoItem) {
        if pendingIDs.contains(item.id) {
            gateKeep(item)
        } else {
            gateMark(item)
        }
        haptics.ui([9], intensity: 0.45)
    }

    /// 右上角「全选 / 全不选」
    func gateSelectAll(_ on: Bool) {
        for item in gateItems {
            if on { gateMark(item) } else { gateKeep(item) }
        }
        haptics.ui([12, 40, 12], intensity: 0.55)
    }

    /// 取消选中 = 这张保住了：移出待删，并放回本组牌堆（用户下滑回去还能重新滑它）。
    /// 与 `restore()` 同口径，只是不弹 toast、不做震动（点选反馈由 `gateToggle` 统一给）。
    private func gateKeep(_ item: PhotoItem) {
        guard let idx = pending.firstIndex(where: { $0.id == item.id }) else { return }
        pending.remove(at: idx)
        progress.markKept(item.id)           // 已保留：重置进度之前都不会再出现
        // 取消选中 = 这张不会被删了。但它还留在确认页网格里（gateItems 是快照），
        // 所以**只停系统侧的预取窗口、不丢本地那张 UIImage** —— 丢了会当场变灰块。
        library.stopCaching(items: [item], targetSize: Tune.GateConfirm.thumbTargetSize)
        if let hi = history.lastIndex(where: { $0.photo.id == item.id }) { history.remove(at: hi) }
        guard group.contains(where: { $0.id == item.id }) else { return }
        if !queue.contains(where: { $0.id == item.id }) {
            queue.insert(item, at: min(cur, queue.count))
        }
        unmarkHandled(item)          // 本组又有照片没处理了 → 进度同步回退
    }

    /// 重新选中 = 还是要删它：从牌堆里摘掉、放回待删、重新记成"已处理"
    private func gateMark(_ item: PhotoItem) {
        guard !pendingIDs.contains(item.id) else { return }
        if let qi = queue.firstIndex(where: { $0.id == item.id }) {
            queue.remove(at: qi)
            if cur > queue.count - 1 { cur = max(0, queue.count - 1) }
        }
        pending.append(item)
        markHandled(item)
        progress.markPendingDelete(item.id)
        library.prefetchGateThumbnail(for: item)
    }

    // MARK: 提交删除（真的调用 PhotoKit）

    /// 提交成功：清空待删与撤销栈、连击归零。来源: app.js:1424-1435 `doCommit()`
    func didCommitDeletion(count: Int, megabytes: Double) {
        library.releaseGateThumbnails(for: pending)      // 照片没了，缩略图缓存也留不得
        // 已经从系统相册删掉的 id 不必再留在记录里（相册变化回调也会兜一遍，这里更及时）
        progress.forget(ids: Set(pending.map(\.id)))
        pending = []
        history = []
        resetCombo()
        haptics.ui([26, 60, 18, 40, 34], intensity: 1)
        toast = "已删除 \(count) 张 · 约 \(SizeFormatter.string(megabytes: megabytes))"
            + " · 照片会在「最近删除」里留 30 天"
    }

    /// 用户在系统弹窗点了「不允许」：一张都不会删，状态原样保留。来源: app.js:1609-1613
    func didCancelDeletion() {
        toast = "没有删除任何照片，清单还留着"
        haptics.ui([12], intensity: 0.5)
    }

    /// v9-7：这里原来是 `toast = "删除没成功：\(message) …"`，`message` 是
    /// `NSError.localizedDescription` —— 用户会看到「操作无法完成。(PHPhotosErrorDomain 错误 3300。)」
    /// 这种东西。现在按原因分三条能照着做的话，原始错误只留在 DEBUG 控制台。
    func didFailDeletion() {
        toast = "这次没删成功，待删清单还留着，可以再试一次"
        haptics.ui([12], intensity: 0.5)
    }

    /// 相册权限中途被收回：一张都没删，也不该假装还能删
    func didLoseLibraryAccess() {
        toast = "相册权限被关掉了，一张都没删。到系统设置里打开就能继续"
        haptics.ui([12], intensity: 0.5)
    }

    /// 清单里的照片在系统相册里已经没了（用户在别处删过）——
    /// 把它们从清单里摘掉，别让人对着一份永远删不掉的清单反复点「提交删除」。
    func didFindMissing(ids: [String]) {
        let gone = Set(ids)
        guard !gone.isEmpty else { return }
        let removed = pending.filter { gone.contains($0.id) }
        guard !removed.isEmpty else { return }
        for item in removed { library.releaseGateThumbnail(for: item) }
        pending.removeAll { gone.contains($0.id) }
        history.removeAll { gone.contains($0.photo.id) }
        progress.forget(ids: gone)
        toast = "有 \(removed.count) 张已经不在相册里了，已经从清单里去掉"
        haptics.ui([12], intensity: 0.5)
    }

    // MARK: 前后台

    func enterBackground() {
        // 防抖窗口里可能还压着十几张的改动，进后台就是"可能再也回不来"的时刻 → 同步写盘
        progress.flush(sync: true)
        abortPhrase(relMs: Tune.Release.backgroundMs)
        sound.enterBackground()
        haptics.enterBackground()
    }
    func enterForeground() {
        sound.enterForeground()
        haptics.enterForeground()
    }
}
