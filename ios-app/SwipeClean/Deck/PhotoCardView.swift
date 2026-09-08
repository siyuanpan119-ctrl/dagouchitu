//
//  PhotoCardView.swift
//  一张卡片 —— 对应 Demo 的 buildCard()（app.js:250-268）与 .card / .ov / .stamp 样式
//
//  v7 视觉对齐（A21–A29）。这一版把卡片按 Demo 的**图层结构**重搭了一遍，之前最要命的三处：
//    · A21 阴影：`clipsToBounds + masksToBounds` 把 `0 24px 60px -22px` 的落影**整块裁掉了**，
//      卡片和 #0a0b0f 背景之间没有任何层次。现在拆成「外壳出影 + 内容裁剪」两层。
//    · A23 `.ov`：Demo 最主要的颜色反馈（满卡渐变，左红 / 右橙→紫）在 iOS 上**根本不存在**，
//      只有一枚小红牌淡入。现在补两层 CAGradientLayer，`opacity = min(1,|dx|/thr) × 0.95`。
//    · A29 蓄力：只改了被裁掉的那层阴影 → 屏幕上零反馈。现在补描边 + 外发光 + 内层呼吸渐变。
//  以及 A24/A25（印章改成 Demo 的透明白框竖排、居中）、A27（armed 用方向色不是等级色）、
//  A22（1px 亮描边）、A28（信息胶囊按 `.pill-soft` 规格）。
//
//  图层结构（自下而上）：
//    self            出影（masksToBounds = false）+ armed 环
//      glow          蓄力外发光（独立一层，免得和落影抢同一个 shadow 槽）
//      content       裁剪层（radius 22 / clipsToBounds）
//        imageView   照片
//        liveHost    Live Photo 播放层的容器（v10；只有 Live 照片才在里面塞 PHLivePhotoView）
//        ovLeft/ovRight   `.ov` 渐变（跟手渐显）
//        breath      蓄力内层呼吸渐变
//        stampLeft/stampRight
//        pill
//
//  v6：取图走 PhotoLibraryService 的双层通道（先本机、再按需联网）。
//  三种结果各有归宿：
//    · 拿到图        → 显示（v15 ②：右上角那枚"这一版是从 iCloud 取回来的"云角标已删除）
//    · 离线取不到    → 报给上层（DeckView → 会话层），由会话层跳过这一张
//    · 其他失败      → 静默停掉转圈，保留 #14161c 占位底，不打扰用户
//

import Photos
import PhotosUI
import UIKit

final class PhotoCardView: UIView {

    /// 圆角照搬 Demo（styles.css `.card { border-radius: 22px }`）
    static let cornerRadius: CGFloat = Tune.Chrome.Card.cornerRadius

    private typealias C = Tune.Chrome.Card

    private(set) var item: PhotoItem?

    /// 裁剪层：照片 / 渐变 / 印章都在它里面，圆角与 overflow:hidden 由它负责。
    /// self 只负责出影 —— 这是 A21 的关键，两件事不能由同一层干。
    private let content = UIView()
    private let imageView = UIImageView()
    /// Live 播放层的容器。**必须在 init 里就插在 imageView 之上**：`.ov` 渐变 / 呼吸 / 印章
    /// 都是直接加在 `content.layer` 上的 sublayer，谁先插进去谁在下面 —— 播放层要是等到
    /// 运行时再 addSubview，它的 layer 会排到渐变**上面**，把 A23 的颜色反馈整块盖掉。
    private let liveHost = UIView()
    private var liveView: PHLivePhotoView?
    private let loading = UIActivityIndicatorView(style: .medium)
    private let ovLeft = CAGradientLayer()
    private let ovRight = CAGradientLayer()
    private let breath = CAGradientLayer()
    private let glow = CALayer()
    private let armedRing = CALayer()
    private let stampLeft = StampView(sign: -1)
    private let stampRight = StampView(sign: 1)
    private let footer = UILabel()
    private let footerBackdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let footerTint = UIView()
    // v15 ②：右上角的云角标（cloudBadge / cloudIcon）整枚删除。
    // 用户看不懂它是什么意思，而它想说的那件事（图从哪来）对"该不该删这张"毫无帮助。
    // 它是 content 的子视图、frame 手算、只有 alpha 一个状态 —— 删掉不留占位，
    // 也不参与任何布局链（左上角 LIVE 角标、底部信息胶囊的 frame 都不引用它）。
    /// 左上角「LIVE」角标：这张是 Live Photo，点一下能播（v10）
    private let liveBadge = UIView()
    private let liveIcon = UIImageView()
    private let liveLabel = UILabel()
    private var requestToken = UUID()
    /// 进行中的取图请求（换图时要取消，别让旧请求占着网络）
    private var requestHandle: Int?
    /// 这张卡已经贴上过"非 degraded 的终版"（之后任何低清回调都不许覆盖它）
    private var deliveredFinal = false
    /// 这张在 iCloud 上、本地取不到、当前又没网
    private(set) var isOfflineUnavailable = false
    /// 上报"这张现在取不到"（由 DeckView 接到会话层）
    var onOfflineUnavailable: ((PhotoItem) -> Void)?
    private var holding = false

    // ---- Live Photo（v10）----
    /// 进行中的 Live 请求
    private var liveHandle: Int?
    private var livePhoto: PHLivePhoto?
    /// 这张卡"成为当前张"时自动播的那一次已经播过了（只播一次，不循环）
    private var didAutoPlayLive = false
    /// 现在是不是当前那张（由 DeckView 告知）
    private var isCurrentCard = false
    /// 正在播用户点出来的那一遍（有声）
    private var playingWithSound = false
    /// v11 诊断：`willBeginPlayback` 有没有真的回来过（区分"没起播"和"起播了但没渲染"）
    private var liveBeginSeen = false
    /// 起播代号：每次发起播放 +1，异步块靠它判断"我这次还算不算最新的那次"
    private var liveStartGen = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false

        // ---- A21：外壳只出影 ----
        // CSS 的 `0 24px 60px -22px rgba(0,0,0,.95)`：spread -22 会把阴影形状先缩 22 再模糊，
        // iOS 没有 spread，只能用 shadowPath 把"发影的形状"收进去近似（见 layoutSubviews）。
        layer.masksToBounds = false
        clipsToBounds = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = Float(C.shadowAlpha)
        layer.shadowRadius = C.shadowRadius
        layer.shadowOffset = CGSize(width: 0, height: C.shadowOffsetY)

