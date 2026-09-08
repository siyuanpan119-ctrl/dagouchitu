//
//  SettingsSheetView.swift
//  设置 —— 对应 Demo 的 #sheet-settings（app.js:1440-1530 音包 / 震动 / 分组上限）
//
//  v7 视觉对齐（A53–A58）：
//    · A53 音包 / 震动 / 排序从"纵向整行列表"改成 Demo 的 **chips 三列网格**
//      （`.chips-wrap`：容器 padding 8 / radius 12 / rgba(0,0,0,.28) / 1px 描边；
//       chip 每行 3 个、最小高 38、radius 10、标题 11px + 副标题 9px）
//    · A54 选中态 = 品牌渐变底 + 1.5px 亮描边 + 外发光 + 右上角 9pt「✓」
//    · A55 分组按 `.grp` 结构：上分隔线 + 12px 上下留白 + `12px/700/txt-2` 标题 + `10.5px/txt-3` 子标题
//    · A56 补独立通栏「试听」按钮（`.btn-try-side`，38 高 / 12.5pt / 底 .07）
//    · A57 滑杆改成 Demo 的一行式：label 72 + 轨道 4 + 20×20 白圆滑块 + 右侧数值 34
//    · A58 chip 按下 `scale(.95)`
//
//  以下几项是 iOS 侧独有（文档里的 C 类）：排序方式、重置浏览进度、全局震动强度。
//
//  v9 设置页做减法（用户口径）：
//    · 音效 / 震动 chip **只保留名称**，副标题（「节奏包 / 单音」、`summaryLine` 的
//      "点 ×2 间隔 46ms · 强 95% · 锐 82%"）全部删掉 —— 那是调参读数，不是产品文案。
//    · 「震动强度」不再单独成块，并进「删除反馈 › 震动」这一区。
//    · 「示例图片模式」整块删除（含 SettingsStore.sampleMode 与权限页那颗按钮）。
//

import SwiftUI

struct SettingsSheetView: View {

    @ObservedObject var settings: SettingsStore
    @ObservedObject var session: SessionStore
    /// 排序方式与浏览进度都存在这里（不在 UserDefaults），设置页直接观察它
    @ObservedObject private var progress = ProgressStore.shared
    let onClose: () -> Void

    @State private var pendingGroupSize: Double = 10
    @State private var showResetConfirm = false
    /// 隐私政策整屏（上架必需的 App 内入口）
    @State private var showPrivacy = false

    /// 分组上限的可选区间（来源: Tune.Session.groupSizeRange）
    private var groupSizeRange: ClosedRange<Double> {
        Double(Tune.Session.groupSizeRange.lowerBound)...Double(Tune.Session.groupSizeRange.upperBound)
    }

    /// 滚动区的高度上限 = Demo 的面板 92% 上限（styles.css:506）减去面板自己的固定装饰。
    ///
    /// 逐项对着 Demo 的盒子算，不给"差不多"的估值：
    ///   grip(5 + 上 6 + 下 14) + 标题行(17 × 1.3 + margin-bottom 6) + 底部内边距 max(20, safe-bottom)
    private func scrollMaxHeight(_ proxy: GeometryProxy) -> CGFloat {
        let chrome = Tune.Sheet.gripSize.height
            + Tune.Sheet.gripMarginTop + Tune.Sheet.gripMarginBottom
            + Tune.Sheet.headTitleFontSize * 1.3 + Tune.Sheet.headMarginBottom
            + max(Tune.Sheet.panelPaddingBottomMin, proxy.safeAreaInsets.bottom)
        return max(200, proxy.size.height * Tune.Sheet.panelMaxHeightRatio - chrome)
    }

