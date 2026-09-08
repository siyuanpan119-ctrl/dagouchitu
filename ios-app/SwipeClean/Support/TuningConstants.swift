//
//  TuningConstants.swift
//  SwipeClean · M1 手感原型
//
//  ⚠️ 这是整个 App 唯一的"手感真值表"。
//  所有数值 **原样移植** 自 Web Demo（swipe-photo-demo v0.12，产品负责人逐帧调过 12 轮），
//  每一条都带 `来源:` 注释指向 Demo 里的文件与行为。**不要在别处硬编码手感数字。**
//
//  标记说明：
//    来源: xxx.js:NN        → 直接照搬 Demo 源码里的常量 / 表达式
//    来源: styles.css:NN    → 照搬 Demo 的 CSS 动画时长 / 曲线
//    来源: test_flow.py     → 由 493 项断言反推的实测时序
//    【需真机实测】          → Web 上没有对应量（主要是 CoreHaptics 的 intensity/sharpness 曲线，
//                             以及 iOS 音频硬件延迟），必须在真机上按 README 的流程微调
//
import CoreGraphics
import Foundation
import UIKit

// MARK: - 手势（来源: app.js 手势段）

enum Tune {

    /// 手势阈值与跟手曲线
    enum Gesture {
        /// 起手"大狗"的判定位移（横向 px）。来源: app.js:60 `START_PX = 9`
        static let startPx: CGFloat = 9
        /// 轴向锁定位移（px）。必须 < startPx，保证"大"不迟到。来源: app.js:61 `AXIS_PX = 8`
        static let axisPx: CGFloat = 8
        /// 主轴仲裁比例：|dx| > |dy| * 1.1 判为横向。来源: app.js:484
        static let axisRatio: CGFloat = 1.1
        /// 删除阈值 = 卡片宽度的 24%。来源: app.js:78 `CFG.threshold = 24` + app.js:272 `thresholdPx()`
        static let thresholdRatio: CGFloat = 0.24
        /// 越过阈值后的橡皮筋系数（超出部分只跟 42%）。来源: app.js:494
        static let overshootDamping: CGFloat = 0.42
        /// 甩动判定：速度 > 0.55 px/ms 且位移 > 阈值 * 0.45 也算删除。来源: app.js:522
        static let flingSpeed: CGFloat = 0.55
        static let flingMinRatio: CGFloat = 0.45
        /// 速度取"瞬时速度"与"峰值速度 * 0.8"的较大者。来源: app.js:521
        static let peakVelocityWeight: CGFloat = 0.8

        /// 纵向：上滑前进 / 下滑回看的位移阈值 = 一屏高度的 16%。来源: app.js:532-533
        static let verticalRatio: CGFloat = 0.16
        /// 纵向速度判定：|vy| > 0.5 px/ms 且位移 > 24px。来源: app.js:532-533
        static let verticalFlingSpeed: CGFloat = 0.5
        static let verticalFlingMinPx: CGFloat = 24
        /// 第一张再往下拖（没有上一张可看）时的阻尼。来源: app.js:511
        static let firstCardDamping: CGFloat = 0.3

        /// 「单击」的最长按下时长（秒）。v10 新增，Demo 无对应项（Web 上没有 Live Photo）。
        /// 依据：UIKit 自己的 `UITapGestureRecognizer` 判定上限就在 0.3–0.4s 这一档，
        /// 取 0.3 偏严一点 —— 宁可漏判一次播放，也不要把"按住蓄力再松手"误判成点击。
        /// 位移那一侧不用另设阈值：`axisPx`（8pt）没被突破才会走到点击这条路。
        static let tapMaxSec: TimeInterval = 0.3
    }

    /// 双指捏合看细节（v14 · 任务二）。Demo 是网页、没有这套手势，所以**没有 Demo 真值**可抄；
    /// 下面每个数都写清依据，一个都不是随手拍的。
    enum Zoom {
        /// 捏合的判定下限：小于这个倍数当成"手抖"，不进缩放态（也就不打断单指语义）。
        /// 依据：UIKit 的 `UIPinchGestureRecognizer` 自己在 ~1.02 就会 began，
        /// 再留一点余量，避免"两指轻碰卡片"就把画面缩一下。
        static let activateScale: CGFloat = 1.06
        /// 放大上限的**硬顶**。依据：`Tune.GateConfirm.previewMaxLongEdge = 4096` 是我们能取到的
        /// 最长边，超过"原图像素 1:1 贴到屏幕物理像素"之后再放大只是插值，看不到新的细节。
        /// 真正的上限按每张照片的像素算（见 `PhotoCardView.maxZoomScale`），这里只兜住
        /// 小图（比如 1024px 的截图）不要被拉成马赛克。
        static let hardCapScale: CGFloat = 4
        /// 即使照片像素不够，也允许放到这个倍数（用户要"看细节"，2× 是最小可用档）
        static let minCapScale: CGFloat = 2
        /// 缩到多少倍以上才去要"接近原图"那一版（低于它当前显示图的像素本来就够）。
        /// 依据：`PixelFit.sufficientRatio = 0.9` —— 显示图是按屏幕尺寸取的，
        /// 放大 1/0.9 ≈ 1.11 倍就开始不够用了，取 1.15 留一点余量，避免轻捏就发大请求。
        static let detailTriggerScale: CGFloat = 1.15
        /// 松手回弹：欠阻尼弹簧，用卡片排布过渡的同一个时长口径（`Tune.Deck.animateDuration`）。
        static let springBackDamping: CGFloat = 0.72
        static var springBackDuration: TimeInterval { Deck.animateDuration }
    }

    /// 卡片堆排布（抖音式：下一张在下方）
    enum Deck {
        /// 相邻卡缩放：1 - 0.09 * |frac|。来源: app.js:307
        static let scaleFalloff: CGFloat = 0.09
        /// 相邻卡透明度：1 - 0.5 * |frac|。来源: app.js:314
        static let opacityFalloff: CGFloat = 0.5
        /// 当前卡随横向位移的轻微倾斜系数。来源: app.js:303 `dx * 0.026`
        static let currentTiltPerPx: CGFloat = 0.026
        /// 后面几张的固定倾角（deg），随连击等级放大 tiltK = 1 + lv * 0.5。来源: app.js:278/303
        static let stackTiltDeg: CGFloat = 0.9
        static let stackTiltPerLevel: CGFloat = 0.5
        /// 卡片回弹 / 换位动画时长。来源: styles.css:297 `.card.animate .34s cubic-bezier(.22,.9,.18,1)`
        static let animateDuration: TimeInterval = 0.34
        static let animateControl1 = CGPoint(x: 0.22, y: 0.90)
        static let animateControl2 = CGPoint(x: 0.18, y: 1.00)
        /// 整卡飞出（切开特效关闭时的降级路径）。来源: styles.css:298 `.card.flying .42s`
        static let flyingDuration: TimeInterval = 0.42
        /// 预取张数：当前 + 后 3 张。来源: app.js:246 `slice(cur, cur + 4)`
        static let prefetchAhead: Int = 4
    }

    /// 按住蓄力形变（纯视觉，欠阻尼弹簧 + 高频抖动）。来源: app.js:342-390
    enum Hold {
        /// 最大放大 ×1.16。来源: app.js:346 `HOLD_SCALE = 0.16`
        static let scale: CGFloat = 0.16
        /// 抖动频率 19Hz。来源: app.js:347 `HOLD_JIT_HZ = 19`
        static let jitterHz: Double = 19
        /// 抖动幅度上限 1.7px。来源: app.js:348 `HOLD_JIT_PX = 1.7`
        static let jitterPx: CGFloat = 1.7
        /// Y 方向抖动：cos(w * 1.13) * amp * 0.62。来源: app.js:378
        static let jitterYPhase: Double = 1.13
        static let jitterYScale: CGFloat = 0.62
        /// 弹簧：K = 190, C = 15（ζ ≈ 0.54，欠阻尼 → 有过冲）。来源: app.js:349
        static let springK: Double = 190
        static let springC: Double = 15
        /// 按住时 1.1s 时间常数增长，松手 0.22s 回落。来源: app.js:368
        static let tauOn: Double = 1.1
        static let tauOff: Double = 0.22
        /// 目标值 = min(1, 0.35 + 0.65 * min(1, progress))。来源: app.js:367
        static let targetBase: Double = 0.35
        static let targetGain: Double = 0.65
        /// holdProgress 上限 1.4。来源: app.js:359
        static let progressCap: CGFloat = 1.4
    }

    // MARK: - 切开特效（来源: app.js 的 cutGeom / sliceCard / cutFrags）

    enum FX {
        /// 刀光沿切割线扫过的时长。来源: app.js:63 `SLASH_MS = 110`
        static let slashMs: Double = 110
        /// 切开后"先分离"的那一段。来源: app.js:64 `SEP_MS = 120`
        static let sepMs: Double = 120
        /// 断面白热描边：SLASH_MS * 0.5 = 55ms 起，190ms 内衰减。来源: app.js:748-749 + app.js:678 注释
        static let hotEdgeDelayMs: Double = 55
        static let hotEdgeFadeMs: Double = 190
        /// 断面描边线宽（px）与长度系数。来源: app.js:748 `lineStyle(hot, gm, 7, 1.02)`
        static let hotEdgeWidth: CGFloat = 7
        static let hotEdgeLengthK: CGFloat = 1.02
        /// 刀光线宽与长度系数。来源: app.js:760 `lineStyle(b, gm, 5, 1.04)`
        static let beamWidth: CGFloat = 5
        static let beamLengthK: CGFloat = 1.04

        /// 切割线：按下点被夹在照片的 30%~70%（X）/ 14%~86%（Y）。来源: app.js:693-694
        static let anchorXRange: ClosedRange<CGFloat> = 0.30...0.70
        static let anchorYRange: ClosedRange<CGFloat> = 0.14...0.86
        /// 手势倾角先夹到 ±26°，再叠 ±2.5° 自然抖动。来源: app.js:570/572
        static let tiltClampDeg: CGFloat = 26
        static let tiltJitterDeg: CGFloat = 2.5
        /// 换算成斜率前再夹一次 ±32°。来源: app.js:695
        static let tiltHardClampDeg: CGFloat = 32
        /// 切口两端必须收敛在照片宽度的 16%~84%。来源: app.js:697
        static let cutSpanRange: ClosedRange<CGFloat> = 0.16...0.84
        /// 键盘 / 无轨迹时的随机切口。来源: app.js:576-579 `gesRandom()`
        static let randomAnchorX: ClosedRange<CGFloat> = 0.38...0.62
        static let randomAnchorY: ClosedRange<CGFloat> = 0.30...0.70
        static let randomTiltDeg: CGFloat = 16

        /// 两半沿法线分离距离：13 + min(1, combo/16) * 9 → 13~22px。来源: app.js:915
        static let separationBase: CGFloat = 13
        static let separationGain: CGFloat = 9
        static let separationComboSpan: Double = 16
        /// 两半各自的轻微旋转：±(1.4 ~ 3.6)°。来源: app.js:916
        static let sliceSpinRange: ClosedRange<CGFloat> = 1.4...3.6
        /// 先分离的起始时刻 = max(SLASH_MS, hitstop + 20)。来源: app.js:917
        static let separationHoldPadMs: Double = 20
        /// 飞出：领先片 520ms / 拖尾片 620ms。来源: app.js:931-932
        static let leadFlyMs: Double = 520
        static let trailFlyMs: Double = 620
        /// 领先片终点：x = dir * W * 1.25, y = -36, rot = -dir*15 + spin, scale .93。来源: app.js:933-935
        static let leadFlyXRatio: CGFloat = 1.25
        static let leadFlyY: CGFloat = -36
        static let leadFlyRotDeg: CGFloat = 15
        static let leadFlyScale: CGFloat = 0.93
        /// 拖尾片终点：x = dir * W * 0.88, y = +48, rot = dir*19 + spin, scale .9。来源: app.js:936-938
        static let trailFlyXRatio: CGFloat = 0.88
        static let trailFlyY: CGFloat = 48
        static let trailFlyRotDeg: CGFloat = 19
        static let trailFlyScale: CGFloat = 0.90

        /// 粒子数：10 + round(min(1, combo/18) * 26)，上限 CFG.particles = 40。来源: app.js:770-771 / app.js:77
        static let particleBase: Int = 10
        static let particleGain: Int = 26
        static let particleComboSpan: Double = 18
        static let particleCap: Int = 40
        /// 掉帧降级系数。来源: app.js:136 `particleScale()`
        static let particleLowScale: Double = 0.35
        /// 粒子尺寸 4~13px。来源: app.js:785
        static let particleSizeRange: ClosedRange<CGFloat> = 4...13
        /// 沿法线飞散速度 34~166。来源: app.js:780
        static let particleNormalSpeed: ClosedRange<CGFloat> = 34...166
        /// 叠加的滑动方向分量 14~98。来源: app.js:781
        static let particleDirSpeed: ClosedRange<CGFloat> = 14...98
        /// 垂直随机分量 ±28。来源: app.js:782
        static let particleVerticalJitter: CGFloat = 28
        /// 重力位移 46~142px。来源: app.js:791
        static let particleGravity: ClosedRange<CGFloat> = 46...142
        /// 自旋 ±310°。来源: app.js:792
        static let particleSpinDeg: CGFloat = 310
        /// 出生延迟 = u * SLASH_MS * 0.9（跟着刀光走）。来源: app.js:795
        static let particleDelayK: Double = 0.9
        /// 粒子动画时长 760ms（CSS fragGo），1100ms 后回收。来源: styles.css:439 / app.js:798
        static let particleLifeMs: Double = 760
        static let particleReapMs: Double = 1100

        /// 顿帧：min(60, 8 + 52 * min(1, combo/20)) ms。来源: app.js:639
        static let hitstopBaseMs: Double = 8
        static let hitstopGainMs: Double = 52
        static let hitstopMaxMs: Double = 60
        static let hitstopComboSpan: Double = 20
        /// 顿帧的画面表现 `#app.hitstop { transform: scale(1.014); filter: contrast(1.18) saturate(1.16) brightness(1.07) }`
        /// 来源: styles.css:75
        static let hitstopScale: CGFloat = 1.014
        static let hitstopContrast: CGFloat = 1.18
        static let hitstopSaturate: CGFloat = 1.16
        static let hitstopBrightness: CGFloat = 1.07
        /// 删除瞬间的白闪强度。来源: app.js:994 `whiteFlash(0.15)`
        static let whiteFlashDelete: Double = 0.15
        /// 里程碑白闪：0.1 + big * 0.05。来源: app.js:625
        static let whiteFlashMilestoneBase: Double = 0.10
        static let whiteFlashMilestoneStep: Double = 0.05
        /// 抖屏时长 240ms（CSS 0.2s + 清理）。来源: app.js:653 / styles.css:68
        static let shakeMs: Double = 240
        /// 慢放 150ms，期间卡片过渡时长 ×1.18（`#app.slowmo { --anim: 1.18 }`）。
        /// 来源: app.js:657-661 + styles.css:76
        static let slowmoMs: Double = 150
        static let slowmoScale: Double = 1.18
        /// 相机 recoil：位移 -dir*7px、旋转 -dir*1.3°、380ms 回弹，400ms 清理。来源: app.js:806-809 / styles.css:797
        static let recoilPx: CGFloat = 7
        static let recoilDeg: CGFloat = 1.3
        static let recoilMs: Double = 380
        /// 侧边冲击光：强度 .72、440ms。来源: app.js:842-845
        static let edgeHitAlpha: Double = 0.72
        static let edgeHitMs: Double = 440

        /// 边缘脉冲：200ms + 40ms * lv（→ 200~400ms）。来源: app.js:819
        static let edgePulseBaseMs: Double = 200
        static let edgePulseStepMs: Double = 40
        /// 边宽 2 + lv（2~7px）、内发光 16 + 9 * lv（16~61px）。来源: app.js:827-828
        static let edgePulseWidthBase: CGFloat = 2
        static let edgePulseGlowBase: CGFloat = 16
        static let edgePulseGlowStep: CGFloat = 9

        // ---- v7 视觉对齐补的量（A33/A34）----