        // 蓄力外发光：`0 0 34px -8px color-mix(tier 46%, transparent)`。
        // 单独一层是因为 CALayer 只有一个 shadow 槽，落影已经占掉了。
        glow.shadowOffset = .zero
        glow.shadowRadius = C.holdGlowRadius
        glow.shadowOpacity = 0
        glow.cornerRadius = Self.cornerRadius
        glow.cornerCurve = .continuous
        layer.addSublayer(glow)

        // ---- 裁剪层 ----
        content.layer.cornerRadius = Self.cornerRadius
        content.layer.cornerCurve = .continuous
        content.clipsToBounds = true
        content.backgroundColor = Tune.ui(C.fill)                     // #14161c
        // A22：第二层 `0 0 0 1px rgba(255,255,255,.07)`，卡片和深色背景之间的分界线
        content.layer.borderWidth = 1
        content.layer.borderColor = UIColor(white: 1, alpha: C.hairlineAlpha).cgColor
        addSubview(content)

        // v11：用户口径覆盖 Demo —— 主图从"填满裁切"改成 **aspect-fit**（完整显示、不裁内容，
        // 两侧或上下留空）。用户原话：「图片尺寸被固定了，横拍的图显示不全。应该在屏幕内
        // 撑满展示，但是不超出屏幕，可以留空。」Web Demo 的 `object-fit: cover` 在这一点上
        // 被产品口径推翻。留空处露出来的就是 `content` 的卡片底色 #14161c（`C.fill`，
        // 和卡片占位底同一个常量，不是新造的色值）。
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        content.addSubview(imageView)

        // Live 播放层容器：常态透明，只在播放那一小段淡入。
        // 这样卡片上"平时"看到的始终是取图链路给的高清静态图（v10-1~v10-3 的成果），
        // 不会被 PHLivePhotoView 自带的那版静止帧顶掉。
        liveHost.isUserInteractionEnabled = false
        liveHost.clipsToBounds = true
        liveHost.alpha = 0
        content.addSubview(liveHost)
        if UIProbe.flat {
            // 取色探针：底图换成纯灰 #808080，叠加层的真实混合结果才能被反算出来
            imageView.isHidden = true
            content.backgroundColor = UIColor(white: 128.0 / 255, alpha: 1)
        }

        // ---- A23：`.ov` 满卡渐变 ----
        // 左：`linear-gradient(270deg, transparent, hsla(354,90%,46%,.7))` → 红在左、右透明
        // 右：`linear-gradient(90deg, transparent, hsla(24,96%,46%,.5), hsla(288,88%,48%,.7))`
        //     → 左透明、橙在中、紫在右
        // CSS 角度是"渐变前进方向"（270deg = 指向左），CAGradientLayer 用起止点，所以要反着写。
        //
        // v8：色标不再用 `UIColor.clear`。CSS 的 `transparent` 在**预乘 alpha** 里插值 ——
        // 只掉 alpha、色相不变；`UIColor.clear` 是透明**黑**，CoreGraphics 又是非预乘插值，
        // 于是整条渐变一路被拉向黑色，跟手时整张卡比 Demo 灰一大截。
        // 现在按 CSS 曲线重采样（`Tune.cssGradient`），透明端用同色相 alpha 0。
        let ovLeftColor = Tune.ui(C.overlayLeftColor)
        let ovRightMid = Tune.ui(C.overlayRightMidColor)
        let ovRightEnd = Tune.ui(C.overlayRightEndColor)

        ovLeft.startPoint = CGPoint(x: 1, y: 0.5)
        ovLeft.endPoint = CGPoint(x: 0, y: 0.5)
        if UIProbe.legacyClearStops {
            ovLeft.colors = [UIColor.clear.cgColor, ovLeftColor.cgColor]
            ovLeft.locations = [NSNumber(value: 0), NSNumber(value: 1)]
        } else {
            let g = Tune.cssGradient([(Tune.fadeOut(ovLeftColor), 0), (ovLeftColor, 1)])
            ovLeft.colors = g.colors
            ovLeft.locations = g.locations
        }
        ovLeft.opacity = 0

        ovRight.startPoint = CGPoint(x: 0, y: 0.5)
        ovRight.endPoint = CGPoint(x: 1, y: 0.5)
        if UIProbe.legacyClearStops {
            ovRight.colors = [UIColor.clear.cgColor, ovRightMid.cgColor, ovRightEnd.cgColor]
            ovRight.locations = [NSNumber(value: 0), NSNumber(value: 0.5), NSNumber(value: 1)]
        } else {
            let g = Tune.cssGradient([(Tune.fadeOut(ovRightMid), 0), (ovRightMid, 0.5), (ovRightEnd, 1)])
            ovRight.colors = g.colors
            ovRight.locations = g.locations
        }
        ovRight.opacity = 0
        content.layer.addSublayer(ovLeft)
        content.layer.addSublayer(ovRight)

        // A29：内层呼吸 `radial-gradient(120% 90% at 50% 110%, tier 20%, transparent 62%)`
        breath.type = .radial
        breath.startPoint = C.holdInnerCenter
        breath.endPoint = CGPoint(x: C.holdInnerCenter.x + C.holdInnerRadius.x,
                                  y: C.holdInnerCenter.y + C.holdInnerRadius.y)
        breath.locations = [NSNumber(value: 0), NSNumber(value: Double(C.holdInnerStopEnd))]
        breath.opacity = 0
        content.layer.addSublayer(breath)

        loading.color = UIColor(white: 1, alpha: 0.6)
        content.addSubview(loading)

        // A25：印章**居中于卡片**（Demo 的 `.ov { display:flex; align-items:center; justify-content:center }`），
        // 不是贴左 / 贴右上。
        stampLeft.alpha = 0
        stampRight.alpha = 0
        content.addSubview(stampLeft)
        content.addSubview(stampRight)

        // A28：信息胶囊 `.pill.pill-soft` —— 底 rgba(0,0,0,.46) + blur(8) + 1px rgba(255,255,255,.14)
        footerBackdrop.layer.cornerRadius = C.pillCornerRadius
        footerBackdrop.layer.cornerCurve = .continuous
        footerBackdrop.clipsToBounds = true
        footerBackdrop.layer.borderWidth = 1
        footerBackdrop.layer.borderColor = UIColor(white: 1, alpha: C.pillBorderAlpha).cgColor
        footerTint.backgroundColor = UIColor(white: 0, alpha: C.pillBackdropAlpha)
        footerBackdrop.contentView.addSubview(footerTint)
        content.addSubview(footerBackdrop)

