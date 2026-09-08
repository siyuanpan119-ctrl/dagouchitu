//
//  HUDView.swift
//  顶栏与叠加信息 —— 对应 Demo 的 .topbar / #combo-tag / #btn-trash / #btn-undo（app.js:1047-1082 updateHUD）
//
//  v7 视觉对齐（A05–A20）：这一版把所有硬编码数值换成 `Tune.Chrome.*`，并按 Demo 的真值重排：
//    · 顶栏顺序 `[垃圾桶+角标] [进度(居中)] [撤销] [设置]`（A07）
//    · 按钮 36×36 圆角 12（不是圆形）、底 .08、1px 描边、按下 scale .94（A08）
//    · 待删数量是垃圾桶**右上角的红角标**，不是按钮里的文字胶囊（A09）
//    · 进度条高 3、填充 brand-2 → brand 固定渐变（不随连击变色）（A11）
//    · 进度文字 10.5pt 常规字重、居中、在进度条**下方**（A12）
//    · 顶栏底色是向下淡出的渐变，向上铺满安全区（A06）
//    · 连击角标：数字 15/17/19、**恒为白色**，等级只加光晕（A13/A14/A15/A19）
//
//  连击数直接叠在照片右上角（小尺寸半透明底，只有数字 + 很小的 combo 字样），
//  没有任何随连击常驻的装饰 —— v0.9 的硬要求。
//

import SwiftUI

struct HUDView: View {

    @ObservedObject var session: SessionStore
    /// 顶部安全区：顶栏 `padding-top = max(14, safe-top)`（来源: styles.css:197）
    let safeTop: CGFloat
    let onTrash: () -> Void
    let onSettings: () -> Void

    private typealias T = Tune.Chrome.TopBar

    var body: some View {
        HStack(spacing: T.gap) {
            // A07/A09：垃圾桶在**最左**，待删张数是它右上角的角标
            TopBarButton(icon: "trash", enabled: true, action: onTrash)
                .overlay(alignment: .topTrailing) {
                    PendingBadge(count: session.pending.count)
                        .offset(x: T.badgeOffset.x, y: T.badgeOffset.y)
                }

            // A11/A12：进度条 + 下方居中的「本组 n/m」，占满中间（Demo 的 `flex: 1`）
            VStack(spacing: T.progressToMeta) {
                ProgressBar(fraction: session.progressFraction)
                    .frame(height: T.progressHeight)
                Text(session.progressLabel)
                    .font(.system(size: T.metaFontSize, weight: .regular))
                    .kerning(T.metaFontSize * T.metaLetterSpacing)
                    .monospacedDigit()
                    .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt3Alpha))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)

            // A10：撤销可用时换成 brand-2 的描边 + 底色 + 图标色
            TopBarButton(icon: "arrow.uturn.backward",
                         enabled: session.canUndo,
                         accent: Tune.c(Tune.Chrome.brand2),
                         accentBorderAlpha: T.undoBorderAlpha,
                         accentFillAlpha: T.undoFillAlpha) {
                session.undo()
            }

            TopBarButton(icon: "slider.horizontal.3", enabled: true, action: onSettings)
        }
        .frame(height: T.contentHeight)
        .padding(.horizontal, T.paddingSide)
        .padding(.top, max(T.paddingTopMin, safeTop))
        .padding(.bottom, T.paddingBottom)
        // A06：`linear-gradient(180deg, rgba(8,9,12,.94), rgba(8,9,12,0))`，向上铺满安全区。
        // 没有它，白底照片会把状态栏的字顶到看不清。
        .background(
            LinearGradient(colors: [Tune.c(T.gradientTop), Tune.c(T.gradientTop).opacity(0)],
                           startPoint: .top, endPoint: .bottom)
        )
        .allowsHitTesting(true)
    }
}

// MARK: - 进度条（A11）

/// 高 3 / 圆角 2 / 槽 rgba(255,255,255,.12) / 填充 **固定** brand-2 → brand 渐变。
/// 宽度过渡 `.34s cubic-bezier(.2,.9,.2,1)`（来源: styles.css:222-231）
private struct ProgressBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Tune.Chrome.TopBar.progressCornerRadius, style: .continuous)
                    .fill(Color.white.opacity(Tune.Chrome.TopBar.progressTrackAlpha))
                RoundedRectangle(cornerRadius: Tune.Chrome.TopBar.progressCornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(colors: [Tune.c(Tune.Chrome.brand2), Tune.c(Tune.Chrome.brand)],
                                       startPoint: .leading, endPoint: .trailing)
                    )
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
                    .animation(.demo(Tune.Chrome.TopBar.progressMs,
                                     Tune.Chrome.TopBar.progressControl1,
                                     Tune.Chrome.TopBar.progressControl2),
                               value: fraction)
            }
        }
    }
}

// MARK: - 顶栏按钮（A08/A10）

