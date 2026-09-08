//
//  RootView.swift
//  根视图：舞台（UIKit）+ HUD + 三个面板 + 权限兜底
//
//  对应 Demo 的 index.html 结构：#screen-deck（顶栏 + 卡片区）、#sheet-gate、#sheet-trash、#sheet-set。
//  SwiftUI 只画"不需要逐帧"的东西；所有跟手 / 特效都在 StageHost 里。
//

import AVFoundation
import Photos
import SwiftUI

struct RootView: View {

    @ObservedObject var settings: SettingsStore
    @ObservedObject var session: SessionStore
    @ObservedObject var library = PhotoLibraryService.shared

    @State private var showTrash = false
    @State private var showSettings = false
    @State private var committing = false
    @Environment(\.scenePhase) private var scenePhase

    // v9：示例图片模式的用户入口已撤掉，`library.sampleMode` 现在只由
    // DEBUG 取色探针（UIProbe.forceSample）打开，Release 恒为 false。
    private var ready: Bool { library.hasLibraryAccess || library.sampleMode }

    var body: some View {
        // v7（A01）：外层这个 GeometryReader **不能**加 `.ignoresSafeArea()` ——
        // 一加安全区就被清零，读不到 top 59 / bottom 34。它只负责"量"，
        // 真正铺满全屏靠里面各层自己的 `.ignoresSafeArea()`。
        GeometryReader { proxy in
            screen(safeTop: proxy.safeAreaInsets.top, safeBottom: proxy.safeAreaInsets.bottom)
        }
    }

