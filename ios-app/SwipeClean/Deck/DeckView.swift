//
//  DeckView.swift
//  卡片堆 + 逐帧手势 —— 移植自 Demo app.js:270-561（layout / HOLD / onDown / onMove / onUp / commitSwipe 的视觉部分）
//
//  为什么用 UIKit 而不是 SwiftUI 手势：
//    · 起手判定要 9px、轴向锁定要 8px，SwiftUI 的 DragGesture 有自己的激活阈值，抢不到这几毫米；
//    · 蓄力形变是 19Hz 抖动 + 欠阻尼弹簧，必须逐帧算（CADisplayLink），SwiftUI 动画对不上；
//    · 切开特效要拿卡片的布局盒与当前 transform，UIKit 直接可取。
//
//  一次横向手势的音频时间线（四个入口都在这里触发）：
//    ① |dx| ≥ 9px      → delegate.deckPhraseStart()   「大」立即 + 「狗」195ms 后
//    ② |dx| 首次 ≥ 阈值 → delegate.deckJiaoOn()        第一声「叫」立即，然后一直叫
//    ③ 拖回阈值内       → delegate.deckJiaoOff()       30ms 淡出，档位留着
//    ④ 松手过阈值       → delegate.deckCommit()        删除 + 切开
//       松手没过阈值    → delegate.deckAbort(170)      整条时间线快速淡出，不删除
//

import UIKit

struct DeckCommitResult {
    let combo: Int
    let tierIndex: Int
}

@MainActor
protocol DeckViewDelegate: AnyObject {
    func deckPhraseStart()
    func deckJiaoOn(progress: Double)
    func deckJiaoMove(progress: Double)
    func deckJiaoOff()
    func deckAbort(relMs: Double)
    func deckPrecue()
    /// 返回 nil 表示这一下被业务层拒绝（组末等菜单 / 正在演出）
    func deckCommit(side: SwipeSide) -> DeckCommitResult?
    /// 返回值 = 会话层**真的**换了一张（`cur` 动了）。
    /// 返回 false 时卡片不会被 `apply()` 重排，调用方必须自己把它放回原位。
    func deckSkipForward() -> Bool
    func deckStepBack() -> Bool
    /// 正在滑的这张在 iCloud 上、本地取不到、当前没网 → 请会话层跳过它
    func deckPhotoUnavailableOffline(_ item: PhotoItem)
}

final class DeckView: UIView {

    weak var delegate: DeckViewDelegate?
    /// 切开的两片挂在这里（在卡片堆之上）
    weak var flyLayer: UIView?
    /// 屏幕级特效层
    weak var fx: ScreenFXView?

    /// 业务状态的镜像（由 SwiftUI 侧同步过来）
    private(set) var queue: [PhotoItem] = []
    private(set) var cur: Int = 0
    private(set) var tierIndex: Int = -1
    private(set) var combo: Int = 0

    private var cardMap: [String: PhotoCardView] = [:]
    private var curBase: CGAffineTransform = .identity
    /// 已经上报过"离线取不到"的照片，一张只报一次（会话层会把它换掉，别重复触发）
    private var reportedOffline: Set<String> = []

    // MARK: 手势状态（对应 Demo 的 drag）

    private struct Drag {
        let startPoint: CGPoint
        /// 按下的时刻（touch.timestamp）。松手时用它判"这是一次轻点还是按住了"
        let startTime: TimeInterval
        let anchor: CGPoint            // 按下点在卡片里的相对位置（切割线要从这里过）
        var dx: CGFloat = 0            // 带橡皮筋的位移（用于渲染）
        var dy: CGFloat = 0
        var rawdx: CGFloat = 0         // 真实位移（用于判定）
        var rawdy: CGFloat = 0
        var axis: SwipeAxis?
        var lastPoint: CGPoint
        var lastTime: TimeInterval
        var vx: CGFloat = 0
        var vy: CGFloat = 0
        var peakV: CGFloat = 0
        var armed = false
        var phrase = false
        var jiao = false
    }

    private var drag: Drag?

    // MARK: 蓄力形变（对应 Demo 的 HOLD，app.js:342-421）

    private struct Hold {
        var on = false
        var level: Double = 0
        var sx: Double = 0            // 弹簧位移
        var sv: Double = 0            // 弹簧速度
        var jx: CGFloat = 0
        var jy: CGFloat = 0
        var lastTs: CFTimeInterval = 0
    }

    private var hold = Hold()
    private var holdLink: CADisplayLink?

    // MARK: 尺寸

    /// 底部安全区（由 StageHost 传入）。卡片框下边距 = max(10, safe-bottom)。来源: styles.css:286
    var safeBottomInset: CGFloat = 0 {
        didSet { if safeBottomInset != oldValue { setNeedsLayout() } }
    }

