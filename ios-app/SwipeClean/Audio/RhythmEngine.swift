//
//  RhythmEngine.swift
//  节奏引擎 —— 逐条移植自 Demo 的 rhythm.js
//
//  一次滑动 = 一条明确的时间线：「大狗」→「叫叫叫…」→ 停（组末则爆成三连）
//
//  阶段 1 · 起手 start()      横向位移过 START_PX 的第一瞬间：「大」立即发声（绝不量化等待），
//                            「狗」计划在 LEAD_GAP=195ms 后连读上来（串行调度器保证不重叠）
//  阶段 2 · 越阈值 jiaoStart() 「大狗」优先：过线时它还没播完，就把第一声「叫」贴在「狗」
//                            收声的那一刻（v16：不丢、不截断、不重叠、也不留空隙）；
//                            「大狗」已播完则立即起。之后一直叫，间隔匀速 JIAO_FLOOR=110ms
//                            （v15.2 覆盖 Demo 的起步加速曲线），音高沿五声音阶逐声上行到顶保持
//
//  v14 · 连击升调改成**连续**：音高 = 最低档 + 0.7 半音 × (连击-1)（封顶 12 半音，
//        来源 rhythm.js:477）+ 同一次滑动内逐声上行的音阶级差，最后钉在 MIDI 84（C6）以下。
//        v13 及以前走的是 tierOf() 四档（combo ≥ 4/8/14 各跳一档 = 3~4 个半音的断层）。
//  阶段 3 · 松手 land()       必定补一声落定「叫」（承接当前档位、即时发声、不叠音）
//  阶段 4 · 组末 mergeRelease() 连发不停，装上终点 mergeAt，在那一刻爆成 0/110/190 三连，与菜单同帧
//
//  ⚠️ 所有数值都在 Tune.Rhythm 里，本文件不写裸数字。
//

import Foundation

/// 事件流探针（真机调参时用来核对时序，行为上不参与业务）
struct RhythmEvent {
    let kind: String        // lead1 / lead2 / jiao / land / rel / hit / try
    let syllable: String
    let midi: Double
    let tier: Int
    let atMs: Int
    let endMs: Int
    let intervalMs: Int
    let mode: String
    let cut: Bool
    let isProtected: Bool
}

final class RhythmEngine {

    static let shared = RhythmEngine()

    #if DEBUG
    /// 只给真机取证探针 `SC_JLOOP=<ms>,demo` 用：把连发临时切回 Demo 的起步加速曲线，
    /// 好在同一台机器上量出「改前 / 改后」两条时间轴。Release 里这个开关根本不存在。
    static var debugForceDemoAccel = false
    #endif

    private let sound = SerialSyllableScheduler.shared

    // MARK: 状态（对应 rhythm.js 的 S）

    /// 参考节拍的绝对音频时间（起手那一声「大」重建它）
    private var phase: Double = 0
    private var combo: Int = 0
    private var volume: Float = 1
    /// 连击升调开关（Demo CFG.comboRise = true 硬编码）。来源: app.js:75
    private var riseOn: Bool = true
    private var pack: SoundPack?
    private var merged = false
    private var trace: [RhythmEvent] = []
    private let traceCap = 240              // 来源: rhythm.js:50 `START_TRACE = 240`

    /// 每发一声「叫」回调一次（app 用来跟震动）
    var onShot: ((Double, Int) -> Void)?

    /// 当前时间线（对应 rhythm.js 的 S.P）
    private final class Phrase {
        var pack: SoundPack
        var top = false
        var jiao = false
        var step = 0
        var n = 0
        var prog: Double = 0
        var iv: Double = 0
        var last: Double = 0
        var mergeAt: Double = 0
        var timer: DispatchWorkItem?
        init(pack: SoundPack) { self.pack = pack }
    }
    private var phrase: Phrase?

    private let lock = NSRecursiveLock()

    // MARK: 配置

    func setVolume(_ v: Float) {
        lock.lock(); volume = v; lock.unlock()
    }
    func setRiseEnabled(_ on: Bool) {
        lock.lock(); riseOn = on; lock.unlock()
    }

    /// v14：连击 → **连续**的半音偏移（0.7 半音/连、封顶 12）。来源: rhythm.js:477
    ///
    /// v13 及以前这里是 `tierIndex()` —— 四档（combo ≥ 4/8/14 各跳一档），
    /// 一跳就是 3~4 个半音，正是用户听到的"到某个阶段断层地提高音调"。
    /// 现在每一次连击都升 0.7 个半音，听感是一条斜坡而不是台阶。
    private func comboSemis(_ combo: Int) -> Double {
        riseOn ? Tune.Rhythm.comboSemis(forCombo: combo) : 0
    }