    var body: some View {
        GeometryReader { proxy in
            SheetContainer(title: "设置", onClose: onClose) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {

                        // ---- 删除反馈：音效 / 震动 chips + 强度 + 试听（A53/A56/A57）----
                        SettingsGroup("音效与震动", isFirst: true) {
                            SubTitle("音效")
                            ChipsWrap {
                                ForEach(SoundLibrary.packs) { pack in
                                    // v9：chip 只留名称。原来副标题是「节奏包 / 单音」，
                                    // 那是实现分类（SoundPack.Kind），对用户没有意义。
                                    ChipView(title: pack.name,
                                             selected: settings.packID == pack.id) {
                                        settings.packID = pack.id
                                        RhythmEngine.shared.preview(pack: pack)
                                    }
                                }
                            }

                            // v2：连击**不再替换**预设，只在预设上叠加（多一记脉冲 / 更强 / 更锐）。
                            // v1 是"连击 ≥2 直接换成 COMBO_HAPTIC"，而实战里连击几乎一直 ≥2，
                            // 于是用户选的预设永远不生效 —— 这就是"震动预设没区别"的头号根因。
                            SubTitle("震动")
                            ChipsWrap {
                                ForEach(HapticsService.shared.availableRecipes) { r in
                                    // v9：chip 只留名称。原来副标题是 `HapticRecipe.summaryLine`，
                                    // 长这样：「点 ×2 间隔 46ms · 强 95% · 锐 82%」——
                                    // 那是调参面板的读数，不是给用户看的。
                                    ChipView(title: r.name,
                                             selected: settings.hapticKey == r.key) {
                                        settings.hapticKey = r.key
                                        HapticsService.shared.presetKey = r.key
                                        // 试触走**和实际删除完全相同**的渲染路径，
                                        // 否则"设置里试的"和"玩到的"是两回事，调不准。
                                        HapticsService.shared.preview(r)
                                    }
                                }
                            }

                            // v9：「震动强度」原本是一个独立分组，用户要求并进「震动」这一区 ——
                            // 它本来就是震动的一个属性，单独成块只会让设置页更长。
                            DemoSliderRow(label: "震动强度",
                                          value: Binding(get: { settings.power },
                                                         set: { settings.power = $0 }),
                                          range: 0...1,
                                          step: 0.01,
                                          valueText: "\(Int(settings.power * 100))%") { _ in
                                HapticsService.shared.preview(HapticsService.shared.currentRecipe)
                            }

                            // A56：Demo 有一枚独立的通栏「试听」按钮，入口比"点选项才会响"好找得多
                            TryButton(title: "试听") {
                                if let pack = SoundLibrary.packs.first(where: { $0.id == settings.packID }) {
                                    RhythmEngine.shared.preview(pack: pack)
                                }
                                HapticsService.shared.preview(HapticsService.shared.currentRecipe)
                            }
                        }

                        // ---- 每次清理多少张（A57）----
                        // v15 ③：分组标题原来叫「分组上限」—— "分组"是代码里的说法（group/groupSize），
                        // 用户看到的其实是"滑几张之后一起确认删除"。
                        SettingsGroup("每次清理多少张") {
                            DemoSliderRow(label: "张数",
                                          value: $pendingGroupSize,
                                          range: groupSizeRange,
                                          step: 1,
                                          valueText: "\(Int(pendingGroupSize))") { _ in
                                let value = Int(pendingGroupSize)
                                guard value != settings.groupSize else { return }
                                settings.groupSize = value
                                session.groupSizeChanged()
                            }
                            // v15 ③：原来这里是「改完立即换一组」—— 那是在描述实现动作，
                            // 而且改完本来就有 toast「已换成一组 N 张」说清楚了。
                            // 换成真正解答"这个设置是干什么的"的一句话。
                            GroupNote("每滑完这么多张，就一起确认删除一次")
                        }

                        // ---- v17-9 · 没网也能滑的照片（本机已有多少 / 还只在 iCloud 上多少）----
                        // 位置按 PLAN §A.2：排在「每次清理多少张」之后、「照片顺序」之前 ——
                        // 它和"这次能滑多少"是同一类事。
                        //
                        // 布局口径（v15 ④ 的教训）：这一组**只是 ScrollView 里多出来的内容**，
                        // 滚动区的高度算法（`scrollMaxHeight` 逐项扣 chrome + 92% + `.clipped()`）
                        // 一个字都没动，也**没有**引入任何新的 `GeometryReader`；
                        // 复用的是现成的 `SettingsGroup` / `TryButton` / `GroupNote`，
                        // 字号/间距全部走 `Tune.Chrome.Settings` 的原值。
                        OfflineStockGroup(session: session)

                        // ---- 排序方式（C 类；改成同一套 chips 呈现）----
                        SettingsGroup("照片顺序") {
                            ChipsWrap {
                                ForEach(PhotoSortMode.allCases, id: \.rawValue) { mode in
                                    ChipView(title: mode.title,
                                             selected: progress.sortMode == mode) {
                                        guard mode != progress.sortMode else { return }
                                        session.sortModeChanged(mode)
                                    }
                                }
                            }
                            // v15 ③：删掉「改完立即换一组」。换顺序后会立刻重新发一组，
                            // 这件事由 toast「已按「…」重新排过了」当场说明，不必再写一条实现说明。
                        }

                        // ---- 重新开始（C 类）----
                        // v15 ③：「重置浏览进度」是工程说法（reset progress）。
                        // 用户关心的只有一件事：滑过的照片能不能再看一遍。
                        SettingsGroup("重新开始") {
                            TryButton(title: "让滑过的照片重新出现", tint: Tune.c(Tune.Chrome.delL)) {
                                showResetConfirm = true
                            }
                            GroupNote("之前滑过的照片会重新出现，不会删除任何照片")
                        }

                        // v9：「示例图片模式」整块删掉（用户要求去掉"预览模式"和它的开关）。
                        // 它原本是开发期没相册权限也能跑的兜底；入口撤掉后，示例模式只剩
                        // DEBUG 取色探针 `UIProbe.forceSample` 一条路，正常授权路径不受影响。

                        #if DEBUG
                        // ---- v14 · 任务一：断网自测入口（**只在 DEBUG 构建里存在**）----
                        // 红线只在"本机没有高清副本"时触发，而游标附近的照片本机基本都有高清，
                        // 所以开飞行模式也测不到。这颗按钮把游标推到相册深处（每次随机换一段），
                        // 配合飞行模式就能自己看到终局页 / 首屏询问。不删照片、不清历史记录。
                        SettingsGroup("调试 · 断网自测（DEBUG）") {
                            TryButton(title: "跳到深库冷区") {
                                session.debugJumpToColdZone(index: nil)
                                onClose()
                            }
                            GroupNote("把游标推到相册深处（本机通常没有高清副本的那一段）；"
                                      + "先开飞行模式再点，就能看到「取不回原图」的终局页。不会删除任何照片")
                        }
                        #endif

                        // ---- 关于（上架必需：App 内要能读到隐私政策）----
                        SettingsGroup("关于") {
                            TryButton(title: "隐私政策") { showPrivacy = true }
                            GroupNote("不联网、不上传照片、不要账号。全文在这里。")
                        }
                    }
                }
                // v15 ④ 根因修复：这里原来是 `proxy.size.height * 0.92 - 120` ——
                // 那个 120 是拍脑袋估的"grip + 标题 + 底部"，而 `proxy` 量到的又是
                // **安全区之内**的高度（不是屏高）。两个误差叠起来，滚动区的下边界实测
                // 落在 851pt，而面板内容盒只到 840pt（见 handoff/v15-verify/shot-settings-diag.png
                // 里的青色框）—— 滚动区比面板能容纳的还高，于是最后一组（照片顺序）被切掉、
                // 够不到，同时有一行内容（张数 + 说明）被画到**面板之外**、盖在舞台上，
                // 这就是用户看到的"滑杆遮挡文字和按钮"。
                // 改法：reserve 逐项对着 Demo 的盒子算（与 TrashSheetView.stickyReserve 同一套
                // 算法），并用**真实**底部安全区；上限比例用 Demo 真值 92%（styles.css:506）。
                .frame(maxHeight: scrollMaxHeight(proxy))
                // 保险：即使将来某个机型把上面这笔算术又算出几 pt 的偏差，
                // 内容也绝不允许画到滚动区之外去盖别的控件。`.clipped()` 不改变布局。
                .clipped()
                .onAppear { pendingGroupSize = Double(settings.groupSize) }
                // 二次确认：这个动作会让几百张滑过的照片重新回来，不能一点就生效
                .confirmationDialog("要重新开始浏览吗？",
                                    isPresented: $showResetConfirm,
                                    titleVisibility: .visible) {
                    Button("重新开始", role: .destructive) {
                        session.resetBrowsingProgress()
                        onClose()
                    }
                    Button("先不用", role: .cancel) {}
                } message: {
                    Text("滑过的照片会重新出现，待删清单会清空。不会删除任何照片。")
                }
                // 隐私政策用系统 sheet 盖上来：它比自绘半层更适合"一屏长文"，
                // 而且下拉关闭是用户已经会的手势，不用再教一遍。
                .sheet(isPresented: $showPrivacy) {
                    PrivacyPolicyView { showPrivacy = false }
                }
            }
        }
    }
}