        /// 方向冲击光宽度 = **屏宽**的 34%（`.edge-hit { width: 34% }`），高 = deck-wrap 高。
        /// 来源: styles.css:812
        static let edgeHitWidthRatio: CGFloat = 0.34
        /// 光带内侧渐变到透明的位置（`linear-gradient(..., transparent 88%)`）。来源: styles.css:813
        static let edgeHitGradientStop: CGFloat = 0.88
        /// **注意这两个是 `color-mix(… N%, transparent)` 的比例，不是 alpha**：
        /// CSS 的 color-mix 是乘法，无等级时 tier 本身就是 `rgba(255,255,255,.62)`，
        /// 有效 alpha = `.62 × ratio`。用 `withAlphaComponent(ratio)` 会让无等级态偏亮 1.6 倍。
        /// 来源: styles.css:786（脉冲内发光 62%）/ styles.css:813（冲击光 70%）
        static let edgePulseGlowMixRatio: CGFloat = 0.62
        static let edgeHitMixRatio: CGFloat = 0.70
    }

    /// 掉帧监控。来源: app.js:118-136
    enum Perf {
        /// FPS < 42 连续 2 秒 → 进入低性能模式。来源: app.js:125-126
        static let lowFpsThreshold: Double = 42
        static let lowHitsToTrigger: Int = 2
        /// 采样窗口 1s。来源: app.js:122
        static let sampleWindow: Double = 1.0
    }

    // MARK: - 分组 / 结算（来源: app.js 的 openGate / playRelease）

    enum Session {
        // ---- 组末三个"等待"常量：v4 全部归零 ----
        //
        // 【为什么归零】Demo 里 `GATE_DELAY(460) + SILENCE_MS(380)` = 840ms 是**寸止定格**：
        // 那段时间里卡片还在屏幕上、整个舞台套着 `freeze` 滤镜（saturate .18 / brightness .62），
        // 是"有画面的张力"，用户看着画面被压暗、屏住呼吸等爆发。
        //
        // iOS 这一侧的组末**没有那张画面**：第 m 张被处理掉时 `session.queue` 已经空了，
        // 舞台上什么都没有（`RootView` 只剩一行"这一组滑完了"）。同一段留白于是不是张力，
        // 而是"滑完最后一张 → 屏幕空白一段 → 才出结算菜单和音效"的纯卡顿。
        //
        // 所以 v4 的产品结论是：**最后一张飞出去的同一帧，确认页开始淡入 +「叫叫叫」同时起。**
        // 此时最后一张的切开碎片还在飞（领先片 520ms / 拖尾片 620ms），确认页从碎片上方淡入，
        // 两段动效刻意重叠 —— 不为"等切开演完"加任何延迟。
        //
        // 常量本身保留（不删），Demo 原值记在 `*Demo` 里：以后要回看"Demo 当初是多少、
        // 为什么 iOS 不能照搬"，看这里就够了。归零后凡是用到它们的地方都会自动走"同帧"分支
        // （见 `SessionStore.commitSwipe` / `playRelease` / `playQuietSettle`）。

        /// 本组滑完 → 闸门升起前的等待。**v4 = 0**（Demo 原值 460，见上）
        static let gateDelayMs: Double = 0
        /// 释放演出的静默定格。**v4 = 0**（Demo 原值 380，见上）
        static let silenceMs: Double = 0
        /// 跳过收尾的克制静默。**v4 = 0**（Demo 原值 260，见上）
        static let quietSilenceMs: Double = 0

        /// Demo 原值，仅作对照记录，**不参与运行**。来源: app.js:62 `GATE_DELAY = 460`
        static let gateDelayMsDemo: Double = 460
        /// 同上。来源: app.js:1092 `SILENCE_MS = 380`
        static let silenceMsDemo: Double = 380
        /// 同上。来源: app.js:1221 `QUIET_SILENCE_MS = 260`
        static let quietSilenceMsDemo: Double = 260
        /// 静默定格（freeze）只有在留出 ≥ 这么多毫秒时才有意义：短于它，滤镜刚淡入 9% 就要被
        /// 爆发解除，只剩一次"莫名其妙暗一下"。归零后组末路径因此不再挂 freeze（见 playRelease）。
        static let freezeMinWindowMs: Double = 120

        /// 分组上限滑杆范围。来源: app.js:194 `groupSize()` 的 clamp(1, 100)
        static let groupSizeRange: ClosedRange<Int> = 1...100
        /// 默认一组 10 张。来源: app.js:73 `CFG.groupSize = 10`
        static let defaultGroupSize: Int = 10

        /// 组末爆发：3 圈冲击环，每圈延迟 110ms。来源: app.js:1200 / app.js:1100
        static let burstRings: Int = 3
        static let burstRingDelayMs: Double = 110
        /// 大碎片 48 片（上限 particles * 1.5）。来源: app.js:1201 / app.js:1109
        static let burstShards: Int = 48
        static let burstShardCapK: Double = 1.5
        /// 缩略图洪流：间隔 max(26, min(90, 90 - maxCombo * 4))ms，最多 18 张，总时长 n*gap + 700。来源: app.js:1135-1152
        static let rushGapBase: Double = 90
        static let rushGapPerCombo: Double = 4
        static let rushGapMin: Double = 26
        static let rushMaxItems: Int = 18
        static let rushTailMs: Double = 700
        /// 爆发帧的抖屏与顿帧。来源: app.js:1203-1204
        static let burstShake: CGFloat = 16
        static let burstHitstopMs: Double = 90
        /// 里程碑：每 5 连一次，%20 → big 3、%10 → big 2，其余 1；角标动画 760ms。来源: app.js:617-623
        static let milestoneEvery: Int = 5
        static let milestoneAnimMs: Double = 760

        // ---- 释放前的「极致静默 + 定格」（v2 补齐；v1 根本没实现这一层）----
        // CSS: `#app.freeze { filter: saturate(.18) brightness(.62) contrast(1.05); transition: filter .18s ease }`
        // 来源: styles.css:78
        /// 目标饱和度。iOS 没有 CSS filter，用 `saturationBlendMode` 的灰纱近似：
        /// 纱本身饱和度为 0，纱的 opacity = 1 - saturate，混合后底下的画面就掉到这个饱和度。
        static let freezeSaturation: CGFloat = 0.18
        /// 目标亮度 → 叠一层黑纱，alpha = 1 - brightness
        static let freezeBrightness: CGFloat = 0.62
        /// `transition: filter .18s ease`
        static let freezeFadeMs: Double = 180
        /// 定格解除得比爆发快一点（爆发那一帧画面必须已经是满饱和的）
        static let freezeReleaseMs: Double = 90

        // ---- 爆发同一帧的彩虹脉冲（CSS: `#app.rainbow { animation: rainbowPulse .9s ease-out }`）----
        // @keyframes rainbowPulse { 0% saturate(3.4) brightness(1.5) hue-rotate(0) · 40% saturate(2.2) brightness(1.16) hue-rotate(90deg) · 100% none }
        // 来源: styles.css:80-85
        static let rainbowMs: Double = 900
        /// 0% 的提亮量（brightness 1.5 → 叠加 50% 的加色纱）
        static let rainbowBrightBoost: CGFloat = 0.50
        /// 40% 时的提亮量（brightness 1.16）
        static let rainbowMidBoost: CGFloat = 0.16
        /// hue-rotate 0° → 90° 用一条彩色渐变纱的色相位移近似
        static let rainbowHueSpanDeg: Double = 90
        /// 40% 关键帧的时间比例
        static let rainbowMidKeyTime: Double = 0.40
    }

    /// 组末菜单 / 待删清单 / 设置 共用的下滑关闭手势。来源: app.js:1289 + app.js:1332
    enum Sheet {
        static let closePx: CGFloat = 96
        static let closeVelocity: CGFloat = 0.55
        static let upDamping: CGFloat = 0.18
        static let springMs: Double = 260
        static let springControl1 = CGPoint(x: 0.2, y: 0.9)
        static let springControl2 = CGPoint(x: 0.2, y: 1.0)

        // ---- 以下是 v2 视觉对齐补的量（全部由 Playwright 抓 computed style 得到，
        //      见 artifacts/demo/styles.json，来源标 styles.css 行号）----

        /// 遮罩（Demo 真值，留档不再使用）：`.sheet { background: rgba(0,0,0,.6); backdrop-filter: blur(3px) }`。
        /// 来源: styles.css:499
        static let scrimAlpha: CGFloat = 0.60
        static let scrimBlurRadius: CGFloat = 3
        /// v9：**用户口径覆盖 Demo 真值**。
        ///
        /// Demo 的 `rgba(0,0,0,.6)` + `blur(3px)` 在 iOS 上（黑纱 + `.ultraThinMaterial`）
        /// 会把主界面整片糊黑 —— 用户明确要求"弹窗后面要能看见后面的东西"。
        /// 这里只留最轻一档压暗、模糊层整个撤掉。
        ///
        /// 数值出处：不新造色值，直接取工程里最轻的那档不透明度常量
        /// `Tune.Chrome.lineAlpha`（`--line: rgba(255,255,255,.1)`，见 styles.css:6-25）。
        /// 面板边界不靠遮罩给：面板自己是**不透明**渐变底（`panelTopColor → panelBottomColor`）
        /// + 1px 上边线（`panelBorderAlpha`）+ `0 -30px 70px -20px rgba(0,0,0,.9)` 那道压边阴影，
        /// 面板上的文字压根不和背景发生混合，可读性与遮罩无关。
        static let scrimAlphaSeeThrough: CGFloat = Chrome.lineAlpha
        /// 遮罩淡入：`transition: opacity .3s ease`。来源: styles.css:500
        static let scrimFadeMs: Double = 300
        /// 面板：只有上两角圆角 26px，**通栏**（width:100%，左右不留边）。来源: styles.css:508
        static let panelCornerRadius: CGFloat = 26
        /// 面板背景 `linear-gradient(180deg, #171a21, #0e1015)`。来源: styles.css:507
        static let panelTopColor = (r: 0.0902, g: 0.1020, b: 0.1294)   // #171a21
        static let panelBottomColor = (r: 0.0549, g: 0.0627, b: 0.0824) // #0e1015
        /// 上边框 1px rgba(255,255,255,.14)。来源: styles.css:508
        static let panelBorderAlpha: CGFloat = 0.14
        /// 面板最高只到屏高的 92%（`.sheet-panel { max-height: 92% }`）。来源: styles.css:506
        /// （待删清单是 84%，见 `Tune.Chrome.Trash.panelMaxHeightRatio`。）
        static let panelMaxHeightRatio: CGFloat = 0.92

        /// 面板内边距 `8px 20px max(20px, safe-bottom)`。来源: styles.css:510
        static let panelPaddingTop: CGFloat = 8
        static let panelPaddingSide: CGFloat = 20
        static let panelPaddingBottomMin: CGFloat = 20
        /// 面板阴影 `0 -30px 70px -20px rgba(0,0,0,.9)`。来源: styles.css:512
        static let panelShadowAlpha: CGFloat = 0.9
        static let panelShadowRadius: CGFloat = 35      // CSS blur 70px ≈ CA shadowRadius 35
        static let panelShadowOffsetY: CGFloat = -30
        /// **普通打开**不是整屏滑入：只上移 24px + 遮罩淡入。来源: styles.css:511 `transform: translateY(24px)`
        static let panelRisePx: CGFloat = 24
        static let panelRiseMs: Double = 340
        static let panelRiseControl1 = CGPoint(x: 0.2, y: 0.9)
        static let panelRiseControl2 = CGPoint(x: 0.2, y: 1.0)
        /// grip：待删/设置 46×5 白 .3，margin 6 auto 14。来源: styles.css:626-628
        static let gripSize = CGSize(width: 46, height: 5)
        static let gripAlpha: CGFloat = 0.30
        static let gripMarginTop: CGFloat = 6
        static let gripMarginBottom: CGFloat = 14
        /// 组末菜单的 grip 用基础样式 38×4 白 .22，margin 4 auto 14。来源: styles.css:624
        static let gateGripSize = CGSize(width: 38, height: 4)
        static let gateGripAlpha: CGFloat = 0.22
        static let gateGripMarginTop: CGFloat = 4

        // ---- v7 视觉对齐补的量：标题行（A44）----

        /// `.sheet-head { display:flex; gap:10px; margin-bottom:6px }`
        /// `h3 { font-size:17; font-weight:800; letter-spacing:-.01em }`
        /// `span { font-size:11.5; color: var(--txt-3); flex:1 }`
        /// 待删清单里 `margin-bottom` 被覆盖成 12（`.trash-panel .sheet-head`）。
        /// 来源: styles.css:516-518 + 531
        static let headGap: CGFloat = 10
        static let headTitleFontSize: CGFloat = 17
        static let headTitleLetterSpacing: CGFloat = -0.01
        static let headSummaryFontSize: CGFloat = 11.5
        static let headMarginBottom: CGFloat = 6
        static let headMarginBottomTrash: CGFloat = 12

        /// **组末菜单专属**的过冲升起（`.sheet#sheet-gate.burst .sheet-panel`）。
        /// 来源: styles.css:877 `animation: gateSpring .62s cubic-bezier(.16,1.5,.3,1)`
        /// + styles.css:878-883 `@keyframes gateSpring { 0% 104% · 56% -3.5% · 78% 1.6% · 100% 0 }`
        static let gateSpringMs: Double = 620
        static let gateSpringControl1 = CGPoint(x: 0.16, y: 1.5)
        static let gateSpringControl2 = CGPoint(x: 0.30, y: 1.0)
        /// 关键帧值是"面板自身高度的百分比"
        static let gateSpringKeyFractions: [CGFloat] = [1.04, -0.035, 0.016, 0]
        static let gateSpringKeyTimes: [Double] = [0, 0.56, 0.78, 1]
        /// burst 打开时遮罩没有 transition（`.sheet#sheet-gate.burst { transition: none }`）→ 同帧全亮。
        /// 来源: styles.css:876
        static let gateScrimInstant = true
        /// burst 类挂 900ms 后摘掉。来源: app.js:1175
        static let gateBurstHoldMs: Double = 900
    }

    // MARK: - 组末全屏确认页（v3 新增）

    /// 原型：`gate-mockups/index.html` 第三轮 · **变体 4（无切痕 + 无入场演出）**。
    /// 每条数值都能在 `gate-mockups/_r3.css` / `_r3.js.html` 里查到原值（注释里标了选择器/行为）。
    ///
    /// 这一屏的定位是**删除前的最后一次核对**，不是庆祝：
    /// 照片永远全彩（零 filter），语义交给"选中 = 会被删除"，入场只有 260ms 淡入。
    ///
    /// 原型坐标系是 430×932；这里除"距屏幕上/下边的绝对插入量"外都是与屏宽无关的绝对量。
    enum GateConfirm {

        // ---- 顶部（`.cf-top { padding: 60px 20px 0 }`）----
        static let padTop: CGFloat = 60
        static let padSide: CGFloat = 20
        /// `.cf-grip { width:46; height:5; radius:3; background:rgba(255,255,255,.3); margin:0 auto 14 }`
        static let gripSize = CGSize(width: 46, height: 5)
        static let gripAlpha: CGFloat = 0.30
        static let gripMarginBottom: CGFloat = 14
        /// `.cf-tt { font-size:23; font-weight:900; letter-spacing:-.02em }`（= .gate-head h3）
        static let titleSize: CGFloat = 23
        static let titleTracking: CGFloat = -0.46          // -.02em × 23px
        /// `.cf-cnt { margin-top:6; font-size:12.5 }`，其中 `b` 是 14px/800 的 del-l
        static let countMarginTop: CGFloat = 6
        static let countSize: CGFloat = 12.5
        static let countStrongSize: CGFloat = 14
        /// `.cf-tools { margin-top:11 }` / `.cf-hint { font-size:10.5 }`
        static let toolsMarginTop: CGFloat = 11
        static let hintSize: CGFloat = 10.5
        /// `.cf-selall { height:26; padding:0 11; radius:9; font-size:11/700 }`
        static let selAllHeight: CGFloat = 26
        static let selAllPadSide: CGFloat = 11
        static let selAllCorner: CGFloat = 9
        static let selAllFontSize: CGFloat = 11

