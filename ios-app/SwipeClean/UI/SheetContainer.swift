//
//  SheetContainer.swift
//  底部面板 + 下滑关闭手势 —— 参数照搬 Demo（app.js:1289-1345 的 sheet 拖拽）
//
//  · 下滑超过 96px，或速度够快 → 关闭
//  · 往上拖只跟 18%（怎么使劲也拉不上去，明确告诉用户"这里只能往下关"）
//  · 回弹 260ms cubic-bezier(.2,.9,.2,1)
//
//  说明：SwiftUI 的 DragGesture 不给时间戳，拿不到 px/ms 的真速度，
//  这里用 predictedEndTranslation 与当前位移的差值近似"甩动"，阈值按 Demo 的 0.55px/ms 折算。【需真机实测】
//
//  v7 视觉对齐（A38–A45 / A52）：
//    · A38 面板是**通栏**的（`width:100%`），只有上两角 26 圆角、只有一条上边线 —— 之前左右留 8、
//      底留 6、四角圆角 + 整圈描边，看起来是"悬浮卡片"，和 Demo 完全两种形态。
//    · A39/A40 背景换成 `#171a21 → #0e1015` 竖向渐变，补 `0 -30px 70px -20px` 上方阴影。
//    · A41 入场**只上移 24px**（`.34s cubic-bezier(.2,.9,.2,1)`），不是整屏滑入。
//    · A42 遮罩 `rgba(0,0,0,.6)` + `blur(3px)`。**v9 已被用户口径覆盖**（见 body 里的注释）。
//    · A43 grip 46×5 / 白 .3 / 上 6 下 14。
//    · A44 标题行左对齐，右侧跟一条 11.5pt 摘要（两栏）。
//    · A45 内边距 `8 / 20 / max(20, safe-bottom)`。
//    · A52 `BigButton` 换成 Demo 的 54 高渐变主按钮。
//

import SwiftUI

struct SheetContainer<Content: View>: View {

    let title: String
    /// A44：标题右边那条 11.5pt 的摘要（`.sheet-head span`）。空字符串就不画。
    var summary: String = ""
    let onClose: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var offset: CGFloat = 0
    /// A41：面板自己的入场位移（24 → 0）。用 State 而不是 transition，
    /// 因为 `.move(edge:)` 会把整块面板从屏幕外推进来，那是另一种动效。
    @State private var risen = false

    private typealias S = Tune.Sheet

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                // v9（用户口径覆盖 Demo 真值）：A42 原本是 `rgba(0,0,0,.6)` + `blur(3px)`，
                // iOS 侧用「黑纱 .6 + .ultraThinMaterial」近似 —— 实测下来主界面整片糊黑，
                // 卡片和顶栏完全看不见。用户明确要求"弹窗后面要能看见后面的东西"，
                // 所以这里：① 模糊层整个撤掉；② 黑纱降到 `scrimAlphaSeeThrough`（0.10）。
                //
                // 可读性不受影响：面板自己是不透明渐变底 + 1px 上边线 + 一道压边阴影，
                // 面板上的文字不与背景混合。遮罩现在只剩两个职责 ——
                // 轻微区分层级，以及承接"点遮罩关闭"的手势（`onTapGesture` 保留）。
                Rectangle()
                    .fill(Color.black.opacity(S.scrimAlphaSeeThrough))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())      // alpha 很低了，显式给一块命中区，别让点击落空
                    .onTapGesture { close() }

                panel(safeBottom: proxy.safeAreaInsets.bottom)
            }
        }
        .transition(.opacity)
    }

    private func panel(safeBottom: CGFloat) -> some View {
        VStack(spacing: 0) {
            // A43：grip 46×5 / rgba(255,255,255,.3) / margin 6 auto 14
            Capsule()
                .fill(Color.white.opacity(S.gripAlpha))
                .frame(width: S.gripSize.width, height: S.gripSize.height)
                .padding(.top, S.gripMarginTop)
                .padding(.bottom, S.gripMarginBottom)

            // A44：标题左对齐 + 右侧摘要，`gap 10`、`margin-bottom 6`
            if !title.isEmpty {
                HStack(spacing: S.headGap) {
                    Text(title)
                        .font(.system(size: S.headTitleFontSize, weight: .demo(css: 800)))
                        .kerning(S.headTitleFontSize * S.headTitleLetterSpacing)
                        .foregroundStyle(Tune.c(Tune.Chrome.txt))
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: S.headSummaryFontSize, weight: .regular))
                            .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt3Alpha))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.bottom, S.headMarginBottom)
            }

            content()
        }
        // A45：`padding: 8px 20px max(20px, safe-bottom)`（grip 的 margin 已经包含 8 里的一部分，
        // 这里按 Demo 原样给左右 20 与底部安全区）
        .padding(.horizontal, S.panelPaddingSide)
        .padding(.bottom, max(S.panelPaddingBottomMin, safeBottom))
        .frame(maxWidth: .infinity)
        // A38/A39：通栏 + 只有上两角圆角 + 竖向渐变底
        .background(
            UnevenRoundedRectangle(topLeadingRadius: S.panelCornerRadius,
                                   bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 0,
                                   topTrailingRadius: S.panelCornerRadius,
                                   style: .continuous)
                .fill(LinearGradient(colors: [Tune.c(S.panelTopColor), Tune.c(S.panelBottomColor)],
                                     startPoint: .top, endPoint: .bottom))
                // A40：`0 -30px 70px -20px rgba(0,0,0,.9)` —— 面板要在舞台上"压出"一道暗边
                .shadow(color: .black.opacity(S.panelShadowAlpha),
                        radius: S.panelShadowRadius, y: S.panelShadowOffsetY)
        )
        // A38：只有 `border-top`，不是整圈描边
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(S.panelBorderAlpha))
                .frame(height: 1)
        }
        .clipShape(
            UnevenRoundedRectangle(topLeadingRadius: S.panelCornerRadius,
                                   bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 0,
                                   topTrailingRadius: S.panelCornerRadius,
                                   style: .continuous)
        )
        .offset(y: offset + (risen ? 0 : S.panelRisePx))
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    let dy = value.translation.height
                    // 往上拖只跟 18%
                    offset = dy > 0 ? dy : dy * S.upDamping
                }
                .onEnded { value in
                    let dy = value.translation.height
                    let fling = value.predictedEndTranslation.height - dy
                    if dy > S.closePx || fling > 160 {
                        close()
                    } else {
                        withAnimation(.demo(S.springMs, S.springControl1, S.springControl2)) {
                            offset = 0
                        }
                    }
                }
        )
        .ignoresSafeArea(edges: .bottom)
        .onAppear {
            // A41：`transform: translateY(24px) → none`，`.34s cubic-bezier(.2,.9,.2,1)`
            withAnimation(.demo(S.panelRiseMs, S.panelRiseControl1, S.panelRiseControl2)) {
                risen = true
            }
        }
    }

    private func close() {
        offset = 0
        onClose()
    }
}