    /// 同一次滑动内"逐声上行"走到第几级（连发第 1 声 = 0 级，之后逐声 +1，到顶保持）
    private func stepUp(_ step: Int, max m: Int) -> Int {
        riseOn ? max(0, min(m, step)) : 0
    }

    // MARK: 探针

    func currentTrace() -> [RhythmEvent] {
        lock.lock(); defer { lock.unlock() }
        return trace
    }
    func clearTrace() {
        lock.lock(); trace.removeAll(); lock.unlock()
    }
    var isPhraseOn: Bool { lock.lock(); defer { lock.unlock() }; return phrase != nil }
    var isJiaoOn: Bool { lock.lock(); defer { lock.unlock() }; return phrase?.jiao ?? false }
    var isMerged: Bool { lock.lock(); defer { lock.unlock() }; return merged }

    private func log(_ kind: String, _ syl: Syllable?, _ midi: Double, _ tier: Int,
                     _ voice: Voice?, _ at: Double, _ iv: Double, _ mode: String = "") {
        let start = voice?.t ?? at
        let end = voice?.endAt ?? at
        trace.append(RhythmEvent(kind: kind, syllable: syl?.key ?? "",
                                 midi: (midi * 100).rounded() / 100, tier: tier,
                                 atMs: Int((start * 1000).rounded()), endMs: Int((end * 1000).rounded()),
                                 intervalMs: Int(iv.rounded()), mode: mode,
                                 cut: voice?.cut ?? false, isProtected: voice?.isProtected ?? false))
        if trace.count > traceCap { trace.removeFirst() }
    }

    // MARK: 发声原语（对应 rhythm.js:130-141 fire()）

    @discardableResult
    private func fire(_ syl: Syllable, midi: Double, at when: Double, gain: Float,
                      dur: Double? = nil, tail: Bool = false, tag: String,
                      isProtected: Bool = false,
                      channel: String = SerialSyllableScheduler.mainChannel,
                      gapMs: Double = Tune.Rhythm.gapMs,
                      // v16 起业务侧不再抢播（「大狗」优先，见 jiaoStart 注释）。
                      // 调度器保留这条通路，改口径时可一行回退。
                      preempt: Bool = false) -> Voice? {
        let opt = SliceOptions(dur: dur ?? syl.hitDur,
                               rate: syl.rate(forMidi: midi),
                               volume: gain,
                               tag: tag,
                               channel: channel,
                               gapMs: gapMs,
                               isProtected: isProtected,
                               tail: tail,
                               preempt: preempt)
        return sound.slice(syl, at: when, options: opt)
    }

    // MARK: 节拍网格

    /// 单发命中用：超窗则重置相位并立即发声，绝不为了对拍让声音滞后于手指。来源: rhythm.js:146-154
    private func quantize(_ nowT: Double, per: Double) -> (t: Double, quantized: Bool) {
        if phase == 0 || nowT - phase > per * 8 { phase = nowT }
        let k = ((nowT - phase) / per).rounded()
        let bt = phase + k * per
        if bt >= nowT && bt - nowT <= Tune.Rhythm.waitMs / 1000 { return (bt, true) }
        if nowT - bt >= 0 && nowT - bt <= Tune.Rhythm.catchMs / 1000 {
            return (nowT + Tune.Audio.scheduleLeadSec, true)
        }
        phase = nowT + Tune.Audio.scheduleLeadSec
        return (nowT + Tune.Audio.scheduleLeadSec, false)
    }

    /// 「叫」连发吸附到 16 分网格：只在容差内才吸，且不许把间隔压到封底以下。来源: rhythm.js:156-164
    private func snap(want: Double, from: Double, per: Double) -> Double {
        guard phase != 0 else { return want }
        let g16 = per / 2
        let k = ((want - phase) / g16).rounded()
        let t = phase + k * g16
        if abs(t - want) > Tune.Rhythm.snapMs / 1000 { return want }
        if t - from < (Tune.Rhythm.jiaoFloorMs * 0.92) / 1000 { return want }
        return t
    }

    // MARK: 连发

    /// 连发是否走匀速流水线（v15.2 用户口径；`SC_JLOOP=<ms>,demo` 取证时临时切回 Demo 曲线）
    private var uniformLoop: Bool {
        #if DEBUG
        if RhythmEngine.debugForceDemoAccel { return false }
        #endif
        return Tune.Rhythm.jiaoUniformLoop
    }

