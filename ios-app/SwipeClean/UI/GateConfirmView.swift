//
//  GateConfirmView.swift
//  组末「确认页」（全屏）—— 原型 gate-mockups/index.html 第三轮 · 变体 4（无切痕 + 无入场演出）
//
//  ## v3 为什么把 sheet 换成全屏
//
//  v2 的组末是个底部 sheet（`GateSheetView`，见 `git show v2-compiled:SwipeClean/UI/GateSheetView.swift`）：
//  只有"N 张滑完了 + 待删张数 + 预计释放 + 三个按钮"。用户在按下「提交删除」之前
//  **根本看不到到底是哪几张**要被删 —— 这一步本该是"删除前的最后一次核对"，却只给了个数字。
//
//  v3 换成全屏确认页，把这一组待删的照片全部铺出来逐张核对。原型第三轮定的方向：
//
//  1. 这一屏的主任务是**确认**，不是庆祝 → 网格真的可滚动，入场只有 260ms 淡入，没有任何演出；
//     落地后页面上**不存在任何运行中的动画**（无呼吸、无闪烁、无循环）。
//  2. **不用灰度表达待删**（灰了就看不清照片）→ 照片永远全彩、零 filter，
//     语义交给标准多选：**选中 = 会被删除，点一下取消选中**。
//
//  ## 与状态机的关系
//
//  "选中态"不是这个视图的局部状态，而就是"这张还在 `session.pending` 里"。
//  点一下取消选中 = 真的把它从待删清单里摘掉并放回本组牌堆（`SessionStore.gateToggle`）。
//  网格本身绑的是 `session.gateItems`（闸门升起那一帧的快照），所以取消选中的那张
//  会**留在原位**变成未选中态，而不是当场消失。
//
//  ## 同帧起跑
//
//  三连「叫叫叫」（0/110/190ms）在**松手那一刻**就按同一个 `FrameAnchor` 钉进了音频渲染管线，
//  `gateOpen = true` 由 `FrameSync` 排在那个锚点的 display link 回调里提交。
//  淡入由 `gateOpen` 触发（v4 之前是 `onAppear`），所以**画面淡入的第 0 帧就是三连的第一声**。
//  这里不需要（也不能）自己再排一次定时器去"对齐音效"。
//
//  为什么淡入不能再挂 `onAppear`：v4 起这个视图在**松手预热**那一刻就被挂进视图树了
//  （`session.gatePrewarm`，opacity 0、不吃手势），为的是把 ≈46ms 的首次构建从锚点帧上挪走。
//  onAppear 那时就跑了，比锚点早，挂在它上面淡入就等于提前露面。
//
//  静默结算（上滑跳过收尾 / 本组一张都没标记删除）走 `playQuietSettle`，绝不播三连音；
//  此时网格是空的，用本组最后一张虚化压暗当背景兜底，避免出现一整屏黑。
//

import SwiftUI

struct GateConfirmView: View {

    @ObservedObject var session: SessionStore
    /// 删除这 N 张（唯一真删入口，会弹系统批量删除确认）
    let onCommit: () -> Void
    /// 先不删，继续：换下一组，待删清单原样保留
    let onLater: () -> Void
    /// 回到本组再看看：不提交、不换组
    let onBack: () -> Void

    private typealias G = Tune.GateConfirm