// MARK: - 分组（A55）

/// `.grp { padding: 12px 0; border-top: 1px solid var(--line) }`（首个分组无上边线）
/// `.grp-title { 12px / 700 / --txt-2 / letter-spacing .04em / margin-bottom 11 }`
private struct SettingsGroup<Content: View>: View {

    let title: String
    var isFirst: Bool = false
    @ViewBuilder var content: () -> Content

    private typealias S = Tune.Chrome.Settings

    init(_ title: String, isFirst: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.isFirst = isFirst
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isFirst {
                Rectangle()
                    .fill(Color.white.opacity(Tune.Chrome.lineAlpha))
                    .frame(height: 1)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: S.groupTitleFontSize, weight: .demo(css: 700)))
                    .kerning(S.groupTitleFontSize * S.groupTitleLetterSpacing)
                    .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
                    .padding(.bottom, S.groupTitleMarginBottom)
                content()
            }
            .padding(.vertical, S.groupPaddingV)
        }
    }
}

/// `.side-sub { font-size: 10.5px; color: var(--txt-3); margin: 10px 0 6px; letter-spacing: .04em }`
private struct SubTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    private typealias S = Tune.Chrome.Settings
    var body: some View {
        Text(text)
            .font(.system(size: S.subTitleFontSize, weight: .regular))
            .kerning(S.subTitleFontSize * S.groupTitleLetterSpacing)
            .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt3Alpha))
            .padding(.top, S.subTitleMarginTop)
            .padding(.bottom, S.subTitleMarginBottom)
    }
}