    /// 「叫」的下一个间隔（ms）。
    ///
    /// v15.2 用户口径（覆盖 Demo）：连发**不做起步加速** —— 第一声「叫」就是流水线第 1 声，
    /// 第 1→2、第 2→3……一律同一个间隔（Demo 自己的封底值 JIAO_FLOOR=110ms）。
    /// Demo 原口径是「按发数指数衰减 × 位移超出量加成，封底 110ms」（来源: rhythm.js:172-178），
    /// combo=1 实测 190→185→145→133→125→120→116→…→110ms，那 6 声起步正是用户听到的停顿。
    /// `Tune.Rhythm.jiaoUniformLoop = false` 即回到 Demo 曲线。
    private func jiaoInterval(_ p: Phrase) -> Double {
        if uniformLoop { return Tune.Rhythm.jiaoFloorMs }
        let base = Tune.Rhythm.eighthNote(combo: combo) * 1000
        let k = exp(-Double(p.n) / Tune.Rhythm.accelTau)
        let push = min(1, max(0, (p.prog - 1) / Tune.Rhythm.pushSpan))
        let iv = Tune.Rhythm.jiaoFloorMs
            + (base - Tune.Rhythm.jiaoFloorMs) * k * (1 - Tune.Rhythm.pushK * push)
        return max(Tune.Rhythm.jiaoFloorMs, iv)
    }

    /// 来源: rhythm.js:180-192 `fireJiao()`
    ///
    /// `gapMs` 只给「越过阈值的第一声」用：传 0 表示**贴着「狗」的收声那一刻**起，
    /// 中间不留任何间隙（与起手「大」入队时同一个口径）。其余每一声都走默认 gap。
    private func fireJiao(_ p: Phrase, at: Double, gapMs: Double = Tune.Rhythm.gapMs) {
        guard let syl = SoundLibrary.loopSyllable(of: p.pack) else { return }
        // 逐声上行：连发第 1 声在连击基准音上，之后每声升一级五声音阶，到顶保持；
        // 组末（p.top）直接钉在最高级
        let rung = stepUp(p.top ? syl.maxStepUp : p.step, max: syl.maxStepUp)
        let midi = syl.midi(comboSemis: comboSemis(combo), stepUp: rung)
        let iv = p.iv > 0 ? p.iv : Tune.Rhythm.eighthNote(combo: combo) * 1000
        // 连发越快，切片越短：机枪一样的「叫叫叫」
        let dur = min(syl.hitDur, max(Tune.Rhythm.jiaoDurFloor, iv * Tune.Rhythm.jiaoDurIntervalK / 1000))
        let gain = (Tune.Rhythm.jiaoVolumeBase
                    + Tune.Rhythm.jiaoVolumeStep * Float(min(Tune.Rhythm.jiaoVolumeStepCap, p.step))) * volume
        let rec = fire(syl, midi: midi, at: at, gain: gain, dur: dur, tag: "jiao",
                       isProtected: false, gapMs: gapMs)
        log("jiao", syl, midi, rung, rec, at, iv, gapMs == 0 ? "handoff" : "")
        p.step += 1
        p.n += 1
        p.last = rec?.t ?? at
        onShot?(iv, rung)
    }