    /// 入场淡入（变体 4 的唯一入场动画）
    @State private var appeared = false
    /// 正在退场（整页下移 240ms，动画结束后才真正提交状态）
    @State private var leaving = false
    /// 长按预览中的那张
    @State private var previewItem: PhotoItem?
    /// 按下缩放的那张
    @State private var pressedID: String?
    /// 刚刚长按过的那张 —— 松手后的那次 tap 要被吞掉（原型 `pd.long` 同款）
    @State private var longFiredID: String?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                background(size: geo.size)
                scrollArea
                topFade
                header
                bottomFade
                actions
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .offset(y: leaving ? geo.size.height : (appeared ? 0 : G.fadeInRise))
            .opacity(appeared ? 1 : 0)
            .overlay { preview }
        }
        .ignoresSafeArea()
        .onAppear {
            GateTiming.shared.noteGateAppear()
            // 预建挂载时 gateOpen 还是 false，什么都不做；真正露面由下面的 onChange 触发。
            // （「再看看」后重开走的是"视图已在树上、gateOpen 再次变 true"这条路。）
            if session.gateOpen { fadeIn() }
            PhotoLibraryService.shared.startCaching(items: session.gateItems,
                                                    targetSize: G.thumbTargetSize)
            #if DEBUG
            SCTrace.log("SC_UI gateMount open=\(session.gateOpen)"
                        + " prewarm=\(session.gatePrewarm) items=\(session.gateItems.count)")
            // 预建挂载时 gateOpen 还是 false、gateItems 可能还是空的，这时候开预览等于开在
            // 一个马上要被顶掉的实例上（v12 第一次跑就是这么空转的）。只在**真正露面**时才开。
            if session.gateOpen { sweepPreviewIfRequested() }
            #endif
        }
        .onChange(of: session.gateOpen) { _, open in
            if open { fadeIn() } else { appeared = false }
            #if DEBUG
            if open { sweepPreviewIfRequested() }
            #endif
        }
        .onDisappear {
            #if DEBUG
            SCTrace.log("SC_UI gateUnmount open=\(session.gateOpen)")
            #endif
            PhotoLibraryService.shared.stopCaching(items: session.gateItems,
                                                   targetSize: G.thumbTargetSize)
        }
    }

    #if DEBUG
    /// v12 真机自动验收（配合 `SC_SWEEP`）：确认页一露面就自己"长按"第一格开一次大图预览，
    /// 好让 `SC_THUMB preview` / `previewOrig` 这两条量化数据在没有 XCUITest 的真机上也能落到日志里。
    /// 节拍在 `SweepProbe`；这里只把"设置 previewItem（带原来的动画曲线）"交给它。
    private func sweepPreviewIfRequested() {
        SweepProbe.shared.openPreviewIfRequested(items: session.gateItems) { item in
            withAnimation(previewCurve) { previewItem = item }
        }
    }
    #endif

    /// 入场淡入：与三连「叫叫叫」的第一声同帧起跑（由 `gateOpen` 在锚点帧翻转触发）
    private func fadeIn() {
        guard !appeared else { return }
        withAnimation(.timingCurve(Double(G.fadeControl1.x), Double(G.fadeControl1.y),
                                   Double(G.fadeControl2.x), Double(G.fadeControl2.y),
                                   duration: G.fadeInMs / 1000)) {
            appeared = true
        }
    }

    // MARK: - 背景

    /// `.cf-page { background: radial-gradient(70% 42% at 50% 0%, hsla(268,80%,40%,.2), transparent 70%), #0a0b0f }`
    private func background(size: CGSize) -> some View {
        ZStack {
            Color(red: Tune.Chrome.appBg.r, green: Tune.Chrome.appBg.g, blue: Tune.Chrome.appBg.b)

            // 静默结算：网格空的时候只剩纯色 = 一整屏黑，用本组最后一张虚化压暗兜底
            if session.gateItems.isEmpty, let backdrop = session.gateBackdrop {
                GatePhotoView(item: backdrop, targetSize: G.previewTargetSize, kind: "backdrop")
                    .scaleEffect(G.backdropScale)          // 虚化会把边缘吃掉一圈，放大一点补回来
                    .blur(radius: G.backdropBlur)
                    .overlay(Color.black.opacity(G.backdropDim))
                    .clipped()
            }

            RadialGradient(
                colors: [
                    Color(red: G.glowColor.r, green: G.glowColor.g, blue: G.glowColor.b)
                        .opacity(G.glowAlpha),
                    .clear
                ],
                center: .top, startRadius: 0, endRadius: size.width * G.glowRadiusFraction
            )
        }
    }

    // MARK: - 顶部：grip + 标题 + 实时计数 + 全选

    /// `.cf-top { padding: 60px 20px 0 }`
    private var header: some View {
        VStack(spacing: 0) {
            Text("确认要删除的照片")
                .font(.system(size: G.titleSize, weight: .black))
                .tracking(G.titleTracking)
                .foregroundStyle(.white)

            countLine
                .padding(.top, G.countMarginTop)

            HStack(spacing: 8) {
                Spacer(minLength: 6)
                selectAllButton
            }
            .padding(.top, G.toolsMarginTop)
        }
        .padding(.top, G.padTop)
        .padding(.horizontal, G.padSide)
        .frame(maxWidth: .infinity)
    }

    /// 「N 张待删 · 约 XX MB」，随每次点击实时更新
    private var countLine: some View {
        let n = session.gateSelectedCount
        let strong = Font.system(size: G.countStrongSize, weight: .heavy)
        let del = Color(red: Tune.Chrome.delL.r, green: Tune.Chrome.delL.g, blue: Tune.Chrome.delL.b)
        let base = Font.system(size: G.countSize, weight: .medium)

        return (
            Text("\(n)").font(strong).foregroundColor(del)
            + Text(" 张待删 · 约 ").font(base)
            + Text(SizeFormatter.string(megabytes: session.gateSelectedMegabytes))
                .font(strong).foregroundColor(del)
        )
        .monospacedDigit()                       // font-variant-numeric: tabular-nums
        .foregroundStyle(.white.opacity(Tune.Chrome.txt3Alpha))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// `.cf-selall`：文案随选中数在「全选 / 全不选」之间切
    private var selectAllButton: some View {
        Button {
            session.gateSelectAll(!session.gateAllSelected)
        } label: {
            Text(session.gateAllSelected ? "全不选" : "全选")
                .font(.system(size: G.selAllFontSize, weight: .bold))
                .foregroundStyle(.white.opacity(0.82))
                .padding(.horizontal, G.selAllPadSide)
                .frame(height: G.selAllHeight)
                .background(
                    RoundedRectangle(cornerRadius: G.selAllCorner, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: G.selAllCorner, style: .continuous)
                                .strokeBorder(Color.white.opacity(Tune.Chrome.lineAlpha), lineWidth: 1)
                        )
                )
        }
        .buttonStyle(PressScaleStyle(scale: 0.96))
        .opacity(session.gateItems.isEmpty ? 0 : 1)
        .disabled(session.gateItems.isEmpty)
    }

    // MARK: - 中部：可滚动的 3 列网格

    /// `.cf-scroll { top:176; bottom:196; padding:4px 16px 0 }`
    ///
    /// 176 / 196 是原型在 430×932 里量出来的**绝对插入量**，不随屏高缩放 ——
    /// 上面那块（60 顶距 + grip + 23px 标题 + 计数 + 工具行）和下面那三个按钮都是绝对尺寸，
    /// 所以插入量也必须是绝对值，按比例换算反而会在小屏上压掉网格。
    private var scrollArea: some View {
        ScrollView {
            if session.gateItems.isEmpty {
                emptyState
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: G.gridGap),
                                   count: G.columns),
                    spacing: G.gridGap
                ) {
                    ForEach(session.gateItems) { item in
                        tile(item)
                    }
                }
                .padding(.top, G.gridPadTop)
                Text("共 \(session.gateItems.count) 张")
                    .font(.system(size: G.endTextSize, weight: .medium))
                    .tracking(0.4)
                    .foregroundStyle(.white.opacity(0.34))
                    .padding(.top, G.endPadTop)
                    .padding(.bottom, G.endPadBottom)
            }
        }
        .padding(.horizontal, G.gridPadSide)
        .padding(.top, G.scrollTopInset)
        .padding(.bottom, G.scrollBottomInset)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(.white.opacity(0.5))
            Text("这一组没有要删的照片")
                .font(.system(size: 14, weight: .heavy))
                .foregroundStyle(.white.opacity(0.82))
            Text("这一组你都留下了，可以直接看下一组。")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(Tune.Chrome.txt3Alpha))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    // MARK: 单张缩略图（照片永远全彩：不去饱和、不压暗）

    private func tile(_ item: PhotoItem) -> some View {
        let selected = session.isMarkedForDeletion(item)
        let pressed = pressedID == item.id
        return GateTileView(item: item, selected: selected, pressed: pressed)
            .contentShape(Rectangle())
            // 点一下 = 切换选中；长按过的那一下不算点击（原型 `if (pd.long) return`）
            .onTapGesture {
                if longFiredID == item.id {
                    longFiredID = nil
                } else {
                    withAnimation(stateCurve) { session.gateToggle(item) }
                }
            }
            // 380ms 长按 → 全彩大图预览；松手即返回。手指移动超过 8pt 由手势自己判失败（= 在滚动）
            .onLongPressGesture(minimumDuration: G.longPressSec,
                                maximumDistance: G.moveTolerance,
                                pressing: { pressing in
                if pressing {
                    longFiredID = nil
                    withAnimation(stateCurve) { pressedID = item.id }
                } else {
                    withAnimation(stateCurve) { pressedID = nil }
                    if previewItem?.id == item.id {
                        withAnimation(previewCurve) { previewItem = nil }
                    }
                }
            }, perform: {
                longFiredID = item.id
                pressedID = nil
                HapticsService.shared.ui([12, 40, 12], intensity: 0.6)
                withAnimation(previewCurve) { previewItem = item }
            })
    }

    // MARK: - 上下渐隐条（告诉用户"还有内容"，同时给吸底按钮让位）

    private var topFade: some View {
        LinearGradient(colors: [appBg, appBg.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: G.topFadeHeight)
            .padding(.top, G.scrollTopInset)
            .allowsHitTesting(false)
    }

    private var bottomFade: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            LinearGradient(colors: [appBg.opacity(0), appBg], startPoint: .top, endPoint: .bottom)
                .frame(height: G.bottomFadeHeight)
                .padding(.bottom, G.scrollBottomInset)
        }
        .allowsHitTesting(false)
    }

    // MARK: - 底部三个吸底按钮（滚动时不动）

    private var actions: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: G.actionsGap) {
                Button { commit() } label: {
                    Text(session.gateSelectedCount > 0
                         ? "删除这 \(session.gateSelectedCount) 张"
                         : "还没选中照片")
                        .font(.system(size: G.primaryFontSize, weight: .bold))
                        .foregroundStyle(primaryEnabled ? Color.white : disabledTextColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: G.primaryHeight)
                        .background(primaryBackground)
                }
                .buttonStyle(PressScaleStyle(scale: G.buttonPressScale))
                .disabled(!primaryEnabled)

                ghostButton("先不删，继续") { later() }
                ghostButton("再看看") { dismiss() }
            }
            .padding(.horizontal, G.padSide)
            .padding(.bottom, G.actionsBottom)
        }
    }

    private var primaryEnabled: Bool { session.gateSelectedCount > 0 }

    private var disabledTextColor: Color {
        Color(red: Tune.Chrome.txt.r, green: Tune.Chrome.txt.g, blue: Tune.Chrome.txt.b)
            .opacity(G.primaryDisabledTextAlpha)
    }

    @ViewBuilder
    private var primaryBackground: some View {
        if primaryEnabled {
            // v9（用户口径覆盖原型真值）：原型是 `linear-gradient(100deg, …)`
            // + `0 14px 34px -12px hsla(354,88%,56%,.8)` 外发光。用户对待删清单那颗删除按钮
            // 的原话是「把那些光晕去掉，就保留红色按钮即可」——组末确认页这颗是同一件事
            // （同样是"提交删除"的主按钮），两处不统一会更奇怪，所以一起改成品牌红纯色。
            // 色值同样取 `Tune.Chrome.delL`（`--del-l` = rgb(245,61,80)），不新造色值。
            RoundedRectangle(cornerRadius: G.primaryCorner, style: .continuous)
                .fill(Color(red: Tune.Chrome.delL.r, green: Tune.Chrome.delL.g,
                            blue: Tune.Chrome.delL.b))
        } else {
            RoundedRectangle(cornerRadius: G.primaryCorner, style: .continuous)
                .fill(Color.white.opacity(G.primaryDisabledFillAlpha))
                .overlay(
                    RoundedRectangle(cornerRadius: G.primaryCorner, style: .continuous)
                        .strokeBorder(Color.white.opacity(Tune.Chrome.lineAlpha), lineWidth: 1)
                )
        }
    }

    private func ghostButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: G.ghostFontSize, weight: .semibold))
                .foregroundStyle(Color(red: Tune.Chrome.txt.r, green: Tune.Chrome.txt.g,
                                       blue: Tune.Chrome.txt.b).opacity(G.ghostTextAlpha))
                .frame(maxWidth: .infinity)
                .frame(height: G.ghostHeight)
                .background(
                    RoundedRectangle(cornerRadius: G.ghostCorner, style: .continuous)
                        .fill(Color.white.opacity(G.ghostFillAlpha))
                        .overlay(
                            RoundedRectangle(cornerRadius: G.ghostCorner, style: .continuous)
                                .strokeBorder(Color.white.opacity(Tune.Chrome.lineAlpha), lineWidth: 1)
                        )
                )
        }
        .buttonStyle(PressScaleStyle(scale: G.buttonPressScale))
    }

    // MARK: - 长按大图预览（松手返回）

    @ViewBuilder
    private var preview: some View {
        if let item = previewItem {
            ZStack {
                Color(red: 4.0 / 255, green: 5.0 / 255, blue: 8.0 / 255)
                    .opacity(G.previewBackAlpha)
                    .background(.ultraThinMaterial)          // backdrop-filter: blur(10px)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    // v12：预览在 990×1410 那一版之上再要一版接近原图的（wantsOriginal）
                    GatePhotoView(item: item, targetSize: G.previewTargetSize,
                                  kind: "preview", wantsOriginal: true)
                        .frame(width: G.previewWidth, height: G.previewImageHeight)
                        .clipShape(RoundedRectangle(cornerRadius: G.previewCorner, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: G.previewCorner, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.95), radius: 30, y: 24)

                    // v9：去掉「（估算）」后缀
                    Text(SizeFormatter.string(bytes: item.byteSize))
                        .font(.system(size: 14, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.top, 12)

                    Text(Self.metaText(item))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(Tune.Chrome.txt3Alpha))

                    Text(session.isMarkedForDeletion(item) ? "会被删除" : "会保留")
                        .font(.system(size: 10.5, weight: .heavy))
                        .foregroundStyle(session.isMarkedForDeletion(item)
                                         ? Color(red: 1, green: 0.85, blue: 0.87)
                                         : Color(red: 0.44, green: 0.87, blue: 0.71))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(session.isMarkedForDeletion(item)
                                           ? Color(red: Tune.Chrome.delL.r, green: Tune.Chrome.delL.g,
                                                   blue: Tune.Chrome.delL.b).opacity(0.16)
                                           : Color(red: 0.13, green: 0.72, blue: 0.55).opacity(0.14))
                                .overlay(Capsule().strokeBorder(
                                    session.isMarkedForDeletion(item)
                                    ? Color(red: Tune.Chrome.delL.r, green: Tune.Chrome.delL.g,
                                            blue: Tune.Chrome.delL.b).opacity(0.5)
                                    : Color(red: 0.13, green: 0.72, blue: 0.55).opacity(0.45),
                                    lineWidth: 1))
                        )
                        .padding(.top, 8)

                    Text("松手返回")
                        .font(.system(size: 10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.top, 8)
                }
                .frame(width: G.previewWidth)
            }
            .transition(.opacity)
            .allowsHitTesting(false)      // 手指还按在缩略图上，预览层不能抢事件
        }
    }

    // MARK: - 手势 / 动作

    /// 预览页第二行：拍摄日期 + 视频标记（口径与卡片脚注 `PhotoCardView.footerText` 一致）
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy 年 M 月 d 日"
        return f
    }()

    private static func metaText(_ item: PhotoItem) -> String {
        var parts: [String] = []
        if let date = item.creationDate { parts.append(dateFormatter.string(from: date)) }
        parts.append("\(item.pixelWidth)×\(item.pixelHeight)")
        if item.isVideo { parts.append("视频") }
        return parts.joined(separator: " · ")
    }

    private var appBg: Color {
        Color(red: Tune.Chrome.appBg.r, green: Tune.Chrome.appBg.g, blue: Tune.Chrome.appBg.b)
    }

    private var stateCurve: Animation {
        .timingCurve(Double(G.stateControl1.x), Double(G.stateControl1.y),
                     Double(G.stateControl2.x), Double(G.stateControl2.y),
                     duration: G.stateMs / 1000)
    }

    private var previewCurve: Animation {
        .timingCurve(Double(G.previewControl1.x), Double(G.previewControl1.y),
                     Double(G.previewControl2.x), Double(G.previewControl2.y),
                     duration: G.previewPopMs / 1000)
    }

    /// 退场统一走这里：整页下移 240ms，动画结束后才提交状态变更（否则视图被立刻拆掉，看不到退场）
    private func leave(_ commit: @escaping () -> Void) {
        guard !leaving else { return }
        previewItem = nil
        // leaving 必须**在 withAnimation 里**翻，否则整页会瞬移到屏幕外、再干等 240ms
        withAnimation(.timingCurve(Double(G.dismissControl1.x), Double(G.dismissControl1.y),
                                   Double(G.dismissControl2.x), Double(G.dismissControl2.y),
                                   duration: G.dismissMs / 1000)) {
            leaving = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + G.dismissMs / 1000) { commit() }
    }

    /// 「回到本组再看看」：不提交、不换组
    private func dismiss() { leave(onBack) }
    private func later() { leave(onLater) }
    /// 提交删除不做退场动画：系统的批量删除确认框马上会盖上来，页面得留在原地等结果
    private func commit() {
        guard primaryEnabled else { return }
        previewItem = nil
        onCommit()
    }
}