/// `.grp-note { font-size: 10.5px; line-height: 1.65; color: var(--txt-3); margin: 9px 0 0 }`
private struct GroupNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    private typealias S = Tune.Chrome.Settings
    var body: some View {
        Text(text)
            .font(.system(size: S.subTitleFontSize, weight: .regular))
            .lineSpacing(S.subTitleFontSize * 0.65)
            .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt3Alpha))
            .padding(.top, 9)
    }
}

// MARK: - v17-9 「没网也能滑的照片」（本机已有多少 / 还只在 iCloud 上多少 / 多下载一些）

/// 这一组只回答用户的三个问题：**这台手机上现在有多少张能滑、还有多少张只在云上、
/// 能不能多下一些下来**。
///
/// **刻意不展示**的工程读数（PLAN §2.2）：命中率、抽样张数、并发路数、字节数、
/// "预取窗口"、`PixelFit` 比值、组数 —— 一个都不上屏，它们只进 `SC_WARM` / `SC_EST` 日志。
///
/// 两个数都是**抽样估算**（`LocalHiQualEstimator`：全库等间距 200 张，判定与红线闸口
/// 完全同口径），95% 置信区间 ±6% → 所以只报到百位，并且每一处都写「大约」。
///
/// 布局：只用现成的 `SettingsGroup` / `TryButton` + 两行文字，
/// **不引入 `GeometryReader`**（v15 ④ 那个"滑杆遮挡文字"就是 GeometryReader 参与布局造成的），
/// 字号与间距全部取 `Tune.Chrome.Settings` 的原值，一个视觉常量都没新造。
///
/// ## v17-18 用户逐条否掉的东西（2026-09-04 15:57，别加回来）
///
/// 用户原话「确认框、下载中进度、暂停/恢复的文案完全不像人话」+「不需要告诉用户
/// 要下载多少张，下载多少分钟，用户点击之后直接开始下载就行，不要弹窗」+「不需要说明行」：
///
///   · **确认框整个删掉** —— 点按钮 = 立即开始下载；
///   · **不报分母、不报剩余时间、不报 MB** —— 只报"已经下好 N 张"（这是事实，不是估算）；
///   · **说明行（`GroupNote`）删掉** —— 那段"照片存进系统相册、App 不复制不上传、
///     空间不够系统可能收回"是写给我自己的免责声明，不是用户要看的；
///   · **一个字都不提后台**（v17-19 加了 `BGProcessingTask`，但用户明确说不要写文案）——
///     系统给不给后台时间不由我们决定，写了就是许愿。
private struct OfflineStockGroup: View {