    /// 连发排程：只提前 ~18ms 交给音频层，所以任何时候收声都是即时的。来源: rhythm.js:195-211
    ///
    /// v16：匀速流水线下**不再吸附 16 分网格**。Demo 的 snap 是为"加速曲线里逐渐对齐拍点"服务的，
    /// 而 16 分格 = 8 分音符的一半（combo=1 时 116ms）与 JIAO_FLOOR=110ms 天生对不上 ——
    /// 一旦第一声「叫」落在「狗」收声那个非整格的时刻，后面就会被吸成 106.9 / 116 / 116…，
    /// 正是用户不要的忽快忽慢。回到 Demo 曲线（`jiaoUniformLoop = false`）时 snap 原样生效。
    private func schedule(_ p: Phrase) {
        clearTimer(p)
        let nowT = sound.now()
        let per = Tune.Rhythm.eighthNote(combo: combo)
        p.iv = jiaoInterval(p)
        let want = p.last + p.iv / 1000
        let at = uniformLoop ? want : snap(want: want, from: p.last, per: per)
        if p.mergeAt > 0 && at >= p.mergeAt - 0.05 {       // 交棒给组末三连
            p.jiao = false
            return
        }
        let waitMs = max(0, (at - nowT) * 1000 - Tune.Rhythm.scheduleLookaheadMs)
        let work = DispatchWorkItem { [weak self, weak p] in
            guard let self, let p else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            p.timer = nil
            guard p.jiao, self.phrase === p else { return }
            self.fireJiao(p, at: max(self.sound.now() + Tune.Audio.scheduleLeadSec, at))
            if p.jiao { self.schedule(p) }
        }
        p.timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + waitMs / 1000, execute: work)
    }

    private func clearTimer(_ p: Phrase?) {
        p?.timer?.cancel()
        p?.timer = nil
    }

    // MARK: 总闸

    /// 一切收声的总闸：手势取消 / 切后台 / 撤销 / 换组 / 回弹 都走这里。来源: rhythm.js:260-267
    @discardableResult
    func abort(relMs: Double = Tune.Release.abortMs) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let had = phrase != nil
        clearTimer(phrase)
        phrase = nil
        sound.cancelAll(relMs: relMs)
        return had
    }

    /// 来源: rhythm.js:270-273 `reset()`
    func reset() {
        lock.lock(); defer { lock.unlock() }
        abort(relMs: Tune.Release.resetMs)
        phase = 0
        combo = 0
        merged = false
    }

    // MARK: 阶段 1 · 起手「大狗」

    /// combo = 这一击如果删成了之后的连击数。来源: rhythm.js:276-306
    @discardableResult
    func start(pack packIn: SoundPack, combo comboIn: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard packIn.isRhythm, volume > 0,
              let pair = SoundLibrary.leadSyllables(of: packIn) else { return false }
        abort(relMs: Tune.Release.resetMs)
        pack = packIn
        combo = comboIn
        merged = false

        let semis = comboSemis(comboIn)
        let p = Phrase(pack: packIn)
        phrase = p

        let nowT = sound.now()
        // 「大」：立即，绝不量化等待（gap = 0，它是队列里的第一个）
        let midi0 = pair.0.midi(comboSemis: semis, stepUp: 0)
        let r0 = fire(pair.0, midi: midi0, at: nowT + Tune.Audio.scheduleLeadSec,
                      gain: Tune.Rhythm.leadVolume * volume, dur: pair.0.hitDur,
                      tag: "lead", isProtected: true, gapMs: 0)
        phase = r0?.t ?? (nowT + Tune.Audio.scheduleLeadSec)   // 用起手这一声重建 8 分音符网格
        log("lead1", pair.0, midi0, 0, r0, phase, 0)

        // 「狗」：计划在 LEAD_GAP 之后连读上来；若「大」变调后更长，串行调度器会把它推到
        // 「大」结束之后（+GAP），保证「大」完整播完、两声绝不重叠。
        let t1 = phase + Tune.Rhythm.leadGapMs / 1000
        let midi1 = pair.1.midi(comboSemis: semis, stepUp: 0)
        let r1 = fire(pair.1, midi: midi1, at: t1, gain: Tune.Rhythm.leadVolume * volume,
                      dur: pair.1.hitDur, tag: "lead", isProtected: true)
        log("lead2", pair.1, midi1, 0, r1, t1, ((r1?.t ?? t1) - phase) * 1000)
        return true
    }

    // MARK: 阶段 2 · 越阈值 → 一直叫

    /// 来源: rhythm.js:309-323
    ///
    /// v16 口径（用户最终确认，覆盖 v15/v15.1 的抢播取舍）：**先保「大狗」，再无缝接「叫」**。
    ///   ①「大」「狗」是品牌识别音 —— 不丢、不截断、也**不与「叫」重叠**，一律照原样播完。
    ///   ② 过线时如果「大狗」还没播完（快滑），第一声「叫」不抢播，而是排在「狗」**收声的
    ///     那一刻**：`gapMs = 0` 交给串行调度器，起始时间就等于护栏 `guardUntil`（= 狗.endAt），
    ///     两段之间既不重叠也不留空隙。手指过线到出声的这段等待 = 「狗」剩下的时长，
    ///     日志里按 `waitLeadMs` 如实打出来。
    ///   ③ 慢滑（过线时「大狗」早播完了）护栏已过期，这一声就落在 `now + lead`，与 v14/v15 一致。
    ///   ④ 该丢的仍然只有**队列里还没响的「叫」**（`cancelPending(tag:"jiao")`）；
    ///     若「大狗」还没播完手指就退回阈值内 / 松手，`jiaoStop()` / `land()` 会把这声还没响的
    ///     「叫」一起掐掉，绝不遗留一串幽灵叫。
    ///   ⑤ 第一声之后仍是匀速流水线：每声间隔 `JIAO_FLOOR = 110ms`（v15.2）。
    @discardableResult
    func jiaoStart(pack packIn: SoundPack, combo comboIn: Int, progress: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let p = phrase, packIn.isRhythm, volume > 0 else { return false }
        if p.jiao { return true }
        combo = comboIn
        p.prog = progress > 0 ? progress : 1
        p.jiao = true
        // v15.2：连发匀速时，第一声「叫」的切片长度也按连发间隔算 —— 它就是流水线第 1 声，
        // 和后面每一声同一个模子（Demo 口径下这里是 8 分音符，保持原样可回退）。
        p.iv = Tune.Rhythm.jiaoUniformLoop
            ? Tune.Rhythm.jiaoFloorMs
            : Tune.Rhythm.eighthNote(combo: comboIn) * 1000
        let nowT = sound.now()
        // 取证：此刻「大 / 狗」还剩多少毫秒没播完 —— 这就是第一声「叫」要让出的等待
        let waitLead = sound.protectedTailMs(channel: SerialSyllableScheduler.mainChannel)
        // ④ 只丢没响的「叫」；「大 / 狗」一个都不碰（此刻通常为 0，连发一旦开始就有意义）
        let dropped = sound.cancelPending(tag: "jiao")
        // ② 第一声「叫」：gap = 0，贴着「狗」的收声那一刻起（慢滑时即刻起）
        fireJiao(p, at: nowT + Tune.Audio.scheduleLeadSec, gapMs: 0)
        let lag = max(0, (p.last - nowT) * 1000)     // 过线 → 第一声「叫」实际起点的间隔
        SCTrace.log(String(format: "SC_JIAO handoff combo=%d prog=%.2f waitLeadMs=%.1f lagMs=%.1f droppedJiao=%d",
                           comboIn, p.prog, waitLead, lag, dropped))
        schedule(p)
        return true
    }

    /// 拖动中喂位移比例（>1 表示已越阈值）：位移越大加速越猛。来源: rhythm.js:326-329
    func jiaoMove(progress: Double) {
        lock.lock(); defer { lock.unlock() }
        phrase?.prog = max(0, progress)
    }

    /// 停止叫声（拖回阈值内）。音高档位不清零 —— 再次越过阈值时承接当前档位继续上行。来源: rhythm.js:333-340
    ///
    /// v16 边界：「大狗」还没播完手指就退回阈值内时，第一声「叫」还排在「狗」后面**没响**，
    /// `cancel(tag:"jiao")` 会把这种未来项直接掐掉（不是淡出）—— 干净停下，不遗留一串叫；
    /// 「大狗」是 protect，不在 `tag == "jiao"` 里，照原样播完。
    @discardableResult
    func jiaoStop(relMs: Double = Tune.Release.jiaoStopMs) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let p = phrase, p.jiao else { return false }
        p.jiao = false
        clearTimer(p)
        sound.cancel(tag: "jiao", relMs: relMs)
        return true
    }

    // MARK: 阶段 3b · 落定「叫」

    /// 松手且确实删除的那一瞬间必发一声，音高承接当前档位，**不做任何量化等待**。来源: rhythm.js:347-380
    @discardableResult
    func land(pack packIn: SoundPack, combo comboIn: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard volume > 0 else { return 0 }
        guard packIn.isRhythm, let syl = SoundLibrary.loopSyllable(of: packIn) else {
            // 单音包：沿用单发逻辑（一次删除只给一声）。来源: rhythm.js:351-357
            playMono(combo: comboIn, gain: volume)
            abort(relMs: Tune.Release.monoMs)
            return 0
        }
        let nowT = sound.now()
        // 承接当前档位：fireJiao 发完会把 step++，所以「当前」是 step-1 那一级
        let rung: Int
        if let p = phrase {
            rung = stepUp(p.top ? syl.maxStepUp : max(0, p.step - 1), max: syl.maxStepUp)
        } else {
            rung = 0
        }
        // 不再掐还没响的「狗」—— 它必须完整播完；落定「叫」排在它后面
        sound.cancelPending(tag: "jiao")     // 队列上限：未发声的连发全丢，只留下面这一声
        clearTimer(phrase)
        phrase?.jiao = false
        combo = comboIn
        let midi = syl.midi(comboSemis: comboSemis(comboIn), stepUp: rung)

        // 防叠音：上一声「叫」已经响出来且不足 70ms，那一声本身就是落定音（听感上是同一声的延续）
        if let p = phrase, p.last > 0, p.last <= nowT, nowT - p.last < Tune.Rhythm.landContinuationSec {
            log("land", syl, midi, rung, nil, p.last, 0, "cont")
            phrase = nil
            return 1
        }
        // protect = true：即使卡片已经飞出、手指已松开，这一声也按序完整播出
        let rec = fire(syl, midi: midi, at: nowT + Tune.Audio.scheduleLeadSec,
                       gain: Tune.Rhythm.landVolume * volume,
                       dur: min(syl.hitDur, Tune.Rhythm.landMaxDur),
                       tag: "land", isProtected: true)
        log("land", syl, midi, rung, rec, nowT, 0, "fire")
        phrase = nil
        return 1
    }

    // MARK: 阶段 4 · 组末合并（三连与菜单同帧）

    /// leadMs = 从现在到「确认菜单过冲升起」的毫秒数。连发不停，只是被装上终点。来源: rhythm.js:385-451
    ///
    /// v2 追加 `atEngineTime`：直接给一个**采样级的绝对落点**（= FrameAnchor.audioEngineTime）。
    /// 走 leadMs 的老路时 mergeAt 是"读一次 now() 再加偏移"，读 now() 那一刻的主线程抖动
    /// 会整体平移三连；给绝对时刻就没有这个误差，声音落点与画面首帧偏差能压进 1ms。
    @discardableResult
    func mergeRelease(pack packIn: SoundPack, maxCombo: Int, leadMs: Double,
                      atEngineTime: Double? = nil) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard volume > 0 else { return 0 }
        let nowT0 = sound.now()
        // 绝对锚点优先；换算回"从现在起多少 ms"供各处定时器使用
        let effectiveLeadMs = atEngineTime.map { max(0, ($0 - nowT0) * 1000) } ?? max(0, leadMs)
        guard packIn.isRhythm, let syl = SoundLibrary.loopSyllable(of: packIn) else {
            // 单音包：没有时间线可合并，按老规矩在菜单升起那一刻给一声。来源: rhythm.js:390-399
            let semis = 2 + min(1.0, Double(maxCombo) / 20) * 2
            let monoAt = atEngineTime ?? (nowT0 + effectiveLeadMs / 1000)
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, effectiveLeadMs - Tune.Rhythm.tripleLeadMs) / 1000) { [weak self] in
                self?.playMonoRaw(semis: semis, gain: self?.volume ?? 1, at: monoAt)
            }
            merged = true
            return 420
        }

        let nowT = nowT0
        let mergeAt = atEngineTime ?? (nowT + effectiveLeadMs / 1000)
        if let p = phrase, p.jiao {
            // 关键：不 stop、不重播。只给正在跑的连发装上终点 + 顶到最高档 + 顶到最快
            p.mergeAt = mergeAt
            p.top = true
            p.n = max(p.n, Tune.Rhythm.mergeMinShots)
            schedule(p)
        } else {
            // 快甩删除（叫声还没起）：直接把三连排在菜单那一刻，仍然只播一次
            clearTimer(phrase)
            phrase = nil
        }

        // 音高冲到最高级：连击的连续偏移（取本组最高连击）+ 五声音阶最高一级，封在 C6 以下
        let top = syl.midi(comboSemis: comboSemis(max(combo, maxCombo)), stepUp: syl.maxStepUp)
        var lastEnd: Double = 0
        for i in 0..<3 {
            let dur = i == 2 ? syl.dur : min(syl.hitDur, Tune.Rhythm.releaseHeadMaxDur)
            lastEnd = max(lastEnd, Tune.Rhythm.releaseAtsMs[i] + (dur / syl.rate(forMidi: top)) * 1000)
        }

        // 三连只提前 TRIPLE_LEAD(90ms) 入队 —— 否则会把还在跑的「叫」挤到三连之后。来源: rhythm.js:423-425
        let fireTriple: () -> Void = { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            if let q = self.phrase, q.mergeAt == mergeAt {
                self.clearTimer(q)
                q.jiao = false
            }
            for j in 0..<3 {
                let isLast = j == 2
                let at = mergeAt + Tune.Rhythm.releaseAtsMs[j] / 1000
                let dur = isLast ? syl.dur : min(syl.hitDur, Tune.Rhythm.releaseHeadMaxDur)
                let gain = (isLast ? Tune.Rhythm.releaseLastVolume
                            : Tune.Rhythm.releaseVolumeBase + Tune.Rhythm.releaseVolumeStep * Float(j)) * self.volume
                // 前两声不 protect（下一声会 20ms 接续淡出），末声 protect：整段拉长 + 尾音
                let rec = self.fire(syl, midi: top, at: at, gain: gain, dur: dur, tail: isLast,
                                    tag: "rel", isProtected: isLast,
                                    channel: SerialSyllableScheduler.mainChannel,
                                    gapMs: Tune.Rhythm.releaseGapMs)
                // 第一声「叫」真正被排到哪个采样点上 —— 组末"同帧"实测的音频侧读数就是它
                if j == 0 { GateTiming.shared.noteAudioFirstShot(engineTime: rec?.t ?? at) }
                self.log("rel", syl, top, 0, rec, at,
                         j > 0 ? Tune.Rhythm.releaseAtsMs[j] - Tune.Rhythm.releaseAtsMs[j - 1] : 0)
            }
        }
        let waitMs = max(0, effectiveLeadMs - Tune.Rhythm.tripleLeadMs)
        if waitMs <= 4 {
            fireTriple()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + waitMs / 1000, execute: fireTriple)
        }

        merged = true
        // 三连排完后把时间线收干净（连发定时器已经在 mergeAt 前自然停下）
        DispatchQueue.main.asyncAfter(deadline: .now() + (effectiveLeadMs + 260) / 1000) { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            if let q = self.phrase, q.mergeAt == mergeAt {
                self.clearTimer(q)
                self.phrase = nil
            }
        }
        return (effectiveLeadMs + lastEnd + Tune.Rhythm.tailDelay * Double(Tune.Rhythm.tailTaps) * 1000).rounded()
    }

    /// 非合并路径的组末释放（上滑走到闸门、或调试入口）。来源: rhythm.js:455-460
    ///
    /// `atEngineTime` 给了就把三连钉在那个采样点上（组末同帧用），否则维持 Demo 的"立刻"。
    @discardableResult
    func release(pack packIn: SoundPack, maxCombo: Int, atEngineTime: Double? = nil) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard volume > 0 else { return 0 }
        abort(relMs: Tune.Release.resetMs)
        return mergeRelease(pack: packIn, maxCombo: maxCombo, leadMs: 0, atEngineTime: atEngineTime)
    }

    // MARK: 单发命中（节奏音包的兜底路径 / 单音包）

    /// 来源: rhythm.js:465-507 `hit()`
    @discardableResult
    func hit(pack packIn: SoundPack, combo comboIn: Int, gain: Float = 1) -> Bool {
        lock.lock(); defer { lock.unlock() }
        combo = comboIn
        guard volume > 0 else { return false }
        guard packIn.isRhythm, let syl = SoundLibrary.loopSyllable(of: packIn) else {
            playMono(combo: comboIn, gain: gain * volume)
            return true
        }
        pack = packIn
        let midi = syl.midi(comboSemis: comboSemis(comboIn), stepUp: 0)
        let nowT = sound.now()
        let per = Tune.Rhythm.eighthNote(combo: comboIn)
        let qz = quantize(nowT, per: per)
        let rec = fire(syl, midi: midi, at: qz.t, gain: gain * volume,
                       dur: min(syl.hitDur, Tune.Rhythm.hitMaxDur), tag: "jiao", isProtected: true)
        log("hit", syl, midi, 0, rec, qz.t, 0, qz.quantized ? "quantized" : "immediate")
        return true
    }

    // MARK: 试听

    /// 节奏音包 → 三个音节的连读（由串行调度器衔接，间隙 PRE_GAP=18ms）；其他 → 只播一次。
    /// 都走独立的 'try' 声道，绝不碰手势时间线。来源: rhythm.js:515-537
    @discardableResult
    func preview(pack packIn: SoundPack) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard volume > 0 else { return 0 }
        guard packIn.isRhythm, !packIn.syllables.isEmpty else {
            playMono(combo: 1, gain: volume)
            return 1
        }
        sound.cancel(tag: "try", relMs: Tune.Rhythm.previewCancelMs)   // 上一次试听先收掉，不叠
        sound.clearChannel(SerialSyllableScheduler.tryChannel)
        var n = 0
        let base = sound.now() + Tune.Rhythm.previewLeadSec
        let syls = SoundLibrary.syllables(of: packIn)
        for (i, syl) in syls.enumerated() {
            let midi = syl.midi(comboSemis: 0, stepUp: 0)   // 试听不带连击：最低档 = 最接近原声
            let gain = volume * (i == syls.count - 1 ? 1 : Tune.Rhythm.previewVolume)
            // when 一律给 base：真正的起点由串行调度器排在上一音节之后，听感就是连读一个词
            let rec = fire(syl, midi: midi, at: base, gain: gain,
                           dur: min(syl.dur, Tune.Rhythm.previewMaxDur), tag: "try", isProtected: true,
                           channel: SerialSyllableScheduler.tryChannel, gapMs: Tune.Rhythm.previewGapMs)
            log("try", syl, midi, 3, rec, base, Tune.Rhythm.previewGapMs, "seq")
            n += 1
        }
        return n
    }

    // MARK: 单音包（Demo 的 builders.pop 合成音，iOS 侧用程序生成的采样代替）

    /// semis = riseOn ? min(12, max(0, combo - 1) * 0.7) : 0。来源: rhythm.js:354 / rhythm.js:477
    private func playMono(combo comboIn: Int, gain: Float) {
        let semis = riseOn ? min(12.0, Double(max(0, comboIn - 1)) * 0.7) : 0
        playMonoRaw(semis: semis, gain: gain)
    }

    private func playMonoRaw(semis: Double, gain: Float, at when: Double? = nil) {
        let syl = SoundLibrary.synthPop
        let opt = SliceOptions(dur: syl.hitDur, rate: pow(2, semis / 12), volume: gain,
                               tag: "mono", channel: SerialSyllableScheduler.mainChannel,
                               gapMs: Tune.Rhythm.gapMs, isProtected: true)
        sound.slice(syl, at: when ?? (sound.now() + Tune.Audio.scheduleLeadSec), options: opt)
    }

    // MARK: v14 DEBUG 探针：连击 → 音高映射表

    #if DEBUG
    /// `SC_PITCH=<maxCombo>`：把 combo 1…N 的音高逐条算出来落进 `sc-trace.log`，
    /// 并按 320ms 一声在**试听声道**上放一遍（不碰手势时间线、不删任何照片），
    /// 用来同时验证「数值单调连续」和「听感是不是平滑上行」。
    func debugPitchRamp(pack packIn: SoundPack, maxCombo: Int, play: Bool) {
        guard let syl = SoundLibrary.loopSyllable(of: packIn) else {
            SCTrace.log("SC_PITCH abort（音包 \(packIn.id) 取不到 loopSyllable）")
            return
        }
        let base = Double(syl.targetMidi[syl.targetMidi.count - 1])
        SCTrace.log("SC_PITCH begin pack=\(packIn.id) syl=\(syl.key) baseMidi=\(Int(base))"
                    + " perCombo=\(Tune.Rhythm.comboSemisPerCombo) cap=\(Tune.Rhythm.comboSemisCap)"
                    + " ceiling=\(Int(Tune.Rhythm.scaleCeilingMidi))")
        for c in 1...max(1, maxCombo) {
            let semis = Tune.Rhythm.comboSemis(forCombo: c)
            let m0 = syl.midi(comboSemis: semis, stepUp: 0)
            let mTop = syl.midi(comboSemis: semis, stepUp: syl.maxStepUp)
            // 同一台机器上 v13 的老口径（四档）拿来对照
            let old = syl.midi(atTier: Tune.Rhythm.pitchTier(forCombo: c))
            SCTrace.log(String(format: "SC_PITCH combo=%d semis=%.2f midi=%.2f rate=%.4f"
                               + " midiTop=%.2f rateTop=%.4f v13Midi=%.2f v13Rate=%.4f",
                               c, semis, m0, syl.rate(forMidi: m0),
                               mTop, syl.rate(forMidi: mTop),
                               old, syl.rate(forMidi: old)))
            guard play else { continue }
            let at = sound.now() + Tune.Rhythm.previewLeadSec + Double(c - 1) * 0.32
            fire(syl, midi: m0, at: at, gain: volume,
                 dur: min(syl.hitDur, Tune.Rhythm.previewMaxDur), tag: "try", isProtected: true,
                 channel: SerialSyllableScheduler.tryChannel, gapMs: Tune.Rhythm.previewGapMs)
        }
        SCTrace.log("SC_PITCH end played=\(play)")
    }
    #endif
}