    private func screen(safeTop: CGFloat, safeBottom: CGFloat) -> some View {
        ZStack {
            Tune.c(Tune.Chrome.appBg).ignoresSafeArea()   // #0a0b0f

            if ready {
                deckScreen(safeTop: safeTop, safeBottom: safeBottom)
            } else {
                PermissionGateView(library: library)
            }

            // ---- 面板层 ----
            // 组末结算是**全屏确认页**（v3；v2 是底部 sheet）。它自己管入场淡入和退场下移，
            // 所以这里刻意不给它任何 SwiftUI 过渡 / 隐式动画：
            // `gateOpen = true` 由 FrameSync 排在爆发那一帧提交，确认页跟着那一帧开始淡入，
            // 淡入的第 0 帧就是三连「叫叫叫」的第一声。多套一层 .animation 只会让这个对齐失准。
            //
            // v4：挂载条件从 `gateOpen` 放宽到 `gateOpen || gatePrewarm` —— 松手那一刻先把
            // 整页**建出来**（此时 opacity 0、不吃手势），锚点那一帧只剩"淡入"这件便宜事。
            // 否则整页首次构建（≈46ms 实测）会砸在锚点帧上，把确认页推迟好几帧才上屏。
            if ready && (session.gateOpen || session.gatePrewarm) && !showTrash && !showSettings {
                GateConfirmView(session: session,
                                onCommit: commitDeletion,
                                onLater: { session.nextGroup() },
                                onBack: { session.gateBack() })
                    .transition(.identity)
                    .allowsHitTesting(session.gateOpen)
                    .zIndex(3)
            }
            if ready && showTrash {
                TrashSheetView(session: session,
                               onCommit: commitDeletion,
                               onClose: { showTrash = false })
                    .zIndex(4)
            }
            if showSettings {
                SettingsSheetView(settings: settings, session: session,
                                  onClose: { showSettings = false })
                    .zIndex(5)
            }

            // ---- Toast ----
            // A59：`bottom: 78` 是相对 `#app`（屏底）的 78，不是安全区内的 42。
            if let toast = session.toast {
                VStack {
                    Spacer()
                    ToastView(text: toast).padding(.bottom, Tune.Chrome.Toast.bottom)
                }
                .ignoresSafeArea()
                .zIndex(9)
                .transition(.opacity)
                .task(id: toast) {
                    try? await Task.sleep(nanoseconds: UInt64(Tune.Chrome.Toast.holdMs * 1_000_000))
                    if session.toast == toast { session.toast = nil }
                }
            }

            // ---- 轻提示 ----
            // 和 toast 分开：离线跳过是"一闪而过的耳语"，不该顶掉"新的一组 10 张"这类正经提示，
            // 也不该出现在同一个位置互相打断。
            if let hint = session.hint {
                VStack {
                    HintPill(text: hint).padding(.top, 8)
                    Spacer()
                }
                .zIndex(8)
                .transition(.opacity)
                .task(id: hint) {
                    try? await Task.sleep(nanoseconds: 1_100_000_000)
                    if session.hint == hint { session.hint = nil }
                }
            }

            if committing {
                Color.black.opacity(0.4).ignoresSafeArea()
                    .overlay(ProgressView().tint(.white))
                    .zIndex(10)
            }
        }
        .preferredColorScheme(.dark)
        // A41/A42：面板不是整屏滑入 —— 遮罩 `.3s ease` 淡入（`.sheet { transition: opacity .3s ease }`），
        // 面板自己只上移 24px（在 SheetContainer 里做）。所以这里的时长必须是遮罩的 300ms。
        .animation(.easeInOut(duration: Tune.Sheet.scrimFadeMs / 1000), value: showTrash)
        .animation(.easeInOut(duration: Tune.Sheet.scrimFadeMs / 1000), value: showSettings)
        .onAppear {
            ProgressStore.shared.load()          // 判重集合先进内存，再发第一组
            NetworkReachability.shared.start()   // 有没有网决定要不要走第二层取图
            PerfMonitor.shared.start()
            SerialSyllableScheduler.shared.prepare()
            HapticsService.shared.prepare()
            if ready { session.startIfNeeded() }
            #if DEBUG
            logProbeEnv()
            startSweepIfRequested()
            startWarmProbeIfRequested()
            startPitchProbeIfRequested()
            startJiaoLoopProbeIfRequested()
            startZoomProbeIfRequested()
            startColdZoneIfRequested()
            startVDragProbeIfRequested()
            startShotProbeIfRequested()
            // v15 ④：`SC_SETTINGS=1` 一启动就把设置面板打开 —— 修"滑杆遮挡文字/按钮"
            // 这个布局 bug 需要改前/改后各一张截图，而模拟器没有命令行点按通道。
            // 只是把用户点齿轮时同一个 @State 置真，不改任何布局与业务。
            if ProcessInfo.processInfo.environment["SC_SETTINGS"] == "1" {
                showSettings = true
            }
            #endif
        }
        .onChange(of: library.isReady) { _, isReady in
            if isReady { session.startIfNeeded() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                session.enterForeground()
                // v9-7：用户可能刚从系统设置回来（把相册权限改小或关掉）。
                // 不体检的话，App 会继续拿着一份已经无效的 fetchResult 装作一切正常，
                // 直到用户点了删除才在系统层报错 —— 那时候才提示就太晚了。
                library.refreshAuthorization()
            case .background, .inactive: session.enterBackground()
            @unknown default: break
            }
        }
    }

    #if DEBUG
    /// v14-8：三个探针原来都是 `guard … else { return }` 静默早退 —— 真机上一旦没出日志，
    /// 分不清是"环境变量没到 App"还是"到了但内部条件不满足"，只能靠猜。这里在 onAppear
    /// 无条件打一行，把三个开关读到的值和音包 id 落盘，让每一趟都能自证。
    private func logProbeEnv() {
        SCTrace.log("SC_PROBEENV pitch=\(UIProbe.pitchRamp.map(String.init) ?? "-")"
                    + " zoom=\(UIProbe.zoomProbe.map { String(format: "%.2f", $0) } ?? "-")"
                    + " cold=\(UIProbe.coldZone ?? "-")"
                    + " sweep=\(UIProbe.sweep.map(String.init) ?? "-")"
                    + " vdrag=\(UIProbe.vdrag.map { $0.count } .map(String.init) ?? "-")"
                    + " shotAt=\(UIProbe.shotAt.map { $0.count } .map(String.init) ?? "-")"
                    // v17-22：把 warm 两个开关也打出来。上一趟真机排查里"日志里没有
                    // SC_WARMPROBE"有两种完全不同的解释 —— ①环境变量没送进来
                    // ②送进来了但那条 2 秒后的 Task 还没轮到就被系统挂起了。
                    // 这一行把①摘出去：能看见 warm=3 就说明变量到了，问题只能在②。
                    + " warm=\(UIProbe.warmRun.map(String.init) ?? "-")"
                    + " warmEst=\(UIProbe.warmEstimate ? "1" : "-")"
                    + " packID=\(settings.packID)")
    }