/// 36×36、**圆角 12**（Demo 不是圆形）、底 rgba(255,255,255,.08)、1px rgba(255,255,255,.1)、
/// 图标 18、按下 `scale(.94)`、禁用 `opacity .3`（来源: styles.css:203-216）
private struct TopBarButton: View {
    let icon: String
    let enabled: Bool
    var accent: Color?
    var accentBorderAlpha: CGFloat = 0
    var accentFillAlpha: CGFloat = 0
    let action: () -> Void

    private typealias T = Tune.Chrome.TopBar

    /// 可用 + 有强调色（撤销）时才染色
    private var isAccented: Bool { enabled && accent != nil }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                // Demo 是 18×18 的 stroke-only 图标（stroke-width 1.7）：
                // SF Symbol 用 18pt + regular 线宽最接近，粗体会明显比 Demo 重。
                .font(.system(size: T.iconSize, weight: .regular))
                .foregroundStyle(isAccented ? accent! : Color.white)
                .frame(width: T.buttonSize, height: T.buttonSize)
                .background(
                    RoundedRectangle(cornerRadius: T.buttonCornerRadius, style: .continuous)
                        .fill(isAccented
                              ? accent!.opacity(accentFillAlpha)
                              : Color.white.opacity(T.buttonFillAlpha))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: T.buttonCornerRadius, style: .continuous)
                        .strokeBorder(isAccented
                                      ? accent!.opacity(accentBorderAlpha)
                                      : Color.white.opacity(T.buttonBorderAlpha),
                                      lineWidth: 1)
                )
        }
        .buttonStyle(PressScaleStyle(scale: T.buttonPressScale))
        .disabled(!enabled)
        .opacity(enabled ? 1 : T.disabledOpacity)
    }
}

// 按下缩一下（Demo 里几乎每个可点元素都有 `:active { transform: scale(x) }`）的
// `PressScaleStyle` 已经在 GateConfirmView.swift 里定义过，全工程共用那一份，这里不再重复声明。

// MARK: - 待删角标（A09）

/// 19×19 / 圆角 10 / 底 --del-l / 11pt 700 / `0 3px 10px -2px hsla(354,90%,60%,.9)`；
/// 出现 `scale(0)→scale(1)` `.26s cubic-bezier(.3,1.6,.4,1)`，+1 时 `bump`（50% scale 1.35）
private struct PendingBadge: View {
    let count: Int
    @State private var bump = false

    private typealias T = Tune.Chrome.TopBar

    var body: some View {
        Group {
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: T.badgeFontSize, weight: .demo(css: T.badgeFontWeightCSS)))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: T.badgeMinWidth, minHeight: T.badgeHeight)
                    .background(
                        RoundedRectangle(cornerRadius: T.badgeCornerRadius, style: .continuous)
                            .fill(Tune.c(Tune.Chrome.delL))
                            .shadow(color: Tune.c(Tune.Chrome.delL).opacity(T.badgeShadowAlpha),
                                    radius: T.badgeShadowRadius, y: T.badgeShadowOffsetY)
                    )
                    .scaleEffect(bump ? T.badgeBumpScale : 1)
                    .transition(.scale.animation(.demo(T.badgePopMs,
                                                       T.badgePopControl1,
                                                       T.badgePopControl2)))
                    .onChange(of: count) { _, _ in
                        // bump：50% 处 scale(1.35)，所以去程/回程各占一半时长
                        bump = true
                        withAnimation(.easeInOut(duration: T.badgeBumpMs / 2000)) { bump = false }
                    }
            }
        }
        .animation(.demo(T.badgePopMs, T.badgePopControl1, T.badgePopControl2), value: count > 0)
    }
}

// MARK: - 连击角标（A13–A20）

/// Demo 真值（styles.css:236-276 + demo-baseline/styles_combo_tier2.json）：
///   · 数字 15px / 900 / 斜体 / **纯白**，里程碑升到 17 / 19
///   · 等级只改**光晕**：数字加 `text-shadow 0 0 11px tier`，容器换底/边/外发光
///   · 命中动画只作用在**数字**上：`scale(1.42) rotate(-5deg) → none`
///   · 位置相对 deck-wrap `top 12 / right 22`，transform-origin 右上角
struct ComboTag: View {

    @ObservedObject var session: SessionStore

    @State private var big = 1
    @State private var hit = false
    @State private var mile = false

    private typealias C = Tune.Chrome.ComboTag