        footer.font = .systemFont(ofSize: C.pillFontSize, weight: Tune.Chrome.weight(css: C.pillFontWeightCSS))
        footer.textColor = UIColor(white: 1, alpha: C.pillTextAlpha)
        footer.layer.shadowColor = UIColor.black.cgColor
        footer.layer.shadowOpacity = Float(C.pillTextShadowAlpha)
        footer.layer.shadowRadius = C.pillTextShadowRadius
        footer.layer.shadowOffset = CGSize(width: 0, height: C.pillTextShadowOffsetY)
        content.addSubview(footer)

        // Live 角标：套 Demo `.tag` 的壳（10/700、padding 4×8、radius 7、底 .42、1px .16），
        // 只是放在**左上角**，内容是 SF Symbol `livephoto` + 「LIVE」。
        // 一个色值都没新造：全部来自 Tune.Chrome.Card 的 tag* 常量。
        liveBadge.backgroundColor = UIColor(white: 0, alpha: C.tagBackdropAlpha)
        liveBadge.layer.cornerRadius = C.tagCornerRadius
        liveBadge.layer.cornerCurve = .continuous
        liveBadge.layer.borderWidth = 1
        liveBadge.layer.borderColor = UIColor(white: 1, alpha: C.tagBorderAlpha).cgColor
        liveBadge.alpha = 0
        liveIcon.image = UIImage(systemName: "livephoto")
        liveIcon.tintColor = .white
        liveIcon.contentMode = .scaleAspectFit
        liveBadge.addSubview(liveIcon)
        liveLabel.text = "LIVE"
        liveLabel.font = .systemFont(ofSize: C.tagFontSize, weight: Tune.Chrome.weight(css: 700))
        liveLabel.textColor = .white
        liveBadge.addSubview(liveLabel)
        content.addSubview(liveBadge)

        // A27：armed 环用**方向色**（左 --del-l / 右 --del-r），2px。
        // CSS 的 `0 0 0 2px` 长在盒子外面，iOS 只能画在里面，视觉上等价。
        armedRing.borderWidth = C.armedBorderWidth
        armedRing.cornerRadius = Self.cornerRadius
        armedRing.cornerCurve = .continuous
        armedRing.opacity = 0
        layer.addSublayer(armedRing)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未使用") }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
        imageView.frame = bounds
        // v11：播放层跟着静态图用同一套 fit 规则。
        // `PHLivePhotoView` 自己怎么缩放内容没有公开保证（`contentMode` 对它不一定生效），
        // 所以这里把**容器本身**收成和照片同比例的那块 fit 矩形 —— 这样无论它内部是
        // fill 还是 fit，画面都和 imageView 里的静态图严丝合缝，切换时不会跳。
        let fit = fittedPhotoRect()
        liveHost.frame = fit
        liveView?.frame = CGRect(origin: .zero, size: fit.size)
        ovLeft.frame = bounds
        ovRight.frame = bounds
        breath.frame = bounds
        glow.frame = bounds
        armedRing.frame = bounds
        loading.center = CGPoint(x: bounds.midX, y: bounds.midY)

        // A25：印章居中
        let ls = stampLeft.intrinsicContentSize
        stampLeft.bounds = CGRect(origin: .zero, size: ls)
        stampLeft.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let rs = stampRight.intrinsicContentSize
        stampRight.bounds = CGRect(origin: .zero, size: rs)
        stampRight.center = CGPoint(x: bounds.midX, y: bounds.midY)

        // A28：`.card-foot { left:10; bottom:10 }`，胶囊高度由字体 + padding 决定（不再写死 30）
        footer.sizeToFit()
        let pillH = ceil(footer.bounds.height) + C.pillPaddingV * 2
        let pillW = min(bounds.width * 0.78, ceil(footer.bounds.width) + C.pillPaddingH * 2)
        footerBackdrop.frame = CGRect(x: C.pillInset, y: bounds.height - C.pillInset - pillH,
                                      width: pillW, height: pillH)
        footerTint.frame = footerBackdrop.bounds
        footer.frame = footerBackdrop.frame.insetBy(dx: C.pillPaddingH, dy: C.pillPaddingV)

        let tagH = ceil(C.tagFontSize * 1.2) + C.tagPaddingV * 2

        // Live 角标：左上角，同一个 tagInset / tagH，宽度按「图标 + 4 + LIVE」算
        liveLabel.sizeToFit()
        let liveIconW = C.tagFontSize + 2
        let liveW = C.tagPaddingH * 2 + liveIconW + 4 + ceil(liveLabel.bounds.width)
        liveBadge.frame = CGRect(x: C.tagInset, y: C.tagInset, width: liveW, height: tagH)
        liveIcon.frame = CGRect(x: C.tagPaddingH, y: C.tagPaddingV,
                                width: liveIconW, height: tagH - C.tagPaddingV * 2)
        liveLabel.frame = CGRect(x: liveIcon.frame.maxX + 4, y: 0,
                                 width: ceil(liveLabel.bounds.width), height: tagH)

