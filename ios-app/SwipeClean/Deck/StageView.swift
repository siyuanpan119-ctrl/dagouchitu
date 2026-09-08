//
//  StageView.swift
//  舞台：卡片堆 + 切开特效层 + 屏幕特效层 打包成一个 UIKit 层级，再桥到 SwiftUI
//
//  层级（自下而上，对应 Demo 的 #app 内部结构）：
//    deck      卡片堆（吃手势）
//    flyLayer  切开的两片 / 整卡飞出（不吃手势）
//    fx        白闪 / 抖屏 / 边缘脉冲 / 侧边冲击光 / 组末爆发（不吃手势）
//
//  SwiftUI 只负责 HUD 与各类面板；所有逐帧的东西都留在这一层。
//

import SwiftUI
import UIKit

final class StageView: UIView {

    let deck = DeckView()
    let flyLayer = UIView()
    let fx = ScreenFXView()

    /// v7（A01/A30/A32/A36）：舞台自己只占 HUD 以下的 deck-wrap（393×749），
    /// 但 Demo 的白闪 `.shake-veil` / 边缘脉冲 `.edge-frame` / 组末爆发 `.burst-layer`
    /// 都挂在 **`#app`（393×852，含顶栏）** 上。所以特效层要**向上溢出**顶栏这么多，
    /// 由 SwiftUI 侧把顶栏高度告诉我们（clipsToBounds 必须保持 false）。
    var chromeTopInset: CGFloat = 0 {
        didSet { if chromeTopInset != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        addSubview(deck)
        addSubview(flyLayer)
        addSubview(fx)

        flyLayer.isUserInteractionEnabled = false
        deck.flyLayer = flyLayer
        deck.fx = fx
        fx.stage = self
        fx.deck = deck
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未使用") }

    override func layoutSubviews() {
        super.layoutSubviews()
        deck.frame = bounds
        flyLayer.frame = bounds
        // 特效层 = 屏幕可视区（顶栏 + deck-wrap）
        fx.frame = CGRect(x: 0, y: -chromeTopInset,
                          width: bounds.width, height: bounds.height + chromeTopInset)
        fx.chromeTopInset = chromeTopInset
    }
}

// MARK: - SwiftUI 桥

struct StageHost: UIViewRepresentable {

    @ObservedObject var session: SessionStore
    /// 底部安全区高度：卡片框下边距 = max(10, safe-bottom)（A04）。
    /// 不靠 UIView.safeAreaInsets 反推 —— 这层被 SwiftUI 的 `ignoresSafeArea` 包着，
    /// 拿到的值不可靠，所以由 RootView 量好直接传进来。
    var safeBottom: CGFloat = 0
    /// 顶栏高度：特效层要向上盖住顶栏才等于 Demo 的 `#app`（A01）
    var chromeTopInset: CGFloat = 0

    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeUIView(context: Context) -> StageView {
        let stage = StageView()
        stage.deck.delegate = context.coordinator
        context.coordinator.stage = stage
        StageBridge.shared.stage = stage
        return stage
    }

    func updateUIView(_ stage: StageView, context: Context) {
        let coordinator = context.coordinator
        coordinator.stage = stage
        StageBridge.shared.stage = stage
        stage.chromeTopInset = chromeTopInset
        stage.deck.safeBottomInset = safeBottom
        stage.deck.acceptsGestures = !(session.gateOpen || session.releasing)
        stage.deck.apply(queue: session.queue,
                         cur: session.cur,
                         tierIndex: session.tierIndex,
                         combo: session.combo,
                         animated: true)
        // 注意：组末爆发**不再**在这里消费 releaseBurst。
        // SwiftUI 的 update 是"下一次提交时才跑"，把爆发挂在这条链上等于自愿接受 1~3 帧抖动；
        // v2 由 SessionStore 通过 StageBridge 直接、同步地把动画排到锚点上（见 playRelease）。
    }

    // MARK: 协调器：把手势语义接到会话状态机上

    @MainActor
    final class Coordinator: DeckViewDelegate {

        let session: SessionStore
        weak var stage: StageView?

        init(session: SessionStore) {
            self.session = session
            session.bindShotHaptics()
        }

        // 音频时间线四个入口
        func deckPhraseStart() { session.phraseStart() }
        func deckJiaoOn(progress: Double) { session.jiaoOn(progress: progress) }
        func deckJiaoMove(progress: Double) { session.jiaoMove(progress: progress) }
        func deckJiaoOff() { session.jiaoOff() }
        func deckAbort(relMs: Double) { session.abortPhrase(relMs: relMs) }
        func deckPrecue() { session.precue() }

        func deckCommit(side: SwipeSide) -> DeckCommitResult? {
            guard session.commitSwipe(side: side) != nil else { return nil }
            let result = DeckCommitResult(combo: session.combo, tierIndex: session.tierIndex)
            // 里程碑（每 5 连）的纯视觉 + 把字号档位转给连击角标（A19）
            if let big = stage?.deck.playMilestone(combo: session.combo) {
                session.noteMilestone(big: big)
            }
            return result
        }

        func deckSkipForward() -> Bool { session.skipForward() }
        func deckPhotoUnavailableOffline(_ item: PhotoItem) { session.noteOfflineUnavailable(item) }
        func deckStepBack() -> Bool { session.stepBack() }
    }
}

// MARK: - 舞台桥（让非视图层同步拿到当前舞台）

/// ## 为什么需要它
///
/// 组末爆发的四条链路必须在**同一个函数体内**排到同一个锚点上：音频要 engine 时刻、
/// 触感要相对延迟、CA 要 beginTime、菜单要在锚点帧提交。只有音频/触感在 SessionStore 手里，
/// 而 CA 在 UIKit 层 —— v1 靠 `@Published releaseBurst` 通知 SwiftUI 再转给 UIKit，
/// 这条路上凭空多出 1~3 帧的提交延迟，且延迟量不可控。
///
/// 所以这里留一个**弱引用的直连**：SessionStore 在锚点还没到之前就能同步地把 CA 动画排好。
/// 弱引用 + 只在主线程用，不会造成生命周期问题。
@MainActor
final class StageBridge {

    static let shared = StageBridge()
    private init() {}

    weak var stage: StageView?

    /// 组末缩略图洪流用的小图，提前解好放这里（60×78 @2x）
    private(set) var releaseThumbnails: [UIImage] = []
    private var thumbnailToken = 0

    /// 组末预热：把洪流要用的缩略图凑齐。
    ///
    /// v1 在爆发那一刻才请求，还要 `asyncAfter(0.12)` 兜底 —— 于是 iCloud 相册上
    /// 爆发必定晚 120ms，本地相册也要晚一次解码。
    ///
    /// v4：爆发就在松手后 2 帧，**异步请求根本来不及**。所以先从「标记即预取」的同步缓存里
    /// 直接抓（滑的时候就已经解好了），抓不到的那几张再异步补 —— 补上了下一次洪流用得上，
    /// 补不上就少几张，绝不为它等。
    func prewarmThumbnails(_ items: [PhotoItem]) {
        thumbnailToken += 1
        let token = thumbnailToken
        releaseThumbnails = []
        guard !items.isEmpty else { return }
        let size = CGSize(width: 120, height: 156)
        for item in items {
            if let ready = PhotoLibraryService.shared.gateThumbnail(for: item) {
                releaseThumbnails.append(ready)
                continue
            }
            PhotoLibraryService.shared.requestImage(for: item, targetSize: size) { [weak self] image, isFinal in
                guard let self, isFinal, token == self.thumbnailToken, let image else { return }
                self.releaseThumbnails.append(image)
            }
        }
    }

    func clearThumbnails() {
        thumbnailToken += 1
        releaseThumbnails = []
    }
}