        // ---- 中部滚动区（`.cf-scroll { top:176; bottom:196; padding:4px 16px 0 }`）----
        static let scrollTopInset: CGFloat = 176
        static let scrollBottomInset: CGFloat = 196
        static let gridPadSide: CGFloat = 16
        static let gridPadTop: CGFloat = 4
        /// `.cf-grid { grid-template-columns: repeat(3,1fr); gap:7 }`
        static let columns: Int = 3
        static let gridGap: CGFloat = 7
        /// `.cf-end { padding:14px 0 18px; font-size:10 }`
        static let endTextSize: CGFloat = 10
        static let endPadTop: CGFloat = 14
        static let endPadBottom: CGFloat = 18
        /// 上下渐隐条：`.cf-topfade{height:16}` / `.cf-fade{height:34}`
        static let topFadeHeight: CGFloat = 16
        static let bottomFadeHeight: CGFloat = 34

        // ---- 单张缩略图 ----
        /// `.cf-t { aspect-ratio:4/5; border-radius:11 }`
        static let tileAspect: CGFloat = 4.0 / 5.0
        static let tileCorner: CGFloat = 11
        /// `.cf-t { background:#14161c; border:1px solid var(--line) }`
        static let tileFill = (r: 0.0784, g: 0.0863, b: 0.1098)     // #14161c
        static let tileBorderAlpha: CGFloat = 0.10
        /// 选中 = 会被删除：`box-shadow: inset 0 0 0 2px hsl(354 90% 60%)`（inset，不撑大布局）
        static let ringWidth: CGFloat = 2
        /// 选中态的红色叠色。
        /// 原型里是 `.cf-tint { background: hsla(354,90%,54%,.08) }`，
        /// 但用户明确要求去掉：「选中态的图片上不用盖红色遮罩，有点伤眼睛，原色展示+红色选中框就可以」。
        /// 所以这里恒为 0 —— 选中态只靠 2px 红描边 + 对勾角标表达，照片本身零处理。
        static let tintAlpha: CGFloat = 0
        /// `.cf-mark { right:5; top:5; 20×20; border:1.5px rgba(255,255,255,.8); background:rgba(8,9,12,.28) }`
        static let markSize: CGFloat = 20
        static let markInset: CGFloat = 5
        static let markBorderWidth: CGFloat = 1.5
        static let markBorderAlpha: CGFloat = 0.80
        static let markBorderOnAlpha: CGFloat = 0.92
        static let markBackAlpha: CGFloat = 0.28
        /// 对勾 11×11 stroke 2.8
        static let checkSize: CGFloat = 11
        static let checkStroke: CGFloat = 2.8
        /// `.cf-sz { left:5; bottom:5; font-size:8.5; padding:2px 5px; radius:7; background:rgba(0,0,0,.46) }`
        static let sizeFontSize: CGFloat = 8.5
        static let sizeInset: CGFloat = 5
        static let sizePadH: CGFloat = 5
        static let sizePadV: CGFloat = 2
        static let sizeCorner: CGFloat = 7
        static let sizeBackAlpha: CGFloat = 0.46
        static let sizeBackKeptAlpha: CGFloat = 0.32
        /// 选中态切换：140ms cubic-bezier(.2,.9,.2,1)（要求 120~160ms 的中点）
        static let stateMs: Double = 140
        static let stateControl1 = CGPoint(x: 0.2, y: 0.9)
        static let stateControl2 = CGPoint(x: 0.2, y: 1.0)
        /// 按下时 `.cf-in { transform: scale(.955) }`
        static let pressScale: CGFloat = 0.955

        // ---- 手势 ----
        /// `LP_MS = 380` 长按触发大图预览
        static let longPressSec: Double = 0.38
        /// `MOVE_TOL = 8` 位移超过就判为滚动，取消长按 / 取消点选
        static let moveTolerance: CGFloat = 8

        // ---- 入场 / 退场 ----
        /// 变体 4 的唯一入场动画：`opacity 0→1 + translateY(10px→0)`，260ms cubic-bezier(.2,.9,.2,1)
        static let fadeInMs: Double = 260
        static let fadeInRise: CGFloat = 10
        static let fadeControl1 = CGPoint(x: 0.2, y: 0.9)
        static let fadeControl2 = CGPoint(x: 0.2, y: 1.0)
        /// 下滑关闭：`.cf-page { transition: transform 240ms cubic-bezier(.3,.7,.2,1) }`
        static let dismissMs: Double = 240
        static let dismissControl1 = CGPoint(x: 0.3, y: 0.7)
        static let dismissControl2 = CGPoint(x: 0.2, y: 1.0)

        // ---- 底部吸底按钮（`.cf-acts { left:20; right:20; bottom:32 }`）----
        static let actionsBottom: CGFloat = 32
        static let actionsGap: CGFloat = 9
        /// 主按钮 = `.btn-primary.btn-danger`：height 54 / radius 17 / font 15.5-700
        /// / `linear-gradient(100deg, hsl(354 88% 56%), hsl(12 90% 58%))`
        /// / `box-shadow: 0 14px 34px -12px hsla(354,88%,56%,.8)`。来源: styles.css:174-184
        static let primaryHeight: CGFloat = 54
        static let primaryCorner: CGFloat = 17
        static let primaryFontSize: CGFloat = 15.5
        static let primaryFrom = (r: 241.0 / 255, g: 44.0 / 255, b: 64.0 / 255)    // hsl(354 88% 56%)
        static let primaryTo = (r: 244.0 / 255, g: 90.0 / 255, b: 52.0 / 255)      // hsl(12 90% 58%)
        static let primaryShadowAlpha: CGFloat = 0.80
        static let primaryShadowRadius: CGFloat = 17      // CSS blur 34 ≈ CA radius 17
        static let primaryShadowOffsetY: CGFloat = 14
        static let primaryShadowSpread: CGFloat = -12
        /// `.cf-acts .btn-ghost { height:40; font-size:12.5 }`（styles.css:560）
        /// 其余沿用 `.btn-ghost`：radius 15 / 底 rgba(255,255,255,.04) / 1px --line / 字 rgba(244,246,250,.82)
        static let ghostHeight: CGFloat = 40
        static let ghostFontSize: CGFloat = 12.5
        static let ghostCorner: CGFloat = 15
        static let ghostFillAlpha: CGFloat = 0.04
        static let ghostTextAlpha: CGFloat = 0.82
        /// 主按钮禁用态：`background: rgba(255,255,255,.07); color: rgba(244,246,250,.38)`
        static let primaryDisabledFillAlpha: CGFloat = 0.07
        static let primaryDisabledTextAlpha: CGFloat = 0.38
        /// `:active { transform: scale(.975) }`
        static let buttonPressScale: CGFloat = 0.975

        // ---- 长按大图预览 ----
        /// `.cf-prev { background: rgba(4,5,8,.74); backdrop-filter: blur(10px) }`
        static let previewBackAlpha: CGFloat = 0.74
        static let previewBackBlur: CGFloat = 10
        /// `.cf-prev-in { width:330 }` / `.cf-prev-img { height:470; radius:22 }`
        static let previewWidth: CGFloat = 330
        static let previewImageHeight: CGFloat = 470
        static let previewCorner: CGFloat = 22
        /// `transform: scale(.92) → none`，160ms cubic-bezier(.16,1.4,.3,1)
        static let previewPopMs: Double = 160
        static let previewFromScale: CGFloat = 0.92
        static let previewControl1 = CGPoint(x: 0.16, y: 1.4)
        static let previewControl2 = CGPoint(x: 0.30, y: 1.0)

        // ---- 顶部氛围光（`radial-gradient(70% 42% at 50% 0%, hsla(268,80%,40%,.2), transparent 70%)`）----
        static let glowColor = (r: 0.20, g: 0.0784, b: 0.3608)   // hsl(268 80% 40%)
        static let glowAlpha: CGFloat = 0.20
        static let glowRadiusFraction: CGFloat = 0.70

        // ---- 静默结算（本组 0 张待删）的背景兜底 ----
        // 网格是空的，如果只留 #0a0b0f 就是一整屏黑 —— 用本组最后一张虚化压暗当底，
        // 让用户知道"确认页是接着刚才那组开的"，而不是 App 黑屏了。
        static let backdropBlur: CGFloat = 30
        static let backdropDim: CGFloat = 0.55
        static let backdropScale: CGFloat = 1.12

        /// 确认页缩略图请求的**目标像素**。
        ///
        /// v12（用户口径：「确认菜单也很糊，放高清图」）：原来写死 `300×375`，注释里的算法是
        /// "3 列 ≈ 116pt 宽 → ×2.6 取整到 300"。真机 iPhone 14 Pro Max（430pt 宽、scale 3）上
        /// 一格的**真实**尺寸是 `(430 − 16×2 − 7×2)/3 = 128pt`，按 4:5 是 160pt 高，
        /// 也就是需要 `384×480` 像素 —— 请求 300×375 只有 0.78 倍，再被 `scaledToFill`
        /// 放大，看上去就是糊。
        ///
        /// 所以这里改成**按屏幕当场算**：格子 pt 尺寸 × 屏幕 scale，一个像素都不多要、
        /// 也一个像素都不少要。列数 / 间距 / 边距 / 宽高比全部复用上面那几条常量，
        /// 不新造数值。
        static var thumbTargetSize: CGSize {
            let screenW = UIScreen.main.bounds.width
            let usable = screenW - gridPadSide * 2 - gridGap * CGFloat(columns - 1)
            let tileW = max(1, usable / CGFloat(columns))
            let tileH = tileW / tileAspect
            let s = UIScreen.main.scale
            return CGSize(width: (tileW * s).rounded(), height: (tileH * s).rounded())
        }
        /// 长按预览的**目标像素** = 显示尺寸（330×470pt）× 屏幕 scale。
        /// v12：原来写死 900×1200，而 3x 屏上显示区要 `990×1410` —— 又是一版"比屏幕还小"的图。
        /// 在这一版之上还会再要一版接近原图的（见 `GatePhotoView` 的 `wantsOriginal`）。
        static var previewTargetSize: CGSize {
            let s = UIScreen.main.scale
            return CGSize(width: (previewWidth * s).rounded(), height: (previewImageHeight * s).rounded())
        }
        /// 长按预览"接近原图"那一版的长边上限（v12）。
        /// 4096 = 常见 GPU 纹理上限，也刚好把 12MP 原图（长边 4032）整张放进来；
        /// 再大的（拼接全景）按比例缩到 4096 以内，避免一次几百 MB 的解码。
        static let previewMaxLongEdge: CGFloat = 4096
    }

    // MARK: - 界面色板 / 尺寸（v2 像素级对齐，逐条来自 styles.css + Playwright computed style）

    /// 这一节是"截图级对比"的产物：每条都能在 artifacts/demo/styles.json 里查到原值。
    /// **凡是这里有的值，UI 代码里不允许再写字面量。**
    enum Chrome {

        // ---- 全局色（styles.css:6-25 的 :root）----
        /// `--bg: #07080b`
        static let bg = (r: 0.0275, g: 0.0314, b: 0.0431)
        /// `#app { background: #0a0b0f }`
        static let appBg = (r: 0.0392, g: 0.0431, b: 0.0588)
        /// `--txt: #f4f6fa`
        static let txt = (r: 0.9569, g: 0.9647, b: 0.9804)
        /// `--txt-2: rgba(244,246,250,.62)` / `--txt-3: .52`
        static let txt2Alpha: CGFloat = 0.62
        static let txt3Alpha: CGFloat = 0.52
        /// `--del-l: hsl(354 90% 60%)` → rgb(245,61,80)（Playwright 实测）
        static let delL = (r: 245.0 / 255, g: 61.0 / 255, b: 80.0 / 255)
        /// `--del-r: hsl(24 96% 58%)` → rgb(252,140,17)
        static let delR = (r: 252.0 / 255, g: 140.0 / 255, b: 17.0 / 255)
        /// `--brand: hsl(268 88% 66%)` → rgb(163,92,245)（Playwright 实测）
        static let brand = (r: 163.0 / 255, g: 92.0 / 255, b: 245.0 / 255)
        /// `--brand-2: hsl(196 96% 58%)` → rgb(45,196,251)（Playwright 实测）
        static let brand2 = (r: 45.0 / 255, g: 196.0 / 255, b: 251.0 / 255)
        /// `--line: rgba(255,255,255,.1)`
        static let lineAlpha: CGFloat = 0.10

        // ---- 顶栏（styles.css:197-232）----
        enum TopBar {
            /// `padding: max(14px, env(safe-area-inset-top)) 12px 8px`
            static let paddingTopMin: CGFloat = 14
            static let paddingSide: CGFloat = 12
            static let paddingBottom: CGFloat = 8
            /// `gap: 8px`
            static let gap: CGFloat = 8
            /// 顶栏底色是**由上到下的渐变** `rgba(8,9,12,.94) → rgba(8,9,12,0)`
            static let gradientTop = (r: 8.0 / 255, g: 9.0 / 255, b: 12.0 / 255, a: 0.94)
            /// 按钮 36×36、**圆角 12（不是圆形）**、底 rgba(255,255,255,.08)、1px 描边 rgba(255,255,255,.1)
            static let buttonSize: CGFloat = 36
            static let buttonCornerRadius: CGFloat = 12
            static let buttonFillAlpha: CGFloat = 0.08
            static let buttonBorderAlpha: CGFloat = 0.10
            /// 图标 18×18、stroke-width 1.7
            static let iconSize: CGFloat = 18
            static let iconStrokeWidth: CGFloat = 1.7
            /// 撤销可用时描边/底色换成 brand-2（`hsla(196,96%,58%,.45)` / `.14`）
            static let undoBorderAlpha: CGFloat = 0.45
            static let undoFillAlpha: CGFloat = 0.14
            /// 禁用态 opacity .3
            static let disabledOpacity: CGFloat = 0.30
            /// 待删角标：19×19、圆角 10、底 del-l、字 11/700、右上偏移 -5/-5
            static let badgeMinWidth: CGFloat = 19
            static let badgeHeight: CGFloat = 19
            static let badgeCornerRadius: CGFloat = 10
            static let badgeFontSize: CGFloat = 11
            static let badgeOffset = CGPoint(x: 5, y: -5)
            /// 角标出现：`transform: scale(0)→scale(1)`，.26s cubic-bezier(.3,1.6,.4,1)
            static let badgePopMs: Double = 260
            static let badgePopControl1 = CGPoint(x: 0.3, y: 1.6)
            static let badgePopControl2 = CGPoint(x: 0.4, y: 1.0)
            /// 数字 +1 时弹一下：`@keyframes bump { 50% { scale(1.35) } }` .3s ease
            static let badgeBumpMs: Double = 300
            static let badgeBumpScale: CGFloat = 1.35
            /// 进度条：**高 3px**、圆角 2、槽 rgba(255,255,255,.12)
            static let progressHeight: CGFloat = 3
            static let progressCornerRadius: CGFloat = 2
            static let progressTrackAlpha: CGFloat = 0.12
            /// 填充是**固定的 brand-2 → brand 横向渐变**，不随连击变色
            static let progressFillFromBrand2 = true
            /// 宽度过渡 .34s cubic-bezier(.2,.9,.2,1)
            static let progressMs: Double = 340
            static let progressControl1 = CGPoint(x: 0.2, y: 0.9)
            static let progressControl2 = CGPoint(x: 0.2, y: 1.0)
            /// 进度条与文字之间 3px（`.tb-progress { margin: 0 0 3px }`）
            static let progressToMeta: CGFloat = 3
            /// 「本组 n/m」：10.5px、**常规字重**、txt-3、letter-spacing .02em、tabular-nums
            static let metaFontSize: CGFloat = 10.5
            static let metaLetterSpacing: CGFloat = 0.02

            // ---- v7 视觉对齐补的量（Playwright 实测，见 handoff/demo-baseline/styles_deck.json）----