    /// v14-10 的自激防护：整个进程生命周期内只自动按一次。
    private static var stallTapped = false

    /// v14-10：`SC_STALL=retry` —— 终局页一出现就替我们按一次「连上 Wi-Fi 后继续」。
    /// 真机上没法用 XCUITest 点按钮（签名限制，见 SweepProbe 文件头），所以只能在
    /// 页面挂载时直接调按钮绑的那个闭包。截图先抓（0.35s），按钮后按（1.2s），
    /// 两件事不会互相盖掉。
    private func autoTapStalledIfRequested(retry: (() -> Void)?) {
        guard ProcessInfo.processInfo.environment["SC_STALL"] == "retry",
              let retry else { return }
        // 只按一次。按下去之后如果还是没网，终局页会立刻重新挂载 —— 每次挂载都再按
        // 就成了自激循环（v14-10 第一版实测把 App 跑挂了）。真人也只会按一次。
        guard !Self.stallTapped else { return }
        Self.stallTapped = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            SCTrace.log("SC_STALL 自动按下「连上 Wi-Fi 后继续」")
            retry()
        }
    }

    /// v12 真机自动验收（`SC_SWEEP=<N>`，只有 DEBUG + 带环境变量时才动）。
    ///
    /// 真机上跑不了 XCUITest（本机 Xcode 没登开发者账号，`…scuitests.xctrunner` 签不出
    /// 描述文件），而 A/C/D 三件事只有在**真实相册**上才复现，所以让 App 自己走一趟。
    /// 节拍与安全边界都写在 `SweepProbe` 里：整趟只有标记 / 跳过 / 开关面板这些可逆动作，
    /// **绝不触发任何删除**。这里只负责把"开关待删清单"这件事（面板挂载在 @State 上）交给它。
    private func startSweepIfRequested() {
        SweepProbe.shared.startIfRequested(session: session) { open in showTrash = open }
    }

    /// v17 真机验收（`SC_WARMRUN=<云端图张数>` / `SC_WARMEST=1`）：走的就是设置页那颗
    /// 「多下载一些到手机」按钮同一条路 —— `start(target:)`，`target` 只是把 300 的额度
    /// 调小好让一趟跑得完（v17-17 起没有"算账"这一步了）。
    /// 不额外开后门、不跳过任何闸。因为按钮在设置页里、真机跑不了 XCUITest，
    /// 而「Live 有没有下全」「下完之后闸口认不认」只有真实 iCloud 相册才验得到。
    ///
    /// **只读 + 只下载**：整趟不标记、不跳过、不写 progress，也不碰任何删除路径。
    private func startWarmProbeIfRequested() {
        if UIProbe.warmEstimate {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                LocalHiQualEstimator.shared.refreshIfNeeded()
            }
        }
        guard let n = UIProbe.warmRun else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let warmer = DownloadWarmer.shared
            // v17-22：把当时的 App 状态一起打出来。真机上"没有 SC_WARM 日志"最常见的原因
            // 不是代码，而是手机息屏了 —— 息屏时这条 Task 连不到 2 秒就被系统挂起，
            // 之后 PhotoKit 回调和定时器一起冻住（v13 采集踩过同一个坑）。
            // 看到 state=inactive/background 就该先去把手机点亮、自动锁定设「永不」。
            let st = UIApplication.shared.applicationState
            let stName = st == .active ? "active" : (st == .inactive ? "inactive" : "background")
            SCTrace.log("SC_WARMPROBE begin target=\(n) state=\(stName)")
            warmer.start(target: n)
            SCTrace.log("SC_WARMPROBE started phase=\(String(describing: warmer.phase))")
            // 轮询到跑完 / 停下为止，每 3 秒打一行，方便脚本 tail 判完成
            for _ in 0..<400 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                let p = warmer.phase
                SCTrace.log("SC_WARMPROBE tick phase=\(String(describing: p))"
                            + " done=\(warmer.done)"
                            + " freeMB=\(DownloadWarmer.freeMB())")
                switch p {
                case .running: continue
                default:
                    SCTrace.log("SC_WARMPROBE end phase=\(String(describing: p))")
                    return
                }
            }
            SCTrace.log("SC_WARMPROBE end phase=timeout")
        }
    }

    /// v14 · 任务三验收（`SC_PITCH=<maxCombo>`）：把「连击 → 音高」映射表落日志 + 放一遍。
    /// 走的是试听声道，手势时间线一动不动，也不碰任何照片。
    private func startPitchProbeIfRequested() {
        guard let n = UIProbe.pitchRamp else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            RhythmEngine.shared.debugPitchRamp(pack: settings.pack, maxCombo: n, play: true)
        }
    }

    /// v15.2 · 真机取证（`SC_JLOOP=<按住毫秒>[,demo]`）：把「越阈值第一声叫 → 一直叫叫叫」
    /// 这条时间线在真机上跑一趟，每一声的引擎时刻与间隔落进 `sc-trace.log`。
    ///
    /// 走的是手势音频时间线本体（`start()` → `jiaoStart()` → 按住 → `jiaoStop()`），
    /// 与真手指同一段代码；`,demo` 把连发切回 Demo 的起步加速曲线做改前对照。
    /// **只发声**：不碰照片、不动进度、不开确认页。
    private func startJiaoLoopProbeIfRequested() {
        guard let cfg = UIProbe.jiaoLoop else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            let eng = RhythmEngine.shared
            RhythmEngine.debugForceDemoAccel = cfg.demoAccel
            eng.setVolume(1)
            eng.clearTrace()
            SCTrace.log("SC_JLOOP begin holdMs=\(Int(cfg.holdMs)) demoAccel=\(cfg.demoAccel ? 1 : 0)"
                        + " pack=\(settings.pack.id) uniform=\(Tune.Rhythm.jiaoUniformLoop ? 1 : 0)")
            // v16 取证：输出通路延迟（不是端到端听感延迟，口径见 latencyBreakdownMs 注释）
            let lat = SerialSyllableScheduler.shared.latencyBreakdownMs()
            SCTrace.log(String(format: "SC_AUDIOLAT outputMs=%.2f ioBufferMs=%.2f scheduleLeadMs=%.2f"
                               + " lookaheadMs=%.1f sampleRate=%.0f route=%@",
                               lat.output, lat.ioBuffer, lat.scheduleLead, lat.lookahead, lat.sampleRate,
                               AVAudioSession.sharedInstance().currentRoute.outputs
                                   .map { $0.portType.rawValue }.joined(separator: "+")))
            _ = eng.start(pack: settings.pack, combo: 1)          // 起手「大狗」
            try? await Task.sleep(nanoseconds: 60_000_000)        // 60ms 后越阈值（快滑口径）
            _ = eng.jiaoStart(pack: settings.pack, combo: 1, progress: 1.0)
            try? await Task.sleep(nanoseconds: UInt64(cfg.holdMs * 1_000_000))
            _ = eng.jiaoStop()                                    // 拖回阈值内 = 干净停
            // v16 边界取证：停手那一刻的引擎时刻 —— rows 里 atMs 大于它的「叫」就是
            // 「排了但不该响」的那一声；再等 600ms 看队列里还剩不剩活的「叫」（应为 0）。
            let stopMs = Int((SerialSyllableScheduler.shared.now() * 1000).rounded())
            try? await Task.sleep(nanoseconds: 600_000_000)
            SCTrace.log("SC_JLOOP stop stopMs=\(stopMs)"
                        + " pendingJiao=\(SerialSyllableScheduler.shared.pendingCount(tag: "jiao"))"
                        + " liveVoices=\(SerialSyllableScheduler.shared.voiceCount())")
            var lastJiao: Int? = nil
            for e in eng.currentTrace() {
                var gap = -1
                if e.kind == "jiao" {
                    if let l = lastJiao { gap = e.atMs - l }
                    lastJiao = e.atMs
                }
                SCTrace.log("SC_JLOOP row kind=\(e.kind) syl=\(e.syllable) atMs=\(e.atMs)"
                            + " endMs=\(e.endMs) ivMs=\(e.intervalMs) gapMs=\(gap)"
                            + " protect=\(e.isProtected ? 1 : 0) cut=\(e.cut ? 1 : 0) mode=\(e.mode)")
            }
            SCTrace.log("SC_JLOOP end shots=\(eng.currentTrace().count)")
            RhythmEngine.debugForceDemoAccel = false
        }
    }

    /// v14 · 任务一验收（`SC_COLD=<下标|deep>`）：启动就把游标推到深库冷区，
    /// 走的正是设置页那颗 DEBUG 按钮的同一个入口。
    private func startColdZoneIfRequested() {
        guard let raw = UIProbe.coldZone else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            session.debugJumpToColdZone(index: Int(raw))
        }
    }

    /// v14 · 任务二验收（`SC_ZOOM=<倍数>`）：等第一张卡片的高清图落地之后，
    /// 在它上面做一次缩放并把取到的像素落日志。只读不写，绝不动照片。
    private func startZoomProbeIfRequested() {
        guard let scale = UIProbe.zoomProbe else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            StageBridge.shared.stage?.deck.debugZoom(scale: scale)
        }
    }

    /// v14-18 · P0 取证（`SC_VDRAG=-400,400,…`）：依次做几次纵向手势，把每一次的
    /// 「手势前 / 跟手中 / 松手后」卡片位置和会话状态落日志。
    ///
    /// 用户报「往下滑滑不动」，但外部只能看到一块不动的界面 —— 分不清是手势没被收到、
    /// 判定没过阈值、还是判定过了但业务层什么都没做。这三行日志正好把它们分开。
    private func startVDragProbeIfRequested() {
        guard let list = UIProbe.vdrag else { return }
        Task { @MainActor in
            // 等第一组牌发完（深库冷区取图慢，给足时间）
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            for dy in list {
                StageBridge.shared.stage?.deck.debugVerticalDrag(dyPx: dy)
                try? await Task.sleep(nanoseconds: 1_600_000_000)
            }
            SCTrace.log("SC_VDRAG done n=\(list.count)")
        }
    }

    /// v14-23 · `SC_SHOTAT=3,10,40`：按秒定时全屏截图，写进 `Documents/shot-t<秒>.png`。
    /// 跑批时外部看不到屏幕，"卡住那一刻长什么样"只能靠 App 自己拍。
    private func startShotProbeIfRequested() {
        guard let list = UIProbe.shotAt else { return }
        for sec in list {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(0, sec) * 1_000_000_000))
                SCShot.capture("t\(Int(sec))")
            }
        }
    }

    #endif

    // MARK: 主画面

    /// v7（A01/A02）：**舞台坐标系改回 Demo 的全屏口径**。
    ///
    /// 之前是 `HUD(52) + ZStack{StageHost}.padding(.horizontal,12).padding(.bottom,10)`：
    /// 舞台只有 369×697，于是白闪、边缘脉冲、粒子爆发全被压小，横向删除阈值也从
    /// 94.3pt 缩到 88.6pt（偏松 6%，直接影响误删率）。
    ///
    /// 现在照 Demo 的结构分层：
    ///   `.topbar`   = max(14, safe-top) + 36 + 8 → 真机 103（HUDView 自己吃掉顶部安全区）
    ///   `.deck-wrap`= 剩下的 393×749，**含左右 12 与底部安全区**
    ///   卡片框      = deck-wrap 再 inset（左右 12 / 上 2 / 下 max(10, safe-bottom)），由 DeckView 内部算
    /// 这样 `fx.frame` 才等于屏幕可视区，阈值也才等于 393×24%。
    private func deckScreen(safeTop: CGFloat, safeBottom: CGFloat) -> some View {
        // 顶栏总高 = max(14, safe-top) + 36 + 8（来源: styles.css:197）
        let topBarHeight = max(Tune.Chrome.TopBar.paddingTopMin, safeTop)
            + Tune.Chrome.TopBar.contentHeight + Tune.Chrome.TopBar.paddingBottom
        return VStack(spacing: 0) {
            HUDView(session: session,
                    safeTop: safeTop,
                    onTrash: { showTrash = true },
                    onSettings: { showSettings = true })

            // v9-7：「只选了部分照片」的兜底。
            // limited 授权下相册里只有用户勾过的那几张，很容易让人以为 App 坏了
            // （"我明明有几千张，怎么滑两下就没了"）。这里说清楚现状，
            // 并直接给系统的「选更多照片」选择器 —— 不用绕去设置 App。
            if library.isLimited {
                LimitedAccessBar(count: library.totalCount) {
                    library.presentLimitedPickerFromTopMost()
                }
            }

            ZStack {
                StageHost(session: session,
                          safeBottom: safeBottom,
                          chromeTopInset: topBarHeight)
                    .allowsHitTesting(!session.gateOpen && !session.releasing)

                // v4：`!session.releasing` 是新加的。等待归零后，从"最后一张飞出去"到
                // "确认页提交"只隔 2 帧 —— 这行字要是还照旧显示，就会变成一次 17ms 的白字闪烁。
                // 释放演出期间舞台交给爆发和确认页，这行字不该出现。
                // 没网 + 本机都没有副本 → 给一个体面的空态，而不是让用户对着灰卡片猜。
                // 判定不看 queue 是否为空：换牌到上限时牌堆里还有卡，但它们一张都显示不出来。
                // v13 红线：没有高清图就不发牌。v15 ① 把"询问用户要不要用缩略图"那一页
                // 连同缩略图出口一起删了 —— 现在舞台上只剩两种"没有牌"的处境：
                // 取不回来（终局，出路是连 Wi-Fi）、还在取（`dealPreparing`）。
                if session.hiQualStalled && !session.gateOpen && !session.releasing {
                    HiQualStalledView(pendingCount: session.hiQualPending.count,
                                      onRetry: { session.retryHiQual() })
                    #if DEBUG
                        .onAppear {
                            SCShot.capture("stalled")
                            // v14-10：`SC_STALL=retry` 时替我们真的按一次「连上 Wi-Fi 后继续」，
                            // 走的正是按钮绑的那个 `session.retryHiQual()`，不是另开的后门。
                            autoTapStalledIfRequested(retry: { session.retryHiQual() })
                        }
                    #endif
                } else if session.offlineStalled && !session.gateOpen && !session.releasing {
                    OfflineEmptyView { session.retryAfterOffline() }
                    #if DEBUG
                        .onAppear { SCShot.capture("offline-empty") }
                    #endif
                } else if session.dealPreparing && session.queue.isEmpty
                            && !session.gateOpen && !session.releasing {
                    DealPreparingView()
                } else if session.queue.isEmpty && !session.gateOpen && !session.releasing {
                    Text(session.libraryExhausted ? "相册里的照片都过完了" : "这一组过完了")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }

                // A20：连击角标挂在 **deck-wrap** 上（top 12 / right 22），不再挂 HUD。
                if session.combo >= 1 {
                    VStack {
                        HStack {
                            Spacer()
                            ComboTag(session: session)
                                .padding(.trailing, Tune.Chrome.ComboTag.right)
                                .padding(.top, Tune.Chrome.ComboTag.top)
                        }
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // v8：教学胶囊整个撤掉（产品口径）。它是唯一一个常驻在卡片下沿的浮层，
                // 会压住卡片左下角的信息胶囊；这里连同 `CoachHint` 一起删，
                // 不留占位、不留空 VStack —— 舞台下方现在是干净的。
            }
        }
        .ignoresSafeArea()
    }

    // MARK: 提交删除（唯一真删入口）

    private func commitDeletion() {
        let items = session.pending
        guard !items.isEmpty else {
            session.nextGroup()
            showTrash = false
            return
        }
        committing = true
        Task {
            let outcome = await TrashService.commit(items)
            committing = false
            switch outcome {
            case .success(let count, let megabytes):
                session.didCommitDeletion(count: count, megabytes: megabytes)
                showTrash = false
                session.nextGroup()
            case .cancelled:
                session.didCancelDeletion()
            case .accessLost:
                // 权限已经没了 → 顺手把 UI 收回权限页（ready 会变 false）
                library.refreshAuthorization()
                session.didLoseLibraryAccess()
            case .missing(let ids):
                session.didFindMissing(ids: ids)
                if session.pending.isEmpty { showTrash = false }
            case .failed:
                session.didFailDeletion()
            case .nothingToDelete:
                session.nextGroup()
                showTrash = false
            }
        }
    }
}

// MARK: - 权限兜底

struct PermissionGateView: View {

    @ObservedObject var library: PhotoLibraryService

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "photo.stack")
                .font(.system(size: 42, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text("需要相册权限才能开始清理")
                .font(.system(size: 19, weight: .heavy))
                .foregroundStyle(.white)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 34)

            VStack(spacing: 10) {
                if library.authorization == .notDetermined {
                    BigButton(title: "允许访问相册", style: .primary) { library.requestAuthorization() }
                } else if library.authorization == .denied || library.authorization == .restricted {
                    BigButton(title: "去系统设置里打开", style: .primary) {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
                // v9：原来这里还有一颗「先用示例图片试手感」——「示例图片模式」整体删除，
                // 权限页现在只给"去授权"这一条明确出路，不再有第二条会让人困惑的岔路。
            }
            .padding(.horizontal, 24)
            Spacer()
            Text("滑动只是先标记，删除前还会再确认一次。")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
                .padding(.bottom, 22)
        }
    }

    private var message: String {
        // v9：这三条原来都在推销「示例图片模式」，那个功能已经删了，文案不能留悬空指引。
        switch library.authorization {
        case .denied, .restricted:
            return "现在是「不允许」。到系统设置里打开相册权限就能开始。"
        case .limited:
            return "你只选了一部分照片。可以直接清理这些，也可以到系统设置里多选一些。"
        default:
            return "打开相册权限才能开始清理。照片不会上传，也不会被立刻删除。"
        }
    }
}

// MARK: - limited 授权提示条（v9-7）

/// 只授权了部分照片时，顶栏下面挂一条：说清"现在只有 N 张"，并给"选更多"的入口。
/// 刻意不做成 toast/弹窗：这是一个持续存在的状态，不是一次性事件。
struct LimitedAccessBar: View {

    let count: Int
    let onPickMore: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.badge.checkmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
            Text("只授权了 \(count) 张照片")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
            Spacer(minLength: 6)
            Button(action: onPickMore) {
                Text("选更多")
                    .font(.system(size: 11.5, weight: .demo(css: 700)))
                    .foregroundStyle(Tune.c(Tune.Chrome.txt))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(PressScaleStyle(scale: Tune.Chrome.Button.ghostPressScale))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.05))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(Tune.Chrome.lineAlpha))
                .frame(height: 1)
        }
    }
}