    private var hasTier: Bool { session.tierIndex >= 0 }
    private var tier: Color {
        hasTier ? Tune.tiers[session.tierIndex].color : Color.white.opacity(0.62)
    }
    private var tierUI: UIColor { Tune.tierColor(index: session.tierIndex) }
    private var numberSize: CGFloat {
        let idx = max(0, min(C.numberFontSizeByBig.count - 1, big - 1))
        return C.numberFontSizeByBig[idx]
    }

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: C.gap) {
            // A14：数字**永远是白色**，等级只多一层等级色光晕
            Text("\(session.combo)")
                .font(.system(size: numberSize, weight: .black).italic())
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(C.numberShadowAlpha), radius: C.numberShadowRadius, y: 1)
                .shadow(color: hasTier ? tier : .clear, radius: hasTier ? C.lvNumberGlowRadius : 0)
                .scaleEffect(hit ? C.hitScale : 1)
                .rotationEffect(.degrees(hit ? C.hitRotateDeg : 0))
            Text("combo")
                .font(.system(size: C.captionFontSize, weight: .black).italic())
                .kerning(C.captionFontSize * C.captionLetterSpacing)
                .foregroundStyle(captionColor)
        }
        .padding(.top, C.paddingTop)
        .padding(.bottom, C.paddingBottom)
        .padding(.horizontal, C.paddingSide)
        .background(
            RoundedRectangle(cornerRadius: C.cornerRadius, style: .continuous)
                // Demo 是 `backdrop-filter: blur(9px)` + 半透明深色底。
                // iOS 的 Material 与 CSS blur 不是同一算法（见清单 1.2.3），只能做"有/无 + 量级"对齐。
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: C.cornerRadius, style: .continuous)
                        .fill(backdropColor)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: C.cornerRadius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
        .shadow(color: hasTier ? tier : .clear,
                radius: hasTier ? (mile ? C.mileGlowRadius : C.lvGlowRadius) : 0)
        .scaleEffect(mile ? C.mileScale : 1)
        // A18：transform-origin 是**右上角**
        .transition(.asymmetric(
            insertion: .offset(y: C.appearFromY).combined(with: .scale(scale: C.appearFromScale, anchor: .topTrailing))
                .combined(with: .opacity),
            removal: .opacity
        ))
        .onChange(of: session.combo) { _, newValue in
            guard newValue >= 1 else { return }
            if newValue <= 1 { big = 1 }
            hit = true
            withAnimation(.demo(C.hitMs, C.hitControl1, C.hitControl2)) { hit = false }
        }
        .onChange(of: session.milestoneTick) { _, _ in
            big = session.milestoneBig
            // 26% 处到峰值，剩下的时间回落（`@keyframes ctmile`）
            withAnimation(.easeOut(duration: C.mileMs * C.mileKeyTime / 1000)) { mile = true }
            withAnimation(.easeInOut(duration: C.mileMs * (1 - C.mileKeyTime) / 1000)
                .delay(C.mileMs * C.mileKeyTime / 1000)) { mile = false }
        }
    }

    /// 等级态容器底：`color-mix(tier 20%, rgba(6,7,11,.5))`；无等级：`rgba(6,7,11,.42)`
    private var backdropColor: Color {
        guard hasTier else { return Tune.c(C.backdrop) }
        return Color(Tune.mix(tierUI, C.lvBackdropMixRatio, Tune.ui(C.lvBackdropBase)))
    }

    /// 等级态描边：`color-mix(tier 66%, transparent)`；无等级：`rgba(255,255,255,.16)`
    private var borderColor: Color {
        guard hasTier else { return Color.white.opacity(C.borderAlpha) }
        return Color(Tune.mixTransparent(tierUI, C.lvBorderMixRatio))
    }

    /// 「combo」小字：无等级 `rgba(255,255,255,.58)`；有等级 `color-mix(tier 78%, #fff)`
    private var captionColor: Color {
        guard hasTier else { return Color.white.opacity(C.captionPlainAlpha) }
        return Color(Tune.mix(tierUI, C.lvCaptionMixRatio, .white))
    }
}

// MARK: - Toast（A59）

/// `bottom 78`（相对屏底，在 RootView 里给）/ `max-width 84%` / `padding 11×16` / `radius 14`
/// / 底 `rgba(20,22,28,.94)` + `blur(14)` / `1px --line` / `0 18px 40px -14px rgba(0,0,0,.9)`
/// / `12px / line-height 1.55 / 居中`；入场 `translateY(12) → 0`
struct ToastView: View {

    let text: String
    @State private var risen = false

    private typealias T = Tune.Chrome.Toast

    var body: some View {
        GeometryReader { geo in
            HStack {
                Spacer()
                content
                    .frame(maxWidth: geo.size.width * T.maxWidthRatio)
                Spacer()
            }
        }
        .frame(height: contentHeightGuess)
    }

    /// GeometryReader 会把高度撑满，这里给一个够用的固定高度（两行 12pt/1.55 ≈ 37 + 上下 padding）
    private var contentHeightGuess: CGFloat { T.fontSize * T.lineHeightRatio * 2 + T.paddingV * 2 }

    private var content: some View {
        Text(text)
            .font(.system(size: T.fontSize, weight: .regular))
            .lineSpacing(T.fontSize * (T.lineHeightRatio - 1))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, T.paddingH)
            .padding(.vertical, T.paddingV)
            .background(
                RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                            .fill(Tune.c(T.backdrop))
                    )
                    .shadow(color: .black.opacity(T.shadowAlpha),
                            radius: T.shadowRadius, y: T.shadowOffsetY)
            )
            .overlay(
                RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(Tune.Chrome.lineAlpha), lineWidth: 1)
            )
            .offset(y: risen ? 0 : T.riseFromY)
            .onAppear {
                withAnimation(.demo(T.riseMs, T.riseControl1, T.riseControl2)) { risen = true }
            }
    }
}