            /// 顶栏总高 = max(14, safe-top) + 36 + 8。实测 safe-area=0 时 topbar 高 58。来源: styles.css:197 + styles_deck.json topbar.height
            static let contentHeight: CGFloat = 36
            /// 按钮按下 `transform: scale(.94)`。来源: styles.css:214 `.tb-btn:active`
            static let buttonPressScale: CGFloat = 0.94
            /// 按钮 `backdrop-filter: blur(10px)`。来源: styles_deck.json tb_btn.backdropFilter
            static let buttonBlurRadius: CGFloat = 10
            /// 角标阴影 `0 3px 10px -2px hsla(354,90%,60%,.9)`。来源: styles_deck.json badge.boxShadow
            static let badgeShadowAlpha: CGFloat = 0.9
            static let badgeShadowRadius: CGFloat = 5      // CSS blur 10px ≈ CA radius 5
            static let badgeShadowOffsetY: CGFloat = 3
            /// 角标字重 700。来源: styles_deck.json badge.fontWeight
            static let badgeFontWeightCSS: Int = 700
        }

        // ---- 连击角标（styles.css:236-276）----
        enum ComboTag {
            /// 相对 deck-wrap：top 12、right 22
            static let top: CGFloat = 12
            static let right: CGFloat = 22
            /// padding 3px 8px 4px、圆角 11、底 rgba(6,7,11,.42)、1px rgba(255,255,255,.16)
            static let paddingTop: CGFloat = 3
            static let paddingSide: CGFloat = 8
            static let paddingBottom: CGFloat = 4
            static let cornerRadius: CGFloat = 11
            static let backdrop = (r: 6.0 / 255, g: 7.0 / 255, b: 11.0 / 255, a: 0.42)
            static let borderAlpha: CGFloat = 0.16
            /// 数字：**15px / 900 / 斜体 / 纯白**（不是等级色！等级只改光晕）
            static let numberFontSize: CGFloat = 15
            /// data-big = 2/3/4 → 17/19/21px
            static let numberFontSizeByBig: [CGFloat] = [15, 17, 19, 21]
            /// "combo" 小字：7.5px / 900 / 斜体 / rgba(255,255,255,.58) / letter-spacing .12em
            static let captionFontSize: CGFloat = 7.5
            static let captionAlpha: CGFloat = 0.58
            static let captionLetterSpacing: CGFloat = 0.12
            /// 出现：opacity .22s ease + transform .26s cubic-bezier(.2,.9,.2,1)，
            /// 起始 `translateY(-6px) scale(.9)`，transform-origin 右上角
            static let appearOpacityMs: Double = 220
            static let appearTransformMs: Double = 260
            static let appearFromY: CGFloat = -6
            static let appearFromScale: CGFloat = 0.9
            /// 命中弹一下：`@keyframes chhit { 0% scale(1.42) rotate(-5deg) }` .3s cubic-bezier(.3,1.7,.4,1)
            static let hitMs: Double = 300
            static let hitScale: CGFloat = 1.42
            static let hitRotateDeg: CGFloat = -5
            static let hitControl1 = CGPoint(x: 0.3, y: 1.7)
            static let hitControl2 = CGPoint(x: 0.4, y: 1.0)
            /// 里程碑脉冲：.62s，26% 处 scale(1.3)
            static let mileMs: Double = 620
            static let mileScale: CGFloat = 1.3

            // ---- v7 视觉对齐补的量 ----

            /// 里程碑脉冲的关键帧时间（26%）与外发光 `0 0 30px -4px tier`。来源: styles.css:272-276 `@keyframes ctmile`
            static let mileKeyTime: Double = 0.26
            static let mileGlowRadius: CGFloat = 15        // CSS blur 30px ≈ CA radius 15
            /// 里程碑后 760ms 移除 `.mile`。来源: app.js:624
            static let mileClearMs: Double = 760
            /// 等级态容器：底 `color-mix(tier 20%, rgba(6,7,11,.5))`、边 `color-mix(tier 66%, transparent)`、
            /// 外发光 `0 0 16px -6px tier`。来源: styles.css:264-266 + styles_combo_tier2.json
            static let lvBackdropMixRatio: CGFloat = 0.20
            static let lvBackdropBase = (r: 6.0 / 255, g: 7.0 / 255, b: 11.0 / 255, a: 0.5)
            static let lvBorderMixRatio: CGFloat = 0.66
            static let lvGlowRadius: CGFloat = 8           // CSS blur 16px ≈ CA radius 8
            /// 等级态数字：**仍是白色**，只多一层 `text-shadow 0 0 11px tier`。来源: styles.css:267
            static let lvNumberGlowRadius: CGFloat = 11
            /// 等级态「combo」小字染成 `color-mix(tier 78%, #fff)`。实测 tier=#ff9f2e 时为 srgb(1, .706, .361)。
            /// 来源: styles_combo_tier2.json combo_i.color
            static let lvCaptionMixRatio: CGFloat = 0.78
            /// 数字 `text-shadow 0 1px 5px rgba(0,0,0,.7)`。来源: styles_deck.json combo_n.textShadow
            static let numberShadowAlpha: CGFloat = 0.7
            static let numberShadowRadius: CGFloat = 2.5
            /// 无等级时的「combo」小字色 rgba(255,255,255,.58)
            static let captionPlainAlpha: CGFloat = 0.58
            /// 数字与「combo」之间 gap 3、基线对齐。来源: styles_deck.json combo_tag.gap
            static let gap: CGFloat = 3
        }

        // ---- 卡片（styles.css:284-300 / 329-341）----
        enum Card {
            /// `left:12; right:12; top:2; bottom: max(10px, safe-bottom)`
            static let insetSide: CGFloat = 12
            static let insetTop: CGFloat = 2
            /// v7 用的下边距下限（`max(10, safe-bottom)` 的那个 10）。
            /// v8 已经不走这条路了，留着只为一键回退（见 `DeckView.cardRect`）。
            static let insetBottomMin: CGFloat = 10
            /// v8 生效值：卡片下沿**距屏底 15pt**（Demo 真值，产品拍板）。
            /// 比安全区（34）小，卡片下沿会轻压 Home 指示条 —— 这是要的效果。
            static let insetBottom: CGFloat = 15
            /// 圆角 22
            static let cornerRadius: CGFloat = 22
            /// 底色 #14161c
            static let fill = (r: 20.0 / 255, g: 22.0 / 255, b: 28.0 / 255)
            /// `box-shadow: 0 24px 60px -22px rgba(0,0,0,.95)` → CA: offsetY 24 / radius 30 / alpha .95
            /// （CSS spread -22 收紧了外扩，iOS 用 shadowPath 收边近似）
            static let shadowOffsetY: CGFloat = 24
            static let shadowRadius: CGFloat = 30
            static let shadowAlpha: CGFloat = 0.95
            static let shadowSpread: CGFloat = -22
            /// 第二层 `0 0 0 1px rgba(255,255,255,.07)` = 1px 亮描边
            static let hairlineAlpha: CGFloat = 0.07
            /// armed（过阈值）：`box-shadow: 0 0 0 2px var(--del-l/r)` → 2px 描边，**用左右色不是等级色**
            static let armedBorderWidth: CGFloat = 2
            /// 信息胶囊 `.pill`：10px / 500（不是 600，computed 实测 500）/ padding 4×8 / 圆角 9 / 底 rgba(0,0,0,.46)
            static let pillFontSize: CGFloat = 10
            static let pillPaddingV: CGFloat = 4
            static let pillPaddingH: CGFloat = 8
            static let pillCornerRadius: CGFloat = 9
            static let pillBackdropAlpha: CGFloat = 0.46
            static let pillBorderAlpha: CGFloat = 0.14
            /// `.card-foot { left:10; bottom:10 }`
            static let pillInset: CGFloat = 10
            /// 「删除」印章 `.stamp`：padding 16×22、圆角 18、3px 描边 currentColor、20px/900、letter-spacing .1em
            /// 起始 `rotate(∓11deg) scale(.86)`，armed 时 `rotate(∓6deg) scale(1.06)`，过渡 .18s ease
            static let stampPaddingV: CGFloat = 16
            static let stampPaddingH: CGFloat = 22
            static let stampCornerRadius: CGFloat = 18
            static let stampBorderWidth: CGFloat = 3
            static let stampFontSize: CGFloat = 20
            static let stampLetterSpacing: CGFloat = 0.1
            static let stampSubFontSize: CGFloat = 11
            static let stampIdleRotateDeg: CGFloat = 11
            static let stampIdleScale: CGFloat = 0.86
            static let stampArmedRotateDeg: CGFloat = 6
            static let stampArmedScale: CGFloat = 1.06
            static let stampMs: Double = 180
            /// 覆盖层渐变：左 `hsla(354,90%,46%,.7)`；右 `hsla(24,96%,46%,.5) → hsla(288,88%,48%,.7)`
            static let overlayLeftAlpha: CGFloat = 0.7
            static let overlayRightAlpha: CGFloat = 0.7

            // ---- v7 视觉对齐补的量（.ov / 蓄力光感 / 印章内部结构）----

            /// `.ov` 满卡渐变的实测 RGB（Playwright computed style，见 styles_deck.json ov_l / ov_r）：
            ///   左：`linear-gradient(270deg, transparent, rgba(223,12,33,.7))` —— 红在**左**边，右边透明
            ///   右：`linear-gradient(90deg, transparent, rgba(230,95,5,.5), rgba(187,15,230,.7))` —— 橙在中、紫在**右**
            static let overlayLeftColor = (r: 223.0 / 255, g: 12.0 / 255, b: 33.0 / 255, a: 0.7)
            static let overlayRightMidColor = (r: 230.0 / 255, g: 95.0 / 255, b: 5.0 / 255, a: 0.5)
            static let overlayRightEndColor = (r: 187.0 / 255, g: 15.0 / 255, b: 230.0 / 255, a: 0.7)
            /// `.ov` 的不透明度 = min(1, |dx|/thr) × 0.95。来源: app.js:316-326（实测 55% 时 ovL = 0.523）
            static let overlayMaxOpacity: CGFloat = 0.95

            /// 蓄力 `.holding` 的阴影升级：`0 30px 74px -22px rgba(0,0,0,.96)`。
            /// 来源: styles.css `.card.holding` + state_dragging.json boxShadow
            static let holdShadowOffsetY: CGFloat = 30
            static let holdShadowRadius: CGFloat = 37      // CSS blur 74px ≈ CA radius 37
            static let holdShadowAlpha: CGFloat = 0.96
            /// 蓄力描边 `0 0 0 1px color-mix(tier 40%, rgba(255,255,255,.1))`（实测 alpha .309）
            static let holdBorderMixRatio: CGFloat = 0.40
            /// 蓄力外发光 `0 0 34px -8px color-mix(tier 46%, transparent)`（实测 alpha .285）
            static let holdGlowMixRatio: CGFloat = 0.46
            static let holdGlowRadius: CGFloat = 17        // CSS blur 34px ≈ CA radius 17
            /// 内层呼吸发光 `radial-gradient(120% 90% at 50% 110%, color-mix(tier 20%), transparent 62%)`
            /// + `holdBreath .52s ease-in-out infinite alternate`（.45 ↔ .9）
            static let holdBreathMs: Double = 520
            static let holdBreathFrom: CGFloat = 0.45
            static let holdBreathTo: CGFloat = 0.90
            static let holdInnerMixRatio: CGFloat = 0.20
            static let holdInnerCenter = CGPoint(x: 0.5, y: 1.1)
            static let holdInnerRadius = CGPoint(x: 1.2, y: 0.9)
            static let holdInnerStopEnd: CGFloat = 0.62

            /// 印章内部：`svg 30×30`（stroke 2.4）+ `gap 8` + 文字。来源: styles_deck.json stamp_svg / stamp_l.gap
            static let stampIconSize: CGFloat = 30
            static let stampIconStrokeWidth: CGFloat = 2.4
            static let stampGap: CGFloat = 8
            /// `backdrop-filter: blur(2px)`（iOS 上没有等价的"只模糊背景 2px"，见 README 的取舍说明）
            static let stampBlurRadius: CGFloat = 2
            /// 印章的**描边和文字都是纯白**（`.stamp { color: #fff; border: 3px solid currentColor }`），
            /// 方向色只体现在 `.ov` 渐变和 armed 描边上。来源: styles.css:346-351
            static let stampContentAlpha: CGFloat = 1.0

            /// 底部信息胶囊用的是 `.pill.pill-soft`：10px / 500 / rgba(255,255,255,.8)、
            /// `letter-spacing .02em`、`backdrop-filter blur(8px)`、`text-shadow 0 1px 4px rgba(0,0,0,.6)`
            /// 来源: styles.css:379-388
            static let pillFontWeightCSS: Int = 500
            static let pillLetterSpacing: CGFloat = 0.02
            static let pillTextAlpha: CGFloat = 0.80
            static let pillBlurRadius: CGFloat = 8
            static let pillTextShadowAlpha: CGFloat = 0.6
            static let pillTextShadowRadius: CGFloat = 2      // CSS blur 4px ≈ CA radius 2
            static let pillTextShadowOffsetY: CGFloat = 1

            /// 右上角角标用 `.tag` 的规格：10px / 700 / `padding 4×8` / `radius 7` /
            /// 底 `rgba(0,0,0,.42)` + `blur(8)` / `1px rgba(255,255,255,.16)`；容器距边 10。
            /// iOS 侧的「云」角标（B 类新增）沿用这套壳子，只把内容换成图标。来源: styles.css:390-397
            static let tagFontSize: CGFloat = 10
            static let tagPaddingV: CGFloat = 4
            static let tagPaddingH: CGFloat = 8
            static let tagCornerRadius: CGFloat = 7
            static let tagBackdropAlpha: CGFloat = 0.42
            static let tagBorderAlpha: CGFloat = 0.16
            static let tagInset: CGFloat = 10
        }

        // ---- 组末菜单（styles.css:600-610 + 173-192）----
        enum Gate {
            /// 标题 23px / 900 / letter-spacing -.02em / 居中
            static let titleFontSize: CGFloat = 23
            static let titleLetterSpacing: CGFloat = -0.02
            static let titleMarginBottom: CGFloat = 16
            /// 两个统计块：2 列、gap 9、下边距 18；块内 padding 14×4、圆角 15、底 rgba(255,255,255,.05)、1px line
            static let statGap: CGFloat = 9
            static let statMarginBottom: CGFloat = 18
            static let statPaddingV: CGFloat = 14
            static let statCornerRadius: CGFloat = 15
            static let statFillAlpha: CGFloat = 0.05
            /// 数字 26px / 800 / -.02em；**第一个块的数字是 del-l 红色**
            static let statValueFontSize: CGFloat = 26
            static let statValueLetterSpacing: CGFloat = -0.02
            /// 说明 10.5px / txt-3
            static let statCaptionFontSize: CGFloat = 10.5
            /// 主按钮：54 高、圆角 17、15.5px/700、上边距 22
            /// `.btn-danger` 渐变 `hsl(354 88% 56%) → hsl(12 90% 58%)`，阴影 `0 14px 34px -12px hsla(354,88%,56%,.8)`
            static let primaryHeight: CGFloat = 54
            static let primaryCornerRadius: CGFloat = 17
            static let primaryFontSize: CGFloat = 15.5
            static let primaryMarginTop: CGFloat = 22
            static let dangerFrom = (r: 242.0 / 255, g: 44.0 / 255, b: 64.0 / 255)
            static let dangerTo = (r: 244.0 / 255, g: 90.0 / 255, b: 52.0 / 255)
            static let dangerShadowAlpha: CGFloat = 0.8
            static let dangerShadowRadius: CGFloat = 17
            static let dangerShadowOffsetY: CGFloat = 14
            /// 次级按钮：**组末菜单里是 40 高 / 12.5px**（`.gate-panel .btn-ghost` 覆盖了 46/14），
            /// 圆角 15、底 rgba(255,255,255,.04)、1px line、字色 rgba(244,246,250,.82)、上边距 10
            static let ghostHeight: CGFloat = 40
            static let ghostFontSize: CGFloat = 12.5
            static let ghostCornerRadius: CGFloat = 15
            static let ghostFillAlpha: CGFloat = 0.04
            static let ghostTextAlpha: CGFloat = 0.82
            static let ghostMarginTop: CGFloat = 10
            /// 按下 `transform: scale(.975)`（主）/ `scale(.96)`（次）
            static let primaryPressScale: CGFloat = 0.975
        }