// MARK: - 通用小组件（视觉语言对齐 Demo 的 pill / btn）

struct PillLabel: View {
    let text: String
    var tint: Color = .white
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint.opacity(0.9))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(0.1)))
    }
}

/// A52：Demo 的三种按钮（styles.css:141-171）
///   · `.btn-danger`（提交删除）：54 高 / `radius 17` / 15.5px 700 / `linear-gradient(100deg, hsl(354 88% 56%), hsl(12 90% 58%))`
///     / `0 14px 34px -12px hsla(354,88%,56%,.8)` / 按下 `scale(.975) brightness(1.08)`
///   · `.btn-primary`：同尺寸，品牌渐变
///   · `.btn-ghost`：46 高 / `radius 15` / 14px / 底 `.04` / `1px --line` / 字 `.82`
struct BigButton: View {

    let title: String
    var style: Style = .soft
    let action: () -> Void

    enum Style { case primary, soft, danger }

    private typealias B = Tune.Chrome.Button

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: fontSize, weight: .demo(css: isGhost ? 600 : 700)))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity)
                .frame(height: isGhost ? B.ghostHeight : B.primaryHeight)
                .background(background)
                .overlay {
                    if isGhost {
                        RoundedRectangle(cornerRadius: B.ghostCornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(Tune.Chrome.lineAlpha), lineWidth: 1)
                    }
                }
        }
        .buttonStyle(PressScaleStyle(scale: isGhost ? B.ghostPressScale : B.primaryPressScale,
                                     brightness: isGhost ? 0 : B.primaryPressBrightness))
    }

    private var isGhost: Bool { style == .soft }
    private var fontSize: CGFloat { isGhost ? B.ghostFontSize : B.primaryFontSize }

    @ViewBuilder private var background: some View {
        switch style {
        case .primary:
            RoundedRectangle(cornerRadius: B.primaryCornerRadius, style: .continuous)
                .fill(LinearGradient(colors: [Tune.c(Tune.Chrome.brand), Tune.c(Tune.Chrome.brand2)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: Tune.c(Tune.Chrome.brand).opacity(B.dangerShadowAlpha),
                        radius: B.dangerShadowRadius, y: B.dangerShadowOffsetY)
        case .danger:
            // v9（用户口径覆盖 Demo 真值）：原本是 `linear-gradient(100deg, …)` 渐变
            // + `0 14px 34px -12px hsla(354,88%,56%,.8)` 的红色外发光。
            // 用户原话「删除按钮的颜色太奇怪了，把那些光晕去掉，就保留红色按钮即可」——
            // 所以渐变和彩色阴影一起撤掉，只剩**品牌红纯色**。
            // 色值取工程既有的 `--del-l`（`Tune.Chrome.delL` = rgb(245,61,80)），
            // 与顶栏待删角标、确认页计数用的是同一支红，不新造色值。
            // 圆角（primaryCornerRadius 17）、白字、按下反馈（PressScaleStyle）都保留。
            RoundedRectangle(cornerRadius: B.primaryCornerRadius, style: .continuous)
                .fill(Tune.c(Tune.Chrome.delL))
        case .soft:
            RoundedRectangle(cornerRadius: B.ghostCornerRadius, style: .continuous)
                .fill(Color.white.opacity(B.ghostFillAlpha))
        }
    }

    private var foreground: Color {
        switch style {
        case .primary, .danger: return .white
        case .soft: return Tune.c(Tune.Chrome.txt).opacity(B.ghostTextAlpha)
        }
    }
}