        updateShadowPaths()
    }

    /// 照片在卡片里 aspect-fit 之后真正占的那块矩形（v11）。
    ///
    /// 尺寸优先用**已经贴上去的图**，其次用 asset 的 `pixelWidth/Height`；两个都没有
    /// （图还没到）就退回整张卡 —— 这一刻播放层是透明的，看不见，等图到了会重新布一次。
    private func fittedPhotoRect() -> CGRect {
        let w: CGFloat
        let h: CGFloat
        if let size = imageView.image?.size, size.width > 0, size.height > 0 {
            w = size.width; h = size.height
        } else if let item, item.pixelWidth > 0, item.pixelHeight > 0 {
            w = CGFloat(item.pixelWidth); h = CGFloat(item.pixelHeight)
        } else {
            return bounds
        }
        guard bounds.width > 1, bounds.height > 1 else { return bounds }
        let scale = min(bounds.width / w, bounds.height / h)
        let size = CGSize(width: w * scale, height: h * scale)
        return CGRect(x: (bounds.width - size.width) / 2,
                      y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// CSS `spread` 的近似：把"发影的形状"按 spread 收缩，再交给 shadowRadius 模糊。
    /// 落影 spread -22、蓄力外发光 spread -8。
    private func updateShadowPaths() {
        let dropInset = -C.shadowSpread                              // -(-22) = 22
        let dropRect = bounds.insetBy(dx: dropInset, dy: dropInset)
        if dropRect.width > 1, dropRect.height > 1 {
            layer.shadowPath = UIBezierPath(roundedRect: dropRect,
                                            cornerRadius: max(1, Self.cornerRadius - dropInset)).cgPath
        }
        let glowInset: CGFloat = 8
        let glowRect = bounds.insetBy(dx: glowInset, dy: glowInset)
        if glowRect.width > 1, glowRect.height > 1 {
            glow.shadowPath = UIBezierPath(roundedRect: CGRect(origin: CGPoint(x: glowInset, y: glowInset),
                                                              size: glowRect.size),
                                           cornerRadius: max(1, Self.cornerRadius - glowInset)).cgPath
        }
    }

    // MARK: 内容

    func configure(item: PhotoItem, targetSize: CGSize) {
        guard self.item?.id != item.id else { return }
        if let handle = requestHandle {
            PhotoLibraryService.shared.cancelDisplayRequest(handle)
            requestHandle = nil
        }
        self.item = item
        imageView.image = nil
        deliveredFinal = false
        resetZoom(animated: false)           // v14：卡片复用时缩放态必须归零
        teardownLive()                       // 卡片复用：上一张的 Live 必须停干净
        liveBadge.alpha = item.isLive ? 1 : 0
        if item.isLive { prepareLive(for: item, targetSize: targetSize) }
        isOfflineUnavailable = false
        loading.startAnimating()
        footer.text = Self.footerText(for: item)
        setNeedsLayout()

        let token = UUID()
        requestToken = token
        requestHandle = PhotoLibraryService.shared.requestDisplayImage(for: item,
                                                                       targetSize: targetSize,
                                                                       fit: true) {
            [weak self] outcome in
            // token 守卫：卡片被复用（用户滑得快）时，旧请求的回调不许覆盖新照片
            guard let self, self.requestToken == token else { return }
            // v10 一致性校验：回调带着它当初问的那张 item，和卡片现在挂的那张必须是同一张。
            // token 已经能挡住绝大多数复用，这一条挡的是"同一 token 内 item 被换掉"的边角。
            guard self.item?.id == item.id else { return }
            switch outcome {
            // fromCloud 仍然要接：v15 ② 删的只是那枚给用户看的云角标，
            // 「这一版是不是联网取回来的」这条**取证日志**（SC_IMG cloud=）还得留着。
            case .ready(let image, let isFinal, let fromCloud):
                // v10 时序保护：高清已经贴上去之后，慢半拍回来的低清不许再覆盖
                guard !(self.deliveredFinal && !isFinal) else { return }
                self.imageView.image = image
                // v11：fit 矩形要按"真正贴上去这一版"的比例重算（播放层跟着它走）
                self.setNeedsLayout()
                if isFinal {
                    self.deliveredFinal = true
                    self.loading.stopAnimating()
                    self.requestHandle = nil
                    // 验收埋点：卡片上真正贴出去的那一版有多少像素（对着卡片 pt 尺寸看倍率）
                    let fit = self.fittedPhotoRect()
                    let shownPx = CGSize(width: (image.size.width * image.scale).rounded(),
                                         height: (image.size.height * image.scale).rounded())
                    // v12：把"够不够清晰"变成可判定的量。
                    //   needPx  = 照片按 aspect-fit 缩进 targetSize 后应有的像素（不放大）
                    //   fitNeed = 屏幕上真正占的那块矩形 × screenScale（人眼的合格线）
                    //   ratio   = 交付像素 / needPx（<1 就是被 PhotoKit 降级了）
                    let assetPx = CGSize(width: CGFloat(item.pixelWidth),
                                         height: CGFloat(item.pixelHeight))
                    let needPx = PixelFit.fitted(assetPx, into: targetSize)
                    let fitNeed = CGSize(width: (fit.width * UIScreen.main.scale).rounded(),
                                         height: (fit.height * UIScreen.main.scale).rounded())
                    let ratio = needPx.width > 0 ? shownPx.width / needPx.width : 0
                    SCTrace.log("SC_IMG card target="
                                + "\(Int(targetSize.width))x\(Int(targetSize.height)) shown="
                                + "\(Int(shownPx.width))x\(Int(shownPx.height))"
                                + " assetPx=\(item.pixelWidth)x\(item.pixelHeight)"
                                + " needPx=\(Int(needPx.width))x\(Int(needPx.height))"
                                + " fitNeedPx=\(Int(fitNeed.width))x\(Int(fitNeed.height))"
                                + " ratio=\(String(format: "%.2f", ratio))"
                                + " cardPt=\(Int(self.bounds.width))x\(Int(self.bounds.height))"
                                // v11：fit 之后照片真正占的 pt 尺寸 —— 清晰度要看
                                // shown 是不是 ≥ fitPt × screenScale
                                + " fitPt=\(Int(fit.width))x\(Int(fit.height))"
                                + " cloud=\(fromCloud)"
                                + " screenScale=\(UIScreen.main.scale) live=\(item.isLive)")
                }
            case .unavailableOffline:
                self.loading.stopAnimating()
                self.requestHandle = nil
                self.isOfflineUnavailable = true
                self.onOfflineUnavailable?(item)
            case .failed:
                self.loading.stopAnimating()
                self.requestHandle = nil
            }
        }
    }

    // MARK: Live Photo（v10）

    /// 播放层按需创建：普通照片一分钱不花（`PHLivePhotoView` 自带一套 AVPlayer 家当）。
    private func ensureLiveView() -> PHLivePhotoView {
        if let liveView { return liveView }
        // v11：初始 frame 就用 fit 矩形（`liveHost` 已经是那块矩形，这里填满它即可）
        let v = PHLivePhotoView(frame: CGRect(origin: .zero, size: fittedPhotoRect().size))
        // 手势**全部**归 DeckView：长按仍然属于"左右滑那套"（蓄力），不许被播放层吃掉。
        v.isUserInteractionEnabled = false
        v.isMuted = true
        v.contentMode = .scaleAspectFit          // v11：和静态图同一套 fit 规则
        v.clipsToBounds = true
        v.delegate = self
        liveHost.addSubview(v)
        liveView = v
        return v
    }

    /// 要一份 PHLivePhoto。自动播那次先只问本机（不联网）。
    ///
    /// v11：本机拿不到时**补一次联网请求**（`allowNetwork: true`）。开了「优化 iPhone
    /// 储存空间」的相册里，Live 的那段视频经常只在 iCloud 上，第一层永远回 nil ——
    /// 那样 `livePhoto` 一直是空的，自动播也就永远不会发生。
    private func prepareLive(for item: PhotoItem, targetSize: CGSize, allowNetwork: Bool = false) {
        let handle = PhotoLibraryService.shared.requestLivePhoto(for: item,
                                                                targetSize: targetSize,
                                                                allowNetwork: allowNetwork) {
            [weak self] live in
            guard let self, self.item?.id == item.id else { return }
            guard let live else {
                self.liveHandle = nil
                // 本机没有 → 有网就联网再要一次（只补这一次，不无限重试）
                if !allowNetwork, NetworkReachability.shared.isOnline {
                    self.prepareLive(for: item, targetSize: targetSize, allowNetwork: true)
                }
                return
            }
            self.livePhoto = live
            // 正在播用户点出来的那一遍时不换 livePhoto（会把播放打断）
            if !self.playingWithSound {
                let v = self.ensureLiveView()
                if v.livePhoto !== live { v.livePhoto = live }
            }
            self.liveHandle = nil
            // 请求回来得比"成为当前张"晚是常事，补一次自动播
            self.autoPlayLiveIfNeeded()
        }
        liveHandle = handle
    }

    /// DeckView 在每次排布时告知"你是不是当前那张"。
    func setCurrent(_ on: Bool) {
        guard isCurrentCard != on else { return }
        isCurrentCard = on
        if on {
            autoPlayLiveIfNeeded()
        } else {
            stopLive()
            resetZoom(animated: false)       // v14：滑走的那张不留缩放态
        }
    }

    /// 滑到就自动播一次：**静音**、只播一次、不循环。
    ///
    /// v11：播放风格从 `.hint` 改成 `.full`（静音）。`.hint` 是系统「照片」App 里滚动时
    /// 那种几百毫秒的轻微动感 —— 在我们这种满屏卡片上，用户的原话就是"live 图没有播放"。
    /// 「自动播一次」要成立，得是**看得出来在动**的一遍；声音仍然只归用户主动那一次。
    private func autoPlayLiveIfNeeded() {
        guard isCurrentCard, !didAutoPlayLive, livePhoto != nil else { return }
        didAutoPlayLive = true
        startLive(style: .full, muted: true, tag: "auto")
    }

    /// 起播的**唯一**入口。
    ///
    /// v11 修的就是这里：`PHLivePhotoView` 拿到 `livePhoto` 之后要自己异步准备一遍内容，
    /// 在**同一个 runloop 里**紧接着调 `startPlayback(with:)` 会被静默丢掉 ——
    /// 实测证据（handoff/v11-verify/before-sc-trace.log）：4 次起播，
    /// `willBeginPlayback` 一次都没回来、`didEndPlayback` 也没有，画面自然一动不动。
    /// 三处一起改：
    ///   ① 内容没变就**不重设** `livePhoto`（重设等于把准备状态推回起点，点第二次永远播不了）；
    ///   ② `startPlayback` 挪到下一个 runloop；
    ///   ③ 0.45s 没收到 `willBeginPlayback` 就补一次（系统偶尔会吞掉第一次）。
    private func startLive(style: PHLivePhotoViewPlaybackStyle, muted: Bool, tag: String) {
        guard let live = livePhoto else { return }
        let v = ensureLiveView()
        if v.livePhoto !== live { v.livePhoto = live }
        v.isMuted = muted
        showLiveHost(true)
        liveBeginSeen = false
        liveStartGen &+= 1
        let gen = liveStartGen
        DispatchQueue.main.async { [weak self] in
            guard let self, self.liveStartGen == gen, let v = self.liveView else { return }
            v.startPlayback(with: style)
            SCTrace.log("SC_LIVE start tag=\(tag) style=\(style == .full ? "full" : "hint") "
                        + "muted=\(v.isMuted) id=\(self.item?.id ?? "-") " + self.liveDiag(v))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.liveStartGen == gen, let v = self.liveView else { return }
                guard !self.liveBeginSeen else { return }
                SCTrace.log("SC_LIVE retry tag=\(tag) " + self.liveDiag(v))
                v.startPlayback(with: style)
            }
        }
        watchLiveBegin(tag: tag)
    }

    /// v11 诊断：起播那一刻播放层到底处在什么状态（这些量才是"没播"的第一手证据）
    private func liveDiag(_ v: PHLivePhotoView) -> String {
        "hostAlpha=\(liveHost.alpha) hostHidden=\(liveHost.isHidden) selfAlpha=\(alpha)"
        + " win=\(window != nil) vFrame=\(Int(v.frame.width))x\(Int(v.frame.height))"
        + " cardPt=\(Int(bounds.width))x\(Int(bounds.height))"
        + " hasContent=\(v.livePhoto != nil)"
    }

    /// v11 诊断：起播后 0.6s 检查 `willBeginPlayback` 到底有没有来过
    private func watchLiveBegin(tag: String) {
        liveBeginSeen = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            SCTrace.log("SC_LIVE watchdog tag=\(tag) beganSeen=\(self.liveBeginSeen) "
                        + "hostAlpha=\(self.liveHost.alpha)")
        }
    }

    /// 单击卡片：完整播一遍，**这一遍有声**（播完自动恢复静音）。
    /// 本机没有可播的 Live（比如「优化存储」把视频留在云上）时才允许联网去要一份。
    func playLiveWithSound() {
        guard let item, item.isLive else { return }
        guard livePhoto != nil else {
            guard liveHandle == nil else { return }
            liveHandle = PhotoLibraryService.shared.requestLivePhoto(
                for: item, targetSize: bounds.size, allowNetwork: true) { [weak self] live in
                    guard let self, self.item?.id == item.id, let live else { return }
                    self.livePhoto = live
                    self.liveHandle = nil
                    self.playLiveWithSound()
                }
            return
        }
        // v11：这里**不再** stopPlayback + 重设 livePhoto —— 那两步正是"点第二次没反应"的原因。
        // 正在播就先收干净再重来，其余一律走同一个 startLive。
        if playingWithSound { liveView?.stopPlayback() }
        playingWithSound = true
        startLive(style: .full, muted: false, tag: "tap")
    }

    /// 滑走 / 复用 / 播完：停播 + 恢复静音 + 收起播放层
    private func stopLive() {
        liveStartGen &+= 1                   // 让还在排队的异步起播/重试作废
        guard let v = liveView else { return }
        v.stopPlayback()
        let hadSound = playingWithSound
        v.isMuted = true
        SCTrace.log("SC_LIVE restore muted=\(v.isMuted) afterSound=\(hadSound)")
        playingWithSound = false
        showLiveHost(false)
    }

    private func teardownLive() {
        if let handle = liveHandle {
            PhotoLibraryService.shared.cancelLiveRequest(handle)
            liveHandle = nil
        }
        stopLive()
        liveView?.livePhoto = nil
        livePhoto = nil
        didAutoPlayLive = false
    }

    /// 播放层淡入淡出（硬切会在画面里"啪"一下，所以给 0.2s）
    private func showLiveHost(_ on: Bool) {
        let target: CGFloat = on ? 1 : 0
        guard liveHost.alpha != target else { return }
        UIView.animate(withDuration: 0.2) { self.liveHost.alpha = target }
    }

    private static func footerText(for item: PhotoItem) -> String {
        var parts: [String] = []
        if let date = item.creationDate {
            let f = DateFormatter()
            f.dateFormat = "yyyy 年 M 月 d 日"
            parts.append(f.string(from: date))
        }
        // v9：去掉「（估算）」后缀。大小是不是估出来的是我们的实现细节，
        // 用户只想知道"这张多大"；后台解出真实大小后这行本来就会自己刷新。
        parts.append(SizeFormatter.string(bytes: item.byteSize))
        if item.isVideo { parts.append("视频") }
        return parts.joined(separator: " · ")
    }

    // MARK: 跟手表现

    /// `.ov` 渐变 + 印章跟手 + armed（来源: app.js:316-326）
    ///
    /// A23：`ovL.style.opacity = dx < 0 ? r*0.95 : 0`；A27：armed 描边用**方向色**。
    /// 这三件事在 Demo 里是同一次写入，所以这里也必须一次写完 —— 分开写会出现
    /// "渐变已经很浓但印章还没转正"的错拍。
    func updateDrag(dx: CGFloat, thresholdPx: CGFloat) {
        guard dx != 0 else {
            ovLeft.opacity = 0
            ovRight.opacity = 0
            stampLeft.alpha = 0
            stampRight.alpha = 0
            stampLeft.setArmed(false)
            stampRight.setArmed(false)
            armedRing.opacity = 0
            return
        }
        let ratio = min(1, abs(dx) / max(1, thresholdPx))
        let value = Float(ratio * C.overlayMaxOpacity)
        // 逐帧写入，不要隐式动画（否则会比手指慢半拍）
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ovLeft.opacity = dx < 0 ? value : 0
        ovRight.opacity = dx > 0 ? value : 0
        let armedLeft = dx < 0 && ratio >= 1
        let armedRight = dx > 0 && ratio >= 1
        if armedLeft || armedRight {
            armedRing.borderColor = Tune.ui(armedLeft ? Tune.Chrome.delL : Tune.Chrome.delR).cgColor
            armedRing.opacity = 1
        } else {
            armedRing.opacity = 0
        }
        CATransaction.commit()

        // 印章整体只跟着渐变一起淡入（Demo 里印章的 opacity 就是 `.ov` 的 opacity），
        // 形变则走 .18s ease 的过渡。
        stampLeft.alpha = dx < 0 ? CGFloat(value) : 0
        stampRight.alpha = dx > 0 ? CGFloat(value) : 0
        stampLeft.setArmed(armedLeft)
        stampRight.setArmed(armedRight)
    }

    /// 蓄力光感（A29）：阴影升级 + tier 描边 + tier 外发光 + 内层呼吸渐变。
    /// 来源: styles.css `.card.holding` / `.card.holding::after`
    func setHolding(_ on: Bool, tierColor: UIColor) {
        guard holding != on || on else { return }
        holding = on

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if on {
            layer.shadowOpacity = Float(C.holdShadowAlpha)
            layer.shadowRadius = C.holdShadowRadius
            layer.shadowOffset = CGSize(width: 0, height: C.holdShadowOffsetY)
            // `0 0 0 1px color-mix(tier 40%, rgba(255,255,255,.1))`
            content.layer.borderColor = Tune.mix(tierColor, C.holdBorderMixRatio,
                                                 UIColor(white: 1, alpha: Tune.Chrome.lineAlpha)).cgColor
            glow.shadowColor = Tune.mixTransparent(tierColor, C.holdGlowMixRatio).cgColor
            glow.shadowOpacity = 1
            // v8：同 `.ov` —— 透明端要保住色相，不能用透明黑（`radial-gradient(..., transparent 62%)`）
            let inner = Tune.mixTransparent(tierColor, C.holdInnerMixRatio)
            breath.colors = [inner.cgColor,
                             (UIProbe.legacyClearStops ? UIColor.clear : Tune.fadeOut(inner)).cgColor]
        } else {
            layer.shadowOpacity = Float(C.shadowAlpha)
            layer.shadowRadius = C.shadowRadius
            layer.shadowOffset = CGSize(width: 0, height: C.shadowOffsetY)
            content.layer.borderColor = UIColor(white: 1, alpha: C.hairlineAlpha).cgColor
            glow.shadowOpacity = 0
        }
        CATransaction.commit()
        updateShadowPaths()
        setBreath(on)
    }

    /// `holdBreath .52s ease-in-out infinite alternate`（.45 ↔ .9）
    private func setBreath(_ on: Bool) {
        if UIProbe.flat {
            // 呼吸动画钉在首帧（Demo 侧探针也钉在 .45），否则两端截图永远对不上
            breath.removeAnimation(forKey: "holdBreath")
            breath.opacity = on ? Float(C.holdBreathFrom) : 0
            return
        }
        guard on else {
            breath.removeAnimation(forKey: "holdBreath")
            breath.opacity = 0
            return
        }
        guard breath.animation(forKey: "holdBreath") == nil else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = C.holdBreathFrom
        a.toValue = C.holdBreathTo
        a.duration = C.holdBreathMs / 1000
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.autoreverses = true
        a.repeatCount = .greatestFiniteMagnitude
        breath.opacity = Float(C.holdBreathFrom)
        breath.add(a, forKey: "holdBreath")
    }

    /// 切开特效要用的照片快照（只画照片本身，不含印章 / 信息胶囊）
    func photoSnapshot() -> UIImage? {
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let renderer = UIGraphicsImageRenderer(bounds: bounds)
        return renderer.image { ctx in
            // v11：aspect-fit 之后照片不再铺满整张卡，先把卡片底色（#14161c）垫上，
            // 否则切开特效飞出去的两半会带着透明的留空条。
            Tune.ui(C.fill).setFill()
            ctx.fill(bounds)
            imageView.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
    }

    // MARK: - 双指捏合看细节（v14 · 任务二）

    /// 当前缩放倍数（1 = 原始大小）。手势结束会回弹到 1，所以它只在捏合期间不等于 1。
    private(set) var zoomScale: CGFloat = 1
    /// 「接近原图」那一版的取图请求（缩放期间才有）
    private var zoomDetailHandle: Int?
    /// 缩放前卡片上贴的那一版（回弹后要还原回去，别把 46MB 的原图一直挂着）
    private var preZoomImage: UIImage?
    /// 这次缩放已经要过一次高清了（一次捏合只发一发请求）
    private var zoomDetailRequested = false

    /// 这张照片的放大上限。
    ///
    /// 依据：放大到"**原图像素 1:1 贴到屏幕物理像素**"就是细节的极限，再放大只是插值。
    /// 也就是 `assetPx / (照片在屏幕上占的 pt × screenScale)`；上下用
    /// `Tune.Zoom.minCapScale / hardCapScale` 夹住（小图至少能放到 2×，大图不超过 4×）。
    var maxZoomScale: CGFloat {
        let fit = fittedPhotoRect()
        guard let item, item.pixelWidth > 0, fit.width > 1 else { return Tune.Zoom.minCapScale }
        let onePixel = CGFloat(item.pixelWidth) / max(1, fit.width * UIScreen.main.scale)
        return min(Tune.Zoom.hardCapScale, max(Tune.Zoom.minCapScale, onePixel))
    }

    /// 逐帧写入缩放态。
    ///
    /// **只作用在照片与 Live 播放层上**：`.ov` 渐变、印章、信息胶囊、云 / LIVE 角标都是
    /// 卡片级别的界面元素（Demo 里它们也不跟着图片走），保持原位就不会错位；
    /// Live 播放层（`liveHost`）和静态图共用同一个 fit 矩形与同一个变换，两者严丝合缝。
    ///
    /// - Parameters:
    ///   - scale: 目标倍数（调用方已经夹在 1…maxZoomScale）
    ///   - anchor: 捏合中心（卡片坐标系）—— 那一点在画面里保持不动
    ///   - pan: 双指质心的累计位移（缩放期间的平移也用双指）
    func applyZoom(scale: CGFloat, anchor: CGPoint, pan: CGPoint) {
        let s = max(1, scale)
        zoomScale = s
        let fit = fittedPhotoRect()
        // 让 anchor 那一点固定：p → s·p + t，要求 s·f + t = f，于是 t = f·(1 - s)
        let fx = anchor.x - bounds.midX
        let fy = anchor.y - bounds.midY
        // 平移夹住：放大后的照片必须始终盖住原来那块 fit 矩形，边上不许露出底色
        let limitX = max(0, (fit.width * s - fit.width) / 2)
        let limitY = max(0, (fit.height * s - fit.height) / 2)
        let tx = min(limitX, max(-limitX, fx * (1 - s) + pan.x))
        let ty = min(limitY, max(-limitY, fy * (1 - s) + pan.y))
        let t = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: s, y: s)
        CATransaction.begin()
        CATransaction.setDisableActions(true)       // 逐帧跟手，不要隐式动画
        imageView.transform = t
        liveHost.transform = t
        CATransaction.commit()
    }

    /// 松手：带阻尼弹回原始大小，并把"接近原图"那一版换回原来的显示图。
    func resetZoom(animated: Bool = true) {
        cancelZoomDetail()
        guard zoomScale != 1 || imageView.transform != .identity else { return }
        zoomScale = 1
        let restore = { [weak self] in
            guard let self else { return }
            self.imageView.transform = .identity
            self.liveHost.transform = .identity
        }
        guard animated else { restore(); return }
        UIView.animate(withDuration: Tune.Zoom.springBackDuration,
                       delay: 0,
                       usingSpringWithDamping: Tune.Zoom.springBackDamping,
                       initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState],
                       animations: restore)
    }

    /// 放大到看细节的量级时，去要一版「接近原图」的图贴上来 —— 否则放大就是把
    /// 按屏幕尺寸取的那一版拉大，必然糊。
    ///
    /// 复用 `requestOriginalImage`（v12 给长按预览做的那条链路）：`resizeMode = .none`、
    /// 长边封在 `previewMaxLongEdge = 4096`、允许联网、并且用 `PixelFit.isSufficient`
    /// 把 `opportunistic` 先回来的低清那一发丢掉。**不进离线池**（一张 12MP 解码约 46MB，
    /// 池子总预算才 120MB），所以不会挤掉 v12/v13 刚修好的卡片清晰度，也不碰高清闸口。
    func requestZoomDetailIfNeeded() {
        guard let item, !zoomDetailRequested, zoomScale >= Tune.Zoom.detailTriggerScale else { return }
        zoomDetailRequested = true
        preZoomImage = imageView.image
        let shownBefore = imageView.image.map {
            CGSize(width: ($0.size.width * $0.scale).rounded(), height: ($0.size.height * $0.scale).rounded())
        } ?? .zero
        SCTrace.log("SC_ZOOM detail request id=\(item.id) scale=\(String(format: "%.2f", zoomScale))"
                    + " max=\(String(format: "%.2f", maxZoomScale))"
                    + " shownPx=\(Int(shownBefore.width))x\(Int(shownBefore.height))"
                    + " assetPx=\(item.pixelWidth)x\(item.pixelHeight)")
        zoomDetailHandle = PhotoLibraryService.shared.requestOriginalImage(for: item) { [weak self] image in
            guard let self, self.item?.id == item.id else { return }
            // 已经松手回弹了就不贴了（贴上去等于凭空换一版图）
            guard self.zoomScale > 1 else { return }
            self.zoomDetailHandle = nil
            let got = CGSize(width: (image.size.width * image.scale).rounded(),
                             height: (image.size.height * image.scale).rounded())
            // 只在"真的更大"时才换（PhotoKit 偶尔给回和显示版一样大的）
            guard got.width > shownBefore.width else {
                SCTrace.log("SC_ZOOM detail skip got=\(Int(got.width))x\(Int(got.height))"
                            + " shownPx=\(Int(shownBefore.width))x\(Int(shownBefore.height))")
                return
            }
            self.imageView.image = image
            let fit = self.fittedPhotoRect()
            let fitNeed = CGSize(width: (fit.width * UIScreen.main.scale * self.zoomScale).rounded(),
                                 height: (fit.height * UIScreen.main.scale * self.zoomScale).rounded())
            SCTrace.log("SC_ZOOM detail ready got=\(Int(got.width))x\(Int(got.height))"
                        + " was=\(Int(shownBefore.width))x\(Int(shownBefore.height))"
                        + " gain=\(String(format: "%.2f", shownBefore.width > 0 ? got.width / shownBefore.width : 0))x"
                        + " needAtZoom=\(Int(fitNeed.width))x\(Int(fitNeed.height))"
                        + " scale=\(String(format: "%.2f", self.zoomScale))")
        }
    }

    /// 收掉高清请求 + 把显示图换回缩放前那一版（省内存）
    private func cancelZoomDetail() {
        if let handle = zoomDetailHandle {
            PhotoLibraryService.shared.cancelOriginalRequest(handle)
            zoomDetailHandle = nil
        }
        if zoomDetailRequested, let before = preZoomImage {
            imageView.image = before
        }
        preZoomImage = nil
        zoomDetailRequested = false
    }
}