        // ---- 待删清单（styles.css:638-650）----
        enum Trash {
            /// 4 列、gap 7
            static let columns: Int = 4
            static let gap: CGFloat = 7
            /// 每格 3:4、圆角 11、1px line
            static let itemAspect: CGFloat = 3.0 / 4.0
            static let itemCornerRadius: CGFloat = 11
            /// 原型里"已标记删除"是把照片压到 .5。
            /// **v12 起不再使用**（用户口径：「不要有蒙层遮挡」）—— 待删态改成 2px 红内描边，
            /// 见 `TrashSheetView.TrashCell`。常量留着做原型对照，不要再往视图上接。
            static let itemImageAlpha: CGFloat = 0.5
            /// 底部「恢复」条：padding 3px、底 rgba(0,0,0,.66)、9.5px / 600
            static let restoreBarPadding: CGFloat = 3
            static let restoreBarAlpha: CGFloat = 0.66
            static let restoreFontSize: CGFloat = 9.5
            /// 标题行：h3 17px/800、右侧摘要 11.5px / txt-3
            static let headFontSize: CGFloat = 17
            static let summaryFontSize: CGFloat = 11.5
            /// 面板最高 84%，列表内部滚动，提交按钮吸底
            static let panelMaxHeightRatio: CGFloat = 0.84

            // ---- v7 视觉对齐补的量 ----

            /// 格子描边 `1px rgba(255,255,255,.1)`、按下 `scale(.93)`。来源: styles.css:645 + `.tg-item:active`
            static let itemBorderAlpha: CGFloat = 0.10
            static let itemPressScale: CGFloat = 0.93
            /// 吸底条：`padding 12px 0 max(6px, safe-bottom)`，底 `linear-gradient(180deg, rgba(14,16,21,0), #0e1015 34%)`
            /// 来源: styles.css:652 + styles_trash.json foot
            static let footPaddingTop: CGFloat = 12
            static let footPaddingBottomMin: CGFloat = 6
            static let footGradientStop: CGFloat = 0.34
            /// 列表底部留 6（`.tg-scroll { padding-bottom: 6px }`）。来源: styles_trash.json scroll.padding
            static let scrollPaddingBottom: CGFloat = 6
            /// 「恢复」条文字（Demo 里是 `::after { content: '恢复' }`）。来源: styles.css:648
            static let restoreTitle = "恢复"
        }

        // ---- 设置（styles.css:600-670）----
        enum Settings {
            /// chip：每行 3 个（flex-basis 33.333%）、最小高 38、padding 6×7（选中 5×6 + 1.5px 描边）
            static let chipsPerRow: Int = 3
            static let chipGap: CGFloat = 6
            static let chipMinHeight: CGFloat = 38
            static let chipCornerRadius: CGFloat = 10
            static let chipFontSize: CGFloat = 11
            static let chipSubFontSize: CGFloat = 9
            static let chipFillAlpha: CGFloat = 0.055
            static let chipSelectedBorderWidth: CGFloat = 1.5
            /// chips 容器：padding 8、圆角 12、底 rgba(0,0,0,.28)、1px line
            static let chipsWrapPadding: CGFloat = 8
            static let chipsWrapCornerRadius: CGFloat = 12
            static let chipsWrapFillAlpha: CGFloat = 0.28
            /// 小标题 `.lib-t`：10px / 700 / txt-3 / letter-spacing .08em
            static let sectionFontSize: CGFloat = 10
            static let sectionLetterSpacing: CGFloat = 0.08
            /// 滑杆：轨道高 4 / 圆角 3 / rgba(255,255,255,.16)，滑块 20×20 白圆
            static let sliderTrackHeight: CGFloat = 4
            static let sliderThumbSize: CGFloat = 20
            /// row：label 宽 72、字 12.5、右侧数值宽 34
            static let rowLabelWidth: CGFloat = 72
            static let rowFontSize: CGFloat = 12.5
            static let rowValueWidth: CGFloat = 34

            // ---- v7 视觉对齐补的量 ----

            /// 未选中 chip 的 `padding 6px 7px`；选中态因为描边变 1.5px，padding 收成 `5px 6px`（盒子尺寸不变）
            /// 来源: styles.css:661-666 + styles_settings.json chip.padding
            static let chipPaddingV: CGFloat = 6
            static let chipPaddingH: CGFloat = 7
            static let chipSelectedPaddingV: CGFloat = 5
            static let chipSelectedPaddingH: CGFloat = 6
            static let chipPressScale: CGFloat = 0.95
            /// chip 选中态：底 `linear-gradient(120deg, hsla(268,88%,66%,.3), hsla(196,96%,58%,.18))`、
            /// 边 `hsla(268,88%,76%,.6)` 实测 rgb(190,140,248)、外发光 `0 6px 20px -8px hsla(268,88%,66%,.8)`
            /// 来源: styles_settings.json chip_on
            static let chipSelectedFromAlpha: CGFloat = 0.30
            static let chipSelectedToAlpha: CGFloat = 0.18
            static let chipSelectedBorder = (r: 190.0 / 255, g: 140.0 / 255, b: 248.0 / 255, a: 0.6)
            static let chipSelectedGlowAlpha: CGFloat = 0.8
            static let chipSelectedGlowRadius: CGFloat = 10   // CSS blur 20px ≈ CA radius 10
            static let chipSelectedGlowOffsetY: CGFloat = 6
            /// 选中角标 `::after { content:'✓'; font-size 9px; top 2; right 4; opacity .92 }`
            static let chipCheckFontSize: CGFloat = 9
            static let chipCheckTop: CGFloat = 2
            static let chipCheckRight: CGFloat = 4
            static let chipCheckOpacity: CGFloat = 0.92
            /// 分组 `.grp { padding: 12px 0; border-top: 1px --line }`（首个分组无上边线）
            static let groupPaddingV: CGFloat = 12
            /// 分组标题 `.grp-title`：12px / 700 / txt-2 / letter-spacing .04em / margin-bottom 11
            static let groupTitleFontSize: CGFloat = 12
            static let groupTitleLetterSpacing: CGFloat = 0.04
            static let groupTitleMarginBottom: CGFloat = 11
            /// 子标题 `.side-sub`：10.5px / txt-3 / letter-spacing .04em / margin 10px 0 6px
            static let subTitleFontSize: CGFloat = 10.5
            static let subTitleMarginTop: CGFloat = 10
            static let subTitleMarginBottom: CGFloat = 6
            /// 独立「试听」按钮 `.btn-try-side`：通栏、高 38、12.5px、底 rgba(255,255,255,.07)、圆角 15、上边距 12
            /// 来源: styles_settings.json btn_try
            static let tryButtonHeight: CGFloat = 38
            static let tryButtonFontSize: CGFloat = 12.5
            static let tryButtonFillAlpha: CGFloat = 0.07
            static let tryButtonCornerRadius: CGFloat = 15
            static let tryButtonMarginTop: CGFloat = 12
            /// 滑杆：轨道圆角 3、滑块阴影 `0 3px 10px rgba(0,0,0,.6)`、行 gap 12、行上边距 11
            static let sliderTrackCornerRadius: CGFloat = 3
            static let sliderTrackAlpha: CGFloat = 0.16
            static let sliderThumbShadowAlpha: CGFloat = 0.6
            static let sliderThumbShadowRadius: CGFloat = 5
            static let sliderThumbShadowOffsetY: CGFloat = 3
            static let rowGap: CGFloat = 12
            static let rowMarginTop: CGFloat = 11
            static let rowValueFontSize: CGFloat = 11.5
        }

        // ---- 面板里的通用按钮（styles.css:141-171；组末菜单另有 40/12.5 的覆盖版，见 Gate）----
        enum Button {
            /// `.btn-primary`：高 54、圆角 17、15.5px / 700、上边距 22、按下 `scale(.975) brightness(1.08)`
            /// 来源: styles.css:141-151 + styles_trash.json btn
            static let primaryHeight: CGFloat = 54
            static let primaryCornerRadius: CGFloat = 17
            static let primaryFontSize: CGFloat = 15.5
            static let primaryMarginTop: CGFloat = 22
            static let primaryPressScale: CGFloat = 0.975
            static let primaryPressBrightness: CGFloat = 0.08
            /// `.btn-danger` 渐变 `linear-gradient(100deg, hsl(354 88% 56%), hsl(12 90% 58%))`
            /// 实测 rgb(242,44,64) → rgb(244,90,52)。来源: styles_trash.json btn.backgroundImage
            static let dangerFrom = (r: 242.0 / 255, g: 44.0 / 255, b: 64.0 / 255)
            static let dangerTo = (r: 244.0 / 255, g: 90.0 / 255, b: 52.0 / 255)
            static let dangerGradientDeg: CGFloat = 100
            /// 阴影 `0 14px 34px -12px hsla(354,88%,56%,.8)`
            static let dangerShadowAlpha: CGFloat = 0.8
            static let dangerShadowRadius: CGFloat = 17     // CSS blur 34px ≈ CA radius 17
            static let dangerShadowOffsetY: CGFloat = 14
            /// `.btn-ghost`：高 46、圆角 15、底 rgba(255,255,255,.04)、1px --line、字 14px / rgba(244,246,250,.82)
            /// 来源: styles.css:160-171
            static let ghostHeight: CGFloat = 46
            static let ghostCornerRadius: CGFloat = 15
            static let ghostFontSize: CGFloat = 14
            static let ghostFillAlpha: CGFloat = 0.04
            static let ghostTextAlpha: CGFloat = 0.82
            static let ghostPressScale: CGFloat = 0.96
        }

        // ---- Toast / 教学（styles.css:363-375 / 705-712）----
        enum Toast {
            static let bottom: CGFloat = 78
            static let paddingV: CGFloat = 11
            static let paddingH: CGFloat = 16
            static let cornerRadius: CGFloat = 14
            static let fontSize: CGFloat = 12
            static let backdrop = (r: 20.0 / 255, g: 22.0 / 255, b: 28.0 / 255, a: 0.94)
            static let maxWidthRatio: CGFloat = 0.84
            static let showMs: Double = 260
            static let riseFromY: CGFloat = 12

            // ---- v7 视觉对齐补的量 ----

            /// `backdrop-filter: blur(14px)`、`1px --line` 描边、`0 18px 40px -14px rgba(0,0,0,.9)` 阴影
            /// 来源: styles.css:363-372
            static let blurRadius: CGFloat = 14
            static let shadowAlpha: CGFloat = 0.9
            static let shadowRadius: CGFloat = 20      // CSS blur 40px ≈ CA radius 20
            static let shadowOffsetY: CGFloat = 18
            /// `line-height: 1.55`
            static let lineHeightRatio: CGFloat = 1.55
            /// 入场 transform `.3s cubic-bezier(.2,.9,.2,1)`；驻留 **2600ms**。来源: styles.css:373 + app.js toast()
            static let riseMs: Double = 300
            static let riseControl1 = CGPoint(x: 0.2, y: 0.9)
            static let riseControl2 = CGPoint(x: 0.2, y: 1.0)
            static let holdMs: Double = 2600
        }


        /// Web 字重 → iOS 字重的**视觉重量**映射（不是数值直译）。
        /// Demo 用 'Noto Sans SC'，iOS 侧用 SF/PingFang：同一个数字字重在 iOS 上看起来更粗，
        /// 所以 700→semibold、800→bold、900→heavy，600→medium。逐项截图比对后定的。
        static func weight(css: Int) -> UIFont.Weight {
            switch css {
            case ...400: return .regular
            case 401...500: return .regular
            case 501...600: return .medium
            case 601...700: return .semibold
            case 701...800: return .bold
            default: return .heavy
            }
        }
    }

    // MARK: - 音画触"同帧对齐"（iOS 专有；Demo 靠浏览器同一个 rAF 天然同帧）

    enum Sync {
        /// 用 CADisplayLink 的 `targetTimestamp` 当锚点，再往后推这么多帧作为共同起点。
        /// 2 帧 @120Hz ≈ 16.6ms，@60Hz ≈ 33.3ms —— 足够让主线程把视图/音频排完，
        /// 又不至于让用户感到"迟到"。【真机实测】14 Pro Max 上 2 帧就够。
        static let anchorFrames: Int = 2
        /// 万一 CADisplayLink 还没起（冷启动第一帧），退化用的固定提前量（秒）
        static let anchorFallbackSec: Double = 0.0166
        /// 音频硬件输出延迟的补偿开关：AVAudioSession.outputLatency 会把"发声时刻"往后推，
        /// 排程时要减掉它，声音才和动画首帧对齐。
        static let compensateOutputLatency = true
        /// 触感相对音频的偏移（s）。Taptic Engine 的机械响应比扬声器慢一点点，
        /// 提前 -6ms 发让"叫"和"震"的峰值重合。【真机实测】可在震动调试面板里改。
        static let hapticLeadSec: Double = -0.006
        /// 组末结算的预热提前量：本组还剩这么多张时就开始 prewarmGroupEnd()
        static let prewarmRemaining: Int = 1
        /// debug HUD 采样的环形缓冲长度
        static let hudSamples: Int = 30
        /// 主线程一段活儿超过这个毫秒数就算"卡"（半帧 @60Hz）
        static let mainThreadWarnMs: Double = 8
        /// 帧间隔超过 `期望帧长 × 这个倍数` 记一次 hitch
        static let hitchFrameFactor: Double = 1.8
        /// 锚点闭包在 display link 里被认领的容差：目标帧的 targetTimestamp
        /// 落在 [锚点 - 半帧, ∞) 时执行 —— 半帧容差保证不会早整一帧，也不会漏。
        static let anchorClaimSlackFrames: Double = 0.5
        /// 锚点闭包最长可以等多久（s）。超时（比如 App 切后台 display link 停了）就直接兜底执行。
        static let anchorTimeoutSec: Double = 0.6
        /// 组末锚点为了"让声音也赶得上"，最多可以再往后让这么多毫秒。
        ///
        /// 声音要在锚点那一刻从**扬声器**出来，就必须提前 `outputLatency + scheduleLead`
        /// 送进渲染管线。v4 把等待归零之后锚点只有 2 帧（120Hz ≈ 16.6ms），
        /// 在 outputLatency 比它还大的机器上（模拟器尤其夸张）声音物理上追不上画面 ——
        /// 这时把锚点整体再往后挪一两帧，画面和声音就能一起落到同一帧。
        ///
        /// 但绝不无限让：组末的诉求是"零等待"，不是"为音频排队"。超过这个上限就认了，
        /// 让声音略晚于画面，画面不再等（实测差多少由 GateTiming 如实打出来）。
        static let audioAlignMaxExtraMs: Double = 24
    }

    // MARK: - 连击等级（来源: data.js:259-265 TIERS）

    struct Tier {
        let at: Int
        let lv: Int
        /// 十六进制色，来源同上
        let hex: UInt32
        let shake: CGFloat
        let hue: Double
    }

    /// lv 驱动边缘脉冲的颜色 / 边宽 / 时长；shake 驱动抖屏幅度。来源: data.js:259-265
    static let tiers: [Tier] = [
        Tier(at: 2,  lv: 1, hex: 0xffd23f, shake: 3,  hue: 46),
        Tier(at: 5,  lv: 2, hex: 0xff9f2e, shake: 5,  hue: 26),
        Tier(at: 10, lv: 3, hex: 0xff4757, shake: 8,  hue: 352),
        Tier(at: 20, lv: 4, hex: 0xc56cff, shake: 11, hue: 282),
        Tier(at: 35, lv: 5, hex: 0x38f2c8, shake: 14, hue: 168)
    ]

    /// 连击 → 等级下标（-1 表示还没有等级）。来源: app.js:583-587 `tierOf()`
    static func tierIndex(forCombo combo: Int) -> Int {
        var idx = -1
        for (i, t) in tiers.enumerated() where combo >= t.at { idx = i }
        return idx
    }

    // MARK: - 音频：节奏引擎（来源: rhythm.js:50-74）