// MARK: - 轻提示（比 toast 更轻、更短、在顶部）

struct HintPill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.black.opacity(0.62)))
    }
}

// MARK: - 离线空态

/// 没网、而且手上这些照片本机都没有副本时的空态。
/// 文案只说用户能理解的事：为什么停下、已经做的不会丢、什么时候回来。
struct OfflineEmptyView: View {

    let onRetry: () -> Void

    var body: some View {
        // 铺一层不透明底：这个空态可能盖在还没散场的牌堆上，
        // 顺手把底下的手势吃掉，避免用户滑到一张根本显示不出来的卡
        //
        // v15 ①：只往**下**铺（`edges: .bottom`）。原来是整屏 `ignoresSafeArea()`，
        // 它会连顶栏一起盖住并吃掉点击 —— 没网时用户既走不掉、也点不开待删清单去确认
        // 已经标好的那些照片，那就真成了死界面。现在顶栏四个控件照常可用。
        ZStack {
            Color.black.opacity(0.9)
                .ignoresSafeArea(edges: .bottom)
                .contentShape(Rectangle())
                .onTapGesture {}
            content
        }
    }

    private var content: some View {
        VStack(spacing: 12) {
            Image(systemName: "icloud.slash")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text("现在连不上网络")
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(.white)
            Text("接下来这些照片还在 iCloud 上，没联网就看不了。\n有网了再回来接着清，标记过的都还在。")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 26)
            Button(action: onRetry) {
                Text("再试一次")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
    }
}

// MARK: - v13 红线：三种"没有高清就没有牌"的处境

/// 正在为这一组取高清图。
///
/// 出现条件很窄：手上一张牌都没有、闸口还在跑。实测 Wi-Fi 下本地即得 P50 19ms、
/// 联网 P50 262ms，所以它通常一闪而过；只有弱网才会真的停留几百毫秒。
/// 与其在那几百毫秒里给用户一张糊图让他做删除决策，不如老实说"在取原图"。
struct DealPreparingView: View {
    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .tint(.white)
                .scaleEffect(1.1)
            Text("正在取原图…")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}

/// **达标池耗尽**的终局页。
///
/// 和 `OfflineEmptyView`（完全没网）、"相册里的照片都过完了"（真见底）都不一样：
/// 这里的事实是「照片还有，但当前网络取不回它们的原图」。
///
/// v15 ①：出口只剩**一个** —— 连上 Wi-Fi 继续。原来那颗「仅凭缩略图继续」删掉了：
/// 产品口径已经收成"给用户看的图必须是高清"，留一颗能按掉红线的按钮就是自相矛盾。
/// 这一页本身就是"没有死界面"的保证：它有明确的原因、明确的出路，且网络一恢复
/// （`SessionStore.reachabilityChanged`）会自动补牌，不用用户再点。
struct HiQualStalledView: View {

    let pendingCount: Int
    let onRetry: () -> Void

    var body: some View {
        ZStack {
            // 盖住底下还没散场的牌堆，并吃掉手势：这时候滑动没有任何意义。
            // v15 ①：只往下铺 —— 顶栏（待删清单 / 设置 / 撤销）必须留给用户，
            // 否则深库 + 没网就把人锁在这一页上了。
            Color.black.opacity(0.92)
                .ignoresSafeArea(edges: .bottom)
                .contentShape(Rectangle())
                .onTapGesture {}
            content
        }
    }

    private var content: some View {
        VStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text("这些照片的原图还在 iCloud 上")
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(.white)
            Text("这一组还有 \(pendingCount) 张原图在 iCloud，当前网络取不回。\n没有原图看不清细节，也就没法判断该不该删 —— 这些照片先给你留着，一张都没算你划过。")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 26)

            VStack(spacing: 9) {
                Button(action: onRetry) {
                    Text("连上 Wi-Fi 后继续")
                        .font(.system(size: 14, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
    }
}