    /// step()：**deck-wrap 的高度**（393×749），纵向换位的行距。来源: app.js:270
    ///
    /// v7（A03）：这里过去用的是卡片高度（697），纵向阈值因此偏小 7%。
    /// 现在 bounds 就是 deck-wrap（RootView 已经把 padding 从舞台外层撤掉），直接用 bounds。
    private var step: CGFloat { bounds.height > 0 ? bounds.height : 620 }
    /// width()：deck-wrap 宽度（393，**不是卡片的 369**）。来源: app.js:271
    private var deckWidth: CGFloat { bounds.width > 0 ? bounds.width : 390 }
    /// 删除阈值（px）= 393 × 24% = 94.3。来源: app.js:272 `thresholdPx()`
    ///
    /// v7（A02）：过去按卡片宽 369 算成 88.6pt，比 Demo 松 6% —— 直接影响误删率。
    private var thresholdPx: CGFloat { deckWidth * Tune.Gesture.thresholdRatio }
    /// 卡片布局盒（所有卡片共用，只靠 transform 区分）。
    ///
    /// v8：下边距改成 Demo 实测真值 **15pt（距屏底）**，不再跟安全区走。
    /// v7 用的是 `max(10, safe-bottom)`，在 iPhone 15 Pro 上被安全区顶到 34/38.5pt，
    /// 卡片比 Demo 短了一截；产品要"和 Demo 一模一样"，接受下沿轻压 Home 指示条。
    /// **回退**：把下面这行换回 `max(Tune.Chrome.Card.insetBottomMin, safeBottomInset)` 即可
    /// （`insetBottomMin = 10` 原样保留着，没有删）。来源: styles.css:286 + 产品实测 15pt
    private var cardRect: CGRect {
        let side = Tune.Chrome.Card.insetSide
        let top = Tune.Chrome.Card.insetTop
        let bottom = Tune.Chrome.Card.insetBottom
        return CGRect(x: side,
                      y: top,
                      width: max(1, bounds.width - side * 2),
                      height: max(1, bounds.height - top - bottom))
    }

    // MARK: 双指缩放（v14 · 任务二）

    /// 缩放手势状态。只在"两根手指同时在卡片上"期间存在。
    private struct Zoom {
        /// 捏合中心（当前卡片坐标系）—— 那一点在画面里保持不动
        var anchor: CGPoint
        /// 双指质心的累计位移（缩放期间的平移也用双指）
        var pan: CGPoint = .zero
        var lastCentroid: CGPoint
        var scale: CGFloat = 1
        var maxScale: CGFloat = 1
    }

    private var zoom: Zoom?
    private lazy var pinch: UIPinchGestureRecognizer = {
        let g = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        g.delegate = self
        // 默认就是 true：捏合一旦被识别，UIKit 会给这个视图发 touchesCancelled ——
        // 正好是我们要的"单指那条时间线立刻收干净、不留半个音"。
        g.cancelsTouchesInView = true
        return g
    }()