    enum Rhythm {
        /// 「大」→「狗」的计划间隔（ms）。来源: rhythm.js:51 `LEAD_GAP = 195`
        static let leadGapMs: Double = 195
        /// 起手两音节的音量（略低于「叫」，不抢戏）。来源: rhythm.js:52 `LEAD_VOL = 0.92`
        static let leadVolume: Float = 0.92
        /// 「叫」连发的封底间隔（ms）。来源: rhythm.js:53 `JIAO_FLOOR = 110`
        static let jiaoFloorMs: Double = 110
        /// v15.2 · **用户口径覆盖 Demo**：连发不做起步加速。
        ///
        /// Demo（rhythm.js:172-178 `jiaoIv()`）的连发间隔是从 8 分音符按发数指数衰减到
        /// JIAO_FLOOR：combo=1 时实测 190→185→145→133→125→120→116→…→110ms，
        /// 也就是「第一声叫」之后要 6 声（≈900ms）才达到机枪速度 —— 用户听到的
        /// 「第一声叫 和 一直不放手的叫叫叫 之间有停顿」就是这段起步。
        /// 产品要求：第一声「叫」直接就是连发流水线的第 1 声，第 1→2 与第 2→3 间隔一致。
        /// 所以连发间隔一律取封底值（Demo 自己的常量，不新造数值）。
        /// 关掉它就回到 Demo 的加速曲线（accelTau / pushSpan / pushK 只在关掉时才起作用）。
        static let jiaoUniformLoop = true
        /// 按发数衰减的时间常数（≈8 发到底）。来源: rhythm.js:54 `ACCEL_TAU = 2.4`
        /// v15.2：`jiaoUniformLoop = true` 时不参与计算（保留 Demo 口径备查/可回退）。
        static let accelTau: Double = 2.4
        /// 位移超出阈值多少倍算"顶到底"。来源: rhythm.js:55 `PUSH_SPAN = 0.9`
        static let pushSpan: Double = 0.9
        /// 位移对加速的最大贡献。来源: rhythm.js:56 `PUSH_K = 0.55`
        static let pushK: Double = 0.55
        /// 吸附到 16 分网格的最大容差（ms）。来源: rhythm.js:57 `SNAP_MS = 26`
        static let snapMs: Double = 26
        /// 单发命中为了对拍最多等 55ms。来源: rhythm.js:58 `WAIT_MS = 55`
        static let waitMs: Double = 55
        /// 落后于网格 90ms 以内就直接补发。来源: rhythm.js:59 `CATCH_MS = 90`
        static let catchMs: Double = 90
        /// 组末三连的相对时刻（ms）。
        /// **产品要求放慢到 1.8 倍**：[0, 110, 190] × 1.8 = [0, 198, 342]。
        /// 迭代记录：Demo 原值 [0, 110, 190] → 1.4 倍 [0, 154, 266] → 1.8 倍（当前）。
        /// 来源: rhythm.js:60 `REL_ATS = [0, 110, 190]`
        static let releaseAtsMs: [Double] = [0, 198, 342]
        /// 组末末声的尾音（delay + feedback）。
        /// **产品要求放慢到 1.8 倍**：0.115 × 1.8 = 0.207。
        /// 迭代记录：Demo 原值 0.115 → 1.4 倍 0.161 → 1.8 倍（当前）。来源: rhythm.js:61 `TAIL`
        static let tailDelay: Double = 0.207
        static let tailFeedback: Float = 0.42
        static let tailMix: Float = 0.55
        static let tailTaps: Int = 5
        /// 串行音节之间允许的极小间隙（ms）。来源: rhythm.js:64 `GAP = 12`
        static let gapMs: Double = 12
        /// 试听连读的音节间隙（ms）。来源: rhythm.js:65 `PRE_GAP = 18`
        static let previewGapMs: Double = 18
        /// 组末三连提前入队的时间（ms），保证顺序排在连发之后。来源: rhythm.js:66 `TRIPLE_LEAD = 90`
        static let tripleLeadMs: Double = 90
        /// 连发排程的前瞻：提前 18ms 交给音频层。来源: rhythm.js:204
        static let scheduleLookaheadMs: Double = 18
        /// 「叫」切片长度 = min(hitDur, max(0.14, iv * 1.25))。来源: rhythm.js:186
        static let jiaoDurFloor: Double = 0.14
        static let jiaoDurIntervalK: Double = 1.25
        /// 「叫」音量 = (0.92 + 0.05 * min(3, step)) * vol。来源: rhythm.js:187
        static let jiaoVolumeBase: Float = 0.92
        static let jiaoVolumeStep: Float = 0.05
        static let jiaoVolumeStepCap: Int = 3
        /// 落定音：音量 1.04、切片 ≤ 0.26s；距上一声 < 70ms 视为同一声的延续。来源: rhythm.js:370/376
        static let landVolume: Float = 1.04
        static let landMaxDur: Double = 0.26
        static let landContinuationSec: Double = 0.07
        /// 单发命中的切片上限。来源: rhythm.js:502 `min(hitDur, 0.24)`
        static let hitMaxDur: Double = 0.24
        /// 组末三连：前两声 1.02 + j*0.05，末声 1.16；前两声切片 ≤0.2s、末声整段。来源: rhythm.js:432-436
        static let releaseVolumeBase: Float = 1.02
        static let releaseVolumeStep: Float = 0.05
        static let releaseLastVolume: Float = 1.16
        static let releaseHeadMaxDur: Double = 0.20
        /// 组末三连入队时的声道间隙（ms）。来源: rhythm.js:436 最后一个参数 `8`
        static let releaseGapMs: Double = 8
        /// mergeRelease 把连发直接顶到"第 6 发"的加速档。来源: rhythm.js:409 `P.n = max(P.n, 6)`
        static let mergeMinShots: Int = 6
        /// 试听：起点 now + 0.022s，切片 ≤0.34s，最后一声满音量、其余 0.96。来源: rhythm.js:525/531-532
        static let previewLeadSec: Double = 0.022
        static let previewMaxDur: Double = 0.34
        static let previewVolume: Float = 0.96
        /// 试听收声的淡出（ms）。来源: rhythm.js:523 `cancelTag('try', 18)`
        static let previewCancelMs: Double = 18

        /// BPM：从 128 线性升到 160，24 连到顶。来源: data.js:146 `bpm: { from: 128, to: 160, peak: 24 }`
        static let bpmFrom: Double = 128
        static let bpmTo: Double = 160
        static let bpmPeakCombo: Double = 24

        // MARK: v14 —— 连击 → **连续**升调（每一击都升一点，不再 4/8/14 分档跳）
        //
        // 现状（v13 及以前）：节奏音包的音高走 `pitchTier(forCombo:)` 的四档
        // （combo ≥ 4 / 8 / 14 各跳一档），一档就是 3~4 个半音 —— 用户听到的正是
        // "到某个阶段断层地提高音调"。
        //
        // Demo 真值：同一份 rhythm.js 里**单音路径**用的是一条连续曲线
        // `mSemis = min(12, max(0, combo - 1) * 0.7)`（rhythm.js:354 / rhythm.js:477），
        // 即「每多一连 +0.7 个半音、封顶 12 个半音」。v14 把节奏音包也换到这条曲线上：
        // 数值全部取自 Demo，没有自己发明。
        //
        // 顺带一个对照：`jiao` 的四档目标音是 [79, 76, 72, 69]，从最低档 69 升到最高档 79
        // 需要 10 个半音，而档位是在 combo 14 到顶的 —— 10 / (14 - 1) ≈ **0.77 半音/连**，
        // 与 Demo 的 0.7 基本同一条斜率。所以换成连续曲线之后整体音高走向没有变，
        // 只是把台阶磨成了斜坡（且因为封顶从 +10 抬到 +12，高连击段比原来更高一点）。

        /// 每多一次连击升多少半音。来源: rhythm.js:477 `Math.max(0, combo - 1) * 0.7`
        static let comboSemisPerCombo: Double = 0.7
        /// 连击升调的上限（半音）。来源: rhythm.js:477 `Math.min(12, …)`
        static let comboSemisCap: Double = 12
        /// 绝对音高天花板（MIDI）。来源: data.js:105-107 —— A 小调五声音阶阶梯
        /// `SCALE_MAX_IDX = 8` → `SCALE[8] = 84`（C6），原注释「参照上限 84（C6），
        /// 绝不无限升到刺耳」。连击偏移 + 同一次滑动内的逐声上行叠加后一律钉在这条线以下。
        static let scaleCeilingMidi: Double = 84

        /// 连击 → 连续的半音偏移（相对该音节最低档 target[3]）。来源: rhythm.js:477
        static func comboSemis(forCombo combo: Int) -> Double {
            min(comboSemisCap, Double(max(0, combo - 1)) * comboSemisPerCombo)
        }

        /// 连击 → 五声音阶档位（index 3 最接近原声，0 最高）。来源: rhythm.js:69-74 `tierOf()`
        ///
        /// v14 起**音高不再用它**（改走上面的连续曲线）；保留是因为它是 Demo 的原始口径，
        /// 也仍然是"同一次滑动内逐声上行"那几级音阶级差的来源表。
        static func pitchTier(forCombo combo: Int) -> Int {
            if combo >= 14 { return 0 }
            if combo >= 8 { return 1 }
            if combo >= 4 { return 2 }
            return 3
        }

        /// 8 分音符时长（秒）。来源: rhythm.js:96 `s8Of()`
        static func eighthNote(combo: Int) -> Double {
            let k = min(1, max(0, Double(combo)) / max(1, bpmPeakCombo))
            let bpm = bpmFrom + (bpmTo - bpmFrom) * k
            return 60 / bpm / 2
        }
    }

    /// 收声用的淡出时长（ms）—— Demo 里每条路径的 relMs 都不一样，全部照搬
    enum Release {
        /// 拖回阈值内：jiaoStop(30)。来源: app.js:449
        static let jiaoStopMs: Double = 30
        /// 松手未过阈值回弹：abortPhrase(170)。来源: app.js:526
        static let reboundMs: Double = 170
        /// 默认 abort：34ms。来源: app.js:453 / app.js:1570
        static let abortMs: Double = 34
        /// 切后台 / 撤销：30ms。来源: app.js:1021 / app.js:1646
        static let backgroundMs: Double = 30
        /// 换组：28ms。来源: app.js:237 / app.js:1188
        static let groupChangeMs: Double = 28
        /// 静默结算路径：30ms。来源: app.js:1227
        static let quietMs: Double = 30
        /// combo 归零 / 单音包收尾：24~26ms。来源: rhythm.js:271 / rhythm.js:355
        static let resetMs: Double = 24
        static let monoMs: Double = 26
    }

    // MARK: - 音频：串行音节调度器（来源: audio.js:29-32, 136, 238, 254-256）

    enum Audio {
        /// 接续淡出 20ms（要求 15~25ms）。来源: audio.js:31 `CUT_REL = 0.02`
        static let cutReleaseSec: Double = 0.02
        /// 同声道两声起点至少错开 60ms。来源: audio.js:32 `MIN_STEP = 0.06`
        static let minStepSec: Double = 0.06
        /// 主输出增益。来源: audio.js:50 `master.gain.value = 0.7`
        static let masterGain: Float = 0.7
        /// 收声淡出被夹在 20~40ms。来源: audio.js:136
        static let cancelReleaseRange: ClosedRange<Double> = 0.02...0.04
        /// 包络：attack = clamp(played * 0.06, 3ms, 8ms)。来源: audio.js:254
        static let attackK: Double = 0.06
        static let attackRange: ClosedRange<Double> = 0.003...0.008
        /// 包络：release = clamp(played * 0.3, 20ms, 40ms)。来源: audio.js:255
        static let releaseK: Double = 0.3
        static let releaseRange: ClosedRange<Double> = 0.02...0.04
        /// 声道 gap 被夹在 0~20ms，默认 8ms。来源: audio.js:238
        static let gapRange: ClosedRange<Double> = 0...0.020
        static let defaultGapMs: Double = 8
        /// 压限器（叫连发到 110ms 间隔时压峰值）。来源: audio.js:53-55
        /// iOS 侧用 AVAudioUnitEQ 无法完全等价，M1 用主混音增益 + 峰值余量近似。【需真机实测】
        static let compressorThresholdDb: Float = -14
        static let compressorRatio: Float = 6
        /// 音量默认值（Demo 里 CFG.volume = 70 → 0.7）。来源: app.js:75
        static let defaultVolume: Float = 0.70
        /// 语音池大小：Demo 的串行调度器同一声道只有一声在响，加上试听声道与余量取 12。
        /// 【需真机实测】池子太小会吞音，太大浪费内存。
        static let voicePoolSize: Int = 12
        /// 采样统一转成这个格式后送进 engine（wav 素材本身是 32k / 48k 混着的）
        static let canonicalSampleRate: Double = 44100
        static let canonicalChannels: UInt32 = 2

        // ---- 以下是 iOS 专有量（Web 的 AudioContext 不需要）----
        /// 最小排程前瞻：Web 是 `now + 0.002`（audio.js:232）。iOS 还要再算上 outputLatency，
        /// 否则排在过去的 buffer 会被直接丢掉。【需真机实测】不同机型 IO buffer 不同。
        static let scheduleLeadSec: Double = 0.004
        /// 接续淡出用的 ramp 步长（s）：AVAudioMixerNode.volume 不支持采样级 ramp，
        /// 用 2ms 一步的定时器近似 Web 的 linearRampToValueAtTime。【需真机实测】
        static let fadeStepSec: Double = 0.002
        /// AVAudioSession 是否允许与其他 App 混音（Demo 无对应项；默认独占，音效就是核心体验）
        static let mixWithOthers: Bool = false
    }

    // MARK: - 触感（来源: data.js:244-278, haptics.js:69-74, app.js:65-66）

    enum Haptics {
        /// 「叫」跟震的最小间隔（ms）。来源: app.js:65 `VIB_GAP = 58`
        static let tickGapMs: Double = 58
        /// 单次手势内跟震次数上限。来源: app.js:66 `VIB_MAX = 40`
        static let tickMaxPerGesture: Int = 40
        /// 起手一记轻震的强度。来源: app.js:435 `vibTick(0.36)`
        static let leadTickScale: Double = 0.36
        /// 「叫」跟震强度 = 0.42 + 0.12 * (3 - tier) / 3。来源: app.js:187
        static let jiaoTickBase: Double = 0.42
        static let jiaoTickGain: Double = 0.12
        /// 全局强度（Demo CFG.pow = 75 → 0.75）。来源: app.js:75
        static let defaultPower: Double = 0.75

        // =====================================================================
        // MARK: 震动预设 v2
        //
        // 【根因记录】v1 的 8 个预设在真机上几乎摸不出区别，原因有五条，按影响排序：
        //
        // (1) **连击覆盖把预设吃掉了**（最致命）。v1 `comboOverrideFrom = 2`：只要连击 ≥2
        //     就整条换成 comboPatterns，用户选的预设直接不生效。而实际使用里连击几乎一直
        //     ≥2，所以"换预设没变化"是必然的 —— 这不是手感调参问题，是逻辑问题。
        //     v2 改成 **调制（modulate）**：连击只在预设基础上加脉冲/加强度，预设的"性格"
        //     始终保留。
        //
        // (2) **全是 transient，把最可感的一维扔了**。Web `navigator.vibrate([42])` 是让马达
        //     持续振 42ms，和 12ms 是"嗡"与"哒"的区别；v1 把 ms 折算成 transient 的
        //     intensity，于是 12/24/42 只剩振幅差 —— 而 Taptic Engine 的 transient 无论强弱
        //     都是同一个"哒"的包裹，振幅差在手上被皮肤压缩得极小。必须引入
        //     `.hapticContinuous` + duration 才能造出"长短/粗细"的差异。
        //
        // (3) **强度被压进了一个窄区间**。intensity = clamp(ms/46, 0.25, 1.0) 再乘全局
        //     power 0.75 → light 0.19 / medium 0.39。0.19 在 iPhone 上基本等于"没震"。
        //
        // (4) **引擎自动关机 + 播放前同步 start()**。`isAutoShutdownEnabled = true` 让引擎
        //     空闲几秒就停；再播时 `engine.start()` 是异步完成的，紧跟其后排的第一个
        //     event 经常被丢掉。像 light 这种"只有一个 event"的预设于是完全无感。
        //
        // (5) sharpness 只有 0.72/0.42 两档，所有预设共用 → 音色（粗糙感）完全没区分。
        //
        // v2 的做法：预设不再是"毫秒数组"，而是一组**知觉正交**的参数（见 HapticRecipe）：
        //   · 形态 kind：哒(tap) / 嗡(buzz) / 混合(hybrid)
        //   · 时长 buzzMs：12ms ↔ 320ms，跨一个半数量级
        //   · 包络 envelope：平/渐强/渐弱/断续 —— 决定"性格"
        //   · sharpness 曲线：0.02 ↔ 1.0 全程可扫，决定"闷"还是"刺"
        //   · 脉冲数与衰减：单响 / 双响 / 心跳
        // 6 个内置预设在这 5 维上刻意拉到互不相邻，保证盲测也能分辨。
        // =====================================================================