    @ObservedObject var session: SessionStore
    @ObservedObject private var warmer = DownloadWarmer.shared
    @ObservedObject private var estimator = LocalHiQualEstimator.shared

    var body: some View {
        SettingsGroup("没网也能滑的照片") {
            headline
            actionRow
        }
        .onAppear {
            // 抽样只在用户进这一页时才跑（绝不在冷启动首屏跑）；先显示上次的数、后台悄悄刷新
            estimator.refreshIfNeeded()
            // 让位规则：手上有牌在发 / 组末确认页开着 / 正在放释放演出 → 下载降到 1 路
            warmer.attachBusyProbe { [weak session] in
                guard let s = session else { return false }
                return s.dealPreparing || s.gateOpen || s.releasing
            }
        }
    }

    // MARK: 两行"大约"（只在没在下载的时候显示，下载中那两行让给状态）

    @ViewBuilder private var headline: some View {
        if showsEstimate {
            if let e = estimator.estimate {
                StockRow(label: "这台手机上已有清晰照片", value: "大约 \(Self.grouped(e.onDeviceRounded)) 张")
                StockRow(label: "还只在 iCloud 上的", value: "大约 \(Self.grouped(e.cloudOnlyRounded)) 张")
            } else {
                // 从来没算过：只说在算，**不显示假数字**
                StatusRow(main: "正在看看有多少张在手机上…", sub: "")
            }
        }
    }

    private var showsEstimate: Bool {
        switch warmer.phase {
        case .idle, .finished, .nothingToDo: return true
        default: return false
        }
    }

    private static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    // MARK: 状态 + 按钮

    @ViewBuilder private var actionRow: some View {
        let s = status
        if !s.main.isEmpty { StatusRow(main: s.main, sub: s.sub) }
        buttons
    }