    /// 正在缩放（或缩放刚结束、手指还没全离开）—— 这期间**一律不接单指语义**
    private var zoomLocked = false
    /// 当前落在本视图上的触点。单指判定只认第一根，第二根一落下就把单指那条路封掉。
    private var activeTouches: Set<UITouch> = []
    /// 起手那根手指。只有它的 move 才算拖动 —— 第二根手指绝不许挪动卡片。
    private var dragTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        // v14：双指缩放要收第二根手指，所以这里必须打开多点触控。
        // 单指语义靠 `dragTouch` + `activeTouches.count` 严格把门（见 touchesBegan/Moved），
        // 不是靠"只收得到一根手指"这种副作用。
        isMultipleTouchEnabled = true
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未使用") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = cardRect
        for card in cardMap.values {
            if card.bounds.size != rect.size {
                card.bounds = CGRect(origin: .zero, size: rect.size)
            }
            // v7（A04）：卡片框不再等于 bounds，中心点每次都要跟着 cardRect 走
            card.center = CGPoint(x: rect.midX, y: rect.midY)
        }
        layoutCards(animated: false)
    }

    // MARK: 状态同步

    func apply(queue: [PhotoItem], cur: Int, tierIndex: Int, combo: Int, animated: Bool) {
        self.queue = queue
        self.cur = cur
        self.tierIndex = tierIndex
        self.combo = combo
        layoutCards(animated: animated)
    }

    /// 结算菜单升起 / 释放演出期间不吃手势（对应 app.js:457 的守卫）
    var acceptsGestures = true {
        didSet {
            guard !acceptsGestures else { return }
            cancelDrag(relMs: Tune.Release.abortMs)
            // v14：菜单升起 / 演出期间把缩放态也收掉，别让卡片带着放大飞出去
            zoom = nil
            currentCard?.resetZoom(animated: false)
        }
    }

    // MARK: 排布（来源: app.js:274-332 `layout()`）

    private func layoutCards(animated: Bool) {
        guard bounds.width > 1 else { return }
        let dy = (drag?.axis == .vertical) ? (drag?.dy ?? 0) : 0
        // UIProbe：把 dx 钉在指定进度上，模拟"拖到一半还没松手"（只在 DEBUG + 带环境变量时生效）
        let dx = UIProbe.dragRatio.map { $0 * thresholdPx }
            ?? ((drag?.axis == .horizontal) ? (drag?.dx ?? 0) : 0)
        let st = step
        // 卡片堆的倾斜随连击等级加剧（只作用于后面那几张）。来源: app.js:278
        let tiltK = 1 + CGFloat(tierIndex >= 0 ? Tune.tiers[tierIndex].lv : 0) * Tune.Deck.stackTiltPerLevel

        var keep = Set<String>()
        let range = (cur - 1)...(cur + 2)      // 渲染窗口。来源: app.js:280
        for i in range where i >= 0 && i < queue.count {
            let photo = queue[i]
            keep.insert(photo.id)
            let card = cardMap[photo.id] ?? makeCard(for: photo)
            let k = CGFloat(i - cur)
            let frac = dy / st + k
            let absf = min(1, abs(frac))
            let tx = (i == cur) ? dx : 0
            let tilt = (i == cur) ? dx * Tune.Deck.currentTiltPerPx : k * Tune.Deck.stackTiltDeg * tiltK
            let scale = 1 - Tune.Deck.scaleFalloff * absf
            let alpha = 1 - Tune.Deck.opacityFalloff * absf
            let base = CGAffineTransform.css(tx: tx, ty: frac * st, scale: scale, rotationDeg: tilt)

            card.layer.zPosition = CGFloat(10 - abs(Int(k)))
            // v10：Live Photo 的"滑到就自动播一次"靠这一句 —— 只有当前那张会播，
            // 滑走的那张会在 setCurrent(false) 里把播放停掉并复位。
            card.setCurrent(i == cur)
            if i == cur {
                curBase = base
                // A23/A27：`.ov` 渐变 + 印章 + armed 环一次写完（armed 用方向色，不再用等级色）
                card.updateDrag(dx: dx, thresholdPx: thresholdPx)
            } else {
                card.updateDrag(dx: 0, thresholdPx: thresholdPx)
            }

            let assign = {
                // 探针的 flat 模式不加蓄力形变：颜色不受 transform 影响，但采样坐标能两端对齐
                card.transform = (i == self.cur && !UIProbe.flat) ? self.holdApplied(to: base) : base
                card.alpha = alpha
            }
            if animated {
                Anim.run(duration: Tune.Deck.animateDuration * animScale,
                         c1: Tune.Deck.animateControl1, c2: Tune.Deck.animateControl2, animations: assign)
            } else {
                assign()
            }
        }

        // 窗口外的卡片直接摘掉（对应 app.js:328-330）
        for (id, card) in cardMap where !keep.contains(id) {
            card.removeFromSuperview()
            cardMap.removeValue(forKey: id)
        }

        if UIProbe.active, let card = currentCard {
            // 跟手中一定是 .holding（app.js:485 轴向锁成 x 就 holdBegin()）
            card.setHolding(true, tierColor: Tune.tierColor(index: tierIndex))
        }

        // 正在滑的这张如果早就报过"取不到"（它在窗口里当 cur+1 时就试过一次），
        // 到它成为当前张时才需要跳过 —— 后面那几张取不到无所谓，用户还没看到。
        reportCurrentIfUnavailable()
    }

    /// 上报要异步：会话层会当场改 queue/group 并回头 apply()，
    /// 在 layoutCards 里同步调用等于自己递归自己。
    private func reportCurrentIfUnavailable() {
        guard let card = currentCard, let item = card.item, card.isOfflineUnavailable else { return }
        guard !reportedOffline.contains(item.id) else { return }
        reportedOffline.insert(item.id)
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.deckPhotoUnavailableOffline(item)
        }
    }

    private func makeCard(for photo: PhotoItem) -> PhotoCardView {
        let card = PhotoCardView(frame: cardRect)
        card.onOfflineUnavailable = { [weak self] item in
            // 只有"正在滑的那张"才触发跳过；预取窗口里后面几张取不到先不管
            guard let self, self.queue.indices.contains(self.cur),
                  self.queue[self.cur].id == item.id else { return }
            self.reportCurrentIfUnavailable()
        }
        card.configure(item: photo, targetSize: PhotoLibraryService.screenTargetSize())
        addSubview(card)
        cardMap[photo.id] = card
        return card
    }

    private var currentCard: PhotoCardView? {
        guard cur >= 0, cur < queue.count else { return nil }
        return cardMap[queue[cur].id]
    }

    // MARK: 蓄力形变（19Hz 抖动 + 欠阻尼弹簧，纯视觉）

    /// holdSuffix()。来源: app.js:351-355
    private func holdApplied(to base: CGAffineTransform) -> CGAffineTransform {
        guard hold.level >= 0.002 || hold.sx >= 0.002 else { return base }
        let s = 1 + Tune.Hold.scale * CGFloat(min(1, max(0, hold.sx)))
        return base.scaledBy(x: s, y: s).translatedBy(x: hold.jx, y: hold.jy)
    }

    /// holdProgress()。来源: app.js:357-360
    private var holdProgress: Double {
        guard let drag, drag.axis == .horizontal else { return 0 }
        return Double(min(Tune.Hold.progressCap, abs(drag.rawdx) / thresholdPx))
    }

    private func holdBegin() {
        hold.on = true
        hold.lastTs = 0
        currentCard?.setHolding(true, tierColor: Tune.tierColor(index: tierIndex))
        startHoldLink()
    }

    private func holdRelease() {
        hold.on = false
        startHoldLink()
    }

    /// 卡片要被切开飞出前必须复位，否则量到的尺寸会带上放大。来源: app.js:415-421
    private func holdClear() {
        hold = Hold()
        stopHoldLink()
        for card in cardMap.values { card.setHolding(false, tierColor: .white) }
        currentCard?.transform = curBase
    }

    private func startHoldLink() {
        guard holdLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(holdFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        holdLink = link
    }

    private func stopHoldLink() {
        holdLink?.invalidate()
        holdLink = nil
    }

    /// 逐帧：时间常数增长 / 回落 + 欠阻尼弹簧 + 19Hz 抖动。来源: app.js:362-390
    @objc private func holdFrame(_ link: CADisplayLink) {
        let ts = link.timestamp
        let dt = min(0.033, hold.lastTs == 0 ? 1.0 / 120 : ts - hold.lastTs)
        hold.lastTs = ts

        let p = holdProgress
        let target = hold.on ? min(1, Tune.Hold.targetBase + Tune.Hold.targetGain * min(1, p)) : 0
        let tau = hold.on ? Tune.Hold.tauOn : Tune.Hold.tauOff
        hold.level += (target - hold.level) * (1 - exp(-dt / tau))

        // 欠阻尼弹簧：追 holdLevel，冲过头再回落（K = 190, C = 15 → ζ ≈ 0.54）
        hold.sv += (hold.level - hold.sx) * Tune.Hold.springK * dt - hold.sv * Tune.Hold.springC * dt
        hold.sx += hold.sv * dt

        let amp = Tune.Hold.jitterPx * CGFloat(hold.level)
        let w = ts * 2 * .pi * Tune.Hold.jitterHz
        hold.jx = CGFloat(sin(w)) * amp
        hold.jy = CGFloat(cos(w * Tune.Hold.jitterYPhase)) * amp * Tune.Hold.jitterYScale

        currentCard?.transform = holdApplied(to: curBase)

        if !hold.on, hold.level < 0.002, abs(hold.sx) < 0.002, abs(hold.sv) < 0.02 {
            hold = Hold()
            currentCard?.transform = curBase
            for card in cardMap.values { card.setHolding(false, tierColor: .white) }
            stopHoldLink()
        }
    }

    // MARK: 触摸（直接用 touches，不用 UIPanGestureRecognizer —— 它自己的激活阈值会吃掉这 9px）

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.formUnion(touches)
        // 第二根手指落下 = 这是一次双指手势（缩放）：把单指那条时间线立刻收干净，
        // 并在所有手指离开之前不再接受任何单指判定。
        if activeTouches.count > 1 {
            zoomLocked = true
            dragTouch = nil
            cancelDrag(relMs: Tune.Release.abortMs)
            return
        }
        guard acceptsGestures, !zoomLocked, !queue.isEmpty, let touch = touches.first else { return }
        dragTouch = touch
        let p = touch.location(in: self)
        // 记录按下点在当前卡片里的相对位置：切割线要从「手指真正碰到的地方」过。来源: app.js:459-467
        var anchor = CGPoint(x: 0.5, y: 0.5)
        if let card = currentCard, card.bounds.width > 0, card.bounds.height > 0 {
            let local = card.convert(p, from: self)
            anchor = CGPoint(x: local.x / card.bounds.width, y: local.y / card.bounds.height)
        }
        drag = Drag(startPoint: p, startTime: touch.timestamp, anchor: anchor,
                    lastPoint: p, lastTime: touch.timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        // 双指期间不动卡片；只认起手那根手指的移动（`numberOfTouches` 的等价把门）
        guard !zoomLocked, activeTouches.count == 1 else { return }
        guard var d = drag, let touch = dragTouch, touches.contains(touch) else { return }
        let p = touch.location(in: self)
        let dx = p.x - d.startPoint.x
        let dy = p.y - d.startPoint.y
        let dt = max(0.001, touch.timestamp - d.lastTime)          // 秒
        d.vx = (p.x - d.lastPoint.x) / CGFloat(dt * 1000)          // px/ms（与 Demo 同口径）
        d.vy = (p.y - d.lastPoint.y) / CGFloat(dt * 1000)
        d.peakV = max(d.peakV, abs(d.vx))
        d.lastPoint = p
        d.lastTime = touch.timestamp

        // 轴向锁定：一旦锁定就不再切换。来源: app.js:482-487
        if d.axis == nil {
            if abs(dx) < Tune.Gesture.axisPx && abs(dy) < Tune.Gesture.axisPx { drag = d; return }
            d.axis = abs(dx) > abs(dy) * Tune.Gesture.axisRatio ? .horizontal : .vertical
            if d.axis == .horizontal {
                d.rawdx = dx
                d.rawdy = dy
                drag = d
                holdBegin()
                d = drag ?? d
            }
        }

        if d.axis == .horizontal {
            let thr = thresholdPx
            d.rawdx = dx
            d.rawdy = dy
            // ① 起手「大狗」：横向位移刚过 9px 的第一瞬间，绝不等拍。来源: app.js:493
            if !d.phrase, abs(dx) >= Tune.Gesture.startPx {
                d.phrase = true
                delegate?.deckPhraseStart()
            }
            // 橡皮筋：越过阈值的部分只跟 42%。来源: app.js:494
            d.dx = abs(dx) > thr
                ? (dx > 0 ? 1 : -1) * (thr + (abs(dx) - thr) * Tune.Gesture.overshootDamping)
                : dx
            let progress = Double(abs(dx) / thr)
            let armed = progress >= 1
            if armed != d.armed {
                d.armed = armed
                if armed {
                    delegate?.deckPrecue()                  // 阈值预告：只震不响
                    d.jiao = true
                    delegate?.deckJiaoOn(progress: progress)  // ② 越过阈值：立刻起「叫」
                } else {
                    d.jiao = false
                    delegate?.deckJiaoOff()                 // ③ 拖回阈值内：立刻停
                }
            }
            if armed { delegate?.deckJiaoMove(progress: progress) }
        } else {
            // 下滑 = 回看上一张：第一张前面没东西可看 → 阻尼。来源: app.js:508-511
            let atFirst = cur == 0 && dy > 0
            d.dy = atFirst ? dy * Tune.Gesture.firstCardDamping : dy
            d.rawdy = dy
        }
        drag = d
        layoutCards(animated: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        releaseZoomLockIfIdle()
        guard let touch = dragTouch, touches.contains(touch) else { return }
        dragTouch = nil
        finishDrag(endTime: touch.timestamp)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        releaseZoomLockIfIdle()
        dragTouch = nil
        cancelDrag(relMs: 120)
    }

    /// 解锁单指语义的**唯一**出口：手指全离开、而且捏合识别器也不在进行中。
    ///
    /// 这一条很关键：捏合被识别的那一刻 UIKit 会给本视图发 `touchesCancelled`
    /// （`cancelsTouchesInView`），`activeTouches` 当场清空 —— 要是只看它就会在
    /// **两指还按着**的时候把单指语义放开，第三根手指落下就能挪卡片。
    private func releaseZoomLockIfIdle() {
        guard activeTouches.isEmpty else { return }
        switch pinch.state {
        case .began, .changed: return          // 捏合还在跑，继续锁
        default: zoomLocked = false
        }
    }

    /// 来源: app.js:516-539 `onUp()`
    private func finishDrag(endTime: TimeInterval? = nil) {
        guard let d = drag else { return }
        let thr = thresholdPx
        let st = step
        drag = nil

        #if DEBUG
        // v14-9：把每一次单指手势的判定结果落盘。这是"双指缩放没有动单指语义"这条
        // 产品红线的**可验证证据**：locked=1 的行一条都不该出现（缩放期间不接受单指判定），
        // 而 left/right/next/prev 的出现证明四种单指语义仍然照常工作。
        SCTrace.log(String(format: "SC_GEST axis=%@ dx=%.0f dy=%.0f vx=%.0f vy=%.0f thr=%.0f locked=%d",
                           d.axis.map { $0 == .horizontal ? "h" : "v" } ?? "-",
                           d.rawdx, d.rawdy, d.vx, d.vy, thr, zoomLocked ? 1 : 0))
        #endif

        switch d.axis {
        case .horizontal:
            holdRelease()
            let rawAbs = abs(d.rawdx)
            // 速度取"瞬时"与"峰值 × 0.8"的较大者。来源: app.js:521-522
            let speed = max(abs(d.vx), d.peakV * Tune.Gesture.peakVelocityWeight)
            let ok = rawAbs > thr
                || (speed > Tune.Gesture.flingSpeed && rawAbs > thr * Tune.Gesture.flingMinRatio)
            if ok {
                #if DEBUG
                SCTrace.log("SC_GEST out=commit-\(d.rawdx < 0 ? "left" : "right")")
                #endif
                commit(side: d.rawdx < 0 ? .left : .right,
                       anchor: d.anchor,
                       tilt: CutGeometry.tilt(fromTranslation: d.rawdx, dy: d.rawdy))
                return
            }
            #if DEBUG
            SCTrace.log("SC_GEST out=rebound（没过阈值，不标记）")
            #endif
            delegate?.deckAbort(relMs: Tune.Release.reboundMs)   // ④ 回弹：不删除
            layoutCards(animated: true)

        case .vertical:
            // 上滑 = 前进一张；下滑 = 回看上一张，永不结算。来源: app.js:528-537
            let goNext = (d.dy < -st * Tune.Gesture.verticalRatio)
                || (d.vy < -Tune.Gesture.verticalFlingSpeed && d.dy < -Tune.Gesture.verticalFlingMinPx)
            let goPrev = (d.dy > st * Tune.Gesture.verticalRatio)
                || (d.vy > Tune.Gesture.verticalFlingSpeed && d.dy > Tune.Gesture.verticalFlingMinPx)
            #if DEBUG
            SCTrace.log("SC_GEST out=\(goNext ? "next" : (goPrev ? "prev" : "vhold"))")
            #endif
            // v14-19 P0：这两条早退原来**直接 return，不排版**。
            // 前提是"会话层一定会换一张，@Published cur 一变 apply() 就会重排卡片"。
            // 可这个前提有洞：`cur` 停在队尾（这一组没发满）或已经在队头时，
            // 会话层什么都不动，SwiftUI 收不到通知，`apply()`/`layoutCards()` 都不会跑 ——
            // 卡片就永远停在手指松开的那个位置（被推上去一半，下半屏露出灰底）。
            // 用户看到的"往下滑滑不动、画面半死"就是这一下。
            // 所以：会话层没真的换牌 → 自己把卡片弹回去。
            if goNext {
                if delegate?.deckSkipForward() != true { layoutCards(animated: true) }
                return
            }
            if goPrev {
                if delegate?.deckStepBack() != true { layoutCards(animated: true) }
                return
            }
            layoutCards(animated: true)

        case nil:
            // 轴向没锁上 = 这根手指从头到尾没走出 axisPx（8pt）。这里原本只有"取消起手音"
            // 一件事，卡片上的单击没有任何既有用途 —— v10 把它给 Live Photo 用：
            // 再加一道**时长闸**，按住不放（那是「蓄力」那套手势的起手）不算点击。
            holdRelease()
            delegate?.deckAbort(relMs: 120)
            let quick = (endTime ?? d.lastTime) - d.startTime <= Tune.Gesture.tapMaxSec
            if quick { currentCard?.playLiveWithSound() }
            layoutCards(animated: true)
        }
    }

    private func cancelDrag(relMs: Double) {
        guard drag != nil else { return }
        drag = nil
        holdRelease()
        delegate?.deckAbort(relMs: relMs)
        layoutCards(animated: true)
    }

    // MARK: 双指捏合 → 缩放（v14 · 任务二）

    /// 单指语义**一个字都没改**：`UIPinchGestureRecognizer` 只在 `numberOfTouches == 2`
    /// 时才允许 begin（见 `gestureRecognizerShouldBegin`），单指怎么滑都不会走到这里。
    /// 反过来，捏合一旦 begin，UIKit 会给本视图发一次 `touchesCancelled`，
    /// 单指那条时间线（大狗 / 叫 / 标记）当场收干净 —— 缩放期间绝不会触发标记。
    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard let card = currentCard else { return }
        switch g.state {
        case .began:
            zoomLocked = true
            cancelDrag(relMs: Tune.Release.abortMs)
            let anchor = g.location(in: card)
            zoom = Zoom(anchor: anchor,
                        lastCentroid: g.location(in: self),
                        scale: 1,
                        maxScale: card.maxZoomScale)
            SCTrace.log("SC_ZOOM begin id=\(card.item?.id ?? "-") anchor="
                        + "\(Int(anchor.x)),\(Int(anchor.y)) max="
                        + String(format: "%.2f", card.maxZoomScale))
        case .changed:
            guard var z = zoom else { return }
            // 只剩一根手指（另一根抬了）就停在当前状态，不把缩放退化成"单指平移"
            guard g.numberOfTouches >= 2 else { zoom = z; return }
            let centroid = g.location(in: self)
            z.pan.x += centroid.x - z.lastCentroid.x
            z.pan.y += centroid.y - z.lastCentroid.y
            z.lastCentroid = centroid
            // 捏合比例 × 上一次的倍数；缩到 1 以下不给"缩小"（卡片堆本身就是满屏的）
            z.scale = min(z.maxScale, max(1, g.scale))
            zoom = z
            guard z.scale >= Tune.Zoom.activateScale || card.zoomScale > 1 else { return }
            card.applyZoom(scale: z.scale, anchor: z.anchor, pan: z.pan)
            card.requestZoomDetailIfNeeded()          // 够大了才去要"接近原图"那一版
        case .ended, .cancelled, .failed:
            let end = card.zoomScale
            zoom = nil
            card.resetZoom()                          // 默认回弹到原始大小（欠阻尼弹簧）
            if activeTouches.isEmpty { zoomLocked = false }   // 手指全离开才放开单指语义
            SCTrace.log("SC_ZOOM end scale=" + String(format: "%.2f", end))
        default:
            break
        }
    }

    // MARK: 纵向手势探针（v14-18，仅 DEBUG）

    #if DEBUG
    /// 驱动一次**纵向**手势，走的正是 `touchesMoved` 纵向分支 + `finishDrag()` 那条真实路径。
    ///
    /// 用户报的「往下滑滑不动」只在真机真实相册上复现，而这台 Mac 的 Xcode 没登开发者账号，
    /// 真机跑不了 XCUITest，命令行也造不出 `UITouch`。这里不伪造触摸、不另开后门：
    /// 把 `drag` 按真实位移填好（含 `cur == 0 && dy > 0` 的首张阻尼），`layoutCards` 一次，
    /// 再调同一个 `finishDrag()`。**判定与善后逻辑一个字都没绕开**，所以量到的就是真实结果。
    ///
    /// 落三行日志：`begin`（手势前的卡片位置）/ `dragging`（跟手到一半的位置）/
    /// `settled`（松手 450ms 后的位置）。`settled` 里 `homed=0` 就是"卡片没回位" ——
    /// 那正是用户看到的那块死界面。
    func debugVerticalDrag(dyPx: CGFloat) {
        guard bounds.height > 1 else { SCTrace.log("SC_VDRAG skip reason=no-bounds"); return }
        let st = step
        SCTrace.log(String(format: "SC_VDRAG begin dy=%.0f st=%.0f cur=%d q=%d cards=%d"
                           + " accepts=%d locked=%d ty0=%.1f",
                           dyPx, st, cur, queue.count, cardMap.count,
                           acceptsGestures ? 1 : 0, zoomLocked ? 1 : 0,
                           currentCard?.transform.ty ?? -9999))
        guard acceptsGestures, !zoomLocked, !queue.isEmpty else {
            SCTrace.log("SC_VDRAG skip reason=guard-rejected")   // 和 touchesBegan 同一道闸
            return
        }
        var d = Drag(startPoint: .zero, startTime: 0,
                     anchor: CGPoint(x: 0.5, y: 0.5), lastPoint: .zero, lastTime: 0)
        d.axis = .vertical
        // 与 touchesMoved 纵向分支逐字一致（app.js:508-511）
        let atFirst = cur == 0 && dyPx > 0
        d.dy = atFirst ? dyPx * Tune.Gesture.firstCardDamping : dyPx
        d.rawdy = dyPx
        drag = d
        layoutCards(animated: false)
        SCTrace.log(String(format: "SC_VDRAG dragging damped=%d dy=%.1f ty=%.1f",
                           atFirst ? 1 : 0, d.dy, currentCard?.transform.ty ?? -9999))
        finishDrag()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self else { return }
            let ty = self.currentCard?.transform.ty ?? -9999
            // 把渲染窗口里每一张卡片的纵向偏移都打出来：冻住的那张可能是 cur-1（下滑时
            // 从上方探头进来的那张），只看 cur 会漏掉
            let all = self.cardMap.values
                .map { String(format: "%.0f", $0.transform.ty) }
                .sorted().joined(separator: "/")
            SCTrace.log(String(format: "SC_VDRAG settled cur=%d q=%d ty=%.1f allTy=%@ homed=%d",
                               self.cur, self.queue.count, ty, all, abs(ty) < 1.0 ? 1 : 0))
        }
    }
    #endif

    // MARK: 删除的那一帧（来源: app.js:946-1016 的视觉部分）

    /// 顿帧时长。来源: app.js:637-640 `hitstopMs()`
    private func hitstopMs(combo: Int) -> Double {
        min(Tune.FX.hitstopMaxMs,
            Tune.FX.hitstopBaseMs + Tune.FX.hitstopGainMs * min(1, Double(combo) / Tune.FX.hitstopComboSpan))
            .rounded()
    }

    private func commit(side: SwipeSide, anchor: CGPoint, tilt: CGFloat) {
        guard cur >= 0, cur < queue.count else { return }
        let photo = queue[cur]
        let card = cardMap[photo.id]
        holdClear()                                   // 先把蓄力形变复位，再量尺寸做切开

        // 先把这张卡从池子里摘掉：接下来它要以"两片"的形式活在特效层
        let snapshot = card?.photoSnapshot()
        let transform = card?.transform ?? curBase
        cardMap.removeValue(forKey: photo.id)
        card?.removeFromSuperview()

        guard let result = delegate?.deckCommit(side: side) else {
            // 业务层拒绝（组末等菜单 / 正在演出）→ 卡片会在下一次 apply 里重建
            layoutCards(animated: true)
            return
        }

        let dir = side.dir
        let color = Tune.tierColor(index: result.tierIndex)
        let hs = hitstopMs(combo: result.combo)
        let shakeAmp = max(2, result.tierIndex >= 0 ? Tune.tiers[result.tierIndex].shake : 2)

        fx?.hitstop(ms: hs)
        fx?.whiteFlash(Tune.FX.whiteFlashDelete)
        fx?.shake(amplitude: shakeAmp)

        if let snapshot, let host = flyLayer {
            let gm = CutGeometry(size: cardRect.size, anchor: anchor, tiltDeg: tilt)
            SliceEffect.play(.init(snapshot: snapshot,
                                   layoutFrame: cardRect,
                                   transform: transform,
                                   cornerRadius: PhotoCardView.cornerRadius,
                                   geometry: gm,
                                   dir: dir,
                                   combo: result.combo,
                                   tierIndex: result.tierIndex,
                                   hitstopMs: hs),
                              in: host)
        }
        fx?.recoil(dir: dir)
        fx?.edgeHit(dir: dir, color: color)
        fx?.edgePulse(color: color,
                      level: result.tierIndex >= 0 ? Tune.tiers[result.tierIndex].lv : 0)

        layoutCards(animated: true)
    }

    /// A37：里程碑那一下的轻微慢放（`#app.slowmo { --anim: 1.18 }`，150ms）。
    /// Demo 是用 CSS 变量缩放所有卡片过渡时长，这里等价成一个乘在 `Anim.run` 上的系数 ——
    /// 只影响"排布过渡"，不影响切开/飞出（那两段在特效层，Demo 也不受 --anim 控制）。
    private var animScale: Double = 1

    private func slowmo() {
        animScale = Tune.FX.slowmoScale
        Anim.after(Tune.FX.slowmoMs) { [weak self] in self?.animScale = 1 }
    }

    /// 里程碑的纯视觉部分（每 5 连一次）。来源: app.js:616-629 `milestone()`
    ///
    /// 返回字号档位 `big`（1/2/3），由调用方转给连击角标（A19）；不是里程碑就返回 nil。
    @discardableResult
    func playMilestone(combo: Int) -> Int? {
        guard combo > 0, combo % Tune.Session.milestoneEvery == 0 else { return nil }
        let big = combo % 20 == 0 ? 3 : (combo % 10 == 0 ? 2 : 1)
        fx?.whiteFlash(Tune.FX.whiteFlashMilestoneBase + Tune.FX.whiteFlashMilestoneStep * Double(big))
        let base = tierIndex >= 0 ? Tune.tiers[tierIndex].shake : 4
        fx?.shake(amplitude: base + CGFloat(big) * 2)
        slowmo()
        return big
    }
}