// MARK: - Live Photo 播放回调

extension PhotoCardView: PHLivePhotoViewDelegate {

    /// v11：这条是 optional 的，**必须显式实现并返回 true** —— 我们把播放层的
    /// `isUserInteractionEnabled` 关了（手势全归 DeckView），别让系统在这一步就把
    /// 程序发起的播放判掉。
    func livePhotoView(_ livePhotoView: PHLivePhotoView,
                       canBeginPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) -> Bool {
        true
    }

    /// v11 诊断：这条回调来了才说明 `startPlayback` 被系统受理了
    func livePhotoView(_ livePhotoView: PHLivePhotoView,
                       willBeginPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
        liveBeginSeen = true
        SCTrace.log("SC_LIVE begin style=\(playbackStyle == .full ? "full" : "hint") "
                    + "muted=\(livePhotoView.isMuted) hostAlpha=\(liveHost.alpha)")
    }

    func livePhotoView(_ livePhotoView: PHLivePhotoView,
                       didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
        // 播完立刻恢复静音，并把播放层收回去（下一次点还能再播一遍）
        SCTrace.log("SC_LIVE end style=\(playbackStyle == .full ? "full" : "hint") withSound=\(playingWithSound)")
        stopLive()
    }
}

// MARK: - 「删除」印章（A24/A26）