    /// 每一句都只说用户关心的事：**下好了几张、现在能不能接着下、要不要他做点什么**。
    /// 张数只报"已经下好多少"（用户 15:57：「可以显示已经下好多少张」）——
    /// 不报分母、不报还剩几分钟、不报 MB（那些是估算，v17-17 已经整套下线）。
    private var status: (main: String, sub: String) {
        let n = warmer.done
        switch warmer.phase {
        case .idle:
            return ("", "")
        case .running:
            return (n > 0 ? "正在下载照片…已经下好 \(n) 张" : "正在下载照片…",
                    "可以先去滑照片，下载会继续")
        case .paused(let reason):
            let head = n > 0 ? "已经下好 \(n) 张" : "还没下好照片"
            switch reason {
            case .user:
                return (head, "暂停了，随时可以继续")
            case .offline:
                return (head, "现在没网，等有网了会自己接着下")
            case .lowSpace:
                return (head, "手机空间快满了，清一清再来下")
            case .background, .failures:
                // 后台宽限期到点、或者连着取不回来 —— 都不解释原因，
                // 用户能做的动作是同一个：回来点一下继续。
                return (head, "先停下了，随时可以继续")
            }
        case .finished:
            return ("下好了 \(n) 张，这些照片没网也能看", "")
        case .nothingToDo:
            return ("接下来这一段照片都在手机上了", "没网也能看")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch warmer.phase {
        case .running:
            TryButton(title: "暂停下载") { warmer.pauseByUser() }
        case .paused:
            TryButton(title: "继续下载") { warmer.resume() }
        default:
            // v17-17：点下去**直接开始下**，没有确认框、也没有"正在计算"这一档
            TryButton(title: startTitle) { warmer.start() }
        }
    }

    private var startTitle: String {
        warmer.doneTotal > 0 ? "再下一批到手机" : "多下载一些到手机"
    }
}

/// 一行状态：主行用 `.row` 的字号（12.5 / txt-2），副行沿用 `.grp-note`（10.5 / txt-3）
private struct StatusRow: View {
    let main: String
    let sub: String
    private typealias S = Tune.Chrome.Settings
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(main)
                .font(.system(size: S.rowFontSize, weight: .regular))
                .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
                .padding(.top, S.rowMarginTop)
            if !sub.isEmpty { GroupNote(sub) }
        }
    }
}

/// 「标签 …… 大约 N 张」一行。左标签用 `.row` 的 label 口径，右数值稍亮一点。
private struct StockRow: View {
    let label: String
    let value: String
    private typealias S = Tune.Chrome.Settings
    var body: some View {
        HStack(spacing: S.rowGap) {
            Text(label)
                .font(.system(size: S.rowFontSize, weight: .regular))
                .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
            Spacer(minLength: S.rowGap)
            Text(value)
                .font(.system(size: S.rowFontSize, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(Tune.c(Tune.Chrome.txt))
        }
        .padding(.top, S.rowMarginTop)
    }
}

// MARK: - chips（A53/A54/A58）

/// `.chips-wrap`：容器 `padding 8 / radius 12 / rgba(0,0,0,.28) / 1px --line`，
/// 内部 chip **每行 3 个**（`flex: 0 1 calc(33.333% - 4px)`），gap 6。
/// SwiftUI 里用 `LazyVGrid(3 × .flexible)` 表达"每行 3 个 + 自动换行"最直白。
private struct ChipsWrap<Content: View>: View {

    @ViewBuilder var content: () -> Content

    private typealias S = Tune.Chrome.Settings

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: S.chipGap), count: S.chipsPerRow)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: S.chipGap) { content() }
            .padding(S.chipsWrapPadding)
            .background(
                RoundedRectangle(cornerRadius: S.chipsWrapCornerRadius, style: .continuous)
                    .fill(Color.black.opacity(S.chipsWrapFillAlpha))
            )
            .overlay(
                RoundedRectangle(cornerRadius: S.chipsWrapCornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(Tune.Chrome.lineAlpha), lineWidth: 1)
            )
    }
}

/// `.chip`：`min-height 38` / `radius 10` / 底 `rgba(255,255,255,.055)` / `1px --line`，
/// 标题 `11px`（`chips-wrap > .chip b`），文字居中、可折行。
/// 选中态（A54）：`linear-gradient(120deg, hsla(268,88%,66%,.3), hsla(196,96%,58%,.18))`
///   + `1.5px hsla(268,88%,76%,.6)` + `0 6px 20px -8px hsla(268,88%,66%,.8)` + 右上角 9px「✓」，
///   并且 padding 从 `6×7` 收成 `5×6`（描边变粗 0.5，盒子尺寸保持不变）。
///
/// v9：chip 不再有副标题 —— 音效/震动的副标题是实现读数（「节奏包」「点 ×2 间隔 46ms…」），
/// 排序方式的副标题也被并进名字里了。副标题这条渲染分支和字段一起删掉，不留只写不读的东西。
private struct ChipView: View {

