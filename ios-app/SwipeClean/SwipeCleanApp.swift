//
//  SwipeCleanApp.swift
//  入口 —— 只做三件事：建状态、预热音频 / 触感 / 素材、把 RootView 挂上去
//
//  预热很重要：AVAudioEngine 第一次 start 有 ~100ms 的启动开销，
//  CHHapticEngine 第一次 start 也要几十毫秒 —— 都不能压在用户第一次滑动那一帧上。
//  来源: app.js:1546-1560（Demo 在启动时预解码所有 wav 并预热 AudioContext）
//

import SwiftUI

@main
struct SwipeCleanApp: App {

    @StateObject private var settings: SettingsStore
    @StateObject private var session: SessionStore

    init() {
        // v17-19：`BGTaskScheduler.register` 必须在 App 启动完成之前调用，晚一步系统直接抛异常。
        // 它只是把 handler 挂上，不代表系统会唤起（要不要唤、什么时候唤全由系统决定），
        // 所以 UI 里一个字都不提后台（用户 15:57：「可以加 BGProcessingTask，但是不需要写文案」）。
        DownloadWarmer.registerBackgroundTask()
        // 进度记录必须在第一次发牌之前就进内存，否则会先发一组"滑过的"再被换掉
        ProgressStore.shared.load()
        NetworkReachability.shared.start()
        let settingsStore = SettingsStore()
        _settings = StateObject(wrappedValue: settingsStore)
        _session = StateObject(wrappedValue: SessionStore(settings: settingsStore))
        // v9：示例图片模式的用户入口已经撤掉（原来是设置页的「示例图片模式」开关）。
        // 这里只剩 DEBUG 取色探针一条路：`UIProbe.forceSample` 在 Release 恒为 false，
        // 所以正式包永远走真实相册的授权路径。
        PhotoLibraryService.shared.sampleMode = UIProbe.forceSample
        #if DEBUG
        // v14-13：心跳必须在 **init** 里就开，不能等 onAppear。
        // 锁屏/黑屏时 SwiftUI 根本不会 onAppear，那正是我们要区分的那种情况：
        // 「App 没进前台」和「App 崩了」在外部看起来一模一样，只有 init 期的心跳能分开。
        SCTrace.log("SC_HB init pid=\(ProcessInfo.processInfo.processIdentifier)"
                    + " mem=\(String(format: "%.1f", SCHeartbeat.footprintMB()))MB")
        DispatchQueue.main.async { SCHeartbeat.startIfRequested() }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView(settings: settings, session: session)
                .statusBarHidden(false)
                .onAppear { warmUp() }
        }
    }

    /// 预热：音频引擎 + 所有 wav 解码 + 触感引擎 + 相册第一批
    private func warmUp() {
        ProgressStore.shared.load()
        NetworkReachability.shared.start()
        SerialSyllableScheduler.shared.prepare()
        HapticsService.shared.prepare()
        PerfMonitor.shared.start()
        if PhotoLibraryService.shared.hasLibraryAccess || PhotoLibraryService.shared.sampleMode {
            PhotoLibraryService.shared.reload()
        }
        #if DEBUG
        // v12-A 诊断：只有带 `SC_PROBE_IMG=<N>` 启动时才跑（见 Album/ImageProbe.swift）
        SCImageProbe.runIfRequested()
        // v13 决策数据：只有带 `SC_LATENCY=<N>` 启动时才跑，量「高清图什么时候到」
        //（见 Album/HiQualLatencyProbe.swift；纯测量，不碰发牌与展示）
        SCHiQualLatencyProbe.runIfRequested()
        // v17 决策数据：只有带 `SC_DLPIN=pick:N|dl|verify` 启动时才跑，
        // 量「让系统把原图下载到本机之后，杀进程 + 断网还留不留得住」
        //（见 Album/DownloadPinProbe.swift；只读 + 触发下载，不碰发牌、不删照片）
        SCDownloadPinProbe.runIfRequested()
        #endif
    }
}