/// Demo 的 `.stamp`（styles.css:346-357）：
///   透明底 + `3px solid currentColor` 描边 + `radius 18` + `padding 16×22`
///   竖排：30×30 线性垃圾桶图标（stroke 2.4）+ gap 8 + 「删除」20px/900/letter-spacing .1em
///   **描边和文字都是纯白**（`color: #fff`）；方向色只出现在 `.ov` 渐变和 armed 环上。
///   形变：`rotate(∓11°) scale(.86)` ⇄ armed `rotate(∓6°) scale(1.06)`，`.18s ease`，左右**反向**倾斜。
private final class StampView: UIView {

    private typealias C = Tune.Chrome.Card

    /// -1 = 左（逆时针倾斜）/ +1 = 右（顺时针倾斜）
    private let sign: CGFloat
    private let icon = UIImageView()
    private let label = UILabel()
    private var armed = false

    init(sign: CGFloat) {
        self.sign = sign
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = C.stampCornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = C.stampBorderWidth
        layer.borderColor = UIColor(white: 1, alpha: C.stampContentAlpha).cgColor
        backgroundColor = .clear                       // 透明底（Demo 只有 blur(2)，没有底色）

        // Demo 用的是 stroke-only 的 SVG（stroke-width 2.4）；SF Symbol 里 `trash` 的
        // 线性版本最接近，字号按 30 给，字重用 regular 匹配 2.4 的线宽。
        icon.image = UIImage(systemName: "trash",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: C.stampIconSize * 0.8,
                                                                           weight: .regular))
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        addSubview(icon)