    let title: String
    let selected: Bool
    let action: () -> Void

    private typealias S = Tune.Chrome.Settings

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: S.chipFontSize, weight: .demo(css: 600)))
                .foregroundStyle(Tune.c(Tune.Chrome.txt))
                .multilineTextAlignment(.center)
                .lineSpacing(S.chipFontSize * 0.24)
                .frame(maxWidth: .infinity)
                .padding(.vertical, selected ? S.chipSelectedPaddingV : S.chipPaddingV)
                .padding(.horizontal, selected ? S.chipSelectedPaddingH : S.chipPaddingH)
                .frame(minHeight: S.chipMinHeight)
                .background(background)
                .overlay(border)
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Text("✓")
                            .font(.system(size: S.chipCheckFontSize, weight: .bold))
                            .foregroundStyle(.white.opacity(S.chipCheckOpacity))
                            .padding(.top, S.chipCheckTop)
                            .padding(.trailing, S.chipCheckRight)
                    }
                }
        }
        .buttonStyle(PressScaleStyle(scale: S.chipPressScale))
    }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: S.chipCornerRadius, style: .continuous)
        if selected {
            shape
                .fill(LinearGradient(colors: [Tune.c(Tune.Chrome.brand).opacity(S.chipSelectedFromAlpha),
                                              Tune.c(Tune.Chrome.brand2).opacity(S.chipSelectedToAlpha)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: Tune.c(Tune.Chrome.brand).opacity(S.chipSelectedGlowAlpha),
                        radius: S.chipSelectedGlowRadius, y: S.chipSelectedGlowOffsetY)
        } else {
            shape.fill(Color.white.opacity(S.chipFillAlpha))
        }
    }

    private var border: some View {
        RoundedRectangle(cornerRadius: S.chipCornerRadius, style: .continuous)
            .strokeBorder(selected ? Tune.c(S.chipSelectedBorder)
                                   : Color.white.opacity(Tune.Chrome.lineAlpha),
                          lineWidth: selected ? S.chipSelectedBorderWidth : 1)
    }
}

/// `.btn-try-side`：通栏 / 高 38 / `12.5px` / 底 `rgba(255,255,255,.07)` / `radius 15` / 上边距 12
private struct TryButton: View {

    let title: String
    var tint: Color = Color.white.opacity(Tune.Chrome.Button.ghostTextAlpha)
    let action: () -> Void

    private typealias S = Tune.Chrome.Settings

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: S.tryButtonFontSize, weight: .demo(css: 600)))
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity)
                .frame(height: S.tryButtonHeight)
                .background(
                    RoundedRectangle(cornerRadius: S.tryButtonCornerRadius, style: .continuous)
                        .fill(Color.white.opacity(S.tryButtonFillAlpha))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: S.tryButtonCornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(Tune.Chrome.lineAlpha), lineWidth: 1)
                )
        }
        .buttonStyle(PressScaleStyle(scale: Tune.Chrome.Button.ghostPressScale))
        .padding(.top, S.tryButtonMarginTop)
    }
}

// MARK: - 滑杆行（A57）