// MARK: - 手势依赖关系（v14 · 任务二）

extension DeckView: UIGestureRecognizerDelegate {

    /// 捏合**只在真的有两根手指**时才开始。这一条就是"单指语义完全不变"的执行点：
    /// 单指滑动期间 `numberOfTouches == 1`，捏合永远 begin 不了，也就不会给本视图
    /// 发 `touchesCancelled` 把正在进行的标记手势打断。
    /// 注意 `override`：`gestureRecognizerShouldBegin` 同时是 `UIView` 自己的方法
    /// （UIView 早就"实现"了这个 delegate 方法用来管自己身上的识别器），不加 override 编译不过。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pinch else { return true }
        return acceptsGestures && gestureRecognizer.numberOfTouches >= 2 && currentCard != nil
    }

    /// 不和任何别的识别器同时识别：舞台上只有这一个识别器，卡片上的单指是 `touches*` 直接处理的，
    /// 两者的互斥靠 `zoomLocked` / `dragTouch`，不靠"同时识别"这种含糊状态。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }
}

#if DEBUG
extension DeckView {

    /// v14 · 任务二真机验收（`SC_ZOOM=<倍数>`）：真机上没法让脚本捏两根手指，
    /// 所以这里**走和手势完全同一条代码路径**（`applyZoom` + `requestZoomDetailIfNeeded`）
    /// 把缩放做出来，把"放大后取到的像素"打进日志，2.5s 后按松手那条路回弹。
    /// 手势识别本身（两指才 begin、单指不受影响）不在这条路里，需要真手指验证。
    func debugZoom(scale: CGFloat) {
        guard let card = currentCard else {
            SCTrace.log("SC_ZOOM probe abort（当前没有卡片）")
            return
        }
        let target = min(card.maxZoomScale, max(1, scale))
        let anchor = CGPoint(x: card.bounds.midX, y: card.bounds.midY)
        SCTrace.log("SC_ZOOM probe begin want=" + String(format: "%.2f", scale)
                    + " applied=" + String(format: "%.2f", target)
                    + " max=" + String(format: "%.2f", card.maxZoomScale))
        card.applyZoom(scale: target, anchor: anchor, pan: .zero)
        card.requestZoomDetailIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak card] in
            card?.resetZoom()
            SCTrace.log("SC_ZOOM probe end（已回弹）")
        }
    }
}
#endif