        label.text = "删除"
        label.font = .systemFont(ofSize: C.stampFontSize, weight: Tune.Chrome.weight(css: 900))
        label.textColor = .white
        label.textAlignment = .center
        // letter-spacing .1em
        label.attributedText = NSAttributedString(
            string: "删除",
            attributes: [.kern: C.stampFontSize * C.stampLetterSpacing,
                         .font: UIFont.systemFont(ofSize: C.stampFontSize,
                                                  weight: Tune.Chrome.weight(css: 900)),
                         .foregroundColor: UIColor.white]
        )
        addSubview(label)

        applyTransform()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未使用") }

    override var intrinsicContentSize: CGSize {
        label.sizeToFit()
        let w = max(C.stampIconSize, ceil(label.bounds.width)) + C.stampPaddingH * 2
        let h = C.stampIconSize + C.stampGap + ceil(label.bounds.height) + C.stampPaddingV * 2
        return CGSize(width: w, height: h)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        icon.frame = CGRect(x: (bounds.width - C.stampIconSize) / 2, y: C.stampPaddingV,
                            width: C.stampIconSize, height: C.stampIconSize)
        label.sizeToFit()
        label.frame = CGRect(x: 0, y: icon.frame.maxY + C.stampGap,
                             width: bounds.width, height: ceil(label.bounds.height))
    }

    func setArmed(_ on: Bool) {
        guard armed != on else { return }
        armed = on
        UIView.animate(withDuration: C.stampMs / 1000,
                       delay: 0,
                       options: [.curveEaseInOut, .beginFromCurrentState]) { self.applyTransform() }
    }

    private func applyTransform() {
        let deg = (armed ? C.stampArmedRotateDeg : C.stampIdleRotateDeg) * sign
        let scale = armed ? C.stampArmedScale : C.stampIdleScale
        transform = CGAffineTransform(rotationAngle: deg * .pi / 180).scaledBy(x: scale, y: scale)
    }
}