/// `.row { display:flex; gap:12px; margin-top:11px }`
///   `label { width:72; font-size:12.5; color:--txt-2 }`
///   轨道 `height 4 / radius 3 / rgba(255,255,255,.16)`
///   滑块 `20×20 白圆 + 0 3px 10px rgba(0,0,0,.6)`
///   `.val { width:34; font-size:11.5; color:--txt-3; text-align:right; tabular-nums }`
///
/// 没有用系统 `Slider`：系统滑块的尺寸/阴影/轨道高度都改不动，
/// 而这一行的比例（72 / 弹性 / 34）恰恰是 Demo 里最容易一眼看出差别的地方。
///
/// v15 ④ 布局 bug 修复（用户报「设置页的滑杆遮挡文字和按钮」）：
/// 老版本把 `GeometryReader` **直接摆进 HStack 参与布局**（外面套 `.frame(height: 20)`
/// 来兜住它的贪心高度）。GeometryReader 没有自身理想尺寸，在 `ScrollView` 的内容里
/// 会拿到"一整屏"的提议再被外层 frame 反向压回来 —— 这一轮反复让这一行的高度/位置
/// 在两次布局里不一致，实测表现就是滑杆所在那一行的文字（「张数」）和说明被**多画了一份**、
/// 落在面板之外的错位置上（见 shot-settings-before.png 顶部），同时面板底部内容被截掉。
///
/// 修法：GeometryReader 退出布局链 —— 只用它当 `.background` 量宽度（背景层的尺寸由
/// 父视图决定，不反向影响父视图），行高由 20pt 滑块自己决定。
/// **一个视觉数值都没改**：轨道 4 / 圆角 3 / 滑块 20 / 阴影 / label 72 / 数值 34 / 行距 11
/// 全部还是 `Tune.Chrome.Settings` 里的原值。
private struct DemoSliderRow: View {

    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueText: String
    let onCommit: (Double) -> Void

    private typealias S = Tune.Chrome.Settings

    /// 轨道实测宽度（只由背景层回填，不参与布局）
    @State private var trackWidth: CGFloat = 0

    private var usable: CGFloat { max(1, trackWidth - S.sliderThumbSize) }
    private var fraction: Double {
        (value - range.lowerBound) / max(0.0001, range.upperBound - range.lowerBound)
    }

    var body: some View {
        HStack(spacing: S.rowGap) {
            Text(label)
                .font(.system(size: S.rowFontSize, weight: .regular))
                .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
                .frame(width: S.rowLabelWidth, alignment: .leading)

            slider

            Text(valueText)
                .font(.system(size: S.rowValueFontSize, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt3Alpha))
                .frame(width: S.rowValueWidth, alignment: .trailing)
        }
        .padding(.top, S.rowMarginTop)
    }

    private var slider: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: S.sliderTrackCornerRadius, style: .continuous)
                .fill(Color.white.opacity(S.sliderTrackAlpha))
                .frame(height: S.sliderTrackHeight)
            Circle()
                .fill(Color.white)
                .frame(width: S.sliderThumbSize, height: S.sliderThumbSize)
                .shadow(color: .black.opacity(S.sliderThumbShadowAlpha),
                        radius: S.sliderThumbShadowRadius, y: S.sliderThumbShadowOffsetY)
                .offset(x: CGFloat(fraction) * usable)
        }
        // 行高就是滑块高度：一个确定的 20pt，不再由 GeometryReader 的贪心尺寸决定
        .frame(height: S.sliderThumbSize)
        .frame(maxWidth: .infinity)
        // 背景层量宽度：它的尺寸由上面这个 frame 决定，**不会**反过来影响布局
        .background(TrackWidthReader { trackWidth = $0 })
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    update(x: g.location.x - S.sliderThumbSize / 2)
                }
                .onEnded { g in
                    update(x: g.location.x - S.sliderThumbSize / 2)
                    onCommit(value)
                }
        )
    }

    private func update(x: CGFloat) {
        let f = Double(max(0, min(1, x / usable)))
        let raw = range.lowerBound + f * (range.upperBound - range.lowerBound)
        // 按 step 量化，避免 1 张/1% 这种整数量在拖动中出现 9.997 这样的中间值
        let stepped = (raw / step).rounded() * step
        value = min(range.upperBound, max(range.lowerBound, stepped))
    }
}

/// 只读宽度的探针：放在 `.background` 里，尺寸完全由父视图决定，因此对布局零影响。
private struct TrackWidthReader: View {
    let onChange: (CGFloat) -> Void
    var body: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { onChange(geo.size.width) }
                .onChange(of: geo.size.width) { _, w in onChange(w) }
        }
    }
}