// MARK: - 单张缩略图

/// 照片全彩、零 filter；两态只差"红内描边 + 对勾 + 8% 叠色"。
private struct GateTileView: View {

    let item: PhotoItem
    let selected: Bool
    let pressed: Bool

    private typealias G = Tune.GateConfirm

    private var del: Color {
        Color(red: Tune.Chrome.delL.r, green: Tune.Chrome.delL.g, blue: Tune.Chrome.delL.b)
    }

    var body: some View {
        ZStack {
            // `.cf-in`：按下时只缩内层，角标与体积角标不跟着缩
            ZStack {
                Color(red: G.tileFill.r, green: G.tileFill.g, blue: G.tileFill.b)
                GatePhotoView(item: item, targetSize: G.thumbTargetSize, kind: "gateTile")
                // 极轻红色叠色 8%：只让选中感成立，不影响看清照片
                del.opacity(selected ? G.tintAlpha : 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: G.tileCorner, style: .continuous))
            .overlay(
                // 基础 1px 描边
                RoundedRectangle(cornerRadius: G.tileCorner, style: .continuous)
                    .strokeBorder(Color.white.opacity(G.tileBorderAlpha), lineWidth: 1)
            )
            .overlay(
                // 选中 = 会被删除：2px 红内描边（strokeBorder 画在内侧，等价 CSS 的 inset 阴影，不撑大布局）
                RoundedRectangle(cornerRadius: G.tileCorner, style: .continuous)
                    .strokeBorder(del, lineWidth: G.ringWidth)
                    .opacity(selected ? 1 : 0)
            )
            .scaleEffect(pressed ? G.pressScale : 1)

            // 右上角标：选中 = 实心红对勾 / 未选中 = 空心白圆圈
            mark
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(G.markInset)

            // 左下体积
            Text(SizeFormatter.string(bytes: item.byteSize))
                .font(.system(size: G.sizeFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(selected ? 1 : 0.72))
                .padding(.horizontal, G.sizePadH)
                .padding(.vertical, G.sizePadV)
                .background(
                    RoundedRectangle(cornerRadius: G.sizeCorner, style: .continuous)
                        .fill(Color.black.opacity(selected ? G.sizeBackAlpha : G.sizeBackKeptAlpha))
                        .overlay(
                            RoundedRectangle(cornerRadius: G.sizeCorner, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(G.sizeInset)
        }
        .aspectRatio(G.tileAspect, contentMode: .fit)
        // `box-shadow: 0 10px 26px -8px rgba(0,0,0,.9)`
        .shadow(color: .black.opacity(0.9), radius: 13 - 8, y: 10)
    }

    private var mark: some View {
        ZStack {
            Circle()
                .fill(selected ? del : Color(red: 8.0 / 255, green: 9.0 / 255, blue: 12.0 / 255)
                    .opacity(G.markBackAlpha))
                .overlay(
                    Circle().strokeBorder(
                        Color.white.opacity(selected ? G.markBorderOnAlpha : G.markBorderAlpha),
                        lineWidth: G.markBorderWidth)
                )
            CheckMarkShape()
                .stroke(Color.white,
                        style: StrokeStyle(lineWidth: G.checkStroke * G.checkSize / 24,
                                           lineCap: .round, lineJoin: .round))
                .frame(width: G.checkSize, height: G.checkSize)
                .opacity(selected ? 1 : 0)
                .scaleEffect(selected ? 1 : 0.55)
        }
        .frame(width: G.markSize, height: G.markSize)
        .shadow(color: selected ? del.opacity(0.6) : .black.opacity(0.45),
                radius: selected ? 4 : 2, y: selected ? 2 : 1)
    }
}

/// 对勾：原型 SVG `M5 13l4 4L19 7`（viewBox 24×24）逐点搬过来
private struct CheckMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x / 24, y: rect.minY + rect.height * y / 24)
        }
        var path = Path()
        path.move(to: p(5, 13))
        path.addLine(to: p(9, 17))
        path.addLine(to: p(19, 7))
        return path
    }
}