        /// 6 个内置预设 + 关闭。数值经真机盲测迭代，目标是**任意两个都能一把摸出来**。
        /// 注：不再保留 v1 的 light/medium/heavy 三兄弟 —— 它们本质是同一手感的三档音量，
        /// 天生难分。改为 crisp/thud 这种"形态不同"的对立面。旧 key 由 migrate(legacyKey:) 映射。
        static let recipes: [HapticRecipe] = [
            // ① 极短极锐的单点：像指甲弹了一下玻璃。对照组里"最干净"的那个。
            HapticRecipe(
                key: "crisp", name: "脆点", blurb: "一记极短极锐的轻弹",
                kind: .tap, pulses: 1, gapMs: 0,
                intensity: 0.62, sharpness: 1.0,
                buzzMs: 0, envelope: .flat,
                attackFraction: 0, decayFraction: 0,
                stutterHz: 0, pulseIntensityFalloff: 1.0, pulseSharpnessDelta: 0
            ),
            // ② 长、钝、渐弱：像闷棍砸在沙袋上。和 ① 是两个极端（12ms 锐 ↔ 105ms 钝）。
            HapticRecipe(
                key: "thud", name: "闷击", blurb: "低频重锤，尾巴慢慢散掉",
                kind: .buzz, pulses: 1, gapMs: 0,
                intensity: 1.0, sharpness: 0.02,
                buzzMs: 105, envelope: .rampDown,
                attackFraction: 0.04, decayFraction: 0.9,
                stutterHz: 0, pulseIntensityFalloff: 1.0, pulseSharpnessDelta: 0
            ),
            // ③ 两记清脆的"哒-哒"，间隔 46ms 刚好能听成两下而不是一下。
            HapticRecipe(
                key: "double", name: "双响", blurb: "两记等间距的清脆点击",
                kind: .tap, pulses: 2, gapMs: 46,
                intensity: 0.95, sharpness: 0.82,
                buzzMs: 0, envelope: .flat,
                attackFraction: 0, decayFraction: 0,
                stutterHz: 0, pulseIntensityFalloff: 0.72, pulseSharpnessDelta: -0.1
            ),
            // ④ 断续 + sharpness 从钝扫到锐：像拉链/锯子划过去，粗糙感最强。
            HapticRecipe(
                key: "ripsaw", name: "锯齿", blurb: "断续的粗糙撕裂感，越走越刺",
                kind: .buzz, pulses: 1, gapMs: 0,
                intensity: 0.88, sharpness: 0.1,
                buzzMs: 210, envelope: .stutter,
                attackFraction: 0.02, decayFraction: 0.12,
                stutterHz: 34, pulseIntensityFalloff: 1.0, pulseSharpnessDelta: 0.9
            ),
            // ⑤ 慢慢涌起来再收掉：唯一一个"起手无感、后段最强"的，辨识度靠反向包络。
            HapticRecipe(
                key: "swell", name: "涌浪", blurb: "从无到有地涨起来，再收回去",
                kind: .buzz, pulses: 1, gapMs: 0,
                intensity: 0.98, sharpness: 0.22,
                buzzMs: 300, envelope: .rampUp,
                attackFraction: 0.78, decayFraction: 0.2,
                stutterHz: 0, pulseIntensityFalloff: 1.0, pulseSharpnessDelta: 0.18
            ),
            // ⑥ 强-弱两跳 + 一条短闷尾：生物感，和 ③ 的机械双响完全不同。
            HapticRecipe(
                key: "heartbeat", name: "心跳", blurb: "咚—哒，再带一条闷闷的尾音",
                kind: .hybrid, pulses: 2, gapMs: 108,
                intensity: 1.0, sharpness: 0.34,
                buzzMs: 64, envelope: .rampDown,
                attackFraction: 0.06, decayFraction: 0.85,
                stutterHz: 0, pulseIntensityFalloff: 0.52, pulseSharpnessDelta: -0.16
            ),
            // ⑦ 关闭
            HapticRecipe(
                key: "none", name: "关闭", blurb: "不震",
                kind: .tap, pulses: 0, gapMs: 0,
                intensity: 0, sharpness: 0,
                buzzMs: 0, envelope: .flat,
                attackFraction: 0, decayFraction: 0,
                stutterHz: 0, pulseIntensityFalloff: 1, pulseSharpnessDelta: 0
            )
        ]

        /// v1 预设 key → v2 预设 key。老用户升级后不会掉到"关闭"。
        static let legacyKeyMap: [String: String] = [
            "light": "crisp", "medium": "double", "heavy": "thud",
            "double": "double", "triple": "ripsaw",
            "heart": "heartbeat", "fade": "swell", "none": "none"
        ]

        static let defaultRecipeKey = "double"

        /// 组末释放：一条长的、逐渐加密加强的"泄洪"感。用 buzz + stutter 加速实现。
        /// 对应 Demo 的 RELEASE_HAPTIC = [30,40,22,34,26,30,34,26,44,22,90]（越往后越密越强）。
        static let releaseRecipe = HapticRecipe(
            key: "__release", name: "组末释放", blurb: "长泄洪",
            kind: .hybrid, pulses: 3, gapMs: 74,
            intensity: 1.0, sharpness: 0.5,
            buzzMs: 420, envelope: .stutterAccelerating,
            attackFraction: 0.1, decayFraction: 0.34,
            stutterHz: 18, pulseIntensityFalloff: 1.0, pulseSharpnessDelta: 0.4
        )

        // ---- 连击「调制」（v2：不再整条覆盖）----
        /// 连击 ≥ 该值才开始调制。1 = 从第一下就有，但第 1 级调制量为 0。
        static let comboModulateFrom: Int = 2
        /// 每升一级：额外加 0.5 个脉冲（累计取整）、intensity +0.05、sharpness +0.045、
        /// buzz 时长 ×1.06。这样 6 级连击下来手感明显更"重"，但预设性格不变。
        static let comboPulseStep: Double = 0.5
        static let comboIntensityStep: Float = 0.05
        static let comboSharpnessStep: Float = 0.045
        static let comboDurationScaleStep: Double = 0.06
        static let comboMaxTier: Int = 6

        /// 方向镜像：左滑=钝在前锐在后，右滑=锐在前钝在后。只改 sharpness 走向，不改事件数量，
        /// 这样"左右不同"能摸出来，又不会让方向影响连击判定（对齐 haptics.js:71-72 的意图）。
        /// 0.16 时量化报告里左右只差 0.018（8 维特征距离），基本等于没差；
        /// 拉到 0.30 —— 前后半段锐度差 0.3 在 Taptic 上是"钝→亮"的明确变化。
        static let sideSharpnessDelta: Float = 0.30

        // ---- CoreHaptics 硬约束（真机实测）----
        /// transient 之间排太密会被引擎合并成一下 —— 实测 iPhone 14 Pro Max 上 <11ms 必合并。
        static let minEventGap: TimeInterval = 0.012
        /// continuous 事件的最短有效时长；比这短的会被当成 transient 处理，音色会突变。
        static let minContinuousDuration: TimeInterval = 0.032
        /// 参数曲线的采样点数。太少包络会有台阶感，太多会超过单 pattern 的 event 上限。
        static let curveResolution: Int = 12
        /// stutter 包络的谷值（不归零，保持"连着但抖"的感觉；归零会听成多个独立事件）
        static let stutterFloor: Float = 0.22
        /// 单个 pattern 的 event 数上限（CoreHaptics 实际能排很多，但排太多会拖长构造耗时）
        static let maxEventsPerPattern: Int = 64
        /// intensity/sharpness 的合法区间
        static let intensityRange: ClosedRange<Float> = 0.0...1.0
        static let sharpnessRange: ClosedRange<Float> = 0.0...1.0
        /// 连击调制后的安全上限（原先是 `Tune.HapticsLab` 里滑杆的区间上界，
        /// 随震动调试面板一起删掉后搬到这里；数值与 v2 完全一致，所以调制结果不变）。
        static let pulsesHardMax: Int = 8
        static let buzzMsHardMax: Double = 600
        /// 全局强度低于这个值就当"关闭"，避免用户把滑杆拉到 1% 时还在耗电排 pattern
        static let powerFloor: Double = 0.02
        /// 排程的最小提前量（s）：比这个还近就直接 `CHHapticTimeImmediate`。
        /// 1ms 是 CoreHaptics 排程链路本身的开销量级，排"0.5ms 之后"没有意义只会更抖。
        static let minScheduleLeadSec: Double = 0.001

        // ---- 跟震（「叫」的节奏震）----
        /// 跟震固定用极短 transient，不走 recipe —— 它是节奏标记，不该有性格。
        static let tickSharpness: Float = 0.42
        static let tickIntensityRange: ClosedRange<Float> = 0.12...0.62

        // ---- 引擎策略（对应根因 (4)）----
        /// **必须 false**：引擎常驻，绝不自动关机。这是"第一下没感觉"的根治手段。
        static let autoShutdown = false
        /// 引擎被系统回收后的重启退避（s），指数增长上限
        static let restartBackoffSec: Double = 0.35
        static let restartMaxAttempts: Int = 5
        /// 冷启动时空跑一个 0 强度 pattern 把引擎彻底热起来
        static let warmupOnStart = true
    }

    // MARK: - 相册（iOS 专有，Demo 无对应项）

    enum Album {
        /// 一次 fetch 的页大小
        static let pageSize: Int = 200
        /// PHCachingImageManager 预取窗口：当前的前 1 张 / 后 4 张（对齐 Demo 的 preloadImgs 口径）
        static let cacheAhead: Int = 4
        static let cacheBehind: Int = 1
        /// 降采样倍率：屏幕尺寸 × 该系数 = 取图的目标像素。
        ///
        /// v10：**跟随屏幕真实 scale**（3x 屏就是 3）。过去硬编码 2.0 —— 在所有 3x 机型
        /// （iPhone 14 Pro Max / 17 Pro …）上等于只要 2/3 分辨率的图，再被 UIImageView
        /// 拉满整张卡，本地截图类照片的小字直接糊掉。
        /// 唯一引用点是 `PhotoLibraryService.screenTargetSize()`（卡片主图与预取共用同一个
        /// 目标尺寸，所以两边一起变清楚，`LocalImagePool` 的 key 也仍然是一套）。
        static var targetScale: CGFloat { UIScreen.main.scale }
        /// 示例图片模式的占位图数量（Resources/SampleAssets/sample_01...12.jpg）
        static let sampleImageCount: Int = 12

        // MARK: v6 数据层：取图 / 预取 / 离线（都不是手感值，改这里不影响手感真值表）

        /// 取图预取窗口：往后看多少张。v6 从 cacheAhead=4 抬到 20 ——
        /// iCloud「优化存储」下一张原图要走网络（几百毫秒起），4 张的窗口根本盖不住滑动速度。
        static let prefetchAhead: Int = 20
        /// 离线可用池上限（张）。LRU 淘汰。
        ///
        /// v17-3：200 → 48。**旧值 200 在真机上从来没生效过**，字节闸永远先触发：
        /// 卡片主图的目标尺寸是屏幕点 × scale（14 Pro Max 上 1290×2796），按他自己相册
        /// 40 张实测的平均交付像素 2.27MP（`handoff/v13-policy/latency-tables.md:45-86`
        /// 的「需要像素」列）算，解码后 RGBA 单张 2.27MP × 4B = **9.1MB**
        /// → 120MB ÷ 9.1MB ≈ **13 张**。留着 200 只会继续误导人。
        /// 新值 48 = 新字节预算 360MB ÷ 9.1MB（≈40 张）再留两成余量给比均值小的照片：
        /// 于是两道闸的口径终于对得上 —— 满屏大图由字节闸卡在 ≈40 张，
        /// 小图才轮到张数闸兜底（那本来就是它的本职：别在小图场景留下几千个条目）。
        /// v17-16：48 → 26（跟着字节预算 360MB → 200MB 一起下调，口径不变：
        /// 200MB ÷ 9.1MB ≈ 22 张，再留两成余量给比均值小的照片）。
        static let localPoolCount: Int = 26

        /// 离线可用池预算（字节）。两道闸都要卡：字节数管住大图，张数管住条目膨胀。
        ///
        /// ## v17-3 新口径：固定 120MB → `min(360MB, 物理内存 / 16)`
        ///
        /// **为什么不改成"存压缩数据而不是解码位图"**（那样 0.4MB/张能装上千张）：
        /// 卡片首帧靠的就是这个池子的**同步命中**（`PhotoLibraryService.swift:568-573`），
        /// 存压缩数据等于把解码搬到主线程，0ms 变成十几毫秒。手感基线不拿来换张数。
        ///
        /// **抬到 360MB 换到什么**：13 张 → **≈40 张**。够盖住默认一组 10 张 + 组末确认页
        /// 回看 + 用户把「每次清理多少张」调到 30 的档。真正的价值在离线：在线时联网取回的
        /// 牌一旦被挤出池子，断网后就再也拿不到高清了（本机根本没有那张的原件），
        /// 池子大 = 那些牌还在手上。
        ///
        /// **代价**：实测稳态 73.4MB、深库跳转瞬时峰值 197.6MB（`phys_footprint`，与 jetsam
        /// 同口径，`handoff/v14-verify/P0-findings.md:92`、`:146`）。池子满载时的新上界
        /// ≈ 197.6 − 120 + 360 = **438MB**。
        /// jetsam 的具体阈值 **Apple 不公开**（"6GB 机型前台 App 到 2GB 量级才危险"是社区
        /// 观察，**无官方依据**）→ 所以不按"反正还有很多"来定，改成跟物理内存挂钩取 1/16
        /// （≈6%）：6GB 机 → 384MB（被 360MB 夹住），3GB 机 → 192MB，
        /// 免得同一个常数在小内存机型上变成 12%。
        /// 内存告警仍然砍掉最旧的一半（`ImageAvailability.swift:181-187`）；被砍掉的图回看时
        /// 重解一次 —— 实测本机达标 P50 19ms / max 73ms，付得起。
        /// ## v17-16 下调（用户 2026-09-04 15:19 拍板「可以下调」）：360MB → **200MB**
        ///
        /// 下调的理由是**今天的真机实测**：v17-3 抬到 360MB 之后，同一台 14 Pro Max 上
        /// 稳态 `phys_footprint` 实测 **250~258MB**（`SC_HB t=14~18s mem=256.4/258.2/256.5/256.1/250.2MB`，
        /// `handoff/v17-verify/raw/offline-after-download3.log`），而 v14 同机同口径是 **73.4MB**
        /// —— 3.4 倍。今天没有被 jetsam 干掉、也没有 crash report（`systemCrashLogs` 里最新
        /// JetsamEvent 是 2026-09-04 01:36，早于本次全部跑批），但离安全水位太远了。
        /// 200MB ÷ 9.1MB ≈ **22 张**，仍然远多于改前那个 120MB（≈13 张），
        /// 也够盖住默认一组 + 组末回看；离线可滑张数主要靠 v17-2 的续扫和 v17-8 的下载来撑，
        /// 不再靠把内存池堆大。
        static var localPoolBudgetBytes: Int {
            min(200 * 1024 * 1024, Int(ProcessInfo.processInfo.physicalMemory / 16))
        }
        /// 本地降级图的目标短边倍率：先要"能看"，不要"最好看"（第一层取图用）
        static let degradedTargetScale: CGFloat = 1.0