/// 走同一条 PhotoKit 取图链路的图片视图（网格 / 预览 / 虚化背景共用）
///
/// v4「首帧就得是满图」：`requestImage` 即使命中 PHCachingImageManager 也是**异步回调**，
/// SwiftUI 的第一帧永远等不到它 —— 而确认页现在与最后一张同帧淡入，第一帧就是用户看到的第一眼。
/// 所以先同步问一次「标记即预取」攒下来的缓存（`gateThumbnail`），命中就直接画；
/// 没命中才走异步链路：这一帧显示 tile 自带的 `#14161c` 占位底，解完了自然填上，**绝不阻塞**。
///
/// v12（用户口径：「确认菜单也很糊，放高清图」）两处修正：
///   · 同步缓存**只有终版才算命中**。以前只要"缓存里有"就不再发请求，而预取那一路的
///     第一发常常是最长边 120px 的低清版（真机 30/30 实测），于是那版低清就成了终稿；
///   · 长按预览额外再要一版**接近原图**的（`wantsOriginal`），松手即取消。
private struct GatePhotoView: View {
    let item: PhotoItem
    let targetSize: CGSize
    /// 只用于日志分类：`tile` / `preview` / `backdrop`
    var kind: String = "tile"
    /// 长按预览：在 `targetSize` 那一版之上，再要一版接近原图的
    var wantsOriginal: Bool = false

    @State private var image: UIImage?
    @State private var originalHandle: Int?

    var body: some View {
        // 注意读取顺序：异步取回来的（可能是更高清的那次回调）优先于缓存
        let shown = image ?? PhotoLibraryService.shared.gateThumbnail(for: item)
        return GeometryReader { geo in
            ZStack {
                if let shown {
                    Image(uiImage: shown)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .task(id: item.id) { load(display: geo.size) }
            #if DEBUG
            .onAppear {
                // 有它才能区分"预览开了但取图没回"和"预览压根没建出来"
                if kind == "preview" { SCTrace.log("SC_THUMB previewMount id=\(item.id)") }
            }
            #endif
        }
        .onDisappear {
            if let handle = originalHandle {
                PhotoLibraryService.shared.cancelOriginalRequest(handle)
                originalHandle = nil
            }
        }
    }

    @MainActor
    private func load(display: CGSize) {
        // v12：显示尺寸（pt）× 屏幕 scale 才是真正需要的像素，日志里逐条记下来，
        // 免得再出现"看着糊但没人说得清差多少"的情况。
        let scale = UIScreen.main.scale
        let needPx = CGSize(width: (display.width * scale).rounded(),
                            height: (display.height * scale).rounded())

        if wantsOriginal, originalHandle == nil {
            originalHandle = PhotoLibraryService.shared.requestOriginalImage(for: item) { img in
                image = img
            }
        }

        // 缓存已经能同步给出这一张的**终版**，且尺寸就是网格那一档 → 不必再解一次
        if PhotoLibraryService.shared.gateThumbnailIsFinal(for: item),
           targetSize == Tune.GateConfirm.thumbTargetSize {
            let got = PhotoLibraryService.shared.gateThumbnail(for: item)
            SCTrace.log("SC_THUMB \(kind) cached"
                        + " displayPt=\(Int(display.width))x\(Int(display.height))"
                        + " needPx=\(Int(needPx.width))x\(Int(needPx.height))"
                        + " got=\(Int((got?.size.width ?? 0) * (got?.scale ?? 1)))x\(Int((got?.size.height ?? 0) * (got?.scale ?? 1)))")
            return
        }
        PhotoLibraryService.shared.requestImage(for: item, targetSize: targetSize) { img, isFinal in
            guard let img else { return }
            // 已经有接近原图的那一版了就别往回退（预览：原图可能先到）
            let gotW = img.size.width * img.scale
            if let current = image, current.size.width * current.scale >= gotW { return }
            image = img
            SCTrace.log("SC_THUMB \(kind)"
                        + " displayPt=\(Int(display.width))x\(Int(display.height))"
                        + " needPx=\(Int(needPx.width))x\(Int(needPx.height))"
                        + " reqPx=\(Int(targetSize.width))x\(Int(targetSize.height))"
                        + " got=\(Int(gotW))x\(Int(img.size.height * img.scale))"
                        + " ratio=\(String(format: "%.2f", needPx.width > 0 ? gotW / needPx.width : 0))"
                        + " final=\(isFinal)")
        }
    }
}

/// `:active { transform: scale(.975) }` —— SwiftUI 的 .plain 按钮没有按下反馈，补一个
struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat
    /// Demo 里主按钮按下还会亮一点（`filter: brightness(x)`），默认 0 表示只缩不提亮
    var brightness: CGFloat = 0
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? Double(brightness) : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