        // MARK: v13 红线：只有高清才能进发牌队列（方案 3）
        //
        // 三个数都来自真机实测，出处 handoff/v13-policy/hiqual-latency.md
        // （iPhone 14 Pro Max，相册 26492 张，Wi-Fi，全库等间距 40 张）。

        /// 单张联网等高清的上限（秒）。超时即入 pending，绝不阻塞牌堆。
        ///
        /// 2500ms = 实测 P99 1090ms、max 1220ms 的约 2 倍。
        /// 冗余是留给弱网 / 蜂窝的 —— 那两种网络本次**没有测过**。
        static let hiQualWaitSeconds: TimeInterval = 2.5

        /// 本地那一跳的上限（秒）。本机解码不该要这么久；
        /// 实测本机拿不到时 1~6ms 就返回，达标时 max 73ms，0.8s 已经是十倍冗余。
        static let hiQualLocalSeconds: TimeInterval = 0.8

        /// 连续多少张不达标就停止往后扫。
        ///
        /// 没有上限的话，离线时会一路扫到库尾：烧电、涨内存、甩出一堆 iCloud 请求，
        /// 最后还给用户一个"没有更多照片了"的假结论。5 张是"偶发几张在云上"和
        /// "这一段整体不可得"的分界。
        static let hiQualStopAfterMisses: Int = 5

        // v15 ①：`hiQualAskUpfrontBelow` / `hiQualAvailabilitySample` 已删除 ——
        // 它们只服务于首屏那次「要不要仅凭缩略图继续」的询问，而缩略图出口整条撤销了。

        // MARK: v17 离线：把本机已有高清的那 25% 全部用起来
        //
        // 这一组数全部从真机实测推导，出处：
        //   · 本机达标率 25%（10/40）             handoff/v13-policy/hiqual-latency.md:51
        //   · 本机判"不达标" P50 1ms / max 6ms    hiqual-latency.md:61-63
        //   · 本机达标耗时 P50 19ms / max 73ms    hiqual-latency.md:41
        //   · v13 冷启动首张出图 0.155s           handoff/v13-verify/README.md:36
        // 都不是手感值（手感真值表在 Tune.Deck / Tune.Release / Tune.Haptics 那几组里）。

        /// 窥视"未来将要发的候选"时，最多翻多少倍下标去凑够 N 张。
        ///
        /// 判重集合（skipped/kept/pendingDelete）会挡掉一大段，凑 N 张得多翻几个下标。
        /// 4 倍是**上界不是目标**：翻不满就返回少几张，绝不为了凑数扫一遍 `fetchResult`
        /// —— `PHFetchResult.object(at:)` 不免费，而这个函数每组要调一次。
        static let peekScanFanout: Int = 4
        /// 窥视结果多备几张，免得每滑一张都重新翻下标
        static let peekReserve: Int = 10

        /// 离线续扫：一组填牌里最多**额外**探测多少张候选。
        ///
        /// 依据：本机达标率 25% → 凑满默认一组 10 张，期望需要 40 张候选；120 = 3 倍冗余。
        /// 代价上界：120 × max 6ms = 720ms 的本机探测，且**全部摊在首张出图之后**。
        /// 不达标的那些不会进 `LocalImagePool`（`PixelFit` 不过就不 insert），
        /// 所以续扫本身不涨内存，只花 CPU；预算存在的意义就是不把电烧在整库上。
        static let offlineScanBudget: Int = 120

        /// 离线续扫在**首张出图之前**最多允许花掉的毫秒数（手感红线的保险丝）。
        ///
        /// **1500 是实测定的，不是推的。** 40ms 那版（按"P50 1ms/张 → 40 张候选"推出来的）
        /// 已经被 2026-09-04 的真机 A/B 推翻，两组只差这一个常量：
        /// （iPhone 14 Pro Max / iOS 26.6 / 26,321 张库 / 同一落点 `SC_COLD=21113` 深库 /
        ///   同一强制离线 `SC_OFFLINE=600` / 同一自动滑 40 步 `SC_SWEEP=40`）
        ///
        ///   · 40ms：`SC_DEAL offscan stop=firstcard scanned=2 ms=42` →
        ///     `filled dealt=0 pending=2 stalled=1`，`SC_SHOT stalled ok`
        ///     —— **真的把「没网了」终局页糊到了用户脸上**；0.1s 后才补出 1 张，
        ///     用户滑一下就撞组末（`SC_SWEEP end gateOpen=true pending=1 queue=0`）。
        ///     40ms 只够探 2 张候选（不是推算里的 40 张：单张探测在深库落点上远慢于 P50 1ms）。
        ///   · 1500ms：首张 **113ms** 就出图（`SC_DEAL step i=1 ok group=1/56 ms=113`），
        ///     第 2/3 张 214/294ms，`filled dealt=46 target=56`，
        ///     `SC_SWEEP end gateOpen=false queue=35` —— 40 步没撞组末，全程没有 stalled 页。
        ///
        /// 为什么放宽不牺牲首张速度：**这是上限不是必等**。落点附近有本机高清图时
        /// 首张仍是 113ms（远没花到 1.5s）；只有"落点附近全是云端图"才会真的花掉这 1.5s，
        /// 而那种情况下的替代品是**立刻给用户一张「没网了」的脸**——等 1.5s 明显更划算。
        static let offlineScanFirstCardBudgetMs: Int = 1500

        /// 离线续扫时按批取候选：`pullPhotos` 每调一次都会顺手起一次 PHAssetResource
        /// 体积解析，一张一张地要 120 次就是 120 次文件系统查询。
        static let offlineScanBatch: Int = 8

        // MARK: v17-7 设置页那两个数：「本机已有多少 / 只在 iCloud 上多少」
        //
        // 口径与红线闸口完全一致：本机不联网 `.highQualityFormat` + `PixelFit(0.9)`
        //（`HiQualGate.isLocallySufficient`）。**不用 `PHAssetResource.locallyAvailable`**
        // —— 40 张实测里它错判 4 张（`HiQualGate.swift:16-18`）。

        /// 抽样张数（全库等间距）。
        ///
        /// 200 是"误差可接受 + 采样耗时可接受"的折中，两头都是算术/实测：
        ///   · 误差：p≈0.25、n=200 → 标准误 √(p(1-p)/n) = 3.1%，95% CI ±6%
        ///     → 两万多张上 ±1300 张 → **只显示到百位、必须写"大约"**（`estimateRoundTo`）；
        ///   · 耗时：不达标那条实测 1~6ms（`hiqual-latency.md:61-63`），达标那条要真解码
        ///     P50 19ms / max 73ms（`:41`）→ 200 张按 25% 命中估 **2~8 秒**（**估算**）。
        static let estimateSampleCount: Int = 200

        /// 显示粒度：只报到百位。依据见上（±6% 的置信区间比个位数大三个数量级）。
        static let estimateRoundTo: Int = 100

        /// 缓存多久算过期（秒）。24 小时是**推断**：用户一天里新增/下载的照片量
        /// 不足以让"大约几千张"这个量级的数变形，没有实测依据。
        static let estimateMaxAgeSeconds: TimeInterval = 24 * 60 * 60

        /// 库总数变化超过这个比例就立刻重采（不等 24 小时）。
        /// 5% 是**推断**：两万多张上就是一千张的增减，那时候旧的命中率确实不该再用。
        static let estimateTotalDriftRatio: Double = 0.05

        // MARK: v17-8 「多下载一些到手机」（下载预热器 DownloadWarmer）
        //
        // 实测出处（这一组里凡是没标"估算/推断"的都能查到日志或表格）：
        //   · 本机达标率 25%（10/40）          handoff/v13-policy/hiqual-latency.md:51
        //   · 下载耗时 / 体积 / 占用见下面 v17-12 那一段的 2026-09-04 真机采样。

        /// 一次「多下载一些到手机」下多少张**云端图**。
        ///
        /// 用户拍板两次：
        ///   · 2026-09-04 上午：固定 300、可以反复点（覆盖 PLAN §2.1 的 300/1000 双档位）；
        ///   · 2026-09-04 15:57 **口径更正**：原话「应该下载 300 张云端图片，而不是
        ///     300 张中的 210 张」→ 这个数是**真的要下载的云端图张数**，不是"未来 300 张"。
        ///     本机已经有高清的照片照样跳过，但**不占这 300 的额度**。
        ///
        /// 按同机实测本机达标率 26%（`SC_EST total=26321 want=200 hit=52 p=0.260`），
        /// 下满 300 张云端图大约要往后扫 400 多张 —— 时间/流量比旧口径多约 43%。
        static let warmTargetPerRun: Int = 300

        /// 流式取候选时一批窥视多少张（v17-17）。
        ///
        /// 旧口径是"一次性窥视 300 张 + 逐张判定"，那一段就是 175s 卡死的现场；
        /// 现在改成边扫边下，每次只要一小批。60 张 ≈ 2 路并发下够跑十几秒，
        /// 单次 `peekUpcoming` 的开销（翻下标 + 批量 fetch）也压在几十毫秒量级。
        static let warmPeekBatch: Int = 60

        /// 下载器窥视时允许翻多少倍下标的**下限**（`peekUpcoming(fanout:)`）。
        ///
        /// 默认的 4 倍对下载器**不够**：它排除掉的 id 会攒到几百上千（`warmVisitedCap` 3000），
        /// 而 `peekSequential` 把"跳过的"也算进扫描预算 —— 4 倍很容易在扫到新照片之前
        /// 就用完，被误判成"序列到头了"。
        ///
        /// 实际用的是 `max(这个数, 排除集合大小 / 批大小 + 8)` —— **必须跟着排除集合一起长**，
        /// 固定倍数会有个悬崖：点到第六七轮时 `visited` 逼近 3000，2400 个下标不够跨过去，
        /// 用户会看到"接下来这一段照片都在手机上了"（假的）。翻下标只是
        /// `PHFetchResult.object(at:)`，几千次也就毫秒级，放宽是安全的。
        static let warmPeekFanout: Int = 40

        // MARK: v17-17 估算全部下线（用户拍板：点了就下，不弹窗、不报张数/分钟）
        //
        // 2026-09-04 15:57 用户原话：「不需要告诉用户要下载多少张，下载多少分钟，
        // 用户点击之后直接开始下载就行，不要弹窗。」
        // → v17-12/v17-14 那一整套（`warmSpaceOverheadRatio` / `warmFallbackItemMB` /
        //   `warmSizeSample*` / `warmPlanBudgetSeconds` / `warmPlanTickEvery` /
        //   `warmSecondsPerItemSeed` / `warmETAMinSamples`）**连同规划阶段一起删掉**。
        //
        // 这么删是**净收益**，不只是砍功能：那个"先把 300 张的账算清楚再下"的规划阶段，
        // 正是 v17-14 记录的"175 秒主线程按死"的现场（云端资产解体积 ≥2.9s/张）。
        // 现在改成**边扫边下**：扫到一张云端图就下一张，永远不需要先看完一批。
        //
        // 那一轮采样数据没有作废，只是不再驱动 UI，留在
        // `handoff/v17-verify/2026-09-04-device-results.md` 备查：
        //   40 张 / 图片数据 60.2MB / 可用空间实测降 83MB（2.08MB/张）/ 24.7s（0.62s/张）。

        /// 并发路数。原件比显示尺寸大 9 倍，4 路会把带宽和 PhotoKit 队列吃满，
        /// 而发牌优先级更高。2 路是 PLAN §2.1 的**推断值，待真机实测调**。
        static let warmLanes: Int = 2

        /// 前台正在发牌 / 组末确认页开着时降到几路：让位给发牌队列（红线级规则）。
        static let warmLanesWhileDealing: Int = 1

        /// 让位判定的轮询间隔（秒）。**推断**：比单张下载耗时（几百 ms 起）小一档即可。
        static let warmYieldPollSeconds: TimeInterval = 0.4

        /// 空间硬闸：可用空间（`volumeAvailableCapacityForImportantUsage`）低于这个数就停。
        /// 2GB 来自 PLAN §2.1 —— 这批人开「优化 iPhone 储存空间」就是因为空间紧，
        /// 把手机撑爆比滑不动严重得多。
        static let warmFreeSpaceFloorBytes: Int64 = 2 * 1024 * 1024 * 1024

        /// 单次下载总量的上限 = 当前可用空间 × 这个比例（PLAN §2.1）。
        static let warmSpaceShare: Double = 0.25

        /// 每处理多少张体检一次空间（PLAN §2.1）。
        static let warmSpaceCheckEvery: Int = 20

        /// 连续多少张失败就整体停（PLAN §2.1 / §2.3 第 5 条）。单张失败一律不重试。
        static let warmFailStreakStop: Int = 20

        /// 单张下载的上限（秒）。沿用 v17-4 探针的默认值（`DownloadPinProbe.timeout`），
        /// 那是**估算**不是实测 —— 原件几 MB，给得比闸口的 2.5s 宽得多。
        static let warmItemTimeoutSeconds: TimeInterval = 60

        /// 断点里"已经窥视处理过"的 id 上限（条）。**推断**：10 轮 × 300 张，
        /// 够覆盖一次长途飞行前的反复下载；超了按最早的先丢，只影响"起点往后推"的精度。
        static let warmVisitedCap: Int = 3000

        /// 进度条上开始给"还要大约几分钟"之前，至少要有几张实测样本。
        /// 5 张：v17-12 实测单张 P50 565ms、max 1452ms（2.6 倍抖动），
        /// 少于 5 张时一张慢的就能把估算翻倍；满 5 张之后一律用**这一轮的实测速度**，
        /// 不再用 `warmSecondsPerItemSeed` 那个 Wi-Fi 初值（蜂窝下差得远）。
        static let warmETAMinSamples: Int = 5

        // MARK: v6 排序：伪乱序批次

        /// 一批伪乱序序列的长度（拍板 300~500）
        static let shuffleBatchSize: Int = 400
        /// 剩余不足这么多张就生成下一批
        static let shuffleRefillThreshold: Int = 50
        /// 生成候选池时最多扫多少张 asset。
        /// 上限存在的唯一理由：几万张全量读属性要几百毫秒，扫描本身在后台线程也别无节制。
        static let shuffleScanLimit: Int = 20_000
        /// 桶权重（拍板值，和不为 1 时按实际非空桶归一化）
        static let bucketWeightScreenshot: Double = 0.35
        static let bucketWeightRecent: Double = 0.25
        static let bucketWeightOld: Double = 0.20
        static let bucketWeightLarge: Double = 0.10
        static let bucketWeightOther: Double = 0.10
        /// 硬约束：连续同桶最多几张（第 3 张必须换桶）
        static let maxSameBucketRun: Int = 2
        /// 「近 30 天」的判定天数
        static let recentDays: Int = 30
        /// 「老照片」= 半年以前
        static let oldDays: Int = 180
        /// 「大文件」阈值（字节）
        static let largeFileBytes: Int64 = 10 * 1024 * 1024

        // MARK: v6 进度记忆

        /// 写盘防抖（秒）。滑一张就 flush 会把主线程和闪存都拖住，进后台另有立即 flush 兜底。
        static let progressFlushDebounce: TimeInterval = 1.5
        /// 一组里最多因为"离线取不到"换掉几张。
        /// 没有这个上限，飞行模式下会变成"无限换牌"死循环。
        static let offlineSkipMaxPerGroup: Int = 20
    }
}

// MARK: - 颜色便捷读取

import SwiftUI

extension Tune.Tier {
    var color: Color {
        Color(
            red: Double((hex >> 16) & 0xff) / 255.0,
            green: Double((hex >> 8) & 0xff) / 255.0,
            blue: Double(hex & 0xff) / 255.0
        )
    }
    var uiColor: UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xff) / 255.0,
            green: CGFloat((hex >> 8) & 0xff) / 255.0,
            blue: CGFloat(hex & 0xff) / 255.0,
            alpha: 1
        )
    }
}

extension Tune {
    /// 当前连击对应的等级色；没有等级时用 Demo 的默认白（rgba(255,255,255,.62)）。来源: app.js:589
    static func tierColor(index: Int) -> UIColor {
        guard index >= 0, index < tiers.count else {
            return UIColor(white: 1, alpha: 0.62)
        }
        return tiers[index].uiColor
    }
}
